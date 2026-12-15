import AppKit

/// Draws i3-style title bars (tabbed rows, stacked columns, single titles) as overlay panels and
/// reports what the mouse does on them.
///
/// Feed it the complete set of bars wanted on every `update(_:restack:)`; it diffs against what
/// it shows, so a change of text or colour redraws only the bar it is in. Each bar is one panel
/// whose tabs are drawn by a single view.
///
/// The panels take mouse events without becoming key or activating the application. A button
/// going down reports `onClick`; a left-button drag that moves further than `dragThreshold`
/// reports `onDrag` from then until the button goes up; scrolling reports `onScroll` in discrete
/// steps. Locations are global points with a top-left origin.
///
/// All methods must be called on the main thread, where the callbacks are made as well.
@MainActor
public final class TitleBarOverlay {
    /// Counts of what the overlay did since it was created or its statistics were reset.
    public struct Statistics: Equatable, Sendable {
        /// Bars put up that were not shown before.
        public internal(set) var created = 0
        /// Bars drawn again because their size, tabs, text, colours or style changed.
        public internal(set) var redrawn = 0
        /// Bars that only moved.
        public internal(set) var moved = 0
        /// Bars taken down because they left the set or had an unusable frame.
        public internal(set) var removed = 0
        /// Requests to order a bar directly above or below its window.
        public internal(set) var ordered = 0

        public init() {}
    }

    private struct Entry {
        let slot: OverlaySlot<TitleBarView>
        var spec: TitleBarSpec
    }

    private let panels: OverlayPanels<TitleBarView>
    private var entries: [Int: Entry] = [:]
    private var font: NSFont
    private var scroll = ScrollAccumulator()
    private var drag: DragTracker?
    private var dragMonitor: Any?

    /// The font, border width and padding of all bars; changing it redraws every bar.
    public var style: TitleBarStyle {
        didSet {
            guard style != oldValue else { return }
            font = style.font.resolve()
            for entry in entries.values where entry.slot.content.setAppearance(font: font, style: style) {
                statistics.redrawn += 1
            }
        }
    }

    /// How far, in points, the mouse has to move with the left button down before it is a drag.
    public var dragThreshold: CGFloat = 4

    /// How far, in points, a trackpad has to scroll for one step.
    public var scrollStepDistance: CGFloat {
        get { scroll.stepDistance }
        set { scroll.stepDistance = newValue }
    }

    /// A button went down on a bar.
    public var onClick: ((TitleBarClick) -> Void)?
    /// The scroll wheel or trackpad moved one step over a bar.
    public var onScroll: ((TitleBarScroll) -> Void)?
    /// A tab is being dragged.
    public var onDrag: ((TitleBarDrag) -> Void)?

    /// Whether `hideAll()` hid the bars. Updates while hidden keep the bars current without
    /// showing them; `showAll()` puts them back.
    public private(set) var isHidden = false
    public private(set) var statistics = Statistics()

    /// A title bar overlay on the live window system.
    public convenience init(style: TitleBarStyle = TitleBarStyle()) {
        self.init(style: style, server: LiveWindowServer())
    }

    init(style: TitleBarStyle, server: OverlayWindowServer) {
        let font = style.font.resolve()
        self.style = style
        self.font = font
        panels = OverlayPanels(server: server, acceptsMouseEvents: true) {
            TitleBarView(font: font, style: style)
        }
        server.displaysChanged = { [weak self] in self?.displaysChanged() }
    }

    /// The bars currently shown.
    public var barIDs: Set<Int> { Set(entries.keys) }

    /// Whether each bar's panel is on one Space, where the application puts it, rather than on all Spaces.
    public var pinsToSpaces: Bool {
        get { panels.pinsToSpaces }
        set {
            panels.pinsToSpaces = newValue
            for entry in entries.values { entry.slot.panel.isPinned = newValue }
        }
    }

    /// The panels that were put on screen since the last call. Each is on the Space that was current then.
    public func takeFreshPanels() -> [CGWindowID] { panels.takeFresh() }

    /// The window number of each bar's panel with the window it is stacked against, for the bars that have
    /// been put on screen.
    public var panelNumbers: [(panel: CGWindowID, target: CGWindowID)] {
        entries.values.compactMap { entry in
            guard entry.slot.isShown, let number = CGWindowID(exactly: entry.slot.panel.windowNumber), number != 0 else { return nil }
            return (number, entry.slot.target)
        }
    }

    /// The spec a bar was last given, with the position of the latest move.
    public func spec(for barID: Int) -> TitleBarSpec? {
        entries[barID]?.spec
    }

    /// How many panels were allocated, as opposed to reused from earlier bars.
    public var panelsAllocated: Int { panels.allocations }

    public func resetStatistics() {
        statistics = Statistics()
    }

