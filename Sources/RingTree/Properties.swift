import RingModel
import Foundation

// Per-container properties set by commands: marks, borders, title format, stickiness, gaps. After i3's
// con_mark, con_unmark, cmd_border, cmd_title_format, cmd_sticky and cmd_gaps.

public enum MarkMode: Sendable {
    /// The container keeps only this mark.
    case replace
    /// The mark is added to the ones it has.
    case add
}

public enum ToggleMode: Sendable {
    case enable, disable, toggle
}

public enum BorderChange: Sendable {
    case normal, pixel, none
    /// To the next style: none, normal, pixel, none... as i3's `border toggle`.
    case toggle
}

public enum GapsEdge: Sendable {
    case inner, outer, horizontal, vertical, top, right, bottom, left
}

public enum GapsChange: Sendable {
    case set, plus, minus, toggle
}

public extension Tree {
    // MARK: Marks

    func con(mark: String) -> Con? {
        allCons.first { $0.marks.contains(mark) }
    }

    /// `mark [--add|--replace] [--toggle] <mark>`. A mark names one container: it is taken from whichever
    /// container had it. With `toggle`, a container that has the mark loses it instead.
    func mark(_ con: Con, _ mark: String, mode: MarkMode = .replace, toggle: Bool = false) {
        if toggle, con.marks.contains(mark) {
            con.marks.removeAll { $0 == mark }
            events.append(.window(.mark, container: con))
            return
        }
        for other in allCons where other !== con && other.marks.contains(mark) {
            other.marks.removeAll { $0 == mark }
            events.append(.window(.mark, container: other))
        }
        switch mode {
        case .replace: con.marks = [mark]
        case .add: if !con.marks.contains(mark) { con.marks.append(mark) }
        }
        events.append(.window(.mark, container: con))
    }

    /// `unmark [<mark>]`. With a container, removes the mark (or all marks) from it; without one, removes the
    /// mark from whichever container has it, or every mark in the tree when no mark is named.
    func unmark(_ con: Con? = nil, _ mark: String? = nil) {
        let targets = con.map { [$0] } ?? allCons
        for target in targets {
            let before = target.marks
            if let mark {
                target.marks.removeAll { $0 == mark }
            } else {
                target.marks.removeAll()
            }
            if target.marks != before { events.append(.window(.mark, container: target)) }
        }
    }

    // MARK: Borders and titles

    /// `border normal|pixel|none|toggle [<px>]`. Without a width, normal and pixel get the configured default
    /// width; toggling keeps i3's order and widths (none, normal 2, pixel 1).
    func setBorder(_ con: Con, _ change: BorderChange, width: Int? = nil) {
        let style: BorderStyle
        var newWidth = width
        switch change {
        case .normal: style = .normal
        case .pixel: style = .pixel
        case .none: style = .none
        case .toggle:
            switch con.borderStyle {
            case .none:
                style = .normal
                newWidth = newWidth ?? 2
            case .normal:
                style = .pixel
                newWidth = newWidth ?? 1
            case .pixel:
                style = .none
                newWidth = newWidth ?? 0
            }
        }
        con.borderStyle = style
        if style == .none {
            con.borderWidth = 0
        } else if let newWidth {
            con.borderWidth = newWidth
        } else {
            con.borderWidth = -1
        }
    }

    /// `title_format <format>`. An empty format or `%title` alone goes back to the plain title.
    func setTitleFormat(_ con: Con, _ format: String) {
        con.titleFormat = format.isEmpty || format == "%title" ? nil : format
        if con.window != nil { events.append(.window(.title, container: con)) }
    }

    // MARK: Sticky

    /// `sticky enable|disable|toggle`. A sticky floating window stays on screen when its output shows another
    /// workspace; on a tiled window the flag is kept but does nothing until it floats, as in i3.
    func setSticky(_ con: Con, _ mode: ToggleMode) {
        let wanted: Bool
        switch mode {
        case .enable: wanted = true
        case .disable: wanted = false
        case .toggle: wanted = !con.sticky
        }
        guard con.sticky != wanted else { return }
        con.sticky = wanted
        // A window made sticky on a workspace that is not shown comes to the one that is.
        pushStickyWindows(oldFocus: nil)
    }

    // MARK: Gaps

    /// `gaps inner|outer|horizontal|vertical|top|right|bottom|left current|all set|plus|minus|toggle <px>`.
    /// `current` changes the focused workspace's own offset, `all` the global gaps and every workspace's offset
    /// back to what the global change means for it, as i3 does.
    func changeGaps(_ edge: GapsEdge, all: Bool, _ change: GapsChange, _ pixels: Int, workspace: Con? = nil) {
        func apply(_ value: Int, global: Int) -> Int {
            switch change {
            case .set: return pixels - global
            case .plus: return value + pixels
            case .minus: return value - pixels
            case .toggle: return value + global == pixels ? -global : pixels - global
            }
        }
        func applyGlobal(_ value: Int) -> Int {
            switch change {
            case .set: return pixels
            case .plus: return value + pixels
            case .minus: return value - pixels
            case .toggle: return value == pixels ? 0 : pixels
            }
        }
        func edges(_ gaps: inout Gaps, _ body: (Int) -> Int) {
            switch edge {
            case .inner: gaps.inner = body(gaps.inner)
            case .outer:
                gaps.top = body(gaps.top); gaps.right = body(gaps.right)
                gaps.bottom = body(gaps.bottom); gaps.left = body(gaps.left)
            case .horizontal: gaps.left = body(gaps.left); gaps.right = body(gaps.right)
            case .vertical: gaps.top = body(gaps.top); gaps.bottom = body(gaps.bottom)
            case .top: gaps.top = body(gaps.top)
            case .right: gaps.right = body(gaps.right)
            case .bottom: gaps.bottom = body(gaps.bottom)
            case .left: gaps.left = body(gaps.left)
            }
        }
        if all {
            edges(&settings.gaps, applyGlobal)
            // The change is for every workspace: none keeps an offset of its own on these edges.
            for target in workspaces { edges(&target.gapsOffset) { _ in 0 } }
            return
        }
        guard let target = workspace ?? focusedWorkspace else { return }
        // A workspace's gaps are the global ones plus its offset, edge by edge.
        var offset = target.gapsOffset
        let global = settings.gaps
        switch edge {
        case .inner: offset.inner = apply(offset.inner, global: global.inner)
        case .outer:
            offset.top = apply(offset.top, global: global.top); offset.right = apply(offset.right, global: global.right)
            offset.bottom = apply(offset.bottom, global: global.bottom); offset.left = apply(offset.left, global: global.left)
        case .horizontal:
            offset.left = apply(offset.left, global: global.left); offset.right = apply(offset.right, global: global.right)
        case .vertical:
            offset.top = apply(offset.top, global: global.top); offset.bottom = apply(offset.bottom, global: global.bottom)
        case .top: offset.top = apply(offset.top, global: global.top)
        case .right: offset.right = apply(offset.right, global: global.right)
        case .bottom: offset.bottom = apply(offset.bottom, global: global.bottom)
        case .left: offset.left = apply(offset.left, global: global.left)
        }
        target.gapsOffset = offset
    }
}
