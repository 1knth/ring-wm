import CoreGraphics
import RingPolicy
import RingRender
import Foundation

struct AgentApp: Equatable {
    let startedAt: TimeInterval
    let slot: String?
    let workspace: String
    var assignedSpace: UInt64?

    init(startedAt: TimeInterval, slot: String? = nil) {
        self.startedAt = startedAt
        self.slot = slot
        self.workspace = WindowManager.agentWorkspace(for: slot)
    }
}

struct BorrowedWindow: Equatable {
    let pid: Int32
    let slot: String?
}

struct AgentSession: Equatable {
    var slot: String?
    var workspace: String?
    var pids: [Int32]
    var borrowedPIDs: [Int32]
    var windowIDs: [UInt32]
    var borrowedWindowIDs: [UInt32]
    var recording: Bool
    var visible: Bool

    var json: [String: Any] {
        [
            "slot": slot ?? NSNull(),
            "workspace": workspace ?? NSNull(),
            "pids": pids.map(Int.init),
            "borrowed_pids": borrowedPIDs.map(Int.init),
            "window_ids": windowIDs.map(Int.init),
            "borrowed_window_ids": borrowedWindowIDs.map(Int.init),
            "recording": recording,
            "visible": visible,
        ]
    }
}

struct AgentWindow: Equatable {
    var id: UInt32
    var pid: Int32
    var frame: CGRect
    /// 0 for an ordinary window; a menu or a popup is far above.
    var level: Int
    var title: String
    var workspace: String?
    var isInSight: Bool
    var borrowed: Bool = false

    var json: [String: Any] {
        ["id": Int(id), "pid": Int(pid), "level": level, "title": title, "workspace": workspace ?? NSNull(),
         "visible": isInSight, "borrowed": borrowed,
         "rect": ["x": Int(frame.minX), "y": Int(frame.minY), "width": Int(frame.width), "height": Int(frame.height)]]
    }
}

extension WindowManager {
    static let agentWorkspace = "agent"

    static func agentWorkspace(for slot: String?) -> String {
        slot.map { "\(agentWorkspace)-\($0)" } ?? agentWorkspace
    }

    static func isAgentWorkspace(_ name: String) -> Bool {
        name == agentWorkspace || name.hasPrefix("\(agentWorkspace)-")
    }

    func adoptAgent(_ pid: Int32, slot: String? = nil) -> Bool {
        guard let startedAt = processStart(pid) else { return false }
        cancelAgentDisplayTeardown()
        agents[pid] = AgentApp(startedAt: startedAt, slot: slot)
        return true
    }

    func forgetEndedAgents() {
        let beforeAgents = agents.count
        let beforeBorrowed = borrowedWindows.count
        agents = agents.filter { pid, app in processStart(pid) == app.startedAt }
        borrowedWindows = borrowedWindows.filter { id, borrowed in
            server.facts(id)?.pid == borrowed.pid
        }
        if agents.count != beforeAgents || borrowedWindows.count != beforeBorrowed {
            scheduleAgentDisplayTeardownIfIdle(resetRetries: true)
        }
    }

    func agentSessions() -> [AgentSession] {
        forgetEndedAgents()
        struct Bucket {
            var launchedWorkspace: String?
            var launchedPIDs: [Int32] = []
            var borrowed: [(id: UInt32, pid: Int32)] = []
        }
        var grouped: [String?: Bucket] = [:]
        for (pid, app) in agents {
            var entry = grouped[app.slot] ?? Bucket()
            entry.launchedWorkspace = app.workspace
            entry.launchedPIDs.append(pid)
            grouped[app.slot] = entry
        }
        for (windowID, borrowed) in borrowedWindows {
            var entry = grouped[borrowed.slot] ?? Bucket()
            entry.borrowed.append((id: windowID, pid: borrowed.pid))
            grouped[borrowed.slot] = entry
        }
        let ordered = grouped.sorted { lhs, rhs in
            switch (lhs.key, rhs.key) {
            case (nil, nil): false
            case (nil, _): true
            case (_, nil): false
            case (let left?, let right?): left < right
            }
        }
        return ordered.map { slot, entry in
            let launchedPIDs = entry.launchedPIDs.sorted()
            let borrowedPIDs = Set(entry.borrowed.map(\.pid)).sorted()
            var windowFacts: [UInt32: ServerFacts] = [:]
            for pid in launchedPIDs {
                for (id, facts) in server.windows(of: pid) {
                    windowFacts[id] = facts
                }
            }
            let borrowedWindowIDs = entry.borrowed.map(\.id).sorted()
            for id in borrowedWindowIDs {
                if let facts = server.facts(id) {
                    windowFacts[id] = facts
                }
            }
            let windowIDs = windowFacts.keys.sorted()
            let recording = windowIDs.contains { server.isRecording($0) }
            let workspace: String?
            if let launchedWorkspace = entry.launchedWorkspace {
                workspace = launchedWorkspace
            } else {
                let workspaces = Set(borrowedWindowIDs.compactMap { tree.con(window: $0)?.workspace?.name })
                workspace = workspaces.count == 1 ? workspaces.first : nil
            }
            let workspaceVisible = entry.launchedWorkspace
                .flatMap { tree.existingWorkspace(named: $0) }
                .map { tree.isVisible(workspace: $0) } ?? false
            let visible = workspaceVisible || windowFacts.contains { isInSight($0.key, $0.value) }
            return AgentSession(
                slot: slot,
                workspace: workspace,
                pids: launchedPIDs,
                borrowedPIDs: borrowedPIDs,
                windowIDs: windowIDs,
                borrowedWindowIDs: borrowedWindowIDs,
                recording: recording,
                visible: visible
            )
        }
    }