    /// Shows exactly the given bars.
    ///
    /// A bar whose frame is empty or not finite counts as absent. When several bars have the
    /// same identifier, the last one wins.
    ///
    /// - Parameter restack: Re-assert the stacking of every bar against its window. Without it,
    ///   only new bars, bars whose window or stacking changed and bars not yet shown are ordered.
    public func update(_ bars: [TitleBarSpec], restack: Bool = true) {
        assertMainThread()
        if bars.isEmpty && entries.isEmpty { return }
        var latest: [Int: TitleBarSpec] = [:]
        var order: [Int] = []
        for bar in bars {
            if latest.updateValue(bar, forKey: bar.id) == nil {
                order.append(bar.id)
            }
        }
        for id in entries.keys where !(latest[id]?.frame.isPlaceable ?? false) {
            remove(id)
        }
        var toStack: [OverlaySlot<TitleBarView>] = []
        for id in order {
            guard let spec = latest[id], spec.frame.isPlaceable else { continue }
            if var entry = entries[id] {
                reconcile(&entry, spec: spec)
                let restacked = entry.slot.target != spec.windowNumber || entry.slot.stacking != spec.stacking
                entry.slot.target = spec.windowNumber
                entry.slot.stacking = spec.stacking
                entries[id] = entry
                if spec.isOnScreen, restack || restacked || !entry.slot.isShown {
                    toStack.append(entry.slot)
                }
            } else if spec.isOnScreen {
                let slot = panels.take(target: spec.windowNumber, stacking: spec.stacking)
                let view = slot.content
                view.owner = self
                view.barID = id
                let frame = PixelGrid.integralOutward(spec.frame)
                // A reused panel keeps its drawing when the new bar draws the same.
                view.setAppearance(font: font, style: style)
                view.setContent(Self.content(of: spec, in: frame))
                panels.place(slot, topLeft: frame)
                statistics.created += 1
                entries[id] = Entry(slot: slot, spec: spec)
                toStack.append(slot)
            }
        }
        if !isHidden {
            stack(toStack)
        }
    }

    /// Moves a bar so that its frame's top-left corner is at `origin` (global points, top-left
    /// origin), taking its tabs along, without reordering. An unknown bar is ignored.
    public func move(_ barID: Int, to origin: CGPoint) {
        assertMainThread()
        guard var entry = entries[barID], origin.x.isFinite, origin.y.isFinite else { return }
        var spec = entry.spec
        let dx = origin.x - spec.frame.minX
        let dy = origin.y - spec.frame.minY
        spec.frame.origin = origin
        for index in spec.tabs.indices {
            spec.tabs[index].frame = spec.tabs[index].frame.translated(dx: dx, dy: dy)
        }
        guard spec.frame.isPlaceable else {
            remove(barID)
            return
        }
        reconcile(&entry, spec: spec)
        entries[barID] = entry
    }

    /// Gives a bar that is up a new frame and tabs, for following a window that is dragged or
    /// resized: no reordering, and a redraw only when its size changed. An unknown bar is ignored.
    public func follow(_ spec: TitleBarSpec) {
        assertMainThread()
        guard var entry = entries[spec.id] else { return }
        guard spec.frame.isPlaceable else {
            remove(spec.id)
            return
        }
        reconcile(&entry, spec: spec)
        entries[spec.id] = entry
    }

    /// Orders the bars stacked against a window directly above or below it again, for when the
    /// window was raised.
    public func restack(_ windowNumber: CGWindowID) {
        assertMainThread()
        guard !isHidden else { return }
        stack(entries.values.filter { $0.slot.target == windowNumber }.map(\.slot))
    }

    /// Takes down every bar and closes all panels, for when the overlay is disabled. A drag in
    /// progress is cancelled.
    public func removeAll() {
        assertMainThread()
        cancelDrag()
        for id in Array(entries.keys) {
            remove(id)
        }
        panels.drain()
    }

    /// Hides every bar, for example while Mission Control is up.
    public func hideAll() {
        assertMainThread()
        isHidden = true
        for entry in entries.values {
            panels.hide(entry.slot)
        }
    }

    /// Shows the bars again after `hideAll()`, stacked against their windows.
    public func showAll() {
        assertMainThread()
        guard isHidden else { return }
        isHidden = false
        // The bar of a window that is not on screen comes back when its window does.
        stack(entries.values.filter(\.spec.isOnScreen).map(\.slot))
    }

    // MARK: - Internals

    /// The panel showing a bar, for tests.
    func panel(for barID: Int) -> NSPanel? {
        entries[barID]?.slot.panel
    }

    /// The view drawing a bar, for tests.
    func view(for barID: Int) -> TitleBarView? {
        entries[barID]?.slot.content
    }

    /// Whether a bar is ordered in.
    func isShown(_ barID: Int) -> Bool {
        entries[barID]?.slot.isShown ?? false
    }

    /// Whether a drag is being tracked, for tests.
    var isTrackingDrag: Bool { drag != nil }

    private static func content(of spec: TitleBarSpec, in panelFrame: CGRect) -> TitleBarView.Content {
        let offset = panelFrame.origin
        return TitleBarView.Content(
            bar: spec.frame.translated(dx: -offset.x, dy: -offset.y),
            tabs: spec.tabs.map { TitleBarView.Tab($0, offset: offset) }
        )
    }

