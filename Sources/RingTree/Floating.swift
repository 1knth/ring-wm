import CoreGraphics
import RingModel
import Foundation

// Floating containers, after i3's floating.c. A floating window is wrapped in a `.floatingCon` that belongs to
// its workspace and carries the position and size; the wrapper's rect includes the window's border.

public extension Tree {
    /// The space a container's border and title bar take around its window: (horizontal, vertical).
    internal func decoration(of con: Con) -> CGSize {
        let width = CGFloat(con.borderWidth >= 0 ? con.borderWidth
            : (con.isFloating ? settings.defaultFloatingBorderWidth : settings.defaultBorderWidth))
        switch con.borderStyle {
        case .none: return .zero
        case .pixel: return CGSize(width: 2 * width, height: 2 * width)
        case .normal: return CGSize(width: 2 * width, height: width + CGFloat(settings.titleBarHeight))
        }
    }

    /// Takes a container out of the tiling and floats it. `automatic` is for a window that floats by its
    /// nature (a dialog) as opposed to by the user's wish; it then gets the default floating border. False when
    /// the container cannot float or already does. i3's `floating_enable`.
    @discardableResult
    func floatingEnable(_ con: Con, automatic: Bool) -> Bool {
        guard con.kind == .con, !con.isFloating, con.floatingWrapper == nil, let workspace = con.workspace,
              let oldParent = con.parent else { return false }
        let setFocus = focused === con || focused.hasParent(con)
        let focusedBefore = focused

        // Where the container's branch stood in the workspace's focus order, the floating container stands.
        var ancestor = con
        var focusBeforeParent = true
        while let parent = ancestor.parent, parent !== workspace {
            focusBeforeParent = focusBeforeParent && parent.focusOrder.first === ancestor
            ancestor = parent
        }
        // When focus is on a container around `con` (after `focus parent`), that container keeps its place at
        // the head: the floating one goes behind it.
        if con.hasParent(focused) { focusBeforeParent = false }
        let ancestorIndex = workspace.focusOrder.firstIndex { $0 === ancestor }

        detach(con)
        fixPercent(oldParent)

        let wrapper = makeCon(.floatingCon, layout: .splith)
        wrapper.parent = workspace
        workspace.floatingNodes.append(wrapper)
        if setFocus {
            workspace.focusOrder.insert(wrapper, at: 0)
        } else if let ancestorIndex, ancestor !== con {
            workspace.focusOrder.insert(wrapper, at: focusBeforeParent ? ancestorIndex : min(ancestorIndex + 1, workspace.focusOrder.count))
        } else {
            workspace.focusOrder.insert(wrapper, at: min(ancestorIndex ?? workspace.focusOrder.count, workspace.focusOrder.count))
        }
        wrapper.nodes = [con]
        wrapper.focusOrder = [con]
        con.parent = wrapper
        con.percent = 1
        con.floating = automatic ? .autoOn : .userOn
        if automatic {
            con.borderStyle = settings.defaultFloatingBorderStyle
        }

        // The container it left may be empty now.
        if oldParent.kind == .con, oldParent.numChildren == 0, oldParent.window == nil {
            close(oldParent)
        }

        wrapper.rect = con.geometry
        if wrapper.rect == .zero {
            // A split container has no geometry of its own: side by side, as wide as its children together.
            for child in con.nodes {
                wrapper.rect.size.width += child.geometry.width
                wrapper.rect.size.height = max(wrapper.rect.height, child.geometry.height)
            }
        }

        let border = decoration(of: con)
        let unplaced = wrapper.rect.origin == .zero
        wrapper.rect.size.width += border.width
        wrapper.rect.size.height += border.height
        // So that the window itself stays where it was.
        if !unplaced {
            wrapper.rect.origin.x -= border.width / 2
            wrapper.rect.origin.y -= con.borderStyle == .normal ? border.height - border.width / 2 : border.height / 2
        }
        checkFloatingSize(wrapper)

        let home = workspace.rect == .zero ? (workspace.outputCon?.output?.visibleFrame ?? .zero) : workspace.rect
        if unplaced {
            centerFloating(wrapper, in: home)
        }
        keepOnDisplay(wrapper)

        if setFocus { activate(focusedBefore) }
        events.append(.window(.floating, container: con))
        return true
    }

    /// Brings a floating container onto the display of its workspace when its rect is on another one: a
    /// dialog remembered on a display that is gone comes back in view. The scratchpad has no display.
    internal func keepOnDisplay(_ wrapper: Con) {
        guard let workspace = wrapper.workspace, !workspace.isInternal, let correct = workspace.outputCon,
              let current = output(containing: CGPoint(x: wrapper.rect.midX, y: wrapper.rect.midY)), current !== correct else { return }
        fixFloatingCoordinates(wrapper, from: current.output?.frame ?? current.rect, to: correct.output?.frame ?? correct.rect)
        if output(containing: CGPoint(x: wrapper.rect.midX, y: wrapper.rect.midY)) !== correct {
            let home = workspace.rect == .zero ? (correct.output?.visibleFrame ?? .zero) : workspace.rect
            centerFloating(wrapper, in: home)
        }
    }