    // A menu, a popup or a tooltip is a window of its own that never enters the tree. AppKit attaches its
    // menus to the window they belong to, and they are on its Space. A window that is not attached, as every
    // popup of a Java app, comes up on the Space the display shows: in front of the user, while the window it
    // belongs to is on a workspace that is not shown (measured on macOS 15.7.7). So an
    // agent's app is told to open its windows on the Space of its window, and one that comes up somewhere
    // else all the same is moved there.

    @discardableResult
    func ensureAgentDisplay() -> AgentDisplayInfo? {
        cancelAgentDisplayTeardown()
        let display = server.ensureAgentDisplay()
        updatePointerFence()
        return display
    }

    func cancelAgentDisplayTeardown() {
        agentDisplayTeardown?.cancel()
        agentDisplayTeardown = nil
        agentDisplayTeardownRetries = 0
    }

    func scheduleAgentDisplayTeardownIfIdle(resetRetries: Bool = false, seen: [UInt32: ServerFacts]? = nil) {
        guard isRunning, !isEvacuatingAgentDisplay, server.hasAgentDisplayHandle else { return }
        guard agents.isEmpty, borrowedWindows.isEmpty else {
            cancelAgentDisplayTeardown()
            return
        }
        if resetRetries {
            agentDisplayTeardownRetries = 0
        } else if agentDisplayTeardownRetries >= Self.agentDisplayIdleTeardownMaxRetries {
            if let ad = server.agentDisplay {
                let remaining = windowsRemainingOnAgentDisplay(ad, seen: seen ?? server.windows(known: Set(records.keys)))
                guard !remaining.hasAny else { return }
            }
            agentDisplayTeardownRetries = 0
        }
        guard agentDisplayTeardown == nil else { return }
        agentDisplayTeardown = scheduler.after(Self.agentDisplayIdleTeardownDelay) { [weak self] in
            self?.performAgentDisplayIdleTeardown()
        }
    }

    private func performAgentDisplayIdleTeardown() {
        agentDisplayTeardown = nil
        guard isRunning, !isEvacuatingAgentDisplay, server.hasAgentDisplayHandle else {
            agentDisplayTeardownRetries = 0
            return
        }
        forgetEndedAgents()
        guard agents.isEmpty, borrowedWindows.isEmpty else {
            agentDisplayTeardownRetries = 0
            return
        }
        if isPausedForPermission || isMissionControlActive || commitScheduled || !movedToVerify.isEmpty || server.hasActiveRecordings {
            retryAgentDisplayTeardown()
            return
        }
        if let ad = server.agentDisplay {
            let remaining = windowsRemainingOnAgentDisplay(ad, seen: server.windows(known: Set(records.keys)))
            if remaining.hasAny {
                if remaining.hasManaged { scheduleCommit() }
                retryAgentDisplayTeardown()
                return
            }
        }
        cancelAgentDisplayTeardown()
        server.releaseAgentDisplay()
        updatePointerFence()
    }

    private func retryAgentDisplayTeardown() {
        guard agentDisplayTeardownRetries < Self.agentDisplayIdleTeardownMaxRetries else { return }
        agentDisplayTeardownRetries += 1
        guard agentDisplayTeardown == nil else { return }
        agentDisplayTeardown = scheduler.after(Self.agentDisplayIdleTeardownDelay) { [weak self] in
            self?.performAgentDisplayIdleTeardown()
        }
    }