    private func reconcile(_ entry: inout Entry, spec: TitleBarSpec) {
        let slot = entry.slot
        let frame = PixelGrid.integralOutward(spec.frame)
        let resized = frame.size != PixelGrid.integralOutward(entry.spec.frame).size
        let changed = slot.content.setContent(Self.content(of: spec, in: frame))
        if changed || resized {
            if !changed { slot.content.requestRedraw() }
            panels.place(slot, topLeft: frame)
            statistics.redrawn += 1
        } else if panels.place(slot, topLeft: frame) {
            statistics.moved += 1
        }
        entry.spec = spec
    }

    private func remove(_ id: Int) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        panels.give(entry.slot)
        statistics.removed += 1
    }

    private func stack(_ slots: [OverlaySlot<TitleBarView>]) {
        statistics.ordered += panels.stack(slots)
    }

    /// Displays were added, removed, rearranged or rescaled: the flip against the primary screen
    /// may have changed. AppKit redraws the views itself when their backing scale changes.
    private func displaysChanged() {
        for (id, var entry) in entries {
            reconcile(&entry, spec: entry.spec)
            entries[id] = entry
        }
    }

    // MARK: - Events

    /// A location in global top-left points, from an event location in the base coordinates of
    /// `window`, or in screen coordinates without one.
    private func globalLocation(_ point: CGPoint, in window: NSWindow?) -> CGPoint {
        let screenPoint = window.map { $0.convertPoint(toScreen: point) } ?? point
        return OverlayGeometry.topLeftPoint(fromAppKit: screenPoint, primaryHeight: panels.server.displays.primaryHeight)
    }

    func mouseDown(_ event: NSEvent, button: MouseButton, in view: TitleBarView) {
        let tabID = view.tabID(at: view.convert(event.locationInWindow, from: nil))
        let location = globalLocation(event.locationInWindow, in: view.window)
        if button == .left {
            beginDrag(barID: view.barID, tabID: tabID, at: location)
        }
        onClick?(TitleBarClick(
            barID: view.barID,
            tabID: tabID,
            button: button,
            location: location,
            modifiers: event.modifierFlags.intersection(.deviceIndependentFlagsMask),
            clickCount: event.clickCount
        ))
    }

    func scrollWheel(_ event: NSEvent, in view: TitleBarView) {
        let steps = scroll.consume(ScrollAccumulator.Sample(
            barID: view.barID,
            deltaX: event.scrollingDeltaX,
            deltaY: event.scrollingDeltaY,
            isPrecise: event.hasPreciseScrollingDeltas,
            phase: ScrollAccumulator.Phase(event.phase),
            isMomentum: !event.momentumPhase.isEmpty,
            timestamp: event.timestamp
        ))
        guard !steps.isEmpty else { return }
        let tabID = view.tabID(at: view.convert(event.locationInWindow, from: nil))
        let location = globalLocation(event.locationInWindow, in: view.window)
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let barID = view.barID
        for direction in steps {
            onScroll?(TitleBarScroll(barID: barID, tabID: tabID, direction: direction, location: location, modifiers: modifiers))
        }
    }

    /// Starts following the left button. The drag events are taken from a local monitor rather
    /// than the view, so that tracking survives the bar being moved, hidden or closed by the
    /// application while the user drags its title.
    private func beginDrag(barID: Int, tabID: Int?, at location: CGPoint) {
        cancelDrag()
        drag = DragTracker(barID: barID, tabID: tabID, origin: location, threshold: dragThreshold)
        dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.trackDrag(event)
            return event
        }
    }

    /// Handles a left-button drag or release while a drag is tracked.
    func trackDrag(_ event: NSEvent) {
        guard var tracker = drag else { return }
        let location = globalLocation(event.locationInWindow, in: event.window)
        switch event.type {
        case .leftMouseDragged:
            let phase = tracker.moved(to: location)
            drag = tracker
            if let phase {
                onDrag?(TitleBarDrag(barID: tracker.barID, tabID: tracker.tabID, location: location, phase: phase))
            }
        case .leftMouseUp:
            stopTrackingDrag()
            if let phase = tracker.released() {
                onDrag?(TitleBarDrag(barID: tracker.barID, tabID: tracker.tabID, location: location, phase: phase))
            }
        default:
            break
        }
    }

    /// Stops a tracked drag whose release never arrived, reporting it as cancelled.
    private func cancelDrag() {
        guard let tracker = drag else { return }
        stopTrackingDrag()
        if let phase = tracker.cancelled() {
            let location = OverlayGeometry.topLeftPoint(
                fromAppKit: NSEvent.mouseLocation,
                primaryHeight: panels.server.displays.primaryHeight
            )
            onDrag?(TitleBarDrag(barID: tracker.barID, tabID: tracker.tabID, location: location, phase: phase))
        }
    }

    private func stopTrackingDrag() {
        drag = nil
        if let dragMonitor {
            NSEvent.removeMonitor(dragMonitor)
        }
        dragMonitor = nil
    }
}
