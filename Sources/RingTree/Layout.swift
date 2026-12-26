import RingModel
import Foundation

// Splitting containers and changing how they lay out their children, after i3's `tree_split` (tree.c),
// `con_set_layout`, `con_toggle_layout` (con.c), `ws_force_orientation` (workspace.c) and the `split`,
// `layout` and `layout toggle` commands (commands.c).

/// What `layout <mode>` asks for. `default` is i3's legacy layout: the container's last split layout.
public enum LayoutMode: Equatable, Sendable {
    case `default`, splith, splitv, stacked, tabbed, accordion
}

/// One entry of `layout toggle <list>`. `split` is not a layout of its own: it is the opposite split layout
/// when the container is split already, else the split layout it had last.
public enum LayoutCycleItem: Equatable, Sendable {
    case split, splith, splitv, stacked, tabbed, accordion
}

/// What `layout toggle` cycles through.
public enum LayoutToggle: Equatable, Sendable {
    /// `layout toggle split`: splith and splitv, or back to the last split layout from stacked or tabbed.
    case split
    /// `layout toggle all`: splith, splitv, stacked, tabbed.
    case all
    /// `layout toggle <layout>...`: the entry after the current layout, wrapping round to the first.
    case cycle([LayoutCycleItem])

    /// Plain `layout toggle`: stacked, tabbed, then back to the last split layout. i3's "default" toggle mode,
    /// which this cycle reproduces exactly.
    public static let `default` = LayoutToggle.cycle([.stacked, .tabbed, .split])
}

public extension Tree {
    // MARK: split

    /// `split h|v`: puts `con` into a new split container of its own, as i3's tree_split. A container that
    /// is the only child of a split container just turns that container; a workspace with fewer than two
    /// children just changes its layout. A floating container is never split beside its wrapper: the split
    /// happens on the wrapper's child, inside it. Focus does not change.
    func split(_ con: Con, _ orientation: Orientation) {
        var con = con
        if con.kind == .floatingCon {
            guard let child = con.nodes.first else { return }
            con = child
        }
        let layout = Layout.split(orientation)

        if let wrapper = con.parent, wrapper.kind == .floatingCon {
            // The new container becomes the wrapper's one child and floats in the window's place.
            let container = wrap(con, layout: layout)
            container.floating = con.floating
            container.scratchpadState = con.scratchpadState
            con.floating = .autoOff
            con.scratchpadState = .none
            return
        }

        switch con.kind {
        case .workspace:
            if con.numChildren < 2 {
                if con.numChildren == 0 { con.workspaceLayout = .default }
                con.layout = layout
                return
            }
            // Everything on the workspace goes into one container, which is then split as any other.
            guard let wrapped = encapsulate(workspace: con) else { return }
            wrapped.borderStyle = settings.defaultBorderStyle
            refreshUrgency(wrapped)
            con = wrapped
        case .con:
            break
        case .root, .output, .floatingCon:
            return
        }

        guard let parent = con.parent else { return }
        if parent.numChildren == 1, parent.layout.isSplit {
            // The parent's split is unused so far: turning it is what the user means.
            parent.layout = layout
            return
        }
        wrap(con, layout: layout)
    }

    /// `split toggle`: splits `con` the other way from its parent: vertically in a splith parent, else
    /// horizontally, as i3's cmd_split. On a workspace, the workspace's own layout decides. When `con` is the
    /// only child of a split container this turns that container.
    func splitToggle(_ con: Con) {
        let current: Layout
        if con.kind == .workspace {
            current = con.layout
        } else if let parent = con.parent {
            current = parent.layout
        } else {
            return
        }
        split(con, current == .splith ? .vertical : .horizontal)
    }

    // MARK: layout

    /// `layout default|splith|splitv|stacking|tabbed`. Acts on the container's parent, or on the workspace
    /// itself when `con` is one, exactly as con_set_layout. A workspace with tiling children is not changed
    /// itself: its children move into a new container with the requested layout. `default` restores the last
    /// split layout.
    func setLayout(_ con: Con, _ mode: LayoutMode) {
        guard let target = con.kind == .workspace ? con : con.parent,
              target.kind == .workspace || target.kind == .con || target.kind == .floatingCon else { return }
        // Remembered here, on the way out of a split layout, for `layout default` and `layout toggle split`.
        if target.layout.isSplit { target.lastSplitLayout = target.layout }

        if target.kind == .workspace {
            if target.numChildren == 0 {
                switch mode {
                case .stacked: target.workspaceLayout = .stacked
                case .tabbed: target.workspaceLayout = .tabbed
                case .accordion: target.workspaceLayout = .accordion
                case .default, .splith, .splitv: target.workspaceLayout = .default
                }
                target.layout = layout(for: mode, restoring: target)
            } else if mode != .default {
                // The workspace keeps its layout; what is on it goes into a container with the requested one,
                // so that `focus parent` and a new window still behave as the user expects.
                let workspaceLastSplit = target.lastSplitLayout
                guard let container = encapsulate(workspace: target) else { return }
                container.layout = layout(for: mode, restoring: target)
                container.lastSplitLayout = workspaceLastSplit
                container.borderStyle = settings.defaultBorderStyle
                refreshUrgency(container)
                flatten(root)
            }
            return
        }
        target.layout = layout(for: mode, restoring: target)
    }

