import CoreGraphics
import RingModel
import Foundation

// Moving containers by command, after i3's move.c and the move commands of commands.c: by direction, to a
// mark, to a position (floating containers), and swapping two containers (i3's `con_swap`). Moving a
// container to another workspace is `move(_:toWorkspace:...)` in Moving.swift.

/// Where `move position ...` puts a floating container.
public enum FloatingMove: Equatable, Sendable {
    /// Coordinates of the screen, or with `ppt` a percentage of the size of the container's output. As in
    /// i3, `absolute` changes nothing here.
    case position(x: Int, xIsPPT: Bool, y: Int, yIsPPT: Bool, absolute: Bool)
    /// Centred on its workspace, or with `absolute` on all outputs together.
    case center(absolute: Bool)
    /// Centred on a point (the pointer).
    case point(CGPoint)
}

public extension Tree {
    // MARK: Floating containers

    /// `move [absolute] position <x> <y>`, `move [absolute] position center`, `move position mouse`. Floating
    /// containers only: a position takes the floating window itself (or its floating container), centring and
    /// the pointer anything inside a floating container. A position no display would show any of is refused;
    /// a pointer on no display moves nothing. i3's `cmd_move_window_to_position`, `cmd_move_window_to_center`
    /// and `cmd_move_window_to_mouse`.
    func moveFloating(_ con: Con, _ move: FloatingMove) throws(TreeError) {
        let notFloating = TreeError("Cannot change position of a window/container because it is not floating.")
        switch move {
        case let .position(x, xIsPPT, y, yIsPPT, absolute):
            // As i3, only the floating window itself (or its floating container), not something inside it.
            guard let wrapper = floatingWrapperOfFloating(con) else { throw notFloating }
            guard let workspace = wrapper.workspace else { return }
            // As in i3, the numbers are coordinates of the screen whether `absolute` is written or not, and a
            // percentage is of the size of the container's output.
            _ = absolute
            let output = outputFrame(of: workspace)
            var rect = wrapper.rect
            rect.origin.x = xIsPPT ? (output.width * CGFloat(x) / 100).rounded() : CGFloat(x)
            rect.origin.y = yIsPPT ? (output.height * CGFloat(y) / 100).rounded() : CGFloat(y)
            guard reposition(wrapper, rect) else { throw TreeError("Cannot move window/container out of bounds.") }
        case let .center(absolute):
            guard let wrapper = con.floatingWrapper else { throw notFloating }
            guard let workspace = wrapper.workspace else { return }
            if absolute {
                // `move absolute position center`: the middle of all outputs together, as in i3.
                let everything = outputs.reduce(CGRect.null) { $0.union($1.output?.frame ?? .null) }
                centerFloating(wrapper, in: everything.isNull ? outputFrame(of: workspace) : everything)
                reassignFloating(wrapper)
            } else {
                centerFloating(wrapper, in: floatingArea(of: workspace))
            }
        case let .point(point):
            guard let wrapper = con.floatingWrapper else { throw notFloating }
            // A pointer that is on no display moves nothing, as in i3's `floating_move_to_pointer`.
            guard let frame = outputs.lazy.compactMap({ $0.output?.frame }).first(where: { $0.contains(point) }) else { return }
            var rect = wrapper.rect
            rect.origin.x = max((point.x - rect.width / 2).rounded(), frame.minX)
            rect.origin.y = max((point.y - rect.height / 2).rounded(), frame.minY)
            if rect.maxX > frame.maxX { rect.origin.x = frame.maxX - rect.width }
            if rect.maxY > frame.maxY { rect.origin.y = frame.maxY - rect.height }
            reposition(wrapper, rect)
        }
    }

