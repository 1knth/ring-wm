import CoreGraphics
import RingModel
import Foundation

// Resizing containers, after i3's resize.c and the resize commands of commands.c. A tiling container grows by
// taking share from a neighbour (or from all its siblings, for `width` and `height`); a floating one by
// changing its floating container's rect.

/// The side or dimension a `resize grow|shrink` command names.
public enum ResizeDirection: Equatable, Sendable {
    case width, height, left, right, up, down

    /// The direction a single-sided resize goes, nil for `width` and `height`.
    var direction: Direction? {
        switch self {
        case .left: .left
        case .right: .right
        case .up: .up
        case .down: .down
        case .width, .height: nil
        }
    }
}

public extension Tree {
    /// `resize grow|shrink <direction> [<px> px] [or <ppt> ppt]`. For a floating container the pixels apply
    /// (left and up move the origin), within the floating size limits. For a tiling one the percentage
    /// applies, or the pixels when `ppt` is 0, taken from or given to the neighbour, as i3. Throws
    /// "Cannot resize." where i3 does. i3's `cmd_resize`.
    func resize(_ con: Con, grow: Bool, _ direction: ResizeDirection, px: Int, ppt: Int) throws(TreeError) {
        let px = grow ? px : -px
        let ppt = grow ? ppt : -ppt
        if let wrapper = con.floatingWrapper {
            resizeFloating(wrapper, direction, px: px)
            return
        }
        if let side = direction.direction {
            guard let (first, second) = tilingParticipants(con, side, bothSides: false) else {
                // i3 says "No second container found in this direction." first.
                throw TreeError("Cannot resize.")
            }
            // For backwards compatibility, "X px or Y ppt" means that the percentage is preferred.
            guard resizeNeighbors(first, second, px: ppt != 0 ? 0 : px, ppt: ppt) else {
                throw TreeError("Cannot resize.")
            }
        } else {
            let orientation: Orientation = direction == .width ? .horizontal : .vertical
            if resizeAllSiblings(con, orientation, px: px, ppt: Double(ppt) / 100) != nil {
                throw TreeError("Cannot resize.")
            }
        }
    }

    /// `resize set [width] <w> [px|ppt] [height] <h> [px|ppt]`. Nil (or 0, as in i3) leaves a dimension alone.
    /// A floating container gets that size, a percentage being of its output; a tiling one that share of its
    /// parent, or that many points, its siblings sharing out the rest. Both dimensions are tried; the error of
    /// the first that could not be set is thrown. i3's `cmd_resize_set`.
    func resizeSet(_ con: Con, width: (value: Int, isPPT: Bool)?, height: (value: Int, isPPT: Bool)?) throws(TreeError) {
        if (width?.value ?? 0) < 0 || (height?.value ?? 0) < 0 {
            throw TreeError("Dimensions cannot be negative.")
        }
        if let wrapper = con.floatingWrapper {
            let output = wrapper.outputCon.map { $0.output?.frame ?? $0.rect } ?? .zero
            func dimension(_ wanted: (value: Int, isPPT: Bool)?, current: CGFloat, outputSize: CGFloat) -> CGFloat {
                guard let wanted, wanted.value != 0 else { return current }
                return wanted.isPPT ? (outputSize * CGFloat(wanted.value) / 100).rounded(.towardZero) : CGFloat(wanted.value)
            }
            resizeFloating(wrapper, to: CGSize(width: dimension(width, current: wrapper.rect.width, outputSize: output.width),
                                               height: dimension(height, current: wrapper.rect.height, outputSize: output.height)))
            return
        }
        var failure: String?
        if let width, width.value > 0 {
            failure = resizeSetTiling(con, .horizontal, width.value, isPPT: width.isPPT)
        }
        if let height, height.value > 0, let error = resizeSetTiling(con, .vertical, height.value, isPPT: height.isPPT) {
            failure = failure ?? error
        }
        if let failure { throw TreeError(failure) }
    }