    private func isFactsOnAgentDisplay(_ facts: ServerFacts, on ad: AgentDisplayInfo, requireActiveState: Bool) -> Bool {
        guard facts.exists, facts.pid != ownPID else { return false }
        if usesSpaces, ad.spaceID != 0, facts.spaceID == ad.spaceID { return true }
        if requireActiveState, !facts.isVisible, !facts.isMinimized, !facts.isAppHidden { return false }
        guard !facts.frame.isEmpty else { return false }
        return ad.frame.contains(CGPoint(x: facts.frame.midX, y: facts.frame.midY))
    }

    private func windowsRemainingOnAgentDisplay(_ ad: AgentDisplayInfo,
                                                seen: [UInt32: ServerFacts]?) -> (hasAny: Bool, hasManaged: Bool) {
        for record in records.values where record.stage == .managed {
            if isFactsOnAgentDisplay(record.facts, on: ad, requireActiveState: false)
                || (seen?[record.id].map { isFactsOnAgentDisplay($0, on: ad, requireActiveState: false) } ?? false) {
                return (true, true)
            }
        }
        guard let seen else { return (true, false) }
        let hasLive = seen.values.contains { isFactsOnAgentDisplay($0, on: ad, requireActiveState: true) }
        return (hasLive, false)
    }

    func updatePointerFence() {
        if server.hasAgentDisplayHandle {
            input.allowedPointerRects = tree.outputs.compactMap { $0.output?.frame }
        } else {
            input.allowedPointerRects = []
        }
    }

    func isHostedOnAgentDisplay(_ placement: WindowPlacement, record: WindowRecord,
                                on agentDisplay: AgentDisplayInfo?) -> Bool {
        guard agentDisplay != nil, !placement.isVisible else { return false }
        return agents[record.pid] != nil || borrowedWindows[placement.window]?.pid == record.pid
    }

    func isHostedOnAgentDisplay(_ window: UInt32, on agentDisplay: AgentDisplayInfo?) -> Bool {
        guard let placement = lastRender?.placement(of: window),
              let record = records[window], record.stage == .managed else { return false }
        return isHostedOnAgentDisplay(placement, record: record, on: agentDisplay)
    }

    func isHostedOnAgentDisplay(_ window: UInt32) -> Bool {
        isHostedOnAgentDisplay(window, on: server.agentDisplay)
    }

    static let agentDisplayMenuBarHeight: CGFloat = 32
    static let agentDisplayCascadeStep: CGFloat = 24
    static let agentDisplayEvacuationTimeout: TimeInterval = 0.5
    static let agentDisplayIdleTeardownDelay: TimeInterval = 1.5
    static let agentDisplayIdleTeardownMaxRetries = 5

    func agentDisplayUsableFrame(on display: AgentDisplayInfo) -> CGRect {
        let topInset = display.frame.height > Self.agentDisplayMenuBarHeight ? Self.agentDisplayMenuBarHeight : 0
        return CGRect(
            x: display.frame.minX,
            y: display.frame.minY + topInset,
            width: max(display.frame.width, 1),
            height: max(display.frame.height - topInset, 1)
        )
    }

    private func agentDisplayCascadeMetrics(on display: AgentDisplayInfo, count: Int)
        -> (usable: CGRect, maxCascade: CGFloat, step: CGFloat, totalSpan: CGFloat)
    {
        let usable = agentDisplayUsableFrame(on: display)
        let maxCascade = min(max(usable.width - min(usable.width, 320), 0),
                             max(usable.height - min(usable.height, 240), 0))
        guard count > 1 else { return (usable, maxCascade, 0, 0) }
        let intervals = CGFloat(count - 1)
        let rawSpan = intervals * Self.agentDisplayCascadeStep
        let step = rawSpan > maxCascade
            ? max(4, maxCascade / intervals)
            : Self.agentDisplayCascadeStep
        let totalSpan = min(intervals * step, maxCascade)
        return (usable, maxCascade, step, totalSpan)
    }

    func agentDisplayClampedSize(for placement: WindowPlacement, on display: AgentDisplayInfo, count: Int) -> CGSize {
        let metrics = agentDisplayCascadeMetrics(on: display, count: count)
        return CGSize(
            width: min(max(placement.frame.width, 1), max(metrics.usable.width - metrics.totalSpan, 1)),
            height: min(max(placement.frame.height, 1), max(metrics.usable.height - metrics.totalSpan, 1))
        )
    }

