import CoreGraphics
import RingModel
import Foundation

/// The layout pass: i3's `render_con`.
///
/// Walks the whole tree, writes `rect`, `windowRect` and `decoRect` on every container on a real output, and
/// returns what the app needs to put the result on screen. Nothing else in the tree changes, and rendering
/// the same tree twice gives the same result.
///
/// The rects written to the tree are absolute, in global points:
///
/// - `rect` is the space a container takes. For a window with its own title bar (a `normal` border in a
///   split or floating container) that includes the title bar. For the children of a tabbed or stacked
///   container it is the area below the tabs, which belong to the parent's rect. A floating wrapper's rect
///   is read, never written. The root's rect is the union of the outputs, an output's is its whole display,
///   a workspace's is its output's usable area without the outer gaps.
/// - `windowRect` is the frame of the window itself, `.zero` for containers without one.
/// - `decoRect` is the container's title: its own title bar, or its tab in the parent. `.zero` without one.
///
/// Every workspace is laid out, shown or not, so its windows already have their frames when it is shown.
/// The scratchpad is not laid out: its windows keep the rects they have and are reported hidden.
@discardableResult
public func render(_ tree: Tree) -> RenderResult {
    var pass = RenderPass(tree: tree)
    return pass.run()
}

/// What the layout of one workspace depends on, worked out once per workspace.
private struct WorkspaceContext {
    let workspace: Con
    /// The workspace's rect: the output's usable area without the outer gaps.
    let rect: IntRect
    /// What a fullscreen container fills: the output's visible frame.
    let fullscreenRect: IntRect
    let outputUUID: String
    /// The gaps in effect, after the smart rules.
    let gaps: Gaps
    /// i3's `con_num_visible_children` of the workspace.
    let visibleLeaves: Int
    /// The container that covers the workspace, if any.
    let fullscreen: Con?
    /// Whether the workspace is the one its output shows.
    let isVisible: Bool
}

/// What the layout decided for a window beyond the three rects it wrote on the container.
private struct LeafLayout {
    /// The window and its border: the container's rect without its own title bar.
    var area: IntRect
    var widths: EdgeWidths
    var hasOwnTitleBar: Bool
}

/// The visible windows and hit regions of one layer of a workspace.
private struct Layer {
    var windows: [WindowID] = []
    var regions: [HitRegion] = []
}

/// One visible workspace's layers, front to back: fullscreen, floating (one layer per wrapper, in
/// `floatingNodes` order, so the last is the frontmost), tiled.
private struct WorkspaceStack {
    var workspace: ConID
    var outputUUID: String
    var isFocused: Bool
    var fullscreen = Layer()
    var floating: [Layer] = []
    var tiled = Layer()
}

private struct RenderPass {
    let tree: Tree
    let settings: TreeSettings
    let barHeight: Int
    /// The height of a tabbed or stacked container's rows: the title bar height, 0 while `tab_bars` is off.
    let tabHeight: Int

    var leaves: [ObjectIdentifier: LeafLayout] = [:]
    /// The window leaves that are on screen.
    var shown: Set<ObjectIdentifier> = []
    /// Hit regions of the fullscreen container of the workspace being collected.
    var fullscreenRegions: [HitRegion] = []

    var windows: [WindowPlacement] = []
    var borders: [WindowBorder] = []
    var stagedBorders: [WindowBorder] = []
    var titleBars: [TitleBar] = []
    var stagedTitleBars: [TitleBar] = []
    /// The container that gets focus when the workspace being collected is shown.
    var stagedFocus: Con?
    var outputs: [OutputLayout] = []
    var stacks: [WorkspaceStack] = []

    init(tree: Tree) {
        self.tree = tree
        settings = tree.settings
        barHeight = max(tree.settings.titleBarHeight, 0)
        tabHeight = tree.settings.tabBars ? barHeight : 0
    }