    /// Puts a floating container back into the tiling, next to the focused tiling container of its workspace.
    /// i3's `floating_disable`.
    func floatingDisable(_ con: Con) {
        guard con.isFloating, let wrapper = con.parent, wrapper.kind == .floatingCon,
              let workspace = wrapper.parent, !workspace.isInternal else { return }
        let setFocus = focused === con || focused.hasParent(con)
        let focusedBefore = focused
        let target = workspace.descendTilingFocused()
        if target.kind == .workspace {
            detach(con)
            con.parent = nil
            wrapper.nodes = []
            wrapper.focusOrder = []
            detach(wrapper)
            attach(con, to: target, ignoreFocus: false)
            con.percent = 0
            if let parent = con.parent { fixPercent(parent) }
        } else {
            wrapper.nodes = []
            wrapper.focusOrder = []
            con.parent = wrapper
            insert(con, into: target, .after)
            detach(wrapper)
        }
        con.floating = .userOff
        // A tiled window is no scratchpad window any more.
        con.scratchpadState = .none
        if setFocus { activate(focusedBefore) }
        events.append(.window(.floating, container: con))
    }

    /// Keeps a floating container within `floating_minimum_size` and `floating_maximum_size`. The limits are
    /// for the window; the border comes on top. i3's `floating_check_size`.
    func checkFloatingSize(_ wrapper: Con) {
        let border = decoration(of: wrapper.descendFocused())
        // The stored size, not `rect.width`: a rect shrunk past nothing has a negative size, which CGRect's
        // accessors would turn into a positive one.
        var size = CGSize(width: max(wrapper.rect.size.width, 0) - border.width, height: max(wrapper.rect.size.height, 0) - border.height)
        let minimum = settings.floatingMinimumSize, maximum = settings.floatingMaximumSize
        // -1 switches a limit off, 0 means the built-in one.
        if minimum.width != -1 { size.width = max(size.width, minimum.width == 0 ? 75 : minimum.width) }
        if minimum.height != -1 { size.height = max(size.height, minimum.height == 0 ? 50 : minimum.height) }
        let everything = outputs.reduce(CGRect.null) { $0.union($1.output?.frame ?? .null) }
        if maximum.width != -1 {
            let limit = maximum.width == 0 ? (everything.isNull ? size.width : everything.width) : maximum.width
            size.width = min(size.width, limit)
        }
        if maximum.height != -1 {
            let limit = maximum.height == 0 ? (everything.isNull ? size.height : everything.height) : maximum.height
            size.height = min(size.height, limit)
        }
        wrapper.rect.size = CGSize(width: size.width + border.width, height: size.height + border.height)
    }

    func centerFloating(_ wrapper: Con, in rect: CGRect) {
        wrapper.rect.origin.x = (rect.minX + rect.width / 2 - wrapper.rect.width / 2).rounded()
        wrapper.rect.origin.y = (rect.minY + rect.height / 2 - wrapper.rect.height / 2).rounded()
    }

    /// Keeps a floating container at the same relative place when it moves from one display to another.
    /// i3's `floating_fix_coordinates`.
    func fixFloatingCoordinates(_ wrapper: Con, from old: CGRect, to new: CGRect) {
        guard old.width > 0, old.height > 0 else { return }
        let relativeX = wrapper.rect.minX - old.minX + wrapper.rect.width / 2
        let relativeY = wrapper.rect.minY - old.minY + wrapper.rect.height / 2
        wrapper.rect.origin.x = (new.minX + relativeX * new.width / old.width - wrapper.rect.width / 2).rounded()
        wrapper.rect.origin.y = (new.minY + relativeY * new.height / old.height - wrapper.rect.height / 2).rounded()
    }

    /// A floating container belongs to the workspace shown on the display its centre is on. After it was moved,
    /// this moves it there if that is another one. True if it changed workspace. i3's
    /// `floating_maybe_reassign_ws`.
    @discardableResult
    func reassignFloating(_ wrapper: Con) -> Bool {
        guard wrapper.kind == .floatingCon, let workspace = wrapper.workspace, !workspace.isInternal,
              let target = output(containing: CGPoint(x: wrapper.rect.midX, y: wrapper.rect.midY)),
              wrapper.outputCon !== target, let visible = visibleWorkspace(of: target) else { return false }
        let leaf = wrapper.descendFocused()
        let needsFocus = focused === leaf || focused.hasParent(wrapper)
        move(wrapper, toWorkspace: visible, fixCoordinates: false, dontWarp: true, ignoreFocus: false)
        if needsFocus {
            show(workspace: visible)
            activate(leaf)
        }
        return true
    }

    /// A floating container has a new place or size, by a command or because the user dragged it.
    func setFloatingRect(_ wrapper: Con, _ rect: CGRect) {
        guard wrapper.kind == .floatingCon else { return }
        wrapper.rect = rect
        checkFloatingSize(wrapper)
        for con in wrapper.nodes where con.scratchpadState == .fresh { con.scratchpadState = .changed }
        reassignFloating(wrapper)
    }
}
