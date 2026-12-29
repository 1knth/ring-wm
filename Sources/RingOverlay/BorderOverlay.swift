import AppKit

/// Draws i3-style border rings around other applications' windows as overlay panels.
///
/// Feed it the complete set of rings wanted on every `update(_:restack:)`; it diffs against what
/// it shows. A ring for a new target gets a panel, a ring whose size, widths, colours, radius or
/// display scale changed is redrawn, a ring that only moved is moved, and the ring of a target
/// missing from the set is removed. While the user drags a window, `move(_:to:)` follows it
/// without any redrawing or reordering.
///
/// Every panel covers its target's frame grown by the border widths, is transparent inside the
/// ring, ignores the mouse so clicks reach the window underneath, and is stacked directly below
/// (or above) its target at the target's window level.
///
/// All methods must be called on the main thread.
@MainActor
public final class BorderOverlay {
    /// Counts of what the overlay did since it was created or its statistics were reset.
    public struct Statistics: Equatable, Sendable {
        /// Rings put up for targets that had none.
        public internal(set) var created = 0
        /// Rings whose content changed: size, widths, colours, radius or display scale.
        public internal(set) var redrawn = 0
        /// Rings that only moved, by `update(_:restack:)`, `move(_:to:)` or a display change.
        public internal(set) var moved = 0
        /// Rings taken down because their target left the set or had nothing left to show.
        public internal(set) var removed = 0
        /// Requests to order a ring directly below or above its target.
        public internal(set) var ordered = 0
        /// Corner drawings rendered; resizing a ring keeps its corners and renders none.
        public internal(set) var cornersDrawn = 0

        public init() {}
    }

    private struct Entry {
        let slot: OverlaySlot<RingView>
        var spec: BorderSpec
        var geometry: RingGeometry
    }

    private let panels: OverlayPanels<RingView>
    private var entries: [CGWindowID: Entry] = [:]

    /// Whether `hideAll()` hid the rings. Updates while hidden keep the rings current without
    /// showing them; `showAll()` puts them back.
    public private(set) var isHidden = false
    public private(set) var statistics = Statistics()
    public var onPanelsChanged: (() -> Void)?

    /// A border overlay on the live window system.
    public convenience init() {
        self.init(server: LiveWindowServer())
    }

    init(server: OverlayWindowServer) {
        panels = OverlayPanels(server: server) { RingView(frame: .zero) }
        server.displaysChanged = { [weak self] in self?.displaysChanged() }
    }

    /// The windows that currently have a ring.
    public var windowNumbers: Set<CGWindowID> { Set(entries.keys) }

    /// Whether each ring's panel is on one Space, where the application puts it, rather than on all Spaces.
    public var pinsToSpaces: Bool {
        get { panels.pinsToSpaces }
        set {
            panels.pinsToSpaces = newValue
            for entry in entries.values { entry.slot.panel.isPinned = newValue }
        }
    }

    /// The panels that were put on screen since the last call. Each is on the Space that was current then.
    public func takeFreshPanels() -> [CGWindowID] { panels.takeFresh() }

    /// The window number of each ring's panel, by the window it surrounds, for the rings that have been put
    /// on screen: a panel has no window number before that.
    public var panelNumbers: [CGWindowID: CGWindowID] {
        var numbers: [CGWindowID: CGWindowID] = [:]
        for (window, entry) in entries where entry.slot.isShown {
            if let number = CGWindowID(exactly: entry.slot.panel.windowNumber), number != 0 { numbers[window] = number }
        }
        return numbers
    }

    public var panelOffsets: [CGWindowID: (panel: CGWindowID, offset: CGPoint)] {
        var offsets: [CGWindowID: (CGWindowID, CGPoint)] = [:]
        for (window, entry) in entries where entry.slot.isShown {
            if let number = CGWindowID(exactly: entry.slot.panel.windowNumber), number != 0 {
                let offset = CGPoint(
                    x: entry.geometry.panelFrame.minX - entry.spec.frame.minX,
                    y: entry.geometry.panelFrame.minY - entry.spec.frame.minY
                )
                offsets[window] = (number, offset)
            }
        }
        return offsets
    }

    /// The spec a window's ring was last given, with the frame of the latest move.
    public func spec(for windowNumber: CGWindowID) -> BorderSpec? {
        entries[windowNumber]?.spec
    }

    /// How many panels were allocated, as opposed to reused from earlier rings.
    public var panelsAllocated: Int { panels.allocations }

    public func resetStatistics() {
        statistics = Statistics()
    }