    mutating func run() -> RenderResult {
        let root = tree.root
        var bounds = CGRect.null
        var unrendered: [Con] = []

        for output in root.nodes where output.kind == .output {
            if !output.isInternal, let info = output.output {
                bounds = bounds.union(IntRect(info.frame).cgRect)
                render(output: output, info: info)
            } else {
                // The internal output with the scratchpad, or an output that has lost its display.
                unrendered.append(contentsOf: output.nodes)
            }
        }
        root.rect = bounds.isNull ? .zero : bounds
        root.windowRect = .zero
        root.decoRect = .zero

        for workspace in unrendered {
            reportHidden(below: workspace)
        }

        // The focused workspace's layers go in front of the other outputs' within each of the three bands.
        let ordered = stacks.filter(\.isFocused) + stacks.filter { !$0.isFocused }
        var bands: [Layer] = []
        bands.append(contentsOf: ordered.map(\.fullscreen))
        bands.append(contentsOf: ordered.flatMap { $0.floating.reversed() })
        bands.append(contentsOf: ordered.map(\.tiled))

        let perWorkspace = stacks.map { stack in
            WorkspaceStacking(workspace: stack.workspace, outputUUID: stack.outputUUID,
                              windows: ([stack.fullscreen] + stack.floating.reversed() + [stack.tiled])
                                  .flatMap(\.windows))
        }

        return RenderResult(
            windows: windows,
            borders: borders,
            stagedBorders: stagedBorders,
            stagedTitleBars: stagedTitleBars,
            titleBars: titleBars,
            focusedWindow: focusedWindow(),
            stacking: bands.flatMap(\.windows),
            workspaceStacking: perWorkspace,
            outputs: outputs,
            regions: bands.flatMap(\.regions)
        )
    }

    // MARK: Layout

    private mutating func render(output: Con, info: OutputInfo) {
        let frame = IntRect(info.frame)
        let visibleFrame = IntRect(info.visibleFrame)
        let usable = usableFrame(of: output, info: info, settings: settings)
        output.rect = frame.cgRect
        output.windowRect = .zero
        output.decoRect = .zero

        var summary = OutputLayout(con: output.id, name: output.name, uuid: info.uuid, frame: frame.cgRect,
                                  visibleFrame: visibleFrame.cgRect, usableFrame: usable.cgRect,
                                  workspace: nil, workspaceRect: usable.cgRect)
        let shownWorkspace = tree.visibleWorkspace(of: output)
        for workspace in output.nodes where workspace.kind == .workspace {
            let context = layout(workspace: workspace, usable: usable, fullscreenRect: visibleFrame,
                                 outputUUID: info.uuid, isVisible: workspace === shownWorkspace)
            collect(context)
            if context.isVisible {
                summary.workspace = workspace.id
                summary.workspaceRect = context.rect.cgRect
            }
        }
        outputs.append(summary)
    }

    private mutating func layout(workspace: Con, usable: IntRect, fullscreenRect: IntRect, outputUUID: String,
                                 isVisible: Bool) -> WorkspaceContext {
        let visibleLeaves = visibleLeafCount(in: workspace)
        let gaps = effectiveGaps(for: workspace, settings: settings, visibleLeaves: visibleLeaves)
        let rect = usable.inset(top: gaps.top, left: gaps.left, bottom: gaps.bottom, right: gaps.right).sanitized
        workspace.rect = rect.cgRect
        workspace.windowRect = .zero
        workspace.decoRect = .zero

        let context = WorkspaceContext(workspace: workspace, rect: rect, fullscreenRect: fullscreenRect,
                                       outputUUID: outputUUID, gaps: gaps, visibleLeaves: visibleLeaves,
                                       fullscreen: fullscreenContainer(of: workspace), isVisible: isVisible)
        var area = rect
        if isStackedOrTabbed(workspace) {
            // i3 insets every child of a tabbed or stacked workspace by the whole inner gap (none of them has
            // a neighbour) and moves its title along, which leaves holes between tabs. Insetting the area as
            // a whole puts the windows in the same place and keeps the tabs filling their row.
            let inner = gaps.inner
            area = rect.inset(top: inner, left: inner, bottom: inner, right: inner).sanitized
        }
        layoutChildren(of: workspace, in: area, context: context, insideFullscreen: false)
        for wrapper in workspace.floatingNodes {
            // The wrapper's rect is the floating frame: the tree operations own it. Only what is inside it
            // is derived here.
            wrapper.windowRect = .zero
            wrapper.decoRect = .zero
            layoutChildren(of: wrapper, in: IntRect(wrapper.rect).sanitized, context: context,
                           insideFullscreen: false)
        }
        return context
    }