    /// `move left|right|up|down [px]`. A floating window (or floating container) moves by `pixels`, and joins
    /// the workspace of the display its centre lands on; moved off every display it stays put. A tiling
    /// container moves in the tree as i3's `tree_move`: it changes places with a neighbouring window, enters a
    /// neighbouring branch at its near end, or leaves its parent to stand beside it; at the edge of its
    /// workspace it goes on to the workspace shown on the next display that way, taking the focus along if it
    /// had it. A container fullscreen on its display only moves to another display, one fullscreen everywhere
    /// does not move. Otherwise focus stays where it was. i3's `cmd_move_direction`.
    func move(_ con: Con, _ direction: Direction, pixels: Int = 10) throws(TreeError) {
        if let wrapper = floatingWrapperOfFloating(con) {
            var rect = wrapper.rect
            let amount = CGFloat(pixels)
            switch direction {
            case .left: rect.origin.x -= amount
            case .right: rect.origin.x += amount
            case .up: rect.origin.y -= amount
            case .down: rect.origin.y += amount
            }
            // Out of bounds, i3 quietly leaves it where it is.
            reposition(wrapper, rect)
            return
        }
        switch con.kind {
        case .root, .output: return
        case .workspace: throw TreeError("Cannot move workspaces in a direction")
        case .con, .floatingCon: break
        }
        guard let parent = con.parent, let workspace = con.workspace, !workspace.isInternal else { return }
        // A container that fills every display stays where it is.
        if con.fullscreenMode == .global { return }

        // The move command does not disturb focus: whatever had it has it afterwards.
        let initiallyFocused = focused
        if con.fullscreenMode == .output || (parent.kind == .workspace && parent.numChildren == 1) {
            // Fullscreen, or alone on its workspace: there is nowhere to go but the next display.
            moveToOutput(con, direction)
        } else {
            treeMove(con, direction, in: workspace)
        }
        keepFocus(initiallyFocused)
    }

    func join(_ con: Con, _ direction: Direction) throws(TreeError) {
        switch con.kind {
        case .root, .output, .floatingCon: return
        case .workspace: throw TreeError("Cannot join workspaces in a direction")
        case .con: break
        }
        guard !con.isFloating, let workspace = con.workspace, !workspace.isInternal,
              con.fullscreenMode == .none else { return }

        let orientation = direction.orientation
        let step = direction.isForward ? 1 : -1
        var candidate = con
        var match: (parent: Con, neighbour: Con)?
        while let parent = candidate.parent,
              parent.kind != .floatingCon, parent.kind != .output, parent.kind != .root {
            if parent.orientation == orientation,
               let index = parent.nodes.firstIndex(of: candidate),
               parent.nodes.indices.contains(index + step) {
                match = (parent, parent.nodes[index + step])
                break
            }
            candidate = parent
        }
        guard let (same, neighbour) = match, fullscreenPermitsFocusing(same) else { return }

        let initiallyFocused = focused
        if !neighbour.nodes.isEmpty {
            insertNear(con, into: neighbour, direction)
        } else {
            split(neighbour, orientation == .horizontal ? .vertical : .horizontal)
            insert(con, into: neighbour, direction.isForward ? .before : .after)
        }
        finishMove(con)
        keepFocus(initiallyFocused)
    }

    // MARK: Swapping

