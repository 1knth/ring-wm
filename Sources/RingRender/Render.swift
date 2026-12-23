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
    var shown: Set<ObjectIdentifier> = []
    var fullscreenRegions: [HitRegion] = []
    var hasUrgent = false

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

        var allStacking: [WindowID] = []
        var allRegions: [HitRegion] = []
        var perWorkspace: [WorkspaceStacking] = []
        perWorkspace.reserveCapacity(stacks.count)

        for stack in stacks where stack.isFocused {
            allStacking.append(contentsOf: stack.fullscreen.windows)
            allRegions.append(contentsOf: stack.fullscreen.regions)
        }
        for stack in stacks where !stack.isFocused {
            allStacking.append(contentsOf: stack.fullscreen.windows)
            allRegions.append(contentsOf: stack.fullscreen.regions)
        }
        for stack in stacks where stack.isFocused {
            for layer in stack.floating.reversed() {
                allStacking.append(contentsOf: layer.windows)
                allRegions.append(contentsOf: layer.regions)
            }
        }
        for stack in stacks where !stack.isFocused {
            for layer in stack.floating.reversed() {
                allStacking.append(contentsOf: layer.windows)
                allRegions.append(contentsOf: layer.regions)
            }
        }
        for stack in stacks where stack.isFocused {
            allStacking.append(contentsOf: stack.tiled.windows)
            allRegions.append(contentsOf: stack.tiled.regions)
        }
        for stack in stacks where !stack.isFocused {
            allStacking.append(contentsOf: stack.tiled.windows)
            allRegions.append(contentsOf: stack.tiled.regions)
        }

        for stack in stacks {
            var wsWindows: [WindowID] = []
            wsWindows.append(contentsOf: stack.fullscreen.windows)
            for layer in stack.floating.reversed() {
                wsWindows.append(contentsOf: layer.windows)
            }
            wsWindows.append(contentsOf: stack.tiled.windows)
            perWorkspace.append(WorkspaceStacking(workspace: stack.workspace, outputUUID: stack.outputUUID,
                                                  windows: wsWindows))
        }

        var placementIndex: [WindowID: Int] = [:]
        if windows.count > 8 {
            placementIndex.reserveCapacity(windows.count)
            for (index, placement) in windows.enumerated() where placementIndex[placement.window] == nil {
                placementIndex[placement.window] = index
            }
        }

        return RenderResult(
            windows: windows,
            borders: borders,
            stagedBorders: stagedBorders,
            stagedTitleBars: stagedTitleBars,
            titleBars: titleBars,
            focusedWindow: focusedWindow(),
            stacking: allStacking,
            workspaceStacking: perWorkspace,
            outputs: outputs,
            regions: allRegions,
            placementIndex: placementIndex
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
        let wsStackedOrTabbed = isStackedOrTabbed(workspace)
        var area = rect
        if wsStackedOrTabbed {
            let inner = gaps.inner
            area = rect.inset(top: inner, left: inner, bottom: inner, right: inner).sanitized
        }
        layoutChildren(of: workspace, in: area, context: context, insideFullscreen: false, isFloating: false,
                       adjacentMask: 0, insideStackedOrTabbed: wsStackedOrTabbed)
        for wrapper in workspace.floatingNodes {
            wrapper.windowRect = .zero
            wrapper.decoRect = .zero
            layoutChildren(of: wrapper, in: IntRect(wrapper.rect).sanitized, context: context,
                           insideFullscreen: false, isFloating: true, adjacentMask: 0, insideStackedOrTabbed: false)
        }
        return context
    }

    private static let adjUp: UInt8 = 1 << 0
    private static let adjRight: UInt8 = 1 << 1
    private static let adjDown: UInt8 = 1 << 2
    private static let adjLeft: UInt8 = 1 << 3

    private mutating func layoutChildren(of parent: Con, in area: IntRect, context: WorkspaceContext,
                                         insideFullscreen: Bool, isFloating: Bool, adjacentMask: UInt8,
                                         insideStackedOrTabbed: Bool) {
        let children = parent.nodes
        let count = children.count
        guard count > 0 else { return }

        let parentArrangement = arrangement(of: parent)
        switch parentArrangement {
        case .splith, .splitv, .output:
            if count == 1 {
                layout(children[0], cell: area.sanitized, tab: nil, context: context,
                       insideFullscreen: insideFullscreen, isFloating: isFloating,
                       adjacentMask: adjacentMask, insideStackedOrTabbed: insideStackedOrTabbed,
                       parentIsSplit: true, parentIsStackedOrTabbed: false)
                return
            }
            let horizontal = parentArrangement != .splitv
            let total = horizontal ? area.width : area.height
            let fallback = 1 / Double(count)
            var sum = 0.0
            for child in children {
                let p = child.percent
                sum += (p > 0 && p.isFinite) ? p : fallback
            }
            let scale = abs(sum - 1) > 1e-9 ? (1.0 / sum) : 1.0
            let totalDouble = Double(total)
            withUnsafeTemporaryAllocation(of: Int.self, capacity: count) { sizes in
                var assigned = 0
                for index in 0..<count {
                    let p = children[index].percent
                    let share = ((p > 0 && p.isFinite) ? p : fallback) * scale
                    let size = Int((share * totalDouble).rounded(.toNearestOrAwayFromZero))
                    sizes[index] = size
                    assigned &+= size
                }
                if assigned != total {
                    let step = assigned < total ? 1 : -1
                    while assigned != total {
                        for index in 0..<count where assigned != total {
                            sizes[index] &+= step
                            assigned &+= step
                        }
                    }
                }
                var offset = 0
                for index in 0..<count {
                    let size = sizes[index]
                    let cell = horizontal
                        ? IntRect(x: area.x + offset, y: area.y, width: size, height: area.height)
                        : IntRect(x: area.x, y: area.y + offset, width: area.width, height: size)
                    offset &+= size
                    var childAdj = adjacentMask
                    if horizontal {
                        if index > 0 { childAdj |= Self.adjLeft }
                        if index + 1 < count { childAdj |= Self.adjRight }
                    } else {
                        if index > 0 { childAdj |= Self.adjUp }
                        if index + 1 < count { childAdj |= Self.adjDown }
                    }
                    layout(children[index], cell: cell.sanitized, tab: nil, context: context,
                           insideFullscreen: insideFullscreen, isFloating: isFloating,
                           adjacentMask: childAdj, insideStackedOrTabbed: insideStackedOrTabbed,
                           parentIsSplit: true, parentIsStackedOrTabbed: false)
                }
            }

        case .tabbed:
            let tabWidth = area.width / count
            let body = area.inset(top: tabHeight).sanitized
            for index in 0..<count {
                let isLast = index == count - 1
                let tab = IntRect(x: area.x + index * tabWidth, y: area.y,
                                  width: isLast ? area.width - index * tabWidth : tabWidth, height: tabHeight)
                layout(children[index], cell: body, tab: tabHeight > 0 ? tab : nil, context: context,
                       insideFullscreen: insideFullscreen, isFloating: isFloating,
                       adjacentMask: adjacentMask, insideStackedOrTabbed: true,
                       parentIsSplit: false, parentIsStackedOrTabbed: true)
            }

        case .stacked:
            let body = area.inset(top: tabHeight * count).sanitized
            for index in 0..<count {
                let tab = IntRect(x: area.x, y: area.y + index * tabHeight, width: area.width, height: tabHeight)
                layout(children[index], cell: body, tab: tabHeight > 0 ? tab : nil, context: context,
                       insideFullscreen: insideFullscreen, isFloating: isFloating,
                       adjacentMask: adjacentMask, insideStackedOrTabbed: true,
                       parentIsSplit: false, parentIsStackedOrTabbed: true)
            }
        }
    }

    private mutating func layout(_ con: Con, cell: IntRect, tab: IntRect?, context: WorkspaceContext,
                                 insideFullscreen: Bool, isFloating: Bool, adjacentMask: UInt8,
                                 insideStackedOrTabbed: Bool, parentIsSplit: Bool, parentIsStackedOrTabbed: Bool) {
        if con.urgent { hasUrgent = true }
        let isFullscreen = con === context.fullscreen
        let nowInsideFullscreen = insideFullscreen || isFullscreen
        var rect = cell
        var deco = tab

        if isFullscreen {
            rect = context.fullscreenRect
            deco = nil
        } else if !isFloating, context.gaps.inner != 0, parentIsSplit, !insideStackedOrTabbed,
                  con.nodes.isEmpty || isStackedOrTabbed(con) {
            let inner = context.gaps.inner
            let half = inner / 2
            rect = rect.inset(
                top: (adjacentMask & Self.adjUp) != 0 ? half : inner,
                left: (adjacentMask & Self.adjLeft) != 0 ? half : inner,
                bottom: (adjacentMask & Self.adjDown) != 0 ? half : inner,
                right: (adjacentMask & Self.adjRight) != 0 ? half : inner
            ).sanitized
        }
        con.rect = rect.cgRect

        guard con.window != nil else {
            con.windowRect = .zero
            con.decoRect = deco?.cgRect ?? .zero
            let nextAdj: UInt8 = isFullscreen ? 0 : adjacentMask
            layoutChildren(of: con, in: rect, context: context, insideFullscreen: nowInsideFullscreen,
                           isFloating: isFloating, adjacentMask: nextAdj,
                           insideStackedOrTabbed: insideStackedOrTabbed || isStackedOrTabbed(con))
            return
        }

        let style: BorderStyle = isFullscreen ? .none : (parentIsStackedOrTabbed ? (settings.tabBars ? .normal : .pixel) : con.borderStyle)
        var area = rect
        var hasOwnTitleBar = false
        if deco == nil, style == .normal, barHeight > 0 {
            deco = IntRect(x: rect.x, y: rect.y, width: rect.width, height: barHeight)
            area = rect.inset(top: barHeight).sanitized
            hasOwnTitleBar = true
        }
        let widths = borderWidths(of: con, style: style, rect: rect, context: context, isFloating: isFloating)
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
    private func borderWidths(of con: Con, style: BorderStyle, rect: IntRect, context: WorkspaceContext,
                              isFloating: Bool) -> EdgeWidths {
        guard style != .none else { return .zero }

        if !isFloating, context.visibleLeaves <= 1 {
            let always = settings.smartBorders == .on || settings.hideEdgeBorders == .smart
            let withoutGaps = settings.smartBorders == .noGaps || settings.hideEdgeBorders == .smartNoGaps
            if always || (withoutGaps && !hasOuterGaps(context.gaps)) { return .zero }
        }

        let width = con.borderWidth >= 0
            ? con.borderWidth
            : max(isFloating ? settings.defaultFloatingBorderWidth : settings.defaultBorderWidth, 0)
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
        fullscreenRegions.removeAll(keepingCapacity: true)

        let staged = context.fullscreen == nil
        var head = workspace
        while let next = head.focusOrder.first, next.parent === head { head = next }
        stagedFocus = head
        let focusTarget = uncovered ? tree.focused : head
        let workspaceInsideFocus = workspace.isDescendant(of: focusTarget)

        var tiledRegions: [HitRegion] = []
        collectChildren(of: workspace, shown: uncovered, staged: staged, insideFullscreen: false,
                        isFloating: false, focusTarget: focusTarget, insideFocus: workspaceInsideFocus,
                        context: context, into: &tiledRegions)
        var floatingRegions: [[HitRegion]] = []
        if !workspace.floatingNodes.isEmpty {
            floatingRegions.reserveCapacity(workspace.floatingNodes.count)
            for wrapper in workspace.floatingNodes {
                var regions: [HitRegion] = []
                let wrapperInsideFocus = workspaceInsideFocus || wrapper === focusTarget
                collectChildren(of: wrapper, shown: uncovered, staged: staged, insideFullscreen: false,
                                isFloating: true, focusTarget: focusTarget, insideFocus: wrapperInsideFocus,
                                context: context, into: &regions)
                floatingRegions.append(regions)
            }
        }
        guard context.isVisible else { return }

        var stack = WorkspaceStack(workspace: workspace.id, outputUUID: context.outputUUID,
                                   isFocused: workspace === tree.focusedWorkspace)
        if let fullscreen = context.fullscreen {
            var fsWindows: [WindowID] = []
            appendShownWindows(below: fullscreen, into: &fsWindows)
            stack.fullscreen = Layer(windows: fsWindows, regions: fullscreenRegions)
        } else {
            var tiledWindows: [WindowID] = []
            appendShownWindows(below: workspace, into: &tiledWindows)
            stack.tiled = Layer(windows: tiledWindows, regions: tiledRegions)
            if !workspace.floatingNodes.isEmpty {
                stack.floating.reserveCapacity(workspace.floatingNodes.count)
                for index in 0..<workspace.floatingNodes.count {
                    var floatWindows: [WindowID] = []
                    appendShownWindows(below: workspace.floatingNodes[index], into: &floatWindows)
                    stack.floating.append(Layer(windows: floatWindows, regions: floatingRegions[index]))
                }
            }
        }
        stacks.append(stack)
    }

    private mutating func collectChildren(of parent: Con, shown: Bool, staged: Bool, insideFullscreen: Bool,
                                          isFloating: Bool, focusTarget: Con, insideFocus: Bool,
                                          context: WorkspaceContext, into regions: inout [HitRegion]) {
        guard !parent.nodes.isEmpty else { return }
        let hasTabs = isStackedOrTabbed(parent)
        let front = hasTabs ? focusedTilingChild(of: parent) : nil

        if shown || staged, hasTabs, tabHeight > 0 {
            let focused = shown ? tree.focused : stagedFocus ?? tree.focused
            var tabs: [TitleBar.Tab] = []
            tabs.reserveCapacity(parent.nodes.count)
            var barRect = CGRect.null
            for child in parent.nodes {
                let childInside = (focused === focusTarget) ? (insideFocus || child === focused) : child.isDescendant(of: focused)
                let entry = tab(for: child, focused: focused, insideFocus: childInside)
                barRect = barRect.union(entry.rect)
                tabs.append(entry)
            }
            let bar = TitleBar(con: parent.id, kind: arrangement(of: parent) == .tabbed ? .tabbed : .stacked,
                               rect: barRect, tabs: tabs, workspace: context.workspace.id)
            if shown {
                titleBars.append(bar)
                for entry in tabs {
                    regions.append(HitRegion(rect: entry.rect, target: .tab(container: parent.id, con: entry.con)))
                }
            } else {
                stagedTitleBars.append(bar)
            }
        }

        for child in parent.nodes {
            let isFront = !hasTabs || child === front
            if child === context.fullscreen, !insideFullscreen {
                let nextShown = context.isVisible
                let nextFocus = nextShown ? tree.focused : stagedFocus ?? tree.focused
                let nextInside = child.isDescendant(of: nextFocus)
                var fsRegions: [HitRegion] = []
                collect(child, shown: nextShown, staged: true, insideFullscreen: true, isFloating: isFloating,
                        focusTarget: nextFocus, insideFocus: nextInside, context: context, into: &fsRegions)
                fullscreenRegions.append(contentsOf: fsRegions)
            } else {
                let childInside = insideFocus || child === focusTarget
                collect(child, shown: shown && isFront, staged: staged && isFront, insideFullscreen: insideFullscreen,
                        isFloating: isFloating, focusTarget: focusTarget, insideFocus: childInside,
                        context: context, into: &regions)
            }
        }
    }

    private mutating func collect(_ con: Con, shown: Bool, staged: Bool, insideFullscreen: Bool, isFloating: Bool,
                                  focusTarget: Con, insideFocus: Bool, context: WorkspaceContext,
                                  into regions: inout [HitRegion]) {
        guard let window = con.window else {
            collectChildren(of: con, shown: shown, staged: staged, insideFullscreen: insideFullscreen,
                            isFloating: isFloating, focusTarget: focusTarget, insideFocus: insideFocus,
                            context: context, into: &regions)
            return
        }

        windows.append(WindowPlacement(window: window.id, con: con.id, frame: con.windowRect, isVisible: shown,
                                       outputUUID: context.outputUUID, isFloating: isFloating,
                                       isFullscreen: insideFullscreen, workspace: context.workspace.id,
                                       isShownInWorkspace: staged))
        guard let leaf = leaves[ObjectIdentifier(con)] else { return }
        let hasBorder = !leaf.widths.isZero || (settings.cornerRadius > 0 && !insideFullscreen)
        guard shown else {
            if staged, hasBorder || leaf.hasOwnTitleBar {
                let target = stagedFocus ?? tree.focused
                let isInside = (target === focusTarget) ? insideFocus : con.isDescendant(of: target)
                if hasBorder {
                    stagedBorders.append(WindowBorder(con: con.id, window: window.id, rect: leaf.area.cgRect,
                                                      widths: leaf.widths,
                                                      colorClass: colorClass(of: con, focused: target, insideFocus: isInside),
                                                      indicator: indicatorEdge(of: con, widths: leaf.widths)))
                }
                if leaf.hasOwnTitleBar {
                    stagedTitleBars.append(TitleBar(con: con.id, kind: .window, rect: con.decoRect,
                                                    tabs: [tab(for: con, focused: target, insideFocus: isInside)],
                                                    workspace: context.workspace.id))
                }
            }
            return
        }
        self.shown.insert(ObjectIdentifier(con))

        regions.append(HitRegion(rect: leaf.area.cgRect, target: .window(con: con.id, window: window.id)))
        if hasBorder || leaf.hasOwnTitleBar {
            let target = tree.focused
            let isInside = (target === focusTarget) ? insideFocus : con.isDescendant(of: target)
            if hasBorder {
                borders.append(WindowBorder(con: con.id, window: window.id, rect: leaf.area.cgRect, widths: leaf.widths,
                                            colorClass: colorClass(of: con, focused: target, insideFocus: isInside),
                                            indicator: indicatorEdge(of: con, widths: leaf.widths)))
            }
            if leaf.hasOwnTitleBar {
                titleBars.append(TitleBar(con: con.id, kind: .window, rect: con.decoRect,
                                          tabs: [tab(for: con, focused: target, insideFocus: isInside)],
                                          workspace: context.workspace.id))
                regions.append(HitRegion(rect: con.decoRect, target: .tab(container: con.id, con: con.id)))
            }
        }
    }

    /// Windows that are not laid out: the scratchpad's. They keep the rects they have.
    private mutating func reportHidden(below workspace: Con) {
        for leaf in workspace.windowLeaves {
            guard let window = leaf.window else { continue }
            windows.append(WindowPlacement(window: window.id, con: leaf.id, frame: leaf.windowRect, isVisible: false,
                                           outputUUID: nil, isFloating: leaf.isInsideFloating, isFullscreen: false))
        }
    }

    private func appendShownWindows(below con: Con, into out: inout [WindowID]) {
        if let window = con.window {
            if shown.contains(ObjectIdentifier(con)) { out.append(window.id) }
            return
        }
        let nodes = con.nodes
        if nodes.count == 1 {
            appendShownWindows(below: nodes[0], into: &out)
            return
        }
        for child in tilingChildrenByFocus(of: con) {
            appendShownWindows(below: child, into: &out)
        }
    }

    // MARK: Decoration

    private func isUrgentFast(_ con: Con) -> Bool {
        hasUrgent ? isUrgent(con) : false
    }

    private func tab(for con: Con, focused: Con, insideFocus: Bool) -> TitleBar.Tab {
        let urgent = isUrgentFast(con)
        return TitleBar.Tab(con: con.id, window: con.window?.id, rect: con.decoRect, title: Titles.text(for: con),
                            marks: settings.showMarks && !con.marks.isEmpty ? Titles.visibleMarks(of: con) : [],
                            colorClass: colorClass(of: con, focused: focused, insideFocus: insideFocus, urgent: urgent),
                            isUrgent: urgent)
    }

    private func colorClass(of con: Con, focused: Con, insideFocus: Bool, urgent: Bool? = nil) -> ColorClass {
        if urgent ?? isUrgentFast(con) { return .urgent }
        if insideFocus { return .focused }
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