    /// Divides `area` among the tiling children of `parent`: i3's `render_con_split`, `render_con_tabbed`
    /// and `render_con_stacked`.
    private mutating func layoutChildren(of parent: Con, in area: IntRect, context: WorkspaceContext,
                                         insideFullscreen: Bool) {
        let children = parent.nodes
        guard !children.isEmpty else { return }

        switch arrangement(of: parent) {
        case .splith, .splitv, .output:
            let horizontal = arrangement(of: parent) != .splitv
            let sizes = splitSizes(percents: children.map(\.percent), total: horizontal ? area.width : area.height)
            var offset = 0
            for (child, size) in zip(children, sizes) {
                let cell = horizontal
                    ? IntRect(x: area.x + offset, y: area.y, width: size, height: area.height)
                    : IntRect(x: area.x, y: area.y + offset, width: area.width, height: size)
                offset += size
                layout(child, cell: cell.sanitized, tab: nil, context: context, insideFullscreen: insideFullscreen)
            }

        case .tabbed:
            // One row of tabs. Each is the row's width divided by the number of children, rounded down;
            // the last takes what is left over.
            let tabWidth = area.width / children.count
            let body = area.inset(top: tabHeight).sanitized
            for (index, child) in children.enumerated() {
                let isLast = index == children.count - 1
                let tab = IntRect(x: area.x + index * tabWidth, y: area.y,
                                  width: isLast ? area.width - index * tabWidth : tabWidth, height: tabHeight)
                layout(child, cell: body, tab: tabHeight > 0 ? tab : nil, context: context,
                       insideFullscreen: insideFullscreen)
            }

        case .stacked:
            // One title row per child, one above the other.
            let body = area.inset(top: tabHeight * children.count).sanitized
            for (index, child) in children.enumerated() {
                let tab = IntRect(x: area.x, y: area.y + index * tabHeight, width: area.width, height: tabHeight)
                layout(child, cell: body, tab: tabHeight > 0 ? tab : nil, context: context,
                       insideFullscreen: insideFullscreen)
            }
        }
    }

    /// Places one container in the cell its parent gave it and lays out what is below it: the part of
    /// i3's `render_con` that deals with gaps, the window's own rect and fullscreen.
    ///
    /// `tab` is the container's title in a tabbed or stacked parent, nil in a split (and in a tabbed or
    /// stacked parent while its rows have no height).
    private mutating func layout(_ con: Con, cell: IntRect, tab: IntRect?, context: WorkspaceContext,
                                 insideFullscreen: Bool) {
        let isFullscreen = con === context.fullscreen
        let insideFullscreen = insideFullscreen || isFullscreen
        var rect = cell
        var deco = tab

        if isFullscreen {
            // No reserve, no gaps, no title, wherever the container sits in the tree.
            rect = context.fullscreenRect
            deco = nil
        } else if shouldInset(con) {
            // Half the inner gap toward a neighbour, which adds its own half; all of it toward the edge.
            // What a fullscreen container covers is laid out as if nothing were fullscreen, so those
            // windows are already in place when it leaves fullscreen.
            let scope = insideFullscreen ? context.fullscreen : nil
            let inner = context.gaps.inner
            func gap(_ direction: Direction) -> Int {
                hasAdjacentContainer(con, direction, fullscreen: scope) ? inner / 2 : inner
            }
            rect = rect.inset(top: gap(.up), left: gap(.left), bottom: gap(.down), right: gap(.right)).sanitized
        }
        con.rect = rect.cgRect

        guard con.window != nil else {
            con.windowRect = .zero
            con.decoRect = deco?.cgRect ?? .zero
            layoutChildren(of: con, in: rect, context: context, insideFullscreen: insideFullscreen)
            return
        }

        let style: BorderStyle = isFullscreen ? .none : effectiveBorderStyle(of: con, settings: settings)
        var area = rect
        var hasOwnTitleBar = false
        if deco == nil, style == .normal, barHeight > 0 {
            // A window with a normal border outside tabbed and stacked containers carries its own title bar
            // at the top of its rect.
            deco = IntRect(x: rect.x, y: rect.y, width: rect.width, height: barHeight)
            area = rect.inset(top: barHeight).sanitized
            hasOwnTitleBar = true
        }
        let widths = borderWidths(of: con, style: style, rect: rect, context: context)
        con.decoRect = deco?.cgRect ?? .zero
        con.windowRect = area.inset(by: widths).sanitized.cgRect
        leaves[ObjectIdentifier(con)] = LeafLayout(area: area, widths: widths, hasOwnTitleBar: hasOwnTitleBar)
    }