    /// `swap container with ...`: the two containers change places, each taking the other's share of its
    /// parent, slot in the focus order, floating state and fullscreen state. Focus stays on the workspace that
    /// has it: when one of the two had focus, the one that takes its place gets it. i3's `con_swap`.
    func swap(_ first: Con, with second: Con) throws(TreeError) {
        guard first.kind == .con, second.kind == .con else { throw TreeError("Only regular containers can be swapped") }
        // i3 refuses this too, but without a word: there is nothing to do.
        guard first !== second else { return }
        if first.hasParent(second) || second.hasParent(first) {
            throw TreeError("Cannot swap containers because they are in a parent-child relationship")
        }
        guard let firstParent = first.parent, let secondParent = second.parent else { return }

        let firstWorkspace = first.workspace, secondWorkspace = second.workspace
        var restoreFocus: Con?
        if firstWorkspace === secondWorkspace, firstWorkspace === focused.workspace {
            restoreFocus = focused
        } else if focused === first || focused.hasParent(first) {
            restoreFocus = second
        } else if focused === second || focused.hasParent(second) {
            restoreFocus = first
        }

        // Each takes the other's place among its siblings and in its parent's focus order. A floating window
        // is the child of its floating container like any other, so this covers floating ones too.
        for list in [\Con.nodes, \Con.focusOrder] as [ReferenceWritableKeyPath<Con, [Con]>] {
            guard let i = firstParent[keyPath: list].firstIndex(of: first),
                  let j = secondParent[keyPath: list].firstIndex(of: second) else { continue }
            if firstParent === secondParent {
                firstParent[keyPath: list].swapAt(i, j)
            } else {
                firstParent[keyPath: list][i] = second
                secondParent[keyPath: list][j] = first
            }
        }
        first.parent = secondParent
        second.parent = firstParent
        (first.floating, second.floating) = (second.floating, first.floating)
        (first.rect, second.rect) = (second.rect, first.rect)
        (first.windowRect, second.windowRect) = (second.windowRect, first.windowRect)
        // So that nothing changes size.
        (first.percent, second.percent) = (second.percent, first.percent)

        if let restoreFocus { focusCon(restoreFocus) }

        // Urgency follows each container to its new parents and workspace.
        for con in [first, second] { updateParentsUrgency(con) }
        if let workspace = first.workspace { updateWorkspaceUrgency(workspace) }
        if let workspace = second.workspace, workspace !== first.workspace { updateWorkspaceUrgency(workspace) }

        // Fullscreen stays with the place: whoever takes a fullscreen container's place is fullscreen.
        let secondMode = second.fullscreenMode
        if first.fullscreenMode == .none {
            disableFullscreen(second)
        } else {
            enableFullscreen(second, mode: first.fullscreenMode)
        }
        if secondMode == .none {
            disableFullscreen(first)
        } else {
            enableFullscreen(first, mode: secondMode)
        }

        if let parent = first.parent { fixPercent(parent) }
        if let parent = second.parent { fixPercent(parent) }
        flatten(root)
    }

    // MARK: Moving to a mark

    /// `move container to mark <mark>`: next to the marked container, behind it in the focus order, or into it
    /// when it is a split container (beside its focused child) or a workspace. A floating mark sends the
    /// container to the mark's workspace. Focus stays on the workspace that has it. Refused when no container
    /// has the mark, when the mark is on the container or inside it, when the mark is in the scratchpad, and
    /// when a fullscreen container holds the focus. i3's `con_move_to_mark`.
    func move(_ con: Con, toMark mark: String) throws(TreeError) {
        guard var target = allCons.first(where: { $0.marks.contains(mark) }) else {
            throw TreeError("Found no container with mark \"\(mark)\"")
        }
        guard con.kind != .root, con.kind != .output, !(con.kind == .workspace && con.isInternal), con.parent != nil,
              let targetWorkspace = target.workspace else { return }
        if targetWorkspace.isInternal {
            // i3 would put the container in the scratchpad without making it a scratchpad window.
            throw TreeError("Cannot move a container to a mark in the scratchpad")
        }
        if target.isFloating {
            move(con, toWorkspace: targetWorkspace, fixCoordinates: true, dontWarp: false, ignoreFocus: false)
            return
        }
        if target.kind == .workspace, target.nodes.isEmpty {
            move(con, toWorkspace: target, fixCoordinates: true, dontWarp: false, ignoreFocus: false)
            return
        }
        // Into a split container (a tabbed one, say): beside its focused child, as a new tab behind it.
        if !target.nodes.isEmpty, target.layout != .output, let child = target.focusOrder.first(where: { $0.kind != .floatingCon }) {
            target = child
        }
        if con === target || target.hasParent(con) {
            throw TreeError("Cannot move the container to or inside itself")
        }
        guard fullscreenPermitsFocusing(targetWorkspace) else { throw TreeError("Cannot move out of a fullscreen container") }
        move(con, toCon: target, behindFocused: false, fixCoordinates: true, ignoreFocus: false, fixPercentage: true)
        repairFocusPath()
    }
}

// MARK: - Moving by direction

