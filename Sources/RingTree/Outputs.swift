import CoreGraphics
import RingModel
import Foundation

// Outputs come and go while ring runs: a display is plugged in, unplugged, rearranged. After i3's randr.c and
// output.c.

public extension Tree {
    /// An output by the name a user gave: its exact name (case does not matter), `primary`, or a part of its
    /// name when only one output has it.
    func output(named name: String) -> Con? {
        let wanted = name.lowercased()
        let all = outputs
        if wanted == "primary" { return all.first { $0.output?.isPrimary == true } ?? all.first }
        if let exact = all.first(where: { $0.name.lowercased() == wanted }) { return exact }
        let partial = all.filter { $0.name.lowercased().contains(wanted) }
        return partial.count == 1 ? partial[0] : nil
    }

    /// The output workspaces fall back to: the primary one, else the first.
    var primaryOutput: Con? {
        outputs.first { $0.output?.isPrimary == true } ?? outputs.first
    }

    /// The output whose display holds a point, else the nearest one.
    func output(containing point: CGPoint) -> Con? {
        let all = outputs
        if let inside = all.first(where: { $0.output?.frame.contains(point) == true }) { return inside }
        func distance(_ frame: CGRect) -> CGFloat {
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            return dx * dx + dy * dy
        }
        return all.min { distance($0.output?.frame ?? .zero) < distance($1.output?.frame ?? .zero) }
    }

    /// Whether an output is one of those a workspace assignment names.
    internal func assignment(_ assignment: TreeSettings.WorkspaceAssignment, names output: Con) -> Bool {
        assignment.outputs.lazy.compactMap { self.output(named: $0) }.first === output
    }

    /// A display was connected. The output gets the workspaces assigned to it that exist elsewhere, and a
    /// workspace of its own if it then has none. Focus stays where it is, except for the very first output.
    /// i3's `output_init_con` and `init_ws_for_output`.
    @discardableResult
    func addOutput(_ info: OutputInfo) -> Con {
        let output = makeCon(.output, layout: .output)
        output.name = info.name
        output.output = info
        output.rect = info.frame
        output.parent = root
        root.nodes.append(output)
        root.focusOrder.append(output)
        events.append(.output)

        let hadFocus = focused.kind != .root
        let previous = focusedWorkspace

        // Workspaces assigned to this output come home.
        for assignment in settings.workspaceAssignments where self.assignment(assignment, names: output) {
            guard let workspace = existingWorkspace(named: assignment.workspace), workspace.parent !== output else { continue }
            moveWorkspace(workspace, toOutput: output)
        }
        renameWorkspacesForTheirMonitors()
        if output.nodes.isEmpty {
            // The first assigned workspace that does not exist yet, else the next free one.
            let assigned = settings.workspaceAssignments.first { assignment in
                self.assignment(assignment, names: output) && existingWorkspace(named: assignment.workspace) == nil
                    && (Self.workspaceNumber(ofName: assignment.workspace) == -1
                        || existingWorkspace(number: Self.workspaceNumber(ofName: assignment.workspace)) == nil)
            }
            if let assigned {
                workspace(named: assigned.workspace, on: output)
            }
            if output.nodes.isEmpty { createWorkspace(on: output) }
        }
        if !hadFocus, let first = visibleWorkspace(of: output) ?? output.nodes.first {
            activate(first.descendFocused())
        } else if let previous, focusedWorkspace !== previous {
            // A new output does not take focus.
            show(workspace: previous)
        }
        return output
    }

    /// A display was disconnected. Its windows go to the primary output (or the first); empty workspaces are
    /// dropped. If it had focus, focus goes along with its focused workspace. The only output there is cannot
    /// be removed. i3's `randr_disable_output`.
    func removeOutput(_ output: Con) {
        guard output.kind == .output, !output.isInternal else { return }
        let target = outputs.first { $0 !== output && $0.output?.isPrimary == true } ?? outputs.first { $0 !== output }
        let wasFocused = focused === output || focused.hasParent(output)
        let next: Con? = wasFocused ? focused : nil
        let nextWorkspace = next?.workspace

        // The last output is kept until another one is there to take its workspaces: the caller adds the new
        // displays before it removes the old.
        guard let target else { return }

        for workspace in output.nodes {
            if workspace !== nextWorkspace, isEmpty(workspace: workspace) {
                events.append(.workspace(.empty, current: workspace, old: nil))
                detach(workspace)
                workspace.parent = nil
                continue
            }
            detach(workspace)
            attach(workspace, to: target, ignoreFocus: false)
            for wrapper in workspace.floatingNodes {
                fixFloatingCoordinates(wrapper, from: output.output?.frame ?? output.rect, to: target.output?.frame ?? target.rect)
            }
            events.append(.workspace(.move, current: workspace, old: nil))
        }
        detach(output)
        output.parent = nil
        if let next, let nextWorkspace, nextWorkspace.parent === target {
            // Focus goes along: the workspace that had it is shown on the output it moved to.
            let old = visibleWorkspace(of: target)
            focusCon(next)
            if let old, old !== nextWorkspace { onRemoveChild(old) }
        } else if wasFocused, let visible = visibleWorkspace(of: target) {
            activate(visible.descendFocused())
        }
        renameWorkspacesForTheirMonitors()
        events.append(.output)
    }

