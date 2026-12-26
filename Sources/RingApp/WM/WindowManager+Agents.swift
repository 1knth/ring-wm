import CoreGraphics
import RingPolicy
import Foundation

struct AgentApp: Equatable {
    let startedAt: TimeInterval
    var assignedSpace: UInt64?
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

    func adoptAgent(_ pid: Int32) -> Bool {
        guard let startedAt = processStart(pid) else { return false }
        agents[pid] = AgentApp(startedAt: startedAt)
        return true
    }

    func forgetEndedAgents() {
        agents = agents.filter { pid, app in processStart(pid) == app.startedAt }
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
        guard usesSpaces else { return lastRender?.placement(of: window)?.isVisible ?? true }
        guard stages.owns(facts.spaceID) else { return true }
        guard let workspace = stages.workspace(onStage: facts.spaceID).flatMap({ tree.con(id: $0) }) else { return false }
        return tree.isVisible(workspace: workspace)
    }
}