extension Tree {
    /// The tiling part of i3's `tree_move`, for a container that is not alone on its workspace.
    fileprivate func treeMove(_ con: Con, _ direction: Direction, in workspace: Con) {
        let orientation = direction.orientation
        let backward = !direction.isForward
        var sameOrientation = parentWithOrientation(con, orientation)
        repeat {
            if sameOrientation == nil {
                if con.isInsideFloating {
                    // Nothing that way inside the floating container: out of it, onto the workspace.
                    attachToWorkspace(con, workspace, direction)
                    finishMove(con)
                    return
                }
                forceOrientationForMove(workspace, orientation)
                sameOrientation = parentWithOrientation(con, orientation)
                guard sameOrientation != nil else { return }
            }
            // The easy case: the move is within the container's own parent.
            if let same = sameOrientation, same === con.parent, let index = same.nodes.firstIndex(of: con) {
                let neighbourIndex = backward ? index - 1 : index + 1
                if same.nodes.indices.contains(neighbourIndex) {
                    let neighbour = same.nodes[neighbourIndex]
                    if !neighbour.nodes.isEmpty {
                        // Into the neighbouring branch, at its near end.
                        insertNear(con, into: neighbour, direction)
                        finishMove(con)
                        return
                    }
                    // A window next to it: they change places.
                    same.nodes.swapAt(index, neighbourIndex)
                    events.append(.window(.move, container: con))
                    return
                }
                if same === workspace {
                    // At the edge of the workspace: on to the next display that way.
                    moveToOutput(con, direction)
                    return
                }
                // Nothing that way in the parent: look again from one level up.
                sameOrientation = parentWithOrientation(same, orientation)
            }
        } while sameOrientation == nil

        // The container leaves its parent: next to (or into) the neighbour of its ancestor `above`, which is a
        // child of `same`.
        guard let same = sameOrientation else { return }
        var above = con
        while let parent = above.parent, parent !== same { above = parent }
        guard above.parent === same, let index = same.nodes.firstIndex(of: above) else { return }
        // Out of a fullscreen container focus may not go, and so neither may the container.
        guard fullscreenPermitsFocusing(same) else { return }

        let neighbourIndex = backward ? index - 1 : index + 1
        let next = same.nodes.indices.contains(neighbourIndex) ? same.nodes[neighbourIndex] : nil
        if let next, !next.nodes.isEmpty {
            insertNear(con, into: next, direction)
        } else if next == nil, let parent = con.parent, parent.parent?.kind == .workspace, parent.numChildren == 1 {
            // The only child of a container at the edge of the workspace: as if the workspace were its parent,
            // it goes on to the next display.
            moveToOutput(con, direction)
            return
        } else {
            insert(con, into: above, backward ? .before : .after)
        }
        finishMove(con)
    }

    /// Moves `con` into the branch `branch` at the end that faces it. i3's `insert_con_into` relative to
    /// `con_descend_direction`.
    fileprivate func insertNear(_ con: Con, into branch: Con, _ direction: Direction) {
        let target = descend(branch, direction)
        let position: InsertPosition = target.parent?.orientation != direction.orientation || !direction.isForward ? .after : .before
        insert(con, into: target, position)
    }

    fileprivate func finishMove(_ con: Con) {
        events.append(.window(.move, container: con))
        flatten(root)
    }

    /// The nearest ancestor that arranges its children along `orientation`, not looking beyond a floating
    /// container or the workspace. i3's `con_parent_with_orientation`.
    fileprivate func parentWithOrientation(_ con: Con, _ orientation: Orientation) -> Con? {
        guard var parent = con.parent, parent.kind != .floatingCon else { return nil }
        while parent.orientation != orientation {
            guard let next = parent.parent, next.kind != .floatingCon, next.kind != .output, next.kind != .root else { return nil }
            parent = next
        }
        return parent
    }