    func agentDisplayFrame(for placement: WindowPlacement, on display: AgentDisplayInfo,
                           index: Int, count: Int) -> CGRect {
        let metrics = agentDisplayCascadeMetrics(on: display, count: count)
        let offset = count > 1 ? min(CGFloat(index) * metrics.step, metrics.maxCascade) : 0
        let origin = CGPoint(x: metrics.usable.minX + offset, y: metrics.usable.minY + offset)
        return CGRect(origin: origin, size: agentDisplayClampedSize(for: placement, on: display, count: count))
    }

    func isOnAgentDisplay(_ window: UInt32, _ facts: ServerFacts, on agentDisplay: AgentDisplayInfo?) -> Bool {
        guard let ad = agentDisplay else { return false }
        if usesSpaces, ad.spaceID != 0, facts.spaceID == ad.spaceID { return true }
        if isHostedOnAgentDisplay(window, on: ad) { return true }
        if !facts.frame.isEmpty {
            let center = CGPoint(x: facts.frame.midX, y: facts.frame.midY)
            if ad.frame.contains(center) { return true }
        }
        return false
    }

    func isOnAgentDisplay(_ window: UInt32, _ facts: ServerFacts) -> Bool {
        isOnAgentDisplay(window, facts, on: server.agentDisplay)
    }

    func evacuateAgentDisplay() {
        cancelAgentDisplayTeardown()
        guard !isEvacuatingAgentDisplay else { return }
        guard let ad = server.agentDisplay else {
            server.releaseAgentDisplay()
            updatePointerFence()
            return
        }
        isEvacuatingAgentDisplay = true
        defer { isEvacuatingAgentDisplay = false }
        server.stopRecordings()
        var moves: [UInt64: [UInt32]] = [:]
        var frameWrites: [(id: UInt32, record: WindowRecord, frame: CGRect)] = []
        let fallbackFrame = tree.outputs.first?.output?.visibleFrame ?? tree.outputs.first?.output?.frame
        let fallbackHome = tree.outputs.first?.output.flatMap { spaceKeys[$0.uuid] }.flatMap { stages.home[$0] }
            ?? stages.home.values.first
            ?? displaySpaces.first?.shown
        for id in records.keys.sorted() {
            guard let record = records[id], record.stage == .managed,
                  isOnAgentDisplay(id, record.facts, on: ad) else { continue }
            if usesSpaces {
                let outputUUID = tree.con(window: id)?.outputCon?.output?.uuid ?? tree.outputs.first?.output?.uuid
                let key = outputUUID.flatMap { spaceKeys[$0] }
                if let home = key.flatMap({ stages.home[$0] }) ?? fallbackHome, record.facts.spaceID != home {
                    moves[home, default: []].append(id)
                }
            }
            if let targetFrame = lastRender?.placement(of: id)?.frame ?? fallbackFrame {
                frameWrites.append((id, record, targetFrame))
            }
        }
        for space in moves.keys.sorted() {
            guard let windows = moves[space], server.move(windows, toSpace: space) else { continue }
            for id in windows {
                records[id]?.facts.spaceID = space
            }
        }
        if apps.isTrusted {
            var pendingWrites = 0
            for entry in frameWrites {
                ledger.invalidate(entry.id)
                pendingWrites += 1
                apps.setFrame(entry.id, pid: entry.record.pid, to: entry.frame) { _ in
                    pendingWrites -= 1
                }
                entry.record.facts.frame = entry.frame
            }
            if pendingWrites > 0 {
                scheduler.pump(until: { pendingWrites == 0 }, timeout: Self.agentDisplayEvacuationTimeout)
            }
        }
        server.releaseAgentDisplay()
        updatePointerFence()
    }

    private func isAgentWorkspaceVisible(for pid: Int32) -> Bool {
        guard let workspaceName = agents[pid]?.workspace,
              let workspace = tree.existingWorkspace(named: workspaceName) else {
            return false
        }
        return tree.isVisible(workspace: workspace)
    }

    private func spaceOfManagedWindows(_ pid: Int32) -> UInt64? {
        let windows = records.values.filter { $0.pid == pid && $0.stage == .managed }.map(\.id).sorted()
        if let wanted = windows.lazy.compactMap({ self.wantedSpaces[$0] }).first {
            return wanted
        }
        if usesSpaces, let ad = server.agentDisplay, ad.spaceID != 0,
           agents[pid] != nil, !isAgentWorkspaceVisible(for: pid) {
            return ad.spaceID
        }
        return nil
    }

