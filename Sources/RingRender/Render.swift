import CoreGraphics
import RingModel
import Foundation

@discardableResult
public func render(_ tree: Tree, minSizes: [WindowID: CGSize] = [:]) -> RenderResult {
    var pass = RenderPass(tree: tree, minSizes: minSizes)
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

private struct Layer {
    var windows: [WindowID] = []
    var regions: [HitRegion] = []
}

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
    let minSizes: [WindowID: CGSize]

    var leafWidths: [ObjectIdentifier: EdgeWidths] = [:]
    var shown: Set<ObjectIdentifier> = []
    var fullscreenRegions: [HitRegion] = []
    var hasUrgent = false

    var windows: [WindowPlacement] = []
    var borders: [WindowBorder] = []
    var stagedBorders: [WindowBorder] = []
    var stagedFocus: Con?
    var outputs: [OutputLayout] = []
    var stacks: [WorkspaceStack] = []

    init(tree: Tree, minSizes: [WindowID: CGSize] = [:]) {
        self.tree = tree
        self.minSizes = minSizes
        settings = tree.settings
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
        let usable = usableFrame(of: output, info: info, tree: tree)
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
                layout(children[0], cell: area.sanitized, context: context,
                       insideFullscreen: insideFullscreen, isFloating: isFloating,
                       adjacentMask: adjacentMask, insideStackedOrTabbed: insideStackedOrTabbed,
                       parentIsSplit: true)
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
                if !minSizes.isEmpty, !isFloating {
                    withUnsafeTemporaryAllocation(of: Int.self, capacity: count) { childMins in
                        var overflows = false
                        for index in 0..<count {
                            let childAdj = childAdjacentMask(
                                base: adjacentMask, horizontal: horizontal, index: index, count: count
                            )
                            let minSize = minimumCellSize(
                                of: children[index], context: context,
                                adjacentMask: childAdj, insideStackedOrTabbed: insideStackedOrTabbed,
                                parentIsSplit: true
                            )
                            let minLength = horizontal ? minSize.width : minSize.height
                            childMins[index] = minLength
                            if minLength > sizes[index] { overflows = true }
                        }
                        if overflows {
                            rebalance(sizes: sizes, minimums: childMins, total: total)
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
                    let childAdj = childAdjacentMask(
                        base: adjacentMask, horizontal: horizontal, index: index, count: count
                    )
                    layout(children[index], cell: cell.sanitized, context: context,
                           insideFullscreen: insideFullscreen, isFloating: isFloating,
                           adjacentMask: childAdj, insideStackedOrTabbed: insideStackedOrTabbed,
                           parentIsSplit: true)
                }
            }

        case .tabbed, .stacked:
            let body = area.sanitized
            for child in children {
                layout(child, cell: body, context: context,
                       insideFullscreen: insideFullscreen, isFloating: isFloating,
                       adjacentMask: adjacentMask, insideStackedOrTabbed: true,
                       parentIsSplit: false)
            }
        }
    }

    private mutating func layout(_ con: Con, cell: IntRect, context: WorkspaceContext,
                                 insideFullscreen: Bool, isFloating: Bool, adjacentMask: UInt8,
                                 insideStackedOrTabbed: Bool, parentIsSplit: Bool) {
        if con.urgent { hasUrgent = true }
        let isFullscreen = con === context.fullscreen
        let nowInsideFullscreen = insideFullscreen || isFullscreen
        var rect = cell

        if isFullscreen {
            rect = context.fullscreenRect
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
        con.decoRect = .zero

        guard con.window != nil else {
            con.windowRect = .zero
            let nextAdj: UInt8 = isFullscreen ? 0 : adjacentMask
            layoutChildren(of: con, in: rect, context: context, insideFullscreen: nowInsideFullscreen,
                           isFloating: isFloating, adjacentMask: nextAdj,
                           insideStackedOrTabbed: insideStackedOrTabbed || isStackedOrTabbed(con))
            return
        }

        let style: BorderStyle = isFullscreen ? .none : con.borderStyle
        let widths = borderWidths(of: con, style: style, rect: rect, context: context, isFloating: isFloating)
        con.windowRect = rect.inset(by: widths).sanitized.cgRect
        leafWidths[ObjectIdentifier(con)] = widths
    }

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
        var widths = EdgeWidths(top: width, right: width, bottom: width, left: width)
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

    private func childAdjacentMask(base: UInt8, horizontal: Bool, index: Int, count: Int) -> UInt8 {
        var mask = base
        if horizontal {
            if index > 0 { mask |= Self.adjLeft }
            if index + 1 < count { mask |= Self.adjRight }
        } else {
            if index > 0 { mask |= Self.adjUp }
            if index + 1 < count { mask |= Self.adjDown }
        }
        return mask
    }

    private func minimumCellSize(of con: Con, context: WorkspaceContext, adjacentMask: UInt8,
                                 insideStackedOrTabbed: Bool, parentIsSplit: Bool) -> (width: Int, height: Int) {
        if con === context.fullscreen { return (0, 0) }
        var gapW = 0
        var gapH = 0
        if context.gaps.inner != 0, parentIsSplit, !insideStackedOrTabbed,
           con.nodes.isEmpty || isStackedOrTabbed(con) {
            let inner = context.gaps.inner
            let half = inner / 2
            let top = (adjacentMask & Self.adjUp) != 0 ? half : inner
            let left = (adjacentMask & Self.adjLeft) != 0 ? half : inner
            let bottom = (adjacentMask & Self.adjDown) != 0 ? half : inner
            let right = (adjacentMask & Self.adjRight) != 0 ? half : inner
            gapW = left + right
            gapH = top + bottom
        }
        if let window = con.window {
            guard let raw = minSizes[window.id] else { return (0, 0) }
            let rawW = raw.width > 0 ? Int(ceil(raw.width)) : 0
            let rawH = raw.height > 0 ? Int(ceil(raw.height)) : 0
            guard rawW > 0 || rawH > 0 else { return (0, 0) }
            let widths = minimumBorderWidths(of: con, context: context, adjacentMask: adjacentMask)
            return (
                rawW > 0 ? rawW + widths.left + widths.right + gapW : 0,
                rawH > 0 ? rawH + widths.top + widths.bottom + gapH : 0
            )
        }
        let children = con.nodes
        guard !children.isEmpty else { return (0, 0) }
        let childInsideTabs = insideStackedOrTabbed || isStackedOrTabbed(con)
        var width = 0
        var height = 0
        switch arrangement(of: con) {
        case .splith, .output:
            for index in 0..<children.count {
                let childAdj = childAdjacentMask(base: adjacentMask, horizontal: true, index: index, count: children.count)
                let childMin = minimumCellSize(
                    of: children[index], context: context,
                    adjacentMask: childAdj, insideStackedOrTabbed: childInsideTabs, parentIsSplit: true
                )
                width += childMin.width
                height = max(height, childMin.height)
            }
        case .splitv:
            for index in 0..<children.count {
                let childAdj = childAdjacentMask(base: adjacentMask, horizontal: false, index: index, count: children.count)
                let childMin = minimumCellSize(
                    of: children[index], context: context,
                    adjacentMask: childAdj, insideStackedOrTabbed: childInsideTabs, parentIsSplit: true
                )
                width = max(width, childMin.width)
                height += childMin.height
            }
        case .tabbed, .stacked:
            for child in children {
                let childMin = minimumCellSize(
                    of: child, context: context,
                    adjacentMask: adjacentMask, insideStackedOrTabbed: true, parentIsSplit: false
                )
                width = max(width, childMin.width)
                height = max(height, childMin.height)
            }
        }
        return (width > 0 ? width + gapW : 0, height > 0 ? height + gapH : 0)
    }

    private func minimumBorderWidths(of con: Con, context: WorkspaceContext, adjacentMask: UInt8) -> EdgeWidths {
        guard con.borderStyle != .none else { return .zero }
        let width = con.borderWidth >= 0 ? con.borderWidth : max(settings.defaultBorderWidth, 0)
        var widths = EdgeWidths(top: width, right: width, bottom: width, left: width)
        guard context.gaps.inner == 0 else { return widths }
        let mode = settings.hideEdgeBorders
        if mode == .vertical || mode == .both {
            if (adjacentMask & Self.adjLeft) == 0 { widths.left = 0 }
            if (adjacentMask & Self.adjRight) == 0 { widths.right = 0 }
        }
        if mode == .horizontal || mode == .both {
            if (adjacentMask & Self.adjUp) == 0 { widths.top = 0 }
            if (adjacentMask & Self.adjDown) == 0 { widths.bottom = 0 }
        }
        return widths
    }

    private func rebalance(sizes: UnsafeMutableBufferPointer<Int>, minimums: UnsafeMutableBufferPointer<Int>, total: Int) {
        let count = sizes.count
        let floor = max(1, min(100, total / count))
        var totalDeficit = 0
        var totalSlack = 0
        for index in 0..<count {
            let minLen = minimums[index]
            if minLen > sizes[index] {
                totalDeficit += minLen - sizes[index]
            } else {
                totalSlack += max(0, sizes[index] - max(floor, minLen))
            }
        }
        let transfer = min(totalDeficit, totalSlack)
        guard transfer > 0 else { return }

        var removed = 0
        for index in 0..<count {
            let slack = sizes[index] - max(floor, minimums[index])
            guard slack > 0 else { continue }
            let take = min(slack, (slack * transfer) / totalSlack)
            sizes[index] -= take
            removed += take
        }
        var remRemove = transfer - removed
        while remRemove > 0 {
            for index in 0..<count where remRemove > 0 {
                guard sizes[index] > max(floor, minimums[index]) else { continue }
                sizes[index] -= 1
                remRemove -= 1
            }
        }

        var added = 0
        for index in 0..<count {
            let deficit = minimums[index] - sizes[index]
            guard deficit > 0 else { continue }
            let give = min(deficit, (deficit * transfer) / totalDeficit)
            sizes[index] += give
            added += give
        }
        var remAdd = transfer - added
        while remAdd > 0 {
            for index in 0..<count where remAdd > 0 {
                guard minimums[index] > sizes[index] else { continue }
                sizes[index] += 1
                remAdd -= 1
            }
        }
    }

    // MARK: Collection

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
        guard let widths = leafWidths[ObjectIdentifier(con)] else { return }
        guard shown else {
            if staged, !widths.isZero {
                let target = stagedFocus ?? tree.focused
                let isInside = (target === focusTarget) ? insideFocus : con.isDescendant(of: target)
                stagedBorders.append(WindowBorder(con: con.id, window: window.id, rect: con.rect,
                                                  widths: widths,
                                                  colorClass: colorClass(of: con, insideFocus: isInside),
                                                  indicator: indicatorEdge(of: con, widths: widths)))
            }
            return
        }
        self.shown.insert(ObjectIdentifier(con))

        regions.append(HitRegion(rect: con.rect, target: .window(con: con.id, window: window.id)))
        if !widths.isZero {
            let target = tree.focused
            let isInside = (target === focusTarget) ? insideFocus : con.isDescendant(of: target)
            borders.append(WindowBorder(con: con.id, window: window.id, rect: con.rect, widths: widths,
                                        colorClass: colorClass(of: con, insideFocus: isInside),
                                        indicator: indicatorEdge(of: con, widths: widths)))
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

    private func colorClass(of con: Con, insideFocus: Bool) -> ColorClass {
        if hasUrgent, isUrgent(con) { return .urgent }
        if insideFocus { return .focused }
        guard let parent = con.parent, parent.focusOrder.first === con else {
            return .unfocused
        }
        return .focusedInactive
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
