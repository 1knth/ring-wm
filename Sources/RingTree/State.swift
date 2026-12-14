import RingModel
import Foundation

// Urgency and fullscreen: the two per-container states other operations have to respect.

public extension Tree {
    // MARK: Focusing a container anywhere

    /// Gives focus to a container wherever it is. `activate` is the bare step and is for containers on the
    /// focused workspace; this one first shows the container's workspace when it is another one, so that the
    /// workspace left behind is tidied up and the switch is announced, and it ends a fullscreen that would
    /// cover the container. A container in the scratchpad is left alone. i3's `con_activate_unblock`.
    func focus(_ con: Con) {
        guard let workspace = con.workspace, !workspace.isInternal else { return }
        let previous = focused
        if let fullscreen = fullscreenCovering(workspace), fullscreen !== con, !con.hasParent(fullscreen) {
            disableFullscreen(fullscreen)
        }
        if workspace !== previous.workspace, previous.kind != .root {
            // The container becomes the focused one of its workspace first, without the workspace being shown
            // yet; then the workspace is shown, which is what tidies up the one left behind and announces the
            // switch, and focus lands on the container.
            makeFocusedInWorkspace(con)
            show(workspace: workspace)
        }
        activate(con)
    }

    // MARK: Urgency

    /// Marks a container urgent or not. The focused container cannot become urgent. The flag is carried up to
    /// the containers around it and to its workspace. i3's `con_set_urgency`.
    func setUrgency(_ con: Con, _ urgent: Bool) {
        if urgent, focused === con { return }
        let was = con.urgent
        con.urgent = urgent
        con.urgentSince = urgent ? (con.urgentSince ?? Date()) : nil
        updateParentsUrgency(con)
        if let workspace = con.workspace { updateWorkspaceUrgency(workspace) }
        if con.urgent != was {
            events.append(.window(.urgent, container: con))
        }
    }

    /// A split container is urgent while anything in it is. i3's `con_update_parents_urgency`.
    internal func updateParentsUrgency(_ con: Con) {
        guard con.kind != .workspace else { return }
        var parent = con.parent
        while let current = parent, current.kind != .workspace, current.kind != .output, current.kind != .root {
            if con.urgent {
                current.urgent = true
            } else if !current.descendants.contains(where: { $0.urgent }) {
                current.urgent = false
            }
            parent = current.parent
        }
    }

    /// A workspace is urgent while anything on it is. i3's `workspace_update_urgent_flag`.
    internal func updateWorkspaceUrgency(_ workspace: Con) {
        let was = workspace.urgent
        workspace.urgent = workspace.descendants.contains { $0.urgent }
        if workspace.urgent != was {
            events.append(.workspace(.urgent, current: workspace, old: nil))
        }
    }

    // MARK: Fullscreen

    /// The container below `con` (or `con` itself) that is fullscreen in the given mode, not looking into other
    /// workspaces' business: the search is breadth first, as i3's `con_get_fullscreen_con`.
    func fullscreenCon(in con: Con, mode: FullscreenMode) -> Con? {
        var queue = [con]
        while !queue.isEmpty {
            let current = queue.removeFirst()
            if current.kind != .workspace, current.kind != .output, current.kind != .root, current.fullscreenMode == mode {
                return current
            }
            queue += current.nodes + current.floatingNodes
        }
        return nil
    }

    /// The fullscreen container that covers a workspace: a global one anywhere, else the workspace's own.
    func fullscreenCovering(_ workspace: Con) -> Con? {
        fullscreenCon(in: root, mode: .global) ?? fullscreenCon(in: workspace, mode: .output)
    }

    /// Whether focus may go to `con` given what is fullscreen now: out of a fullscreen container focus can
    /// only go to another workspace (for an output-wide one) or stay inside. i3's
    /// `con_fullscreen_permits_focusing`.
    func fullscreenPermitsFocusing(_ con: Con) -> Bool {
        var fullscreen: Con? = focused
        while let current = fullscreen, current.fullscreenMode == .none {
            if current.kind == .workspace || current.kind == .output || current.kind == .root { return true }
            fullscreen = current.parent
        }
        guard let fullscreen else { return true }
        if con === fullscreen { return true }
        if fullscreen.fullscreenMode == .output, con.workspace !== fullscreen.workspace { return true }
        return con.hasParent(fullscreen)
    }

    /// Makes `con` fullscreen. A container that is fullscreen in its way stops being so. Focus goes to `con`,
    /// unless it is on another workspace and the mode is not global. i3's `con_enable_fullscreen`.
    func enableFullscreen(_ con: Con, mode: FullscreenMode) {
        guard con.kind != .workspace, mode != .none, con.fullscreenMode != mode else { return }
        let workspace = con.workspace
        if let other = fullscreenCon(in: root, mode: .global) ?? workspace.flatMap({ fullscreenCon(in: $0, mode: .output) }) {
            disableFullscreen(other)
        }
        if mode == .global, let workspace, focusedWorkspace !== workspace { show(workspace: workspace) }
        if workspace === focusedWorkspace {
            activate(con)
        } else {
            // On another workspace: it is what that workspace focuses when it is shown.
            makeFocusedInWorkspace(con)
        }
        con.fullscreenMode = mode
        events.append(.window(.fullscreenMode, container: con))
    }

    func disableFullscreen(_ con: Con) {
        guard con.kind != .workspace, con.fullscreenMode != .none else { return }
        con.fullscreenMode = .none
        events.append(.window(.fullscreenMode, container: con))
    }

    func toggleFullscreen(_ con: Con, mode: FullscreenMode) {
        guard con.kind != .workspace else { return }
        if con.fullscreenMode == .none {
            enableFullscreen(con, mode: mode)
        } else {
            disableFullscreen(con)
        }
    }
}
