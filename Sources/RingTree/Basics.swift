import CoreGraphics
import RingModel
import Foundation

// The primitives every tree operation is built from, after i3's con.c and tree.c: attaching and detaching a
// container, the focus order, sharing out a split's space, closing a container and tidying up after it.
//
// Conventions, as in i3:
//   - `nodes` are the tiling children, `floatingNodes` (workspaces only) the floating containers, and
//     `focusOrder` lists all of them, the most recently focused first.
//   - A floating window is a `.floatingCon` wrapper with exactly one child.
//   - An output's children are its workspaces, sorted: numbered ones by number, then named ones as created.
//     The first workspace in the output's `focusOrder` is the one it shows.
//   - A workspace that is empty and not shown does not exist.

/// Why an operation could not be carried out, in i3's words where i3 has them.
public struct TreeError: Error, Equatable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public enum InsertPosition: Sendable {
    case before, after
}

public extension Con {
    /// The number of tiling children.
    var numChildren: Int { nodes.count }

    /// Inside a floating container (or one itself), as i3's `con_is_floating`.
    var isFloating: Bool { floating.isFloating }

    /// A container that holds other containers and lays them out.
    var isSplit: Bool { !isLeaf && layout != .output }

    /// Sticky itself or holding something sticky.
    var isSticky: Bool { sticky || nodes.contains(where: \.isSticky) }

    func hasParent(_ ancestor: Con) -> Bool {
        var current = parent
        while let con = current {
            if con === ancestor { return true }
            current = con.parent
        }
        return false
    }

    /// Follows the focus order down to a leaf: where focus lands when this container gets it.
    func descendFocused() -> Con {
        var con = self
        while let next = con.focusOrder.first, con !== next { con = next }
        return con
    }

    /// As `descendFocused`, but never into a floating container.
    func descendTilingFocused() -> Con {
        var con = self
        while true {
            guard let next = con.focusOrder.first(where: { $0.kind != .floatingCon }) else { return con }
            con = next
        }
    }

    /// Whether a window can be put into this container: a leaf window cannot hold another.
    var acceptsWindow: Bool {
        if kind == .workspace { return false }
        if isSplit { return false }
        return window == nil
    }

    /// The child of `self` that holds `con`, or is it.
    func childContaining(_ con: Con) -> Con? {
        var child = con
        while let parent = child.parent {
            if parent === self { return child }
            child = parent
        }
        return nil
    }
}

public extension Tree {
    // MARK: Attaching and detaching

    /// Makes `con` a child of `parent`: next to the focused tiling child, or at the end with `ignoreFocus`.
    /// A workspace goes to its sorted place on an output, a floating container to the front of the floating
    /// ones. It enters the focus order last; focusing it is a separate step.
    func attach(_ con: Con, to parent: Con, ignoreFocus: Bool = false) {
        attach(con, to: parent, after: nil, ignoreFocus: ignoreFocus)
    }

    func attach(_ con: Con, to parent: Con, after previous: Con?, ignoreFocus: Bool) {
        var parent = parent
        con.parent = parent
        defer { con.parent?.focusOrder.append(con) }

        if con.kind == .workspace {
            if con.num == -1 || parent.nodes.isEmpty {
                parent.nodes.append(con)
            } else if let index = parent.nodes.firstIndex(where: { $0.num == -1 || $0.num > con.num }) {
                parent.nodes.insert(con, at: index)
            } else {
                parent.nodes.append(con)
            }
            return
        }
        if con.kind == .floatingCon {
            parent.floatingNodes.append(con)
            return
        }

        var current = previous
        if !ignoreFocus, current == nil {
            current = parent.focusOrder.first { $0.kind != .floatingCon }
        }
        // A window attached straight to a workspace goes into a container with the configured
        // `workspace_layout` instead, when there is one.
        if con.window != nil, parent.kind == .workspace, parent.workspaceLayout != .default {
            parent = workspaceAttachTarget(parent)
            con.parent = parent
            current = nil
        }
        if let current, let index = parent.nodes.firstIndex(where: { $0 === current }) {
            parent.nodes.insert(con, at: index + 1)
        } else {
            parent.nodes.append(con)
        }
    }

