import CoreGraphics
import RingModel
import Foundation

// The `focus` commands that move focus relative to where it is: by direction, to a sibling, up and down the
// tree, between floating and tiling, and to another output. After i3's `tree_next`, `get_tree_next`,
// `level_up` and `level_down` (tree.c) and the `cmd_focus_*` commands (commands.c).

/// What `focus floating|tiling|mode_toggle` goes to.
public enum FocusMode: Sendable {
    case floating, tiling
    /// The other kind than the focused container is.
    case toggle
}

public extension Tree {
    // MARK: By direction

    /// `focus left|right|up|down`, from `con` (the focused container by default). Nothing happens from inside
    /// the scratchpad or when there is nothing that way. i3's `cmd_focus_direction`.
    func focusDirection(_ direction: Direction, from con: Con? = nil) {
        let con = con ?? focused
        guard let workspace = con.workspace, !workspace.isInternal else { return }
        treeNext(con, direction)
    }

    /// `focus next|prev`: right or left in a container whose children are side by side (or tabbed), down or
    /// up in one whose children are stacked, as the parent of `con` is. A workspace's parent counts as side by
    /// side, as i3's content container is. i3's `cmd_focus_direction` for `next` and `prev`.
    func focusNext(forward: Bool, from con: Con? = nil) {
        let con = con ?? focused
        guard let workspace = con.workspace, !workspace.isInternal else { return }
        let orientation = con.parent?.orientation ?? .horizontal
        let direction: Direction = switch orientation {
        case .horizontal: forward ? .right : .left
        case .vertical: forward ? .down : .up
        }
        treeNext(con, direction)
    }

    /// `focus next|prev sibling`: the tiling sibling after or before `con` gets focus itself, a split container
    /// included; focus does not descend into it and does not wrap round. The sibling of a workspace is the next
    /// or previous workspace on its output, which is shown and focused itself. A floating container has no
    /// siblings. i3's `cmd_focus_sibling` and `get_tree_next_sibling`.
    func focusSibling(forward: Bool, from con: Con? = nil) {
        let con = con ?? focused
        guard let workspace = con.workspace, !workspace.isInternal, let parent = con.parent,
              let index = parent.nodes.firstIndex(where: { $0 === con }) else { return }
        let nextIndex = forward ? index + 1 : index - 1
        guard parent.nodes.indices.contains(nextIndex) else { return }
        let next = parent.nodes[nextIndex]
        guard fullscreenPermitsFocusing(next) else { return }
        if next.kind == .workspace {
            // Showing a workspace focuses what it focuses; the workspace itself is what gets focus.
            show(workspace: next)
            focusCon(next)
        } else {
            focusShowing(next, on: workspace)
        }
    }

    // MARK: Floating and tiling

    /// `focus floating|tiling|mode_toggle`: focuses what was focused last among the floating containers of the
    /// focused workspace, or among its tiling ones, or among the kind the focused container is not. A
    /// fullscreen container that would cover it stops being fullscreen. Throws when the workspace has nothing
    /// of that kind. i3's `cmd_focus_window_mode`.
    func focusMode(_ mode: FocusMode) throws(TreeError) {
        let toFloating: Bool
        switch mode {
        case .floating: toFloating = true
        case .tiling: toFloating = false
        case .toggle: toFloating = !focused.isInsideFloating
        }
        guard let workspace = focusedWorkspace, !workspace.isInternal,
              let head = workspace.focusOrder.first(where: { ($0.kind == .floatingCon) == toFloating }) else {
            throw TreeError("No window to focus found")
        }
        focus(head.descendFocused())
    }

    // MARK: Up and down the tree

    /// `focus parent`: focus goes one level up, but not out of a fullscreen container and not above the
    /// workspace. From a floating window it skips the floating container and goes to the workspace. True if
    /// focus moved. i3's `cmd_focus_level` and `level_up`.
    @discardableResult
    func focusParent() -> Bool {
        guard let parent = focused.parent, fullscreenPermitsFocusing(parent) else { return false }
        if parent.kind == .floatingCon {
            // A floating container is never focused itself: its workspace is next up.
            guard let workspace = parent.parent else { return false }
            activate(workspace)
            return true
        }
        guard parent.kind == .con || parent.kind == .workspace, focused.kind != .workspace else { return false }
        activate(parent)
        return true
    }

    /// `focus child`: focus goes one level down, to the child that had it last. A floating container is skipped
    /// for its window. True if focus moved. i3's `level_down`.
    @discardableResult
    func focusChild() -> Bool {
        guard focused.workspace != nil, var next = focused.focusOrder.first else { return false }
        if next.kind == .floatingCon {
            guard let child = next.focusOrder.first else { return false }
            next = child
        }
        activate(next)
        return true
    }

    // MARK: Outputs

