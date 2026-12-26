import CoreGraphics
import RingPolicy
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

struct AgentSession: Equatable {
    var slot: String?
    var workspace: String
    var pids: [Int32]
    var windowIDs: [UInt32]
    var recording: Bool
    var visible: Bool

    var json: [String: Any] {
        [
            "slot": slot ?? NSNull(),
            "workspace": workspace,
            "pids": pids.map(Int.init),
            "window_ids": windowIDs.map(Int.init),
            "recording": recording,
            "visible": visible,
        ]
    }
}

/// A window of an app an agent started, in the tree or not (a menu, a popup), as `agent windows` lists it.
struct AgentWindow: Equatable {
    var id: UInt32
    var pid: Int32
    var frame: CGRect
    /// 0 for an ordinary window; a menu or a popup is far above.
    var level: Int
    var title: String
    var workspace: String?
    var isInSight: Bool

    var json: [String: Any] {
        ["id": Int(id), "pid": Int(pid), "level": level, "title": title, "workspace": workspace ?? NSNull(),
         "visible": isInSight,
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
        agents[pid] = AgentApp(startedAt: startedAt, slot: slot)
        return true
    }

    func forgetEndedAgents() {
        agents = agents.filter { pid, app in processStart(pid) == app.startedAt }
    }

    func agentSessions() -> [AgentSession] {
        forgetEndedAgents()
        var grouped: [String: (slot: String?, pids: [Int32])] = [:]
        for (pid, app) in agents {
            var entry = grouped[app.workspace] ?? (slot: app.slot, pids: [])
            entry.pids.append(pid)
            grouped[app.workspace] = entry
        }
        let ordered = grouped.sorted { lhs, rhs in
            if lhs.value.slot == nil { return rhs.value.slot != nil }
            if rhs.value.slot == nil { return false }
            return lhs.key < rhs.key
        }
        return ordered.map { workspace, entry in
            let pids = entry.pids.sorted()
            let windows = pids.flatMap { server.windows(of: $0) }
            let windowIDs = windows.map(\.key).sorted()
            let recording = windowIDs.contains { server.isRecording($0) }
            let workspaceVisible = tree.existingWorkspace(named: workspace).map { tree.isVisible(workspace: $0) } ?? false
            let visible = workspaceVisible || windows.contains { isInSight($0.key, $0.value) }
            return AgentSession(
                slot: entry.slot,
                workspace: workspace,
                pids: pids,
                windowIDs: windowIDs,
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

    private func spaceOfManagedWindows(_ pid: Int32) -> UInt64? {
        let windows = records.values.filter { $0.pid == pid && $0.stage == .managed }.map(\.id).sorted()
        return windows.lazy.compactMap { self.wantedSpaces[$0] }.first
    }

    private func spaceForUnmanagedWindows(_ pid: Int32) -> UInt64? {
        let own = records.values.filter { $0.pid == pid }
        if own.contains(where: { $0.stage == .managed }) { return spaceOfManagedWindows(pid) }
        guard usesSpaces, let first = own.filter(\.isLeftAlone).min(by: { $0.id < $1.id }),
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

    func windows(ofApps pids: [Int32]) -> [AgentWindow] {
        pids.flatMap { pid in
            server.windows(of: pid).sorted { $0.key < $1.key }.map { id, facts in
                let con = tree.con(window: id)
                return AgentWindow(id: id, pid: pid, frame: facts.frame, level: facts.level,
                                   title: con?.window?.title ?? records[id]?.description?.facts.title ?? "",
                                   workspace: con?.workspace?.name, isInSight: isInSight(id, facts))
            }
        }
    }

    func isInSight(_ window: UInt32, _ facts: ServerFacts) -> Bool {
        guard facts.isVisible else { return false }
        guard usesSpaces else {
            if let placement = lastRender?.placement(of: window) { return placement.isVisible }
            guard !facts.isMinimized, !facts.isAppHidden else { return false }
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