    /// `layout toggle split|all` and `layout toggle <list>`, as i3's con_toggle_layout. Like `setLayout`, it
    /// acts on the parent of `con`, or on `con` when it is a workspace. Plain `layout toggle` is
    /// `LayoutToggle.default`: stacked, tabbed, then back to the last split layout.
    func toggleLayout(_ con: Con, _ toggle: LayoutToggle) {
        guard let parent = con.kind == .workspace ? con : con.parent,
              parent.kind == .workspace || parent.kind == .con || parent.kind == .floatingCon else { return }
        switch toggle {
        case .split:
            toggleLayout(con, .cycle([.split]))
        case .all:
            switch parent.layout {
            case .stacked: setLayout(con, .tabbed)
            case .tabbed: setLayout(con, .splith)
            case .splith: setLayout(con, .splitv)
            case .splitv: setLayout(con, .stacked)
            case .accordion: setLayout(con, .splith)
            case .output: return
            }
        case .cycle(let items):
            // The entry after the one matching the current layout; the first when none matches or the match is
            // the last entry.
            var next: Layout?
            var foundCurrent = false
            for item in items {
                let layout: Layout
                switch item {
                case .split:
                    // The other split layout when split already, else the split layout it had last.
                    if parent.layout.isSplit {
                        layout = parent.layout == .splith ? .splitv : .splith
                    } else {
                        layout = parent.lastSplitLayout.isSplit ? parent.lastSplitLayout : .splith
                    }
                case .splith: layout = .splith
                case .splitv: layout = .splitv
                case .stacked: layout = .stacked
                case .tabbed: layout = .tabbed
                case .accordion: layout = .accordion
                }
                if next == nil { next = layout }
                if foundCurrent {
                    next = layout
                    break
                }
                if parent.layout == layout { foundCurrent = true }
            }
            guard let next else { return }
            setLayout(con, mode(for: next))
        }
    }

    // MARK: Orientation

    /// Gives a workspace this orientation by wrapping its children in a container with the old layout when it
    /// differs: i3's ws_force_orientation. A workspace with no tiling children just changes its layout.
    func forceOrientation(_ workspace: Con, _ orientation: Orientation) {
        guard workspace.kind == .workspace else { return }
        let layout = Layout.split(orientation)
        guard workspace.layout != layout else { return }
        if let container = encapsulate(workspace: workspace) {
            container.borderStyle = settings.defaultBorderStyle
            refreshUrgency(container)
        }
        workspace.layout = layout
    }

    // MARK: Helpers

    /// The layout a mode stands for on `con`: `default` is its last split layout.
    internal func layout(for mode: LayoutMode, restoring con: Con) -> Layout {
        switch mode {
        case .default: con.lastSplitLayout.isSplit ? con.lastSplitLayout : .splith
        case .splith: .splith
        case .splitv: .splitv
        case .stacked: .stacked
        case .tabbed: .tabbed
        case .accordion: .accordion
        }
    }

    internal func mode(for layout: Layout) -> LayoutMode {
        switch layout {
        case .splith: .splith
        case .splitv: .splitv
        case .stacked: .stacked
        case .tabbed: .tabbed
        case .accordion: .accordion
        case .output: .default
        }
    }

    /// A new container with `layout` takes `con`'s place in its parent (index, share and focus order), and
    /// `con` becomes its only child. The steps 2 to 4 of i3's tree_split.
    @discardableResult
    internal func wrap(_ con: Con, layout: Layout) -> Con {
        let container = makeCon(.con, layout: layout)
        container.borderStyle = settings.defaultBorderStyle
        guard let parent = con.parent else { return container }
        container.parent = parent
        if let index = parent.nodes.firstIndex(where: { $0 === con }) { parent.nodes[index] = container }
        if let index = parent.focusOrder.firstIndex(where: { $0 === con }) { parent.focusOrder[index] = container }
        container.percent = con.percent
        container.nodes = [con]
        container.focusOrder = [con]
        con.parent = container
        con.percent = 1
        refreshUrgency(container)
        return container
    }

    /// A container is urgent while anything in it is.
    internal func refreshUrgency(_ container: Con) {
        container.urgent = container.descendants.contains { $0.urgent }
    }
}