    /// i3's `workspace_attach_to`: a new container with the workspace's `workspace_layout`, attached to it,
    /// for the window about to be attached. The workspace itself when the layout is the default.
    internal func workspaceAttachTarget(_ workspace: Con) -> Con {
        let layout: Layout
        switch workspace.workspaceLayout {
        case .default: return workspace
        case .stacked: layout = .stacked
        case .tabbed: layout = .tabbed
        case .accordion: layout = .accordion
        }
        let container = makeCon(.con, layout: layout)
        attach(container, to: workspace, ignoreFocus: false)
        container.percent = 0
        fixPercent(workspace)
        return container
    }

    /// Takes `con` out of its parent's children and focus order. It keeps its `parent` pointer, as in i3,
    /// so that the caller can still tidy up the place it left.
    func detach(_ con: Con) {
        guard let parent = con.parent else { return }
        if con.kind == .floatingCon {
            parent.floatingNodes.removeAll { $0 === con }
        } else {
            parent.nodes.removeAll { $0 === con }
        }
        parent.focusOrder.removeAll { $0 === con }
    }

    /// Makes the shares of `con`'s tiling children add up to one. A child with no share yet (a new one has 0)
    /// gets the average of the others, so it enters as an equal.
    func fixPercent(_ con: Con) {
        let children = con.nodes
        guard !children.isEmpty else { return }
        var total = 0.0
        var withShare = 0
        for child in children where child.percent > 0 {
            total += child.percent
            withShare += 1
        }
        if withShare != children.count {
            for child in children where child.percent <= 0 {
                child.percent = withShare == 0 ? 1 : total / Double(withShare)
                total += child.percent
            }
        }
        if total == 0 {
            for child in children { child.percent = 1 / Double(children.count) }
        } else if total != 1 {
            for child in children { child.percent /= total }
        }
    }

    // MARK: Focus

    /// i3's `con_focus`: `con` becomes the focused container and moves to the front of the focus order at
    /// every level above it. A window that was urgent stops being so.
    func focusCon(_ con: Con) {
        var current = con
        while let parent = current.parent {
            if parent.focusOrder.first !== current {
                parent.focusOrder.removeAll { $0 === current }
                parent.focusOrder.insert(current, at: 0)
            }
            current = parent
        }
        focused = con
        if con.urgent, con.isLeaf {
            setUrgency(con, false)
        }
    }

    /// Makes `con` the container focus lands on in its workspace, without giving it focus and without changing
    /// which workspace its output shows. i3 can focus a container on a hidden workspace and focus back, because
    /// it keeps "shown" as a flag of its own; here the workspace an output shows is the first in the output's
    /// focus order, so operations on hidden workspaces must stay below that level.
    func makeFocusedInWorkspace(_ con: Con) {
        var current = con
        while let parent = current.parent, parent.kind != .output, parent.kind != .root {
            if parent.focusOrder.first !== current {
                parent.focusOrder.removeAll { $0 === current }
                parent.focusOrder.insert(current, at: 0)
            }
            current = parent
        }
    }

    /// i3's `con_activate`: focuses `con` and brings its floating container, if it is in one, in front of the
    /// other floating containers of its workspace.
    func activate(_ con: Con) {
        focusCon(con)
        if let wrapper = con.floatingWrapper, let workspace = wrapper.parent, workspace.floatingNodes.last !== wrapper {
            workspace.floatingNodes.removeAll { $0 === wrapper }
            workspace.floatingNodes.append(wrapper)
        }
    }