    /// Shows exactly the given rings.
    ///
    /// A spec without any edge of positive width, or with a frame that is empty or not finite,
    /// has nothing to show and counts as absent. When several specs name the same window, the
    /// last one wins.
    ///
    /// - Parameter restack: Re-assert the stacking of every ring against its target. Without it,
    ///   only new rings, rings whose stacking changed and rings not yet shown are ordered.
    public func update(_ specs: [BorderSpec], restack: Bool = true) {
        assertMainThread()
        if specs.isEmpty && entries.isEmpty { return }
        let displays = panels.server.displays
        var latest: [CGWindowID: BorderSpec] = [:]
        var order: [CGWindowID] = []
        for spec in specs {
            if latest.updateValue(spec, forKey: spec.windowNumber) == nil {
                order.append(spec.windowNumber)
            }
        }
        var wanted: [CGWindowID: RingGeometry] = [:]
        for (window, spec) in latest {
            wanted[window] = RingGeometry(spec: spec, scale: displays.scale(for: spec.frame))
        }
        for window in entries.keys where wanted[window] == nil {
            remove(window)
        }
        var toStack: [OverlaySlot<RingView>] = []
        for window in order {
            guard let spec = latest[window], let geometry = wanted[window] else { continue }
            if var entry = entries[window] {
                reconcile(&entry, spec: spec, geometry: geometry)
                let restacked = entry.slot.stacking != spec.stacking
                entry.slot.stacking = spec.stacking
                entries[window] = entry
                if spec.isOnScreen, restack || restacked || !entry.slot.isShown {
                    toStack.append(entry.slot)
                }
            } else if spec.isOnScreen {
                let slot = panels.take(target: window, stacking: spec.stacking)
                panels.place(slot, topLeft: geometry.panelFrame)
                statistics.cornersDrawn += slot.content.apply(geometry.layout, colors: spec.colors)
                statistics.created += 1
                entries[window] = Entry(slot: slot, spec: spec, geometry: geometry)
                toStack.append(slot)
            }
        }
        if !isHidden {
            stack(toStack)
        }
        onPanelsChanged?()
    }

    public func syncOrigins(for windows: Set<CGWindowID>) {
        assertMainThread()
        for window in windows {
            guard let entry = entries[window], entry.slot.isShown else { continue }
            panels.syncOrigin(entry.slot)
        }
    }

    /// Moves a window's ring to follow the window to `frame` (top-left global points), for
    /// tracking a drag: no reordering, and no redrawing unless the ring's pixel alignment or
    /// display scale changes. A window without a ring is ignored.
    public func move(_ windowNumber: CGWindowID, to frame: CGRect) {
        assertMainThread()
        guard var entry = entries[windowNumber] else { return }
        var spec = entry.spec
        spec.frame = frame
        guard let geometry = RingGeometry(spec: spec, scale: panels.server.displays.scale(for: frame)) else {
            remove(windowNumber)
            onPanelsChanged?()
            return
        }
        reconcile(&entry, spec: spec, geometry: geometry)
        entries[windowNumber] = entry
        onPanelsChanged?()
    }

    /// Orders a window's ring directly below or above it again, for when the window was raised.
    public func restack(_ windowNumber: CGWindowID) {
        assertMainThread()
        guard !isHidden, let entry = entries[windowNumber] else { return }
        stack([entry.slot])
        onPanelsChanged?()
    }

    /// Takes down every ring and closes all panels, for when the overlay is disabled.
    public func removeAll() {
        assertMainThread()
        for window in Array(entries.keys) {
            remove(window)
        }
        panels.drain()
        onPanelsChanged?()
    }

    /// Hides every ring, for example while Mission Control is up.
    public func hideAll() {
        assertMainThread()
        isHidden = true
        for entry in entries.values {
            panels.hide(entry.slot)
        }
        onPanelsChanged?()
    }

    /// Shows the rings again after `hideAll()`, stacked against their targets.
    public func showAll() {
        assertMainThread()
        guard isHidden else { return }
        isHidden = false
        // The ring of a window that is not on screen comes back when its window does.
        stack(entries.values.filter(\.spec.isOnScreen).map(\.slot))
        onPanelsChanged?()
    }

    // MARK: - Internals

    /// The panel showing a window's ring, for tests.
    func panel(for windowNumber: CGWindowID) -> NSPanel? {
        entries[windowNumber]?.slot.panel
    }

    /// The content view of a window's ring, for tests.
    func ringView(for windowNumber: CGWindowID) -> RingView? {
        entries[windowNumber]?.slot.content
    }

    /// Whether a window's ring is ordered in.
    func isShown(_ windowNumber: CGWindowID) -> Bool {
        entries[windowNumber]?.slot.isShown ?? false
    }

    /// The geometry of a window's ring, for tests.
    func geometry(for windowNumber: CGWindowID) -> RingGeometry? {
        entries[windowNumber]?.geometry
    }

    private func reconcile(_ entry: inout Entry, spec: BorderSpec, geometry: RingGeometry) {
        let slot = entry.slot
        if geometry.layout != entry.geometry.layout || spec.colors != entry.spec.colors {
            panels.place(slot, topLeft: geometry.panelFrame)
            statistics.cornersDrawn += slot.content.apply(geometry.layout, colors: spec.colors)
            statistics.redrawn += 1
        } else if panels.place(slot, topLeft: geometry.panelFrame) {
            statistics.moved += 1
        }
        entry.spec = spec
        entry.geometry = geometry
    }

    private func remove(_ window: CGWindowID) {
        guard let entry = entries.removeValue(forKey: window) else { return }
        panels.give(entry.slot)
        statistics.removed += 1
    }

    private func stack(_ slots: [OverlaySlot<RingView>]) {
        statistics.ordered += panels.stack(slots)
    }

    /// Displays were added, removed, rearranged or rescaled: the flip against the primary screen
    /// and the pixel grid of each ring may have changed.
    private func displaysChanged() {
        let displays = panels.server.displays
        for (window, var entry) in entries {
            guard let geometry = RingGeometry(spec: entry.spec, scale: displays.scale(for: entry.spec.frame)) else { continue }
            reconcile(&entry, spec: entry.spec, geometry: geometry)
            entries[window] = entry
        }
        onPanelsChanged?()
    }
}