    /// i3's `con_border_style_rect`: how wide the border is on each edge of a window.
    ///
    /// The smart rules (`hide_edge_borders smart`, `smart_borders on` and their `no_gaps` variants, which
    /// only apply while the workspace has no outer gaps) take the whole border off tiling windows while the
    /// workspace shows a single one. Otherwise the border has the container's width on every edge, except
    /// the top under a title bar, and `hide_edge_borders vertical|horizontal|both` removes the edges that
    /// lie on the workspace's edge (i3's `con_adjacent_borders`); with `smart` and `smart_no_gaps` no single
    /// edge is ever removed. Floating windows always keep their whole border.
    private func borderWidths(of con: Con, style: BorderStyle, rect: IntRect, context: WorkspaceContext) -> EdgeWidths {
        guard style != .none else { return .zero }
        let isFloating = con.isInsideFloating

        if !isFloating, context.visibleLeaves <= 1 {
            let always = settings.smartBorders == .on || settings.hideEdgeBorders == .smart
            let withoutGaps = settings.smartBorders == .noGaps || settings.hideEdgeBorders == .smartNoGaps
            if always || (withoutGaps && !hasOuterGaps(context.gaps)) { return .zero }
        }

        let width = resolvedBorderWidth(of: con, settings: settings)
        var widths = EdgeWidths(top: style == .normal ? 0 : width, right: width, bottom: width, left: width)
        guard !isFloating else { return widths }

        let mode = settings.hideEdgeBorders
        let workspace = context.rect
        if mode == .vertical || mode == .both {
            if rect.x == workspace.x { widths.left = 0 }
            if rect.maxX == workspace.maxX { widths.right = 0 }
        }
        if mode == .horizontal || mode == .both {
            if rect.y == workspace.y { widths.top = 0 }
            if rect.maxY == workspace.maxY { widths.bottom = 0 }
        }
        return widths
    }

    // MARK: Collection

    /// Reports the windows of a laid-out workspace, and for a visible one its borders, title bars, stacking
    /// order and hit regions.
    private mutating func collect(_ context: WorkspaceContext) {
        let workspace = context.workspace
        // While something is fullscreen nothing else on the workspace is on screen.
        let uncovered = context.isVisible && context.fullscreen == nil
        fullscreenRegions = []

        let staged = context.fullscreen == nil
        var head = workspace
        while let next = head.focusOrder.first, next.parent === head { head = next }
        stagedFocus = head
        let tiledRegions = collectChildren(of: workspace, shown: uncovered, staged: staged, insideFullscreen: false,
                                           context: context)
        var floatingRegions: [[HitRegion]] = []
        for wrapper in workspace.floatingNodes {
            floatingRegions.append(collectChildren(of: wrapper, shown: uncovered, staged: staged,
                                                   insideFullscreen: false, context: context))
        }
        guard context.isVisible else { return }

        var stack = WorkspaceStack(workspace: workspace.id, outputUUID: context.outputUUID,
                                   isFocused: workspace === tree.focusedWorkspace)
        if let fullscreen = context.fullscreen {
            stack.fullscreen = Layer(windows: shownWindows(below: fullscreen), regions: fullscreenRegions)
        } else {
            stack.tiled = Layer(windows: shownWindows(below: workspace), regions: tiledRegions)
            stack.floating = zip(workspace.floatingNodes, floatingRegions).map { wrapper, regions in
                Layer(windows: shownWindows(below: wrapper), regions: regions)
            }
        }
        stacks.append(stack)
    }

