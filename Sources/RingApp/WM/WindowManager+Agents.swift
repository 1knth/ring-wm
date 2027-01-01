import CoreGraphics
import RingModel
import RingPolicy
import RingRender
import RingTree
import Foundation

struct AgentApp: Equatable {
    let startedAt: TimeInterval
    let slot: String?
    let workspace: String
    var assignedSpace: UInt64?
    var directsNewWindows = true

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
        Tree.isAgentWorkspaceName(name)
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
            scheduleAgentDisplayTeardownIfIdle()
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
    }

    func scheduleAgentDisplayTeardownIfIdle() {
        guard isRunning, !isEvacuatingAgentDisplay, server.hasAgentDisplayHandle else { return }
        guard agents.isEmpty, borrowedWindows.isEmpty else {
            cancelAgentDisplayTeardown()
            return
        }
        guard agentDisplayTeardown == nil else { return }
        agentDisplayTeardown = scheduler.after(Self.agentDisplayIdleTeardownDelay) { [weak self] in
            self?.performAgentDisplayIdleTeardown()
        }
    }

    private func performAgentDisplayIdleTeardown() {
        agentDisplayTeardown = nil
        guard isRunning, !isEvacuatingAgentDisplay, server.hasAgentDisplayHandle else { return }
        forgetEndedAgents()
        guard agents.isEmpty, borrowedWindows.isEmpty else { return }
        if isPausedForPermission || isMissionControlActive || commitScheduled || !movedToVerify.isEmpty || server.hasActiveRecordings {
            return
        }
        if let ad = server.agentDisplay {
            let remaining = windowsRemainingOnAgentDisplay(ad, seen: server.windows(known: Set(records.keys)))
            if remaining.hasAny {
                if remaining.hasManaged { scheduleCommit() }
                return
            }
        }
        server.releaseAgentDisplay()
        updatePointerFence()
    }

    private func isOnAgentDisplayGeometry(_ facts: ServerFacts, on ad: AgentDisplayInfo) -> Bool {
        if usesSpaces, ad.spaceID != 0, facts.spaceID == ad.spaceID { return true }
        guard !facts.frame.isEmpty else { return false }
        return ad.frame.contains(CGPoint(x: facts.frame.midX, y: facts.frame.midY))
    }

    private func isFactsOnAgentDisplay(_ facts: ServerFacts, on ad: AgentDisplayInfo, requireActiveState: Bool) -> Bool {
        guard facts.exists, facts.pid != ownPID else { return false }
        if requireActiveState, !facts.isVisible, !facts.isMinimized, !facts.isAppHidden { return false }
        return isOnAgentDisplayGeometry(facts, on: ad)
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

    struct AgentDisplayCascade {
        let usable: CGRect
        let maxCascade: CGFloat
        let step: CGFloat
        let totalSpan: CGFloat

        func clampedSize(for placement: WindowPlacement) -> CGSize {
            CGSize(
                width: min(max(placement.frame.width, 1), max(usable.width - totalSpan, 1)),
                height: min(max(placement.frame.height, 1), max(usable.height - totalSpan, 1))
            )
        }

        func frame(for placement: WindowPlacement, index: Int, count: Int) -> CGRect {
            let offset = count > 1 ? min(CGFloat(index) * step, maxCascade) : 0
            return CGRect(
                origin: CGPoint(x: usable.minX + offset, y: usable.minY + offset),
                size: clampedSize(for: placement)
            )
        }
    }

    static let agentDisplayMenuBarHeight: CGFloat = 32
    static let agentDisplayCascadeStep: CGFloat = 24
    static let agentDisplayEvacuationTimeout: TimeInterval = 0.5
    static let agentDisplayRestoreWaitTimeout: TimeInterval = 0.8
    static let agentDisplayIdleTeardownDelay: TimeInterval = 30.0

    func agentDisplayUsableFrame(on display: AgentDisplayInfo) -> CGRect {
        let topInset = display.frame.height > Self.agentDisplayMenuBarHeight ? Self.agentDisplayMenuBarHeight : 0
        return CGRect(
            x: display.frame.minX,
            y: display.frame.minY + topInset,
            width: max(display.frame.width, 1),
            height: max(display.frame.height - topInset, 1)
        )
    }

    func agentDisplayCascade(on display: AgentDisplayInfo, count: Int) -> AgentDisplayCascade {
        let usable = agentDisplayUsableFrame(on: display)
        let maxCascade = min(max(usable.width - min(usable.width, 320), 0),
                             max(usable.height - min(usable.height, 240), 0))
        guard count > 1 else {
            return AgentDisplayCascade(usable: usable, maxCascade: maxCascade, step: 0, totalSpan: 0)
        }
        let intervals = CGFloat(count - 1)
        let rawSpan = intervals * Self.agentDisplayCascadeStep
        let step = rawSpan > maxCascade
            ? max(4, maxCascade / intervals)
            : Self.agentDisplayCascadeStep
        let totalSpan = min(intervals * step, maxCascade)
        return AgentDisplayCascade(usable: usable, maxCascade: maxCascade, step: step, totalSpan: totalSpan)
    }

    func agentDisplayFrame(for placement: WindowPlacement, on display: AgentDisplayInfo,
                           index: Int, count: Int) -> CGRect {
        agentDisplayCascade(on: display, count: count).frame(for: placement, index: index, count: count)
    }

    func isOnAgentDisplay(_ window: UInt32, _ facts: ServerFacts, on agentDisplay: AgentDisplayInfo?) -> Bool {
        guard let ad = agentDisplay else { return false }
        return isOnAgentDisplayGeometry(facts, on: ad) || isHostedOnAgentDisplay(window, on: ad)
    }

    func evacuateAgentDisplay() {
        cancelAgentDisplayTeardown()
        guard !isEvacuatingAgentDisplay else { return }
        isEvacuatingAgentDisplay = true
        defer { isEvacuatingAgentDisplay = false }
        if let ad = server.agentDisplay {
            server.stopRecordings()
            var moves: [UInt64: [UInt32]] = [:]
            var frameWrites: [(id: UInt32, pid: Int32, frame: CGRect)] = []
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
                    frameWrites.append((id, record.pid, targetFrame))
                }
            }
            for id in hiddenAgentFrames.keys.sorted() where records[id]?.stage != .managed {
                guard let savedFrame = hiddenAgentFrames[id],
                      let facts = server.facts(id),
                      isOnAgentDisplayGeometry(facts, on: ad) else { continue }
                hiddenAgentFrames[id] = nil
                parkedAgentStrays.remove(id)
                frameWrites.append((id, facts.pid, savedFrame))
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
                    cancelGlide(entry.id)
                    ledger.invalidate(entry.id)
                    pendingWrites += 1
                    apps.setFrame(entry.id, pid: entry.pid, to: entry.frame) { _ in
                        pendingWrites -= 1
                    }
                    records[entry.id]?.facts.frame = entry.frame
                }
                if pendingWrites > 0 {
                    scheduler.pump(until: { pendingWrites == 0 }, timeout: Self.agentDisplayEvacuationTimeout)
                }
            }
        }
        server.releaseAgentDisplay()
        updatePointerFence()
        if server.hasPendingVirtualDisplayRestore {
            scheduler.pump(until: { !self.server.hasPendingVirtualDisplayRestore },
                           timeout: Self.agentDisplayRestoreWaitTimeout)
        }
    }

    private func hiddenAgentDisplaySpace(for pid: Int32) -> UInt64? {
        guard usesSpaces, let ad = server.agentDisplay, ad.spaceID != 0,
              let workspaceName = agents[pid]?.workspace else { return nil }
        if let workspace = tree.existingWorkspace(named: workspaceName), tree.isVisible(workspace: workspace) {
            return nil
        }
        return ad.spaceID
    }

    private func spaceOfManagedWindows(_ pid: Int32) -> UInt64? {
        let windows = records.values.filter { $0.pid == pid && $0.stage == .managed }.map(\.id).sorted()
        return windows.lazy.compactMap { self.wantedSpaces[$0] }.first ?? hiddenAgentDisplaySpace(for: pid)
    }

    private func spaceForUnmanagedWindows(_ pid: Int32) -> UInt64? {
        let own = records.values.filter { $0.pid == pid }
        if own.contains(where: { $0.stage == .managed }) { return spaceOfManagedWindows(pid) }
        guard usesSpaces else { return nil }
        if let space = hiddenAgentDisplaySpace(for: pid) { return space }
        guard let first = own.filter(\.isLeftAlone).min(by: { $0.id < $1.id }),
              let display = displaySpaces.first(where: { $0.spaces.contains { $0.id == first.facts.spaceID } }) else { return nil }
        return stages.backstage[display.display]
    }

    /// Has each agent's app open its windows where its window is. With every commit: the Space changes when
    /// the user goes to the workspace, or moves the window to another.
    func directAgents() {
        for (pid, app) in agents where app.directsNewWindows {
            guard let space = spaceOfManagedWindows(pid), app.assignedSpace != space else { continue }
            agents[pid]?.assignedSpace = space
            server.assign(pid, toSpace: space)
        }
    }

    func hideStrayAgentWindows() {
        if usesSpaces {
            for pid in agents.keys.sorted() {
                guard let space = spaceForUnmanagedWindows(pid) else { continue }
                let strays = server.windows(of: pid).filter { isStray($0.key, $0.value, from: space) }.keys.sorted()
                hide(strays, of: pid, on: space)
            }
            return
        }
        guard !isPausedForPermission else { return }
        var liveWindows: Set<UInt32> = []
        var windowsByPID: [Int32: [UInt32: ServerFacts]] = [:]
        for pid in agents.keys.sorted() {
            let windows = server.windows(of: pid)
            windowsByPID[pid] = windows
            liveWindows.formUnion(windows.keys)
        }
        let tracked = Set(hiddenAgentFrames.keys)
            .union(parkedAgentStrays)
            .union(unmovableAgentStrays)
            .union(inFlightAgentStrayMoves.keys)
        for id in tracked where !liveWindows.contains(id) && server.facts(id) == nil {
            hiddenAgentFrames[id] = nil
            parkedAgentStrays.remove(id)
            unmovableAgentStrays.remove(id)
            inFlightAgentStrayMoves[id] = nil
        }
        for pid in agents.keys.sorted() where shouldHideAgentStraysWithoutSpaces(for: pid) {
            for (window, facts) in (windowsByPID[pid] ?? [:]).sorted(by: { $0.key < $1.key }) {
                guard isStrayWithoutSpaces(window, facts) else { continue }
                hideAgentWindowWithoutSpaces(window, pid: pid, facts: facts)
            }
        }
    }

    func hideNewAgentWindow(_ window: UInt32, pid: Int32) {
        guard isRunning, !isPausedForPermission, agents[pid] != nil,
              let facts = server.facts(window) else { return }
        if usesSpaces {
            guard let space = spaceOfManagedWindows(pid), isStray(window, facts, from: space) else { return }
            hide([window], of: pid, on: space)
            return
        }
        guard shouldHideAgentStraysWithoutSpaces(for: pid), isStrayWithoutSpaces(window, facts, includeDescribing: true) else {
            return
        }
        hideAgentWindowWithoutSpaces(window, pid: pid, facts: facts)
    }

    func restoreVisibleAgentStrays() {
        guard !usesSpaces, !hiddenAgentFrames.isEmpty, apps.isTrusted else { return }
        for id in hiddenAgentFrames.keys.sorted() {
            guard records[id]?.stage != .managed, let facts = server.facts(id) else {
                hiddenAgentFrames[id] = nil
                parkedAgentStrays.remove(id)
                continue
            }
            if agents[facts.pid] != nil, shouldHideAgentStraysWithoutSpaces(for: facts.pid) {
                continue
            }
            guard let saved = hiddenAgentFrames.removeValue(forKey: id) else { continue }
            parkedAgentStrays.remove(id)
            inFlightAgentStrayMoves[id] = nil
            apps.setFrame(id, pid: facts.pid, to: saved, current: facts.frame) { [weak self] actual in
                guard let self, let actual, self.records[id]?.stage != .managed else { return }
                self.records[id]?.facts.frame = actual
            }
        }
    }

    private func shouldHideAgentStraysWithoutSpaces(for pid: Int32) -> Bool {
        if let workspaceName = agents[pid]?.workspace,
           let workspace = tree.existingWorkspace(named: workspaceName),
           tree.isVisible(workspace: workspace) {
            return false
        }
        if let render = lastRender {
            let hasVisibleManaged = render.windows.contains { placement in
                placement.isVisible && records[placement.window]?.stage == .managed && records[placement.window]?.pid == pid
            }
            if hasVisibleManaged { return false }
        }
        return true
    }

    private func isStrayWithoutSpaces(_ window: UInt32, _ facts: ServerFacts, includeDescribing: Bool = false) -> Bool {
        guard isVisibleUnmanagedWindow(facts),
              inFlightAgentStrayMoves[window] == nil,
              !unmovableAgentStrays.contains(window) else { return false }
        if let record = records[window] {
            if record.stage == .managed { return false }
            if record.stage == .describing && !includeDescribing { return false }
            if record.stage != .describing && !record.isLeftAlone && record.stage != .dormant { return false }
        }
        if let ad = server.agentDisplay {
            return !isOnAgentDisplayGeometry(facts, on: ad)
        }
        if isOffPhysicalScreens(facts.frame) { return false }
        parkedAgentStrays.remove(window)
        return true
    }

    private func physicalScreenAreas() -> [ScreenArea] {
        tree.outputs.compactMap(\.output).map { ScreenArea(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    private func isOffPhysicalScreens(_ frame: CGRect) -> Bool {
        let screens = physicalScreenAreas()
        guard !screens.isEmpty else { return false }
        return !screens.contains { screen in
            let overlap = screen.area.intersection(frame)
            return !overlap.isNull && overlap.width > 8 && overlap.height > 8
        }
    }

    private func hideAgentWindowWithoutSpaces(_ window: UInt32, pid: Int32, facts: ServerFacts) {
        let screens = physicalScreenAreas()
        let ad = server.agentDisplay
        let targetFrame: CGRect
        if let ad {
            let usable = agentDisplayUsableFrame(on: ad)
            let size = CGSize(
                width: min(max(facts.frame.width, 1), usable.width),
                height: min(max(facts.frame.height, 1), usable.height)
            )
            targetFrame = CGRect(origin: usable.origin, size: size)
        } else {
            let center = CGPoint(x: facts.frame.midX, y: facts.frame.midY)
            guard let screen = screens.first(where: { $0.frame.contains(center) }) ?? screens.first else { return }
            let origin = Placement.parkedOrigin(size: facts.frame.size, on: screen, screens: screens)
            targetFrame = CGRect(origin: origin, size: facts.frame.size)
        }
        if hiddenAgentFrames[window] == nil, !isOffPhysicalScreens(facts.frame) {
            hiddenAgentFrames[window] = facts.frame
        }
        nextAgentStrayMoveGeneration &+= 1
        let generation = nextAgentStrayMoveGeneration
        inFlightAgentStrayMoves[window] = generation
        apps.setFrame(window, pid: pid, to: targetFrame, current: facts.frame) { [weak self] actual in
            guard let self, self.inFlightAgentStrayMoves[window] == generation else { return }
            self.inFlightAgentStrayMoves[window] = nil
            guard self.isRunning, self.records[window]?.stage != .managed else { return }
            let movedOff = actual.map { actual in
                if let ad = self.server.agentDisplay {
                    ad.frame.contains(CGPoint(x: actual.midX, y: actual.midY))
                } else {
                    self.isOffPhysicalScreens(actual)
                }
            } ?? false
            if let actual, movedOff {
                self.records[window]?.facts.frame = actual
                if self.server.agentDisplay == nil {
                    self.parkedAgentStrays.insert(window)
                } else {
                    self.parkedAgentStrays.remove(window)
                }
            } else {
                self.unmovableAgentStrays.insert(window)
                self.hiddenAgentFrames[window] = nil
                self.parkedAgentStrays.remove(window)
            }
        }
        if server.frontPID() == pid { scheduleFocusCheck() }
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
        if isOnAgentDisplay(window, facts, on: server.agentDisplay) { return false }
        guard usesSpaces else {
            guard !facts.isMinimized, !facts.isAppHidden else { return false }
            if parkedAgentStrays.contains(window), isOffPhysicalScreens(facts.frame) { return false }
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
