import CoreGraphics
import RingModel
import Foundation

// The questions the layout pass asks about the tree. Each is one of i3's small helpers from con.c, gaps.c
// and resize.c, named in its comment. They are free functions rather than extensions of `Con` so they can
// never clash with what the model or the tree operations add to it.

/// How a container arranges its tiling children. A floating wrapper holds its one child like a horizontal
/// split, as i3's `CT_FLOATING_CON` does, and a container that carries the `output` layout by mistake is
/// treated as one too rather than not being laid out at all.
func arrangement(of con: Con) -> Layout {
    if con.kind == .floatingCon { return .splith }
    return con.layout == .output ? .splith : con.layout
}

func isStackedOrTabbed(_ con: Con) -> Bool {
    let layout = arrangement(of: con)
    return layout == .stacked || layout == .tabbed
}

/// i3's `con_inside_stacked_or_tabbed`: whether any ancestor is a tabbed or stacked container.
func isInsideStackedOrTabbed(_ con: Con) -> Bool {
    var ancestor = con.parent
    while let current = ancestor {
        if isStackedOrTabbed(current) { return true }
        ancestor = current.parent
    }
    return false
}

/// i3's `con_has_parent`: whether `ancestor` is above `con`. A container is not its own ancestor.
func isStrictDescendant(_ con: Con, of ancestor: Con) -> Bool {
    guard let parent = con.parent else { return false }
    return parent.isDescendant(of: ancestor)
}

/// The tiling children of a container, most recently focused first. Entries of `focusOrder` that are not
/// tiling children (floating wrappers, stale containers, repeats) are skipped, and children missing from it
/// follow in layout order, so every child appears exactly once whatever state the focus order is in.
func tilingChildrenByFocus(of con: Con) -> [Con] {
    let nodes = con.nodes
    guard nodes.count > 1 else { return nodes }
    if nodes.count <= 8 {
        var ordered: [Con] = []
        ordered.reserveCapacity(nodes.count)
        for child in con.focusOrder {
            if nodes.contains(where: { $0 === child }), !ordered.contains(where: { $0 === child }) {
                ordered.append(child)
                if ordered.count == nodes.count { return ordered }
            }
        }
        for child in nodes where !ordered.contains(where: { $0 === child }) {
            ordered.append(child)
        }
        return ordered
    }
    var seen = Set<ObjectIdentifier>()
    seen.reserveCapacity(nodes.count)
    var children = Set<ObjectIdentifier>()
    children.reserveCapacity(nodes.count)
    for child in nodes { children.insert(ObjectIdentifier(child)) }
    var ordered: [Con] = []
    ordered.reserveCapacity(nodes.count)
    for child in con.focusOrder {
        let id = ObjectIdentifier(child)
        if children.contains(id), seen.insert(id).inserted {
            ordered.append(child)
            if ordered.count == nodes.count { return ordered }
        }
    }
    for child in nodes {
        if seen.insert(ObjectIdentifier(child)).inserted {
            ordered.append(child)
        }
    }
    return ordered
}

/// The child a tabbed or stacked container shows: the first tiling child in its focus order.
/// i3's `TAILQ_FIRST(&(con->focus_head))`.
func focusedTilingChild(of con: Con) -> Con? {
    let nodes = con.nodes
    guard !nodes.isEmpty else { return nil }
    if nodes.count == 1 { return nodes[0] }
    for child in con.focusOrder {
        if nodes.contains(where: { $0 === child }) {
            return child
        }
    }
    return nodes.first
}

/// i3's `con_num_visible_children`: the tiling leaves below `con` that no tabbed or stacked ancestor hides.
/// Floating containers do not count.
func visibleLeafCount(in con: Con) -> Int {
    let shown = isStackedOrTabbed(con) ? focusedTilingChild(of: con) : nil
    var count = 0
    for child in con.nodes {
        if let shown, child !== shown { continue }
        count += child.nodes.isEmpty ? 1 : visibleLeafCount(in: child)
    }
    return count
}

/// The container that covers the workspace: i3's `con_get_fullscreen_con`, breadth first, a global
/// fullscreen container before a per-output one. Only `.con` containers can be fullscreen; a floating
/// window is fullscreen through the container inside its wrapper.
private func hasAnyFullscreen(in con: Con) -> Bool {
    for child in con.nodes {
        if child.kind == .con, child.fullscreenMode != .none { return true }
        if !child.nodes.isEmpty || !child.floatingNodes.isEmpty, hasAnyFullscreen(in: child) { return true }
    }
    for child in con.floatingNodes {
        if child.kind == .con, child.fullscreenMode != .none { return true }
        if !child.nodes.isEmpty || !child.floatingNodes.isEmpty, hasAnyFullscreen(in: child) { return true }
    }
    return false
}