    /// The container that gets focus when `con` goes away: the next in its parent's focus order, followed down
    /// to a leaf, so focus stays in the same container and on the same workspace when it can. i3's
    /// `con_next_focused`.
    func nextFocused(_ con: Con) -> Con {
        var con = con
        if con.isFloating, con.kind != .floatingCon, let wrapper = con.parent, wrapper.kind == .floatingCon {
            con = wrapper
        }
        guard let parent = con.parent else { return con }
        var next: Con
        if let first = parent.focusOrder.first, first !== con {
            next = first
        } else if let index = parent.focusOrder.firstIndex(where: { $0 === con }), index + 1 < parent.focusOrder.count {
            next = parent.focusOrder[index + 1]
        } else {
            next = parent
        }
        while let first = next.focusOrder.first, first !== con {
            next = first
        }
        return next
    }

    // MARK: Closing

    /// Removes a container and everything in it from the tree. Focus moves to `nextFocused` when the container
    /// held it. With `tidyParent`, a parent left empty is closed too and so on upwards. i3's
    /// `tree_close_internal`, without the part that asks the window to close.
    func close(_ con: Con, tidyParent: Bool = true) {
        guard let parent = con.parent else { return }
        if con.urgent {
            con.urgent = false
            con.urgentSince = nil
            updateParentsUrgency(con)
        }
        for child in con.nodes { close(child, tidyParent: false) }
        for child in con.floatingNodes { close(child, tidyParent: false) }

        if con.window != nil {
            events.append(.window(.close, container: con))
        }
        let hadFocus = focused === con || focused.hasParent(con)
        let next = hadFocus ? nextFocused(con) : nil

        detach(con)
        if con.kind != .floatingCon { fixPercent(parent) }
        con.marks.removeAll()

        if let next, next !== con, !next.hasParent(con) {
            activate(next)
        } else if hadFocus {
            // Nothing else is left to focus on the way up: focus the parent.
            activate(parent)
        }
        // Out of the tree for good: a container without a parent is how the rest of the code knows.
        con.parent = nil
        if tidyParent { onRemoveChild(parent) }
    }

    /// A child of `con` was removed: an empty split or floating container goes too, and a workspace that is
    /// empty and not shown stops existing. i3's `con_on_remove_child`.
    func onRemoveChild(_ con: Con) {
        switch con.kind {
        case .root, .output:
            return
        case .workspace:
            if con.focusOrder.isEmpty, !con.isInternal, !isVisible(workspace: con) {
                events.append(.workspace(.empty, current: con, old: nil))
                close(con)
            }
        case .con, .floatingCon:
            con.urgent = con.descendants.contains { $0.urgent }
            updateParentsUrgency(con)
            if con.numChildren == 0, con.window == nil {
                close(con)
            }
        }
    }

    /// Folds away redundant containers below `con`: a split with one child that is a split the other way and
    /// the same way as its grandparent adds nothing, so its grandchildren move up. i3's `tree_flatten`.
    func flatten(_ con: Con) {
        // Never into a floating container, which holds exactly one child.
        if con.kind == .con, con.window == nil, let parent = con.parent, parent.layout != .output, parent.kind != .floatingCon,
           con.nodes.count == 1, let child = con.nodes.first,
           con.isSplit, child.isSplit, con.layout.isSplit, child.layout.isSplit,
           con.layout != child.layout, child.layout.orientation == parent.orientation {
            let focusNext = child.focusOrder.first
            let wasHead = parent.focusOrder.first === con
            while let current = child.nodes.first {
                detach(current)
                current.parent = parent
                let index = parent.nodes.firstIndex { $0 === con } ?? parent.nodes.count
                parent.nodes.insert(current, at: index)
                parent.focusOrder.append(current)
                current.percent = con.percent
            }
            if let focusNext, wasHead {
                parent.focusOrder.removeAll { $0 === focusNext }
                parent.focusOrder.insert(focusNext, at: 0)
            }
            let hadFocus = focused === con || focused === child
            // The emptied pair goes; its children are already safe one level up.
            detach(child)
            detach(con)
            // Out of the tree for good: a container without a parent is how the rest of the code knows.
            child.parent = nil
            con.parent = nil
            fixPercent(parent)
            if hadFocus { focusCon(parent.descendFocused()) }
            return
        }
        for child in con.nodes { flatten(child) }
        for child in con.floatingNodes { flatten(child) }
    }