    /// Collects what is below `parent` and returns the hit regions of everything in it that is on screen.
    /// The regions of the workspace's fullscreen container go to `fullscreenRegions` instead, since it is
    /// drawn above the layer it sits in.
    /// `staged` is what `shown` would be if the workspace were the one its output shows.
    private mutating func collectChildren(of parent: Con, shown: Bool, staged: Bool, insideFullscreen: Bool,
                                          context: WorkspaceContext) -> [HitRegion] {
        guard !parent.nodes.isEmpty else { return [] }
        var regions: [HitRegion] = []
        let hasTabs = isStackedOrTabbed(parent)
        let front = hasTabs ? focusedTilingChild(of: parent) : nil

        if shown || staged, hasTabs, tabHeight > 0 {
            // A workspace that is not shown has its bars drawn as they will be when it is, which gives it
            // focus: a bar kept for that moment needs no redrawing then.
            let focused = shown ? tree.focused : stagedFocus ?? tree.focused
            let tabs = parent.nodes.map { tab(for: $0, focused: focused) }
            let bar = TitleBar(con: parent.id, kind: arrangement(of: parent) == .tabbed ? .tabbed : .stacked,
                               rect: tabs.reduce(CGRect.null) { $0.union($1.rect) }, tabs: tabs,
                               workspace: context.workspace.id)
            if shown {
                titleBars.append(bar)
                regions += tabs.map { HitRegion(rect: $0.rect, target: .tab(container: parent.id, con: $0.con)) }
            } else {
                stagedTitleBars.append(bar)
            }
        }

        for child in parent.nodes {
            let isFront = !hasTabs || child === front
            if child === context.fullscreen, !insideFullscreen {
                // The fullscreen container is on screen whatever hides its ancestors.
                fullscreenRegions += collect(child, shown: context.isVisible, staged: true, insideFullscreen: true,
                                             context: context)
            } else {
                regions += collect(child, shown: shown && isFront, staged: staged && isFront,
                                   insideFullscreen: insideFullscreen, context: context)
            }
        }
        return regions
    }

    private mutating func collect(_ con: Con, shown: Bool, staged: Bool, insideFullscreen: Bool,
                                  context: WorkspaceContext) -> [HitRegion] {
        guard let window = con.window else {
            return collectChildren(of: con, shown: shown, staged: staged, insideFullscreen: insideFullscreen,
                                   context: context)
        }

        windows.append(WindowPlacement(window: window.id, con: con.id, frame: con.windowRect, isVisible: shown,
                                       outputUUID: context.outputUUID, isFloating: con.isInsideFloating,
                                       isFullscreen: insideFullscreen, workspace: context.workspace.id,
                                       isShownInWorkspace: staged))
        guard let leaf = leaves[ObjectIdentifier(con)] else { return [] }
        guard shown else {
            if staged, !leaf.widths.isZero {
                // As it will be drawn when its workspace is shown, which gives the workspace focus: a border
                // kept for that moment needs no redrawing then.
                stagedBorders.append(WindowBorder(con: con.id, window: window.id, rect: leaf.area.cgRect, widths: leaf.widths,
                                                  colorClass: colorClass(of: con, focused: stagedFocus ?? tree.focused),
                                                  indicator: indicatorEdge(of: con, widths: leaf.widths)))
            }
            if staged, leaf.hasOwnTitleBar {
                stagedTitleBars.append(TitleBar(con: con.id, kind: .window, rect: con.decoRect,
                                                tabs: [tab(for: con, focused: stagedFocus ?? tree.focused)],
                                                workspace: context.workspace.id))
            }
            return []
        }
        self.shown.insert(ObjectIdentifier(con))

        var regions = [HitRegion(rect: leaf.area.cgRect, target: .window(con: con.id, window: window.id))]
        if !leaf.widths.isZero {
            borders.append(WindowBorder(con: con.id, window: window.id, rect: leaf.area.cgRect, widths: leaf.widths,
                                        colorClass: colorClass(of: con),
                                        indicator: indicatorEdge(of: con, widths: leaf.widths)))
        }
        if leaf.hasOwnTitleBar {
            titleBars.append(TitleBar(con: con.id, kind: .window, rect: con.decoRect, tabs: [tab(for: con)],
                                      workspace: context.workspace.id))
            regions.append(HitRegion(rect: con.decoRect, target: .tab(container: con.id, con: con.id)))
        }
        return regions
    }