    /// The user dragged an edge of a tiled window with the mouse: `frame` is the frame the window has now,
    /// `con.windowRect` the one the layout gave it. Each edge that moved is followed: the container (or the
    /// ancestor whose edge it is) and its neighbour on that side trade share, as i3's mouse resize does, with
    /// neither going under a minimum share. An edge with no neighbour (the screen edge) is ignored.
    func resizeTiled(_ con: Con, toFrame frame: CGRect) {
        guard con.kind == .con, con.floatingWrapper == nil, con.workspace?.isInternal == false else { return }
        let old = con.windowRect
        guard old.width > 0, old.height > 0, !frame.isNull, !frame.isInfinite else { return }
        // A fullscreen window covers its output: its edges are not tiling borders.
        var ancestor: Con? = con
        while let current = ancestor, current.kind == .con {
            if current.fullscreenMode != .none { return }
            ancestor = current.parent
        }
        let growth: [(Direction, CGFloat)] = [
            (.left, old.minX - frame.minX), (.right, frame.maxX - old.maxX),
            (.up, old.minY - frame.minY), (.down, frame.maxY - old.maxY),
        ]
        for (side, points) in growth where abs(points) >= 0.5 {
            guard let (first, second) = tilingParticipants(con, side, bothSides: false) else { continue }
            tradeShare(first, second, points: points)
        }
    }
}

extension Tree {
    // MARK: Tiling

    /// The container to resize and its neighbour on the side `direction` names: up from `con` to the first
    /// container whose parent is split the way of the direction (tabbed and stacked parents are passed over)
    /// and has a child on that side. With `bothSides` a child on the other side does too. Nil when the walk
    /// reaches the workspace without finding one. i3's `resize_find_tiling_participants`.
    func tilingParticipants(_ con: Con, _ direction: Direction, bothSides: Bool) -> (first: Con, second: Con)? {
        var first = con
        while first.kind == .con, let parent = first.parent {
            if parent.orientation == direction.orientation, parent.layout != .stacked, parent.layout != .tabbed,
               let index = parent.nodes.firstIndex(where: { $0 === first }) {
                let before = index > 0 ? parent.nodes[index - 1] : nil
                let after = index + 1 < parent.nodes.count ? parent.nodes[index + 1] : nil
                let wanted = direction.isForward ? after : before
                let other = direction.isForward ? before : after
                if let second = wanted ?? (bothSides ? other : nil) {
                    return (first, second)
                }
            }
            first = parent
        }
        return nil
    }

    /// How many points the container spans along its own split axis. i3's `con_rect_size_in_orientation`.
    static func size(_ con: Con, along orientation: Orientation?) -> CGFloat {
        orientation == .vertical ? con.rect.height : con.rect.width
    }

    /// The smallest share `con` may have in its parent: one point of the parent's size, as i3's
    /// `percent_for_1px`. A parent that was never laid out (on a workspace not shown since it was made) has no
    /// size; then the share is kept at `minimumShare` or above.
    func percentFor1px(_ con: Con) -> Double {
        guard let parent = con.parent else { return Self.minimumShare }
        let total = Double(Self.size(parent, along: parent.orientation))
        return total > 0 ? 1 / total : Self.minimumShare
    }

    /// The minimum share older i3 releases used before they measured in pixels. ring keeps it where a point
    /// cannot be measured and for mouse resizes, where a 1-point window is never what the user meant.
    static let minimumShare = 0.05

    /// Converts a change in points to a change of share in `parent`. Nil when the parent has no size to
    /// measure against.
    func shareChange(pixels px: Int, in parent: Con) -> Double? {
        if px == 0 { return 0 }
        let total = Double(Self.size(parent, along: parent.orientation))
        return total > 0 ? Double(px) / total : nil
    }

    /// Moves share between two neighbours: `px` points or `ppt` percentage points (one of them 0), positive
    /// to grow `first`. False, changing nothing, when one of them would end up under a point. i3's
    /// `resize_neighboring_cons`.
    func resizeNeighbors(_ first: Con, _ second: Con, px: Int, ppt: Int) -> Bool {
        guard let parent = first.parent, second.parent === parent else { return false }
        let change: Double
        if ppt != 0 {
            change = Double(ppt) / 100
        } else if let converted = shareChange(pixels: px, in: parent) {
            change = converted
        } else {
            return false
        }
        let newFirst = first.percent + change
        let newSecond = second.percent - change
        if newFirst < percentFor1px(first) || newSecond < percentFor1px(second) { return false }
        first.percent = newFirst
        second.percent = newSecond
        fixPercent(parent)
        return true
    }