    // MARK: Inserting next to a container

    /// Moves `con` to be a sibling of `target`, before or after it, keeping the focus order sensible: `con`
    /// stays ahead of `target` in it exactly when it was before the move. i3's `insert_con_into`.
    func insert(_ con: Con, into target: Con, _ position: InsertPosition) {
        // A floating container holds one child: nothing can become the sibling of that child. Nor of a
        // workspace, whose siblings are workspaces.
        guard let parent = target.parent, parent.kind != .floatingCon, target.kind == .con, con !== target else { return }
        let oldParent = con.parent
        guard let lca = Self.lowestCommonAncestor(con, parent), lca !== con else { return }
        let conAncestor = lca.childContaining(con)
        let targetAncestor = lca.childContaining(target)
        let movesFocus = conAncestor.map { Self.isFocusedDescendant(con, of: $0) } ?? false
        var focusBefore: Bool
        if conAncestor === targetAncestor {
            focusBefore = movesFocus
        } else {
            let first = lca.focusOrder.first { $0 === conAncestor || $0 === targetAncestor }
            focusBefore = first === conAncestor
        }
        // When the focused branch moves, the branch it moves into takes its place in the focus order.
        if movesFocus, focusBefore, let conAncestor, let targetAncestor, conAncestor !== targetAncestor,
           let place = lca.focusOrder.firstIndex(where: { $0 === conAncestor }) {
            lca.focusOrder.removeAll { $0 === targetAncestor }
            let index = min(lca.focusOrder.firstIndex { $0 === conAncestor } ?? place, lca.focusOrder.count)
            lca.focusOrder.insert(targetAncestor, at: index)
        }

        detach(con)
        if let oldParent { fixPercent(oldParent) }

        var con = con
        if parent.kind == .workspace {
            let split = workspaceAttachTarget(parent)
            if split !== parent {
                attach(con, to: split, ignoreFocus: false)
                con.percent = 0
                fixPercent(split)
                con = split
                detach(con)
            }
        }
        con.parent = parent

        if parent === lca, let index = parent.focusOrder.firstIndex(where: { $0 === (targetAncestor ?? target) }) {
            parent.focusOrder.insert(con, at: focusBefore ? index : index + 1)
        } else if focusBefore {
            parent.focusOrder.insert(con, at: 0)
        } else {
            parent.focusOrder.append(con)
        }
        let index = parent.nodes.firstIndex { $0 === target } ?? parent.nodes.count
        parent.nodes.insert(con, at: position == .before ? index : min(index + 1, parent.nodes.count))

        // As if it had just been opened there: its old share means nothing in the new place.
        con.percent = 0
        fixPercent(parent)
        if let oldParent, oldParent !== parent { onRemoveChild(oldParent) }
    }

    static func lowestCommonAncestor(_ a: Con, _ b: Con) -> Con? {
        var ancestors: Set<ObjectIdentifier> = []
        var current: Con? = a
        while let con = current {
            ancestors.insert(ObjectIdentifier(con))
            current = con.parent
        }
        current = b
        while let con = current {
            if ancestors.contains(ObjectIdentifier(con)) { return con }
            current = con.parent
        }
        return nil
    }

    /// Whether following the focus order down from `ancestor` reaches `con`.
    static func isFocusedDescendant(_ con: Con, of ancestor: Con) -> Bool {
        var current = con
        while current !== ancestor {
            guard let parent = current.parent, parent.focusOrder.first === current else { return false }
            current = parent
        }
        return true
    }
}
