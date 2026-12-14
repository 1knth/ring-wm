import CoreGraphics
import RingModel
import Foundation

// Moving a container to another workspace, after i3's `con_move_to_workspace`. Moves within a workspace by
// direction are in Move.swift.

public extension Tree {
    /// Wraps everything tiled on a workspace in one container with the workspace's layout, so that it can be
    /// moved as a whole. Nil when the workspace has no tiling children. i3's `workspace_encapsulate`.
    func encapsulate(workspace: Con) -> Con? {
        guard !workspace.nodes.isEmpty else { return nil }
        let container = makeCon(.con, layout: workspace.layout)
        container.parent = workspace
        let order = workspace.focusOrder.filter { $0.kind != .floatingCon }
        for child in workspace.nodes {
            child.parent = container
            container.nodes.append(child)
        }
        container.focusOrder = order
        workspace.nodes = [container]
        let firstTiling = workspace.focusOrder.firstIndex { $0.kind != .floatingCon } ?? 0
        workspace.focusOrder.removeAll { $0.kind != .floatingCon }
        workspace.focusOrder.insert(container, at: min(firstTiling, workspace.focusOrder.count))
        container.percent = 1
        return container
    }

    /// Moves a container to another workspace, next to what is focused there. Focus stays on the workspace it
    /// was on: the container that follows in the focus order takes it over when the moved one had it. A floating
    /// container moving to another display keeps its relative position with `fixCoordinates`. Moving a
    /// workspace moves its contents. False when a fullscreen container forbids it or there is nothing to move.
    /// i3's `con_move_to_workspace`.
    @discardableResult
    func move(_ con: Con, toWorkspace workspace: Con, fixCoordinates: Bool, dontWarp: Bool, ignoreFocus: Bool) -> Bool {
        guard workspace.kind == .workspace else { return false }
        if con.workspace === workspace, con.kind != .workspace { return false }
        if con === workspace { return false }
        return move(con, toCon: workspace.descendFocused(), behindFocused: true, fixCoordinates: fixCoordinates,
                    ignoreFocus: ignoreFocus, fixPercentage: true)
    }

    /// i3's `_con_move_to_con`: re-parents `con` next to `target` (or into it when `target` is a workspace).
    /// With `behindFocused` it goes after the focused child there, otherwise right after `target` without
    /// regard to focus.
    @discardableResult
    func move(_ con: Con, toCon target: Con, behindFocused: Bool, fixCoordinates: Bool, ignoreFocus: Bool,
              fixPercentage: Bool) -> Bool {
        var con = con
        var target = target
        let originalTarget = target
        // Leaving focus alone is only possible for a container that does not have it.
        let ignoreFocus = ignoreFocus && !(focused === con || focused.hasParent(con))
        guard let targetWorkspace = target.workspace else { return false }
        if !ignoreFocus, !fullscreenPermitsFocusing(targetWorkspace) {
            return false
        }
        if con.isFloating, con.kind != .floatingCon, let wrapper = con.parent, wrapper.kind == .floatingCon {
            con = wrapper
        }
        guard let sourceWorkspace = con.workspace else { return false }

        if con.kind == .workspace {
            // A workspace moves by its contents: the floating containers one by one, the rest as one container.
            for wrapper in sourceWorkspace.floatingNodes {
                move(wrapper, toWorkspace: targetWorkspace, fixCoordinates: true, dontWarp: true, ignoreFocus: false)
            }
            guard let wrapped = encapsulate(workspace: con) else { return false }
            con = wrapped
        }

        let wasUrgent = con.urgent
        let currentWorkspace = focusedWorkspace
        let sourceOutput = con.outputCon, destinationOutput = targetWorkspace.outputCon

        // 1: what gets focus on the workspace the container leaves.
        var focusNext: Con?
        if !ignoreFocus, sourceWorkspace === currentWorkspace, targetWorkspace !== sourceWorkspace {
            let candidate = sourceWorkspace.descendFocused()
            focusNext = candidate === con || candidate.hasParent(con) ? nextFocused(con) : candidate
        }

        // 2: next to the target, which means in its parent, unless the target is a workspace.
        if target.kind != .workspace, let parent = target.parent { target = parent }
        // 3: a floating container holds one child only, so "next to" a floating window is its workspace.
        var anchor = originalTarget
        if target.kind == .floatingCon, let parent = target.parent {
            anchor = target
            target = parent
        }
        if con.kind == .floatingCon { target = targetWorkspace }

        if sourceOutput !== destinationOutput, fixCoordinates, con.kind == .floatingCon,
           let from = sourceOutput?.output?.frame, let to = destinationOutput?.output?.frame {
            fixFloatingCoordinates(con, from: from, to: to)
        }

        // A fullscreen container arriving where something is fullscreen already takes its place.
        var fullscreen = fullscreenCon(in: targetWorkspace, mode: .output)
        let bringsFullscreen = con.fullscreenMode != .none || fullscreenCon(in: con, mode: .global) != nil
            || fullscreenCon(in: con, mode: .output) != nil
        if bringsFullscreen, let other = fullscreen {
            disableFullscreen(other)
            fullscreen = nil
        }

        // 4: re-attach.
        let oldParent = con.parent
        detach(con)
        attach(con, to: target, after: behindFocused ? nil : (anchor.parent === target ? anchor : nil), ignoreFocus: !behindFocused)

        // 5: shares.
        if fixPercentage {
            if let oldParent { fixPercent(oldParent) }
            if con.kind != .floatingCon {
                con.percent = 0
                if let parent = con.parent { fixPercent(parent) }
            }
        }

        // 6: the container becomes the one its new workspace focuses, and focus stays where the user is. On
        // the workspace the user is on that means: in front of everything but the focused container.
        if !ignoreFocus, !targetWorkspace.isInternal, fullscreen == nil {
            let oldFocus = focused
            if targetWorkspace === currentWorkspace, !(oldFocus === con || oldFocus.hasParent(con)) {
                activate(con.descendFocused())
                if oldFocus.kind != .workspace { activate(oldFocus) }
            } else {
                makeFocusedInWorkspace(con.descendFocused())
            }
        }

        // 7: when the container took the focus along, what follows it on the workspace it left gets it.
        if let focusNext, focusNext.parent != nil {
            activate(focusNext.descendFocused())
        } else if focused === con || focused.hasParent(con), let currentWorkspace, currentWorkspace !== targetWorkspace,
                  currentWorkspace.parent != nil {
            activate(currentWorkspace.descendFocused())
        }

        // A container that kept the focus and stayed on the focused workspace (moved within it while something
        // there is fullscreen, so step 6 did not run) is still the focused one: its new place heads the focus
        // order again.
        if focused === con || focused.hasParent(con), let workspace = con.workspace, !workspace.isInternal,
           isVisible(workspace: workspace), workspace.outputCon === focusedOutput || focusedOutput == nil {
            focusCon(focused)
        }

        // 9: urgency moves along.
        if wasUrgent {
            updateWorkspaceUrgency(sourceWorkspace)
            con.urgent = false
            setUrgency(con, true)
        }
        if let oldParent, oldParent !== con.parent { onRemoveChild(oldParent) }
        events.append(.window(.move, container: con))
        return true
    }
}