    /// A display changed its resolution, place or role. Floating windows keep their relative position.
    func updateOutput(_ output: Con, _ info: OutputInfo) {
        let old = output.output
        let oldOrder = orderedOutputs.map(\.id)
        output.output = info
        output.name = info.name
        output.rect = info.frame
        if let old, old.frame != info.frame {
            for workspace in output.nodes {
                for wrapper in workspace.floatingNodes {
                    fixFloatingCoordinates(wrapper, from: old.frame, to: info.frame)
                }
            }
        }
        if orderedOutputs.map(\.id) != oldOrder { renameWorkspacesForTheirMonitors() }
        events.append(.output)
    }

    private func renameWorkspacesForTheirMonitors() {
        guard settings.workspaceScope == .output else { return }
        let oldPreviousName = previousWorkspaceName
        for output in outputs {
            for workspace in output.nodes where assignedOutput(forScopedName: workspace.name) !== output {
                let unprefixed = Self.monitorPrefixParts(workspace.name).map { String($0.remainder) } ?? workspace.name
                var name = scopedWorkspaceName(text: unprefixed, on: output)
                guard name != workspace.name else { continue }
                let sameNumber = output.nodes.first { $0.name == name }
                if sameNumber == nil, let assigned = assignedOutput(forScopedName: name), assigned !== output {
                    name = unusedScopedWorkspaceName(on: output)
                }
                if workspace.name == oldPreviousName { previousWorkspaceName = name }
                if let sameNumber {
                    guard isVisible(workspace: workspace) else {
                        moveWindows(ofHidden: workspace, to: sameNumber)
                        continue
                    }
                    moveWindows(ofHidden: sameNumber, to: workspace)
                }
                setName(of: workspace, to: name)
            }
        }
    }

    private func moveWindows(ofHidden hidden: Con, to workspace: Con) {
        if let fullscreen = fullscreenCon(in: hidden, mode: .output) { disableFullscreen(fullscreen) }
        let lastFocused = hidden.descendFocused()
        var neighbor = workspace.descendTilingFocused()
        for child in hidden.nodes + hidden.floatingNodes {
            move(child, toCon: neighbor, behindFocused: false, fixCoordinates: false, ignoreFocus: true, fixPercentage: true)
            neighbor = child
        }
        if focused === workspace { activate(lastFocused) }
    }

    /// Moves a workspace to another output. The output it leaves gets a new workspace if this was its only
    /// one, and shows its next one if this was the one shown. A workspace that was shown is shown on the output
    /// it arrives at and takes the focus. i3's `workspace_move_to_output`.
    func moveWorkspace(_ workspace: Con, toOutput output: Con) {
        guard workspace.kind == .workspace, let source = workspace.parent, source !== output else { return }
        let previouslyVisible = visibleWorkspace(of: output)
        let wasVisible = isVisible(workspace: workspace)

        if source.kind == .output, source.nodes.count == 1 {
            // The last workspace of its output: the output needs another one.
            let assigned = settings.workspaceAssignments.first { assignment in
                guard self.assignment(assignment, names: source) else { return false }
                let number = Self.workspaceNumber(ofName: assignment.workspace)
                return number == -1 ? existingWorkspace(named: assignment.workspace) == nil : existingWorkspace(number: number) == nil
            }
            if let assigned {
                self.workspace(named: assigned.workspace, on: source)
            }
            if source.nodes.count == 1 { createWorkspace(on: source) }
        }

        detach(workspace)
        if wasVisible, let next = source.focusOrder.first {
            // The workspace that was shown left: its output shows the next one.
            show(workspace: next)
        }
        attach(workspace, to: output, ignoreFocus: false)
        for wrapper in workspace.floatingNodes {
            fixFloatingCoordinates(wrapper, from: source.output?.frame ?? source.rect, to: output.output?.frame ?? output.rect)
        }
        events.append(.workspace(.move, current: workspace, old: nil))
        if wasVisible {
            // A workspace that was on screen is on screen where it arrives, and has the focus, as in i3.
            show(workspace: workspace)
        }
        if let previouslyVisible, previouslyVisible.parent === output, previouslyVisible !== workspace {
            onRemoveChild(previouslyVisible)
        }
    }
}