    /// `focus output ...`: shows the workspace an output shows and focuses what is focused there. The caller
    /// resolves the command's output names with `output(_:from:)`. i3's `cmd_focus_output`.
    func focusOutput(_ output: Con) {
        guard output.kind == .output, !output.isInternal, let workspace = visibleWorkspace(of: output) else { return }
        show(workspace: workspace)
    }
}

private extension Tree {
    /// Moves focus from `con` to the container that way, showing its workspace. A floating container comes to
    /// the front, rotating the others so that their order round the ring stays. i3's `tree_next`.
    func treeNext(_ con: Con, _ direction: Direction) {
        guard let next = treeNextTarget(con, direction) else { return }
        if next.kind == .workspace {
            // A fullscreen container or a floating window the workspace focuses keeps the focus; otherwise
            // focus goes to the tiling container that had it last, when there is one.
            var target = next.descendFocused()
            if target.fullscreenMode == .none {
                let tiling = next.descendTilingFocused()
                if tiling !== next { target = tiling }
            }
            focusShowing(target, on: next)
            return
        }
        if next.kind == .floatingCon, let workspace = next.parent {
            while let last = workspace.floatingNodes.last, last !== next {
                workspace.floatingNodes.removeLast()
                workspace.floatingNodes.insert(last, at: 0)
            }
        }
        guard let workspace = next.workspace else { return }
        focusShowing(next.descendFocused(), on: workspace)
    }

    /// Focuses `target` on `workspace`, showing the workspace first when it is not the focused one: `target`
    /// becomes what the workspace focuses, the workspace is shown (which announces the switch and tidies up the
    /// one left behind), and `target` is activated. Unlike `focus(_:)` this leaves fullscreen alone, as i3's
    /// `workspace_show` followed by `con_activate` does.
    func focusShowing(_ target: Con, on workspace: Con) {
        if workspace !== focusedWorkspace {
            makeFocusedInWorkspace(target)
            show(workspace: workspace)
        }
        activate(target)
    }

    /// The container focus goes to from `con` that way, or nil. Respects fullscreen and `focus_wrapping`; does
    /// not change anything. i3's `get_tree_next`.
    func treeNextTarget(_ start: Con, _ direction: Direction) -> Con? {
        let backward = !direction.isForward
        let orientation = direction.orientation
        var firstWrap: Con?
        var con = start
        guard con.workspace != nil else { return nil }

        if con.kind != .workspace {
            while con.kind != .workspace {
                if con.fullscreenMode == .output {
                    // Out of a fullscreen container directional focus works at the workspace level.
                    guard let workspace = con.workspace else { return nil }
                    con = workspace
                    break
                }
                if con.fullscreenMode == .global {
                    // Focus moves only inside a globally fullscreen container.
                    return firstWrap
                }
                guard let parent = con.parent else { return nil }
                if con.kind == .floatingCon {
                    // Left and right go round the floating containers of the workspace; up and down do nothing.
                    guard orientation == .horizontal,
                          let index = parent.floatingNodes.firstIndex(where: { $0 === con }) else { return nil }
                    let floating = parent.floatingNodes
                    if backward { return index > 0 ? floating[index - 1] : floating.last }
                    return index + 1 < floating.count ? floating[index + 1] : floating.first
                }
                if parent.numChildren > 1, parent.orientation == orientation,
                   let index = parent.nodes.firstIndex(where: { $0 === con }) {
                    let nextIndex = backward ? index - 1 : index + 1
                    let next = parent.nodes.indices.contains(nextIndex) ? parent.nodes[nextIndex] : nil
                    if let next, fullscreenPermitsFocusing(next) { return next }
                    let wrap = backward ? parent.nodes.last : parent.nodes.first
                    switch settings.focusWrapping {
                    case .no:
                        break
                    case .yes, .workspace:
                        if firstWrap == nil, let wrap, fullscreenPermitsFocusing(wrap) { firstWrap = wrap }
                    case .force:
                        // Focus never leaves the container: wrap here or, blocked by fullscreen, go nowhere.
                        if next != nil { return nil }
                        guard let wrap, fullscreenPermitsFocusing(wrap) else { return nil }
                        return wrap
                    }
                }
                con = parent
            }
            if settings.focusWrapping == .workspace { return firstWrap }
        }
        return treeNextWorkspace(con, direction) ?? firstWrap
    }

    /// The workspace shown on the nearest output that way from a workspace's output. None out of a globally
    /// fullscreen container on that workspace. i3's `get_tree_next_workspace`.
    func treeNextWorkspace(_ workspace: Con, _ direction: Direction) -> Con? {
        guard fullscreenCon(in: workspace, mode: .global) == nil, let current = workspace.outputCon, !current.isInternal,
              let next = output(direction, of: current) else { return nil }
        return visibleWorkspace(of: next)
    }
}