func fullscreenContainer(of workspace: Con) -> Con? {
    guard hasAnyFullscreen(in: workspace) else { return nil }
    var queue: [Con] = []
    queue.reserveCapacity(workspace.nodes.count + workspace.floatingNodes.count)
    queue.append(contentsOf: workspace.nodes)
    queue.append(contentsOf: workspace.floatingNodes)
    var firstOutput: Con?
    var index = 0
    while index < queue.count {
        let con = queue[index]
        index += 1
        if con.kind == .con {
            if con.fullscreenMode == .global { return con }
            if firstOutput == nil, con.fullscreenMode == .output { firstOutput = con }
        }
        queue.append(contentsOf: con.nodes)
        queue.append(contentsOf: con.floatingNodes)
    }
    return firstOutput
}

func usableFrame(of output: Con, info: OutputInfo, tree: Tree) -> IntRect {
    let configured = tree.settings.reserved
    var reserve = configured[info.name] ?? configured[output.name] ?? configured["*"] ?? .zero
    for client in tree.clientReserved.values {
        reserve.top = max(reserve.top, client.top)
        reserve.right = max(reserve.right, client.right)
        reserve.bottom = max(reserve.bottom, client.bottom)
        reserve.left = max(reserve.left, client.left)
    }
    return IntRect(info.visibleFrame)
        .inset(top: max(reserve.top, 0), left: max(reserve.left, 0),
               bottom: max(reserve.bottom, 0), right: max(reserve.right, 0))
        .sanitized
}

/// The gaps the config and the `gaps` command ask for on a workspace, before the smart rules: the global
/// gaps, plus the workspace's own from the config (by name, else by number), plus its runtime offset.
func configuredGaps(for workspace: Con, settings: TreeSettings) -> Gaps {
    settings.gaps + ownGaps(of: workspace, settings: settings)
}

/// i3's `calculate_effective_gaps`. `visibleLeaves` is `visibleLeafCount(in: workspace)`.
///
/// `smart_gaps on` drops every gap while the workspace shows a single container; `inverse_outer` keeps the
/// outer gaps only then. Inner gaps are never negative. Outer gaps may be, to cancel the inner gap at the
/// screen edge.
func effectiveGaps(for workspace: Con, settings: TreeSettings, visibleLeaves: Int) -> Gaps {
    let oneChild = visibleLeaves <= 1
        || (workspace.nodes.count == 1 && isStackedOrTabbed(workspace.nodes[0]))
    if settings.smartGaps == .on, oneChild { return .zero }

    let configured = configuredGaps(for: workspace, settings: settings)
    var gaps = Gaps(inner: max(configured.inner, 0))
    if settings.smartGaps != .inverseOuter || oneChild {
        gaps.top = configured.top
        gaps.right = configured.right
        gaps.bottom = configured.bottom
        gaps.left = configured.left
    }
    return gaps
}

/// i3's `has_outer_gaps`.
func hasOuterGaps(_ gaps: Gaps) -> Bool {
    gaps.top > 0 || gaps.right > 0 || gaps.bottom > 0 || gaps.left > 0
}

/// i3's `gaps_should_inset_con`: whether the inner gap goes around this container. It does around windows
/// and around tabbed and stacked containers as a whole, never inside those and never inside a floating
/// container.
///
/// A workspace is never inset. In i3 an empty or tabbed workspace passes `gaps_should_inset_con` (its
/// parent is the split `content` container), but `render_con` only applies the inset to containers that
/// are not fullscreen, and a shown workspace always is (`fullscreen_mode` 1 marks the shown workspace),
/// so its rect only ever loses the outer gaps.
func shouldInset(_ con: Con) -> Bool {
    guard let parent = con.parent, !con.isInsideFloating else { return false }
    guard con.nodes.isEmpty || isStackedOrTabbed(con) else { return false }
    // A tabbed or stacked workspace's children are inset together by the layout pass instead.
    if parent.kind == .workspace { return !isStackedOrTabbed(parent) }
    return parent.kind == .con && arrangement(of: parent).isSplit && !isInsideStackedOrTabbed(con)
}