    /// The container in `con` nearest the side that a container moving in `direction` enters from: along the
    /// way it moves the first or last child, across it the focused one. i3's `con_descend_direction`.
    fileprivate func descend(_ con: Con, _ direction: Direction) -> Con {
        var current = con
        while true {
            guard let orientation = current.orientation else { return current }
            let most: Con?
            if orientation == direction.orientation {
                most = direction.isForward ? current.nodes.first : current.nodes.last
            } else {
                most = current.focusOrder.first { $0.kind != .floatingCon }
            }
            guard let most else { return current }
            current = most
        }
    }

    /// Wraps a workspace's tiling children in one container with the workspace's layout and gives the
    /// workspace the other orientation, so that a container can be placed beside all of them. i3's
    /// `ws_force_orientation`; the layout commands have their own copy of it.
    fileprivate func forceOrientationForMove(_ workspace: Con, _ orientation: Orientation) {
        guard encapsulate(workspace: workspace) != nil else { return }
        workspace.layout = .split(orientation)
        fixPercent(workspace)
    }

    /// Puts `con` straight into a workspace at one end: the start when it moves right or down, the end when it
    /// moves left or up. i3's `attach_to_workspace`.
    fileprivate func attachToWorkspace(_ con: Con, _ workspace: Con, _ direction: Direction) {
        let oldParent = con.parent
        detach(con)
        con.parent = workspace
        if direction.isForward {
            workspace.nodes.insert(con, at: 0)
        } else {
            workspace.nodes.append(con)
        }
        workspace.focusOrder.append(con)
        con.percent = 0
        fixPercent(workspace)
        if let oldParent, oldParent !== workspace {
            fixPercent(oldParent)
            onRemoveChild(oldParent)
        }
    }

    /// Moves `con` onto the workspace shown on the nearest display in `direction`, at the edge it enters by.
    /// Focus goes along when it was in `con`. i3's `move_to_output_directed`.
    fileprivate func moveToOutput(_ con: Con, _ direction: Direction) {
        guard let current = con.outputCon, let output = output(direction, of: current),
              let workspace = visibleWorkspace(of: output), let oldWorkspace = con.workspace else { return }
        let oldFocus = focused
        let movesFocus = oldFocus === con || oldFocus.hasParent(con)
        // A fullscreen container arriving where one is fullscreen already takes its place, as in
        // `_con_move_to_con`.
        let bringsFullscreen = con.fullscreenMode != .none || fullscreenCon(in: con, mode: .output) != nil
            || fullscreenCon(in: con, mode: .global) != nil
        if bringsFullscreen, let other = fullscreenCon(in: workspace, mode: .output) {
            disableFullscreen(other)
        }
        attachToWorkspace(con, workspace, direction)
        if movesFocus {
            // The container is what its new workspace focuses; then that workspace is shown as a switch from
            // the one focus left, which announces it and tidies up.
            makeFocusedInWorkspace(oldFocus)
            focused = oldWorkspace
            show(workspace: workspace)
            focusCon(oldFocus)
        }
        events.append(.window(.move, container: con))
        flatten(root)
    }

    /// `move(_:toCon:...)` does not put a container that holds the focus back at the head of the focus order
    /// when a fullscreen container on the workspace it moves within keeps it from being focused: the focused
    /// container then sits at the end of its new parent's focus order. It is put back at the head, behind the
    /// fullscreen container, which is where i3 leaves focus too.
    fileprivate func repairFocusPath() {
        guard focused !== root, let workspace = focused.workspace, isVisible(workspace: workspace),
              !Self.isFocusedDescendant(focused, of: root) else { return }
        focusCon(focused)
    }

    /// After a move: the container that had focus has it still, at the head of the focus order all the way up.
    fileprivate func keepFocus(_ con: Con) {
        guard con === root || con.hasParent(root), con.workspace?.isInternal != true else { return }
        if focused !== con {
            activate(con)
        } else if !Self.isFocusedDescendant(con, of: root) {
            focusCon(con)
        }
    }
}

// MARK: - Helpers

extension Tree {
    /// The floating container of a floating window, or the floating container itself. Nil for a container that
    /// does not float or is only inside something that floats. What i3's `con_is_floating` accepts.
    fileprivate func floatingWrapperOfFloating(_ con: Con) -> Con? {
        if con.kind == .floatingCon { return con }
        if con.isFloating, let wrapper = con.parent, wrapper.kind == .floatingCon { return wrapper }
        return nil
    }