    private func spaceForUnmanagedWindows(_ pid: Int32) -> UInt64? {
        let own = records.values.filter { $0.pid == pid }
        if own.contains(where: { $0.stage == .managed }) { return spaceOfManagedWindows(pid) }
        guard usesSpaces else { return nil }
        if let ad = server.agentDisplay, ad.spaceID != 0,
           agents[pid] != nil, !isAgentWorkspaceVisible(for: pid) {
            return ad.spaceID
        }
        guard let first = own.filter(\.isLeftAlone).min(by: { $0.id < $1.id }),
              let display = displaySpaces.first(where: { $0.spaces.contains { $0.id == first.facts.spaceID } }) else { return nil }
        return stages.backstage[display.display]
    }

    /// Has each agent's app open its windows where its window is. With every commit: the Space changes when
    /// the user goes to the workspace, or moves the window to another.
    func directAgents() {
        for (pid, app) in agents {
            guard let space = spaceOfManagedWindows(pid), app.assignedSpace != space else { continue }
            agents[pid]?.assignedSpace = space
            server.assign(pid, toSpace: space)
        }
    }

    func hideStrayAgentWindows() {
        for pid in agents.keys.sorted() {
            guard let space = spaceForUnmanagedWindows(pid) else { continue }
            let strays = server.windows(of: pid).filter { isStray($0.key, $0.value, from: space) }.keys.sorted()
            hide(strays, of: pid, on: space)
        }
    }

    func hideNewAgentWindow(_ window: UInt32, pid: Int32) {
        guard isRunning, !isPausedForPermission, agents[pid] != nil, let space = spaceOfManagedWindows(pid),
              let facts = server.facts(window), isStray(window, facts, from: space) else { return }
        hide([window], of: pid, on: space)
    }

    private func isStray(_ window: UInt32, _ facts: ServerFacts, from space: UInt64) -> Bool {
        guard facts.parentID == 0, facts.isVisible, facts.spaceID != space else { return false }
        guard let record = records[window] else { return true }
        return record.isLeftAlone || record.stage == .dormant
    }

    private func hide(_ windows: [UInt32], of pid: Int32, on space: UInt64) {
        guard !windows.isEmpty, server.move(windows, toSpace: space) else { return }
        Log.debug("Space \(space) gets windows \(windows), which \(pid) opened elsewhere")
        if server.frontPID() == pid { scheduleFocusCheck() }
    }

    private func agentWindow(id: UInt32, facts: ServerFacts, borrowed: Bool) -> AgentWindow {
        let con = tree.con(window: id)
        return AgentWindow(id: id, pid: facts.pid, frame: facts.frame, level: facts.level,
                           title: con?.window?.title ?? records[id]?.description?.facts.title ?? "",
                           workspace: con?.workspace?.name, isInSight: isInSight(id, facts),
                           borrowed: borrowed)
    }

    func windows(ofApps pids: [Int32], borrowedIDs: [UInt32] = []) -> [AgentWindow] {
        var seen: Set<UInt32> = []
        var result: [AgentWindow] = []
        for pid in pids {
            for (id, facts) in server.windows(of: pid).sorted(by: { $0.key < $1.key }) {
                guard seen.insert(id).inserted else { continue }
                let isBorrowed = borrowedWindows[id]?.pid == pid
                result.append(agentWindow(id: id, facts: facts, borrowed: isBorrowed))
            }
        }
        for id in borrowedIDs.sorted() {
            guard seen.insert(id).inserted, let borrowed = borrowedWindows[id],
                  let facts = server.facts(id), facts.pid == borrowed.pid else { continue }
            result.append(agentWindow(id: id, facts: facts, borrowed: true))
        }
        return result
    }

    func isInSight(_ window: UInt32, _ facts: ServerFacts) -> Bool {
        guard facts.isVisible else { return false }
        if isOnAgentDisplay(window, facts) { return false }
        guard usesSpaces else {
            guard !facts.isMinimized, !facts.isAppHidden else { return false }
            if let placement = lastRender?.placement(of: window) { return placement.isVisible }
            var current = facts
            var visited: Set<UInt32> = [window]
            while current.parentID != 0, visited.count <= 16 {
                let parentID = current.parentID
                guard visited.insert(parentID).inserted else { return false }
                if let placement = lastRender?.placement(of: parentID) { return placement.isVisible }
                guard let parentFacts = server.facts(parentID) else { return false }
                current = parentFacts
            }
            return isVisibleUnmanagedWindow(current)
        }
        guard stages.owns(facts.spaceID) else { return true }
        guard let workspace = stages.workspace(onStage: facts.spaceID).flatMap({ tree.con(id: $0) }) else { return false }
        return tree.isVisible(workspace: workspace)
    }
}