/// i3's `gaps_has_adjacent_container`: whether a tiling container lies beside `con` in `direction`, found
/// the way a resize finds its partner (`resize_find_tiling_participants`): climb until an ancestor has a
/// sibling on that side in a split of the right orientation.
///
/// `fullscreen` is the fullscreen container being laid out, if `con` is inside one: then only a neighbour
/// that is inside it too counts, because nothing else is on screen.
func hasAdjacentContainer(_ con: Con, _ direction: Direction, fullscreen: Con?) -> Bool {
    if con === fullscreen { return false }

    var first = con
    var second: Con?
    while first.kind != .workspace, first.kind != .floatingCon, second == nil, let parent = first.parent {
        let layout = arrangement(of: parent)
        if layout.isSplit, layout.orientation == direction.orientation,
           let index = parent.nodes.firstIndex(where: { $0 === first }) {
            let neighbour = direction.isForward ? index + 1 : index - 1
            if parent.nodes.indices.contains(neighbour) {
                second = parent.nodes[neighbour]
            }
        }
        if second == nil {
            first = parent
        }
    }

    guard let second else { return false }
    guard let fullscreen else { return true }
    return isStrictDescendant(con, of: fullscreen) && isStrictDescendant(second, of: fullscreen)
}

/// i3's `con_border_style` for a container that is not fullscreen: inside a tabbed or stacked container
/// every child has a title and therefore a `normal` border, whatever its own style.
///
/// i3 makes one exception that ring does not: it hides the title of an only child whose style is `pixel`
/// or `none`. ring always draws a tabbed or stacked container's titles, unless `tab_bars` is off: then
/// the child's title is not drawn and the border takes its place along the top, so every child of a tabbed
/// or stacked container is drawn as `pixel`, at its own width.
func effectiveBorderStyle(of con: Con, settings: TreeSettings) -> BorderStyle {
    if let parent = con.parent, isStackedOrTabbed(parent) { return settings.tabBars ? .normal : .pixel }
    return con.borderStyle
}

/// The border width a container is drawn with: its own, or for -1 the configured default for a floating
/// or a tiling container (i3's `current_border_width` and `default_(floating_)border_width`).
func resolvedBorderWidth(of con: Con, settings: TreeSettings) -> Int {
    if con.borderWidth >= 0 { return con.borderWidth }
    return max(con.isInsideFloating ? settings.defaultFloatingBorderWidth : settings.defaultBorderWidth, 0)
}

/// i3's `con_draw_decoration_into_frame`: a window whose title bar is part of its own rect, because it has
/// a `normal` border and sits in a split container (or floats) rather than in a tabbed or stacked one, and
/// is not fullscreen.
func drawsOwnTitleBar(_ con: Con) -> Bool {
    guard con.window != nil, con.nodes.isEmpty, con.fullscreenMode == .none else { return false }
    if let parent = con.parent, isStackedOrTabbed(parent) { return false }
    return con.borderStyle == .normal
}

/// A container's urgency as i3 shows it in decorations and IPC. A window carries its own flag. A split
/// container or a floating wrapper is urgent while anything inside it is (`con_update_parents_urgency`),
/// and a workspace while any window on it is, floating ones included (`workspace_update_urgent_flag`).
/// The root and outputs never are. Containers above windows are worked out from their windows rather
/// than read, so a stale flag on one cannot outlive the urgency of what is inside it.
func isUrgent(_ con: Con) -> Bool {
    switch con.kind {
    case .root, .output:
        return false
    case .con where con.nodes.isEmpty && con.floatingNodes.isEmpty:
        return con.urgent
    case .con, .floatingCon, .workspace:
        return con.nodes.contains(where: isUrgent) || con.floatingNodes.contains(where: isUrgent)
    }
}

/// The gaps a workspace has of its own, on top of the global ones: from the config, by name or else by
/// number, plus what the `gaps ... current` command added. i3's `workspace->gaps`.
func ownGaps(of workspace: Con, settings: TreeSettings) -> Gaps {
    var gaps = workspace.gapsOffset
    if let own = settings.workspaceGaps[workspace.name] {
        gaps = gaps + own
    } else if workspace.num >= 0, let own = settings.workspaceGaps[String(workspace.num)] {
        gaps = gaps + own
    }
    return gaps
}