    /// The space a workspace's floating containers are placed in: the workspace's rect once it is laid out, else
    /// its display without the menu bar and the Dock. The scratchpad uses the focused display.
    fileprivate func floatingArea(of workspace: Con) -> CGRect {
        if !workspace.isInternal, workspace.rect != .zero { return workspace.rect }
        let output = workspace.isInternal ? (focusedOutput ?? primaryOutput) : workspace.outputCon
        return output?.output?.visibleFrame ?? output?.rect ?? .zero
    }

    /// The whole display a workspace is on (the focused display for the scratchpad).
    fileprivate func outputFrame(of workspace: Con) -> CGRect {
        let output = workspace.isInternal ? (focusedOutput ?? primaryOutput) : workspace.outputCon
        return output?.output?.frame ?? output?.rect ?? .zero
    }

    /// Puts a floating container at a new place, unless no display would show any of it. i3's
    /// `floating_reposition`.
    @discardableResult
    fileprivate func reposition(_ wrapper: Con, _ rect: CGRect) -> Bool {
        let visible = outputs.contains { output in
            guard let frame = output.output?.frame else { return false }
            let overlap = frame.intersection(rect)
            return !overlap.isNull && overlap.width > 0 && overlap.height > 0
        }
        guard visible else { return false }
        setFloatingRect(wrapper, rect)
        return true
    }

    // MARK: Dropping a dragged container

    /// A tiled container was dragged and dropped on another, or on a workspace. On a `side` of the target it
    /// becomes its neighbour there, splitting the target when its container runs the other way; with no side
    /// (the middle) it goes after the target in the target's container; on a workspace it goes there. The
    /// dropped container has focus afterwards. i3's tiling-drag drop.
    public func drop(_ con: Con, onto target: Con, side: Direction?) {
        // Dragging is for the tiling: a floating window is simply moved, and nothing is dropped into one.
        guard con.kind == .con, con !== target, !target.hasParent(con), con.fullscreenMode == .none,
              !con.isInsideFloating, !target.isInsideFloating, con.workspace?.isInternal == false,
              let targetWorkspace = target.workspace, !targetWorkspace.isInternal else { return }
        let hadFocus = focused === con || focused.hasParent(con)
        let focusedBefore = focused
        let oldWorkspace = con.workspace
        if target.kind == .workspace {
            guard con.workspace !== target || !target.nodes.contains(where: { $0 === con }) else { return }
            move(con, toWorkspace: target, fixCoordinates: true, dontWarp: true, ignoreFocus: true)
        } else if target.kind == .con, let side, let parent = target.parent {
            let orientation = side.orientation
            if parent.orientation != orientation {
                if con.parent === parent, parent.numChildren == 2, parent.layout.isSplit || parent.kind == .workspace {
                    // The two share a container: turning it is enough.
                    if parent.kind == .workspace {
                        parent.layout = Layout.split(orientation)
                    } else {
                        parent.lastSplitLayout = parent.layout
                        parent.layout = Layout.split(orientation)
                    }
                } else {
                    split(target, orientation)
                }
            }
            insert(con, into: target, side.isForward ? .after : .before)
        } else if target.kind == .con {
            insert(con, into: target, .after)
        } else {
            return
        }
        events.append(.window(.move, container: con))
        flatten(root)
        guard con.parent != nil || focusedBefore.parent != nil else { return }
        let leaf = hadFocus && focusedBefore.parent != nil ? focusedBefore : (con.parent != nil ? con.descendFocused() : focusedBefore)
        if hadFocus, let oldWorkspace, oldWorkspace.parent != nil, oldWorkspace !== leaf.workspace {
            // The focused container went to another workspace and took `focused` along. For the switch to be
            // announced and the workspace left behind to be tidied, focus is first put back where it came from.
            makeFocusedInWorkspace(leaf)
            focused = oldWorkspace.descendFocused()
        }
        focus(leaf)
    }
}