    /// Windows that are not laid out: the scratchpad's. They keep the rects they have.
    private mutating func reportHidden(below workspace: Con) {
        for leaf in workspace.windowLeaves {
            guard let window = leaf.window else { continue }
            windows.append(WindowPlacement(window: window.id, con: leaf.id, frame: leaf.windowRect, isVisible: false,
                                           outputUUID: nil, isFloating: leaf.isInsideFloating, isFullscreen: false))
        }
    }

    /// The windows on screen below `con`, most recently focused first.
    private func shownWindows(below con: Con) -> [WindowID] {
        if let window = con.window {
            return shown.contains(ObjectIdentifier(con)) ? [window.id] : []
        }
        return tilingChildrenByFocus(of: con).flatMap { shownWindows(below: $0) }
    }

    // MARK: Decoration

    private func tab(for con: Con) -> TitleBar.Tab {
        tab(for: con, focused: tree.focused)
    }

    private func tab(for con: Con, focused: Con) -> TitleBar.Tab {
        TitleBar.Tab(con: con.id, window: con.window?.id, rect: con.decoRect, title: Titles.text(for: con),
                     marks: settings.showMarks ? Titles.visibleMarks(of: con) : [],
                     colorClass: colorClass(of: con, focused: focused), isUrgent: isUrgent(con))
    }

    /// The colour set i3's `x_draw_decoration` picks for a container's border and title.
    ///
    /// Urgent comes first (a split container is urgent while anything in it is). Then the focused container
    /// and everything inside it is `focused`; a container that heads its parent's focus order is
    /// `focusedInactive`, or `focusedTabTitle` when it is a split container whose focus chain ends at the
    /// focused container; everything else is `unfocused`. As in i3, only the parent's focus order counts,
    /// so the shown tab of a tabbed container elsewhere on the screen is `focusedInactive`, and so is a
    /// floating window that does not have focus (it heads its wrapper's focus order).
    private func colorClass(of con: Con) -> ColorClass {
        colorClass(of: con, focused: tree.focused)
    }

    /// The same with another container taken for the focused one: for a workspace that is not shown, the
    /// one that gets focus when it is.
    private func colorClass(of con: Con, focused: Con) -> ColorClass {
        if isUrgent(con) { return .urgent }
        if con.isDescendant(of: focused) { return .focused }
        guard let parent = con.parent, parent.focusOrder.first === con else {
            return .unfocused
        }
        if !con.nodes.isEmpty, descendFocused(from: con) === focused { return .focusedTabTitle }
        return .focusedInactive
    }

    /// i3's `con_descend_focused`: follows the focus order down from `con`, stopping early at the focused
    /// container.
    private func descendFocused(from con: Con) -> Con {
        var current = con
        while current !== tree.focused, let next = current.focusOrder.first, next.parent === current {
            current = next
        }
        return current
    }

    /// The edge i3 paints in the indicator colour: where the next window would open, shown on a window that
    /// is alone in a split container and so looks no different from one that was never split.
    private func indicatorEdge(of con: Con, widths: EdgeWidths) -> Edge? {
        guard let parent = con.parent, parent.kind != .floatingCon, parent.nodes.count == 1 else { return nil }
        switch arrangement(of: parent) {
        case .splith: return widths.right > 0 ? .right : nil
        case .splitv: return widths.bottom > 0 ? .bottom : nil
        default: return nil
        }
    }

    /// The window that should have keyboard focus, if it is on screen.
    private func focusedWindow() -> WindowID? {
        var con = tree.focused
        while con.window == nil, let next = con.focusOrder.first, next.parent === con {
            con = next
        }
        guard let window = con.window, shown.contains(ObjectIdentifier(con)) else { return nil }
        return window.id
    }
}