    /// Grows (or shrinks) a container along `orientation` by `ppt` (a share, 0.1 for 10%), or by `px` points
    /// when `ppt` is 0, and shares the change out evenly among its siblings. The container is the first at or
    /// above `con` whose parent is split that way and has another child. The error i3 reports when it
    /// cannot, nil when it did. i3's `cmd_resize_tiling_width_height`.
    func resizeAllSiblings(_ con: Con, _ orientation: Orientation, px: Int, ppt: Double) -> String? {
        guard let (current, _) = tilingParticipants(con, orientation == .horizontal ? .left : .down, bothSides: true),
              let parent = current.parent else {
            return "Failed to find appropriate tiling containers for resize operation"
        }
        let children = parent.nodes.count
        // Every child has a share in ring; i3 gives the ones without one an equal part here.
        for child in parent.nodes where child.percent == 0 { child.percent = 1 / Double(children) }

        var change = ppt
        if change == 0 {
            guard let converted = shareChange(pixels: px, in: parent) else {
                return "Failed to find appropriate tiling containers for resize operation"
            }
            change = converted
        }
        let newCurrent = current.percent + change
        let subtract = change / Double(children - 1)
        if change < 0, newCurrent < percentFor1px(current) {
            return "Not resizing, container would end with less than 1px"
        }
        if subtract >= 0 {
            for child in parent.nodes where child !== current && child.percent - subtract < percentFor1px(child) {
                // i3 adds the child's address, which means nothing to a user.
                return "Not resizing, already at minimum size"
            }
        }
        current.percent = newCurrent
        for child in parent.nodes where child !== current { child.percent -= subtract }
        fixPercent(parent)
        return nil
    }

    /// Sets a container's width or height in its parent: `value` percent of the parent, or `value` points.
    /// The container is the first at or above `con` whose parent is split that way and has another child.
    /// The error i3 reports when it cannot, nil when it did. i3's `resize_set_tiling`.
    func resizeSetTiling(_ con: Con, _ orientation: Orientation, _ value: Int, isPPT: Bool) -> String? {
        guard let (target, _) = tilingParticipants(con, orientation == .horizontal ? .left : .down, bothSides: true) else {
            return "Failed to find appropriate tiling containers for resize operation"
        }
        if isPPT {
            return resizeAllSiblings(target, orientation, px: 0, ppt: Double(value) / 100 - target.percent)
        }
        let current = orientation == .horizontal ? target.rect.width : target.rect.height
        return resizeAllSiblings(target, orientation, px: value - Int(current.rounded()), ppt: 0)
    }

    /// The edge between two neighbours moved by `points` (positive when `first` grows): they trade that much
    /// share, as far as neither goes under `minimumShare` (or a point). For mouse resizes, which follow the
    /// pointer as far as they can instead of being refused.
    func tradeShare(_ first: Con, _ second: Con, points: CGFloat) {
        guard let parent = first.parent, second.parent === parent else { return }
        let total = Double(Self.size(parent, along: parent.orientation))
        guard total > 0 else { return }
        let minimum = max(Self.minimumShare, 1 / total)
        var change = Double(points) / total
        if change > 0 {
            change = min(change, max(second.percent - minimum, 0))
        } else {
            change = max(change, -max(first.percent - minimum, 0))
        }
        guard change != 0 else { return }
        first.percent += change
        second.percent -= change
        fixPercent(parent)
    }

    // MARK: Floating

    /// Gives a floating container a new size, within the floating size limits; its origin stays. Nothing
    /// happens to a floating container without a window to focus. i3's `floating_resize`.
    func resizeFloating(_ wrapper: Con, to size: CGSize) {
        guard wrapper.descendFocused().window != nil else { return }
        wrapper.rect.size = size
        checkFloatingSize(wrapper)
        markScratchpadChanged(wrapper)
    }

    /// Grows or shrinks a floating container by `px` points: `left` and `up` keep the opposite edge where it
    /// is, `width` and `height` grow to the right and down. The floating size limits apply; when they leave
    /// the size as it was, nothing moves. i3's `cmd_resize_floating`.
    func resizeFloating(_ wrapper: Con, _ direction: ResizeDirection, px: Int) {
        let old = wrapper.rect
        let vertical = direction == .height || direction == .up || direction == .down
        if vertical {
            wrapper.rect.size.height += CGFloat(px)
        } else {
            wrapper.rect.size.width += CGFloat(px)
        }
        checkFloatingSize(wrapper)
        guard wrapper.rect != old else { return }
        if direction == .up {
            wrapper.rect.origin.y -= wrapper.rect.height - old.height
        } else if direction == .left {
            wrapper.rect.origin.x -= wrapper.rect.width - old.width
        }
        markScratchpadChanged(wrapper)
    }

    /// A scratchpad window the user resized keeps its size from now on instead of being centred afresh.
    func markScratchpadChanged(_ wrapper: Con) {
        if wrapper.scratchpadState == .fresh { wrapper.scratchpadState = .changed }
        for con in wrapper.nodes where con.scratchpadState == .fresh { con.scratchpadState = .changed }
    }
}
