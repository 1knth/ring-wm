import CoreGraphics
import Foundation

/// The two buttons `floating_modifier` drags with.
public enum DragButton: Hashable, Sendable {
    /// Left button: move the window.
    case left
    /// Right button: resize it.
    case right

    public init?(button: Int) {
        switch button {
        case MouseButton.left: self = .left
        case MouseButton.right: self = .right
        default: return nil
        }
    }

    public var button: Int {
        self == .left ? MouseButton.left : MouseButton.right
    }
}

/// One scroll wheel event, reduced to what matching needs.
public struct ScrollSample: Equatable, Sendable {
    /// Where the fingers are in a trackpad or Magic Mouse gesture. A wheel with notches has no phases.
    public enum Phase: Equatable, Sendable {
        case none, mayBegin, began, changed, ended, cancelled

        /// From `kCGScrollWheelEventScrollPhase`.
        public init(scrollPhase value: Int64) {
            switch value {
            case 1: self = .began
            case 2: self = .changed
            case 4: self = .ended
            case 8: self = .cancelled
            case 128: self = .mayBegin
            default: self = .none
            }
        }
    }

    /// The glide after the fingers lift.
    public enum Momentum: Equatable, Sendable {
        case none, began, changed, ended

        /// From `kCGScrollWheelEventMomentumPhase`.
        public init(momentumPhase value: Int64) {
            switch value {
            case 1: self = .began
            case 2: self = .changed
            case 3: self = .ended
            default: self = .none
            }
        }
    }

    public var location: CGPoint
    public var modifiers: Modifiers
    /// Positive scrolls up (button 4), negative down (button 5). Points when `isContinuous`, else lines.
    public var vertical: Double
    /// Positive scrolls left (button 6), negative right (button 7).
    public var horizontal: Double
    /// Pixel-precise deltas from a trackpad or Magic Mouse rather than notches of a wheel.
    public var isContinuous: Bool
    public var phase: Phase
    public var momentum: Momentum
    /// Seconds on any steady clock; only differences are used.
    public var timestamp: TimeInterval

    public init(location: CGPoint, modifiers: Modifiers = [], vertical: Double = 0, horizontal: Double = 0,
                isContinuous: Bool = false, phase: Phase = .none, momentum: Momentum = .none,
                timestamp: TimeInterval = 0) {
        self.location = location
        self.modifiers = modifiers
        self.vertical = vertical
        self.horizontal = horizontal
        self.isContinuous = isContinuous
        self.phase = phase
        self.momentum = momentum
        self.timestamp = timestamp
    }

    /// The X11 button this event presses and how far it went that way; nil when nothing moved.
    ///
    /// macOS turns a notched wheel sideways while Shift is held. X11 does not, and `Shift+button4` is
    /// what a config means, so a purely horizontal notch under Shift counts as vertical again.
    public var direction: (button: Int, distance: Double)? {
        var vertical = vertical
        var horizontal = horizontal
        if !isContinuous, modifiers.contains(.shift), vertical == 0 {
            swap(&vertical, &horizontal)
        }
        if vertical == 0, horizontal == 0 { return nil }
        if abs(vertical) >= abs(horizontal) {
            return (vertical > 0 ? MouseButton.scrollUp : MouseButton.scrollDown, abs(vertical))
        }
        return (horizontal > 0 ? MouseButton.scrollLeft : MouseButton.scrollRight, abs(horizontal))
    }
}

/// Decides, for each mouse button and scroll event, whether ring takes it: mouse bindings, the
/// `floating_modifier` drag, and presses the owner wants for itself. Pure state machine; what is under
/// the pointer comes from the `Queries` the caller passes in.
///
/// A press is tried against mouse bindings first (i3 lets a binding override the drag), then the
/// drag, then the owner. Whatever swallows a press also swallows that button's drags and its release.
public struct PointerMatcher: Sendable {
    /// The owner's answers, asked synchronously inside the tap callback. They must come from memory.
    public struct Queries {
        /// What is under this point, or nil when it is nothing mouse bindings apply to.
        public var region: (CGPoint) -> PointerRegion?
        /// Whether a `floating_modifier` press here starts a move or resize.
        public var shouldBeginDrag: (DragButton, CGPoint) -> Bool
        /// Whether the owner takes this press (or scroll step, buttons 4 to 7) for itself.
        public var shouldSwallowMouseDown: (Int, CGPoint, Modifiers) -> Bool

        public init(region: @escaping (CGPoint) -> PointerRegion? = { _ in nil },
                    shouldBeginDrag: @escaping (DragButton, CGPoint) -> Bool = { _, _ in false },
                    shouldSwallowMouseDown: @escaping (Int, CGPoint, Modifiers) -> Bool = { _, _, _ in false }) {
            self.region = region
            self.shouldBeginDrag = shouldBeginDrag
            self.shouldSwallowMouseDown = shouldSwallowMouseDown
        }
    }

    /// What became of a button press.
    public enum Press: Equatable, Sendable {
        /// Nobody wanted it; the app under the pointer gets it.
        case passed
        /// Mouse bindings matched in `region`. `fired` runs now; nil when only a `--release` binding
        /// matched, which runs when the button comes up.
        case binding(fired: MouseBinding?, region: PointerRegion)
        /// A `floating_modifier` drag began.
        case dragBegan(DragButton)
        /// The owner asked for it.
        case ownerSwallowed

        public var swallow: Bool { self != .passed }
    }

    /// What became of a drag event.
    public enum Drag: Equatable, Sendable {
        case passed
        /// Part of a swallowed press that is not a drag session.
        case swallowed
        /// The drag session moved.
        case dragMoved

        public var swallow: Bool { self != .passed }
    }

    public struct Release: Equatable, Sendable {
        public var swallow: Bool
        /// The `--release` binding to run, with the region its press was in.
        public var fired: MouseBinding?
        public var region: PointerRegion?
        /// The drag session this release ended.
        public var endedDrag: DragButton?

        public init(swallow: Bool, fired: MouseBinding? = nil, region: PointerRegion? = nil, endedDrag: DragButton? = nil) {
            self.swallow = swallow
            self.fired = fired
            self.region = region
            self.endedDrag = endedDrag
        }

        public static let passed = Release(swallow: false)
    }

    public enum ScrollTarget: Equatable, Sendable {
        case binding(MouseBinding, region: PointerRegion)
        case owner
    }

    public struct Scroll: Equatable, Sendable {
        public var swallow: Bool
        /// How many times `target` fires for this event: one per wheel notch, one per
        /// `scrollPointsPerClick` of a trackpad gesture.
        public var clicks = 0
        public var button: Int?
        public var target: ScrollTarget?

        public init(swallow: Bool, clicks: Int = 0, button: Int? = nil, target: ScrollTarget? = nil) {
            self.swallow = swallow
            self.clicks = clicks
            self.button = button
            self.target = target
        }
    }

    public private(set) var bindings: [MouseBinding] = []
    /// `floating_modifier`. Empty turns the drag off.
    public var dragModifier: Modifiers = []
    /// While true nothing new is taken. Presses already swallowed still swallow their drags and release.
    public var isSuspended = false
    /// How far a trackpad gesture travels per button press. A wheel notch scrolls about this far.
    public var scrollPointsPerClick: Double = 40
    /// The drag session in progress.
    public private(set) var drag: DragButton?

    private struct HeldButton {
        var release: MouseBinding?
        var region: PointerRegion?
        /// The modifiers may be let go before the button, until another bound press intervenes.
        var armed: Bool
        var generation: Int
    }

    private struct Gesture {
        var claimed = false
        var fingersLifted = false
        var button: Int?
        var travelled = 0.0
        var lastEvent: TimeInterval?
    }

    private var generation = 0
    private var held: [Int: HeldButton] = [:]
    private var gesture = Gesture()

    /// Smooth scrolling without phases (some mice, scroll smoothers) is one gesture while events keep coming.
    private static let phaselessGestureGap: TimeInterval = 0.25
    /// One event never fires more than this, however far a single delta jumps.
    private static let maxClicksPerEvent = 4

    public init(bindings: [MouseBinding] = []) {
        replaceBindings(bindings)
    }

    /// The buttons whose press was swallowed and whose release has not arrived.
    public var swallowedButtons: Set<Int> {
        Set(held.keys)
    }

    public mutating func replaceBindings(_ bindings: [MouseBinding]) {
        self.bindings = bindings
        generation += 1
    }

    /// Stops reporting the drag session. Its remaining events are still swallowed: the app never saw the press.
    public mutating func cancelDrag() {
        drag = nil
    }

    /// Forgets one held button, for when its release was lost (the tap was disabled while it came up).
    /// Returns the drag session that ended with it.
    @discardableResult
    public mutating func forgetButton(_ button: Int) -> DragButton? {
        guard held.removeValue(forKey: button) != nil else { return nil }
        guard let drag, drag.button == button else { return nil }
        self.drag = nil
        return drag
    }

    /// Forgets every held button and the drag. For when the tap was torn down and the releases may never come.
    public mutating func reset() {
        held.removeAll()
        drag = nil
        gesture = Gesture()
    }

    // MARK: Buttons

    public mutating func buttonDown(_ button: Int, at location: CGPoint, modifiers: Modifiers,
                                    queries: Queries) -> Press {
        guard !isSuspended else {
            held[button] = nil
            return .passed
        }
        if let (applicable, region) = applicableBindings(button, at: location, modifiers: modifiers, queries: queries) {
            for held in self.held.keys { self.held[held]?.armed = false }
            held[button] = HeldButton(release: applicable.first { $0.onRelease }, region: region, armed: true,
                                      generation: generation)
            return .binding(fired: applicable.first { !$0.onRelease }, region: region)
        }
        if drag == nil, !dragModifier.isEmpty, modifiers.isSuperset(of: dragModifier),
           let dragButton = DragButton(button: button), queries.shouldBeginDrag(dragButton, location) {
            drag = dragButton
            held[button] = HeldButton(armed: false, generation: generation)
            return .dragBegan(dragButton)
        }
        if queries.shouldSwallowMouseDown(button, location, modifiers) {
            held[button] = HeldButton(armed: false, generation: generation)
            return .ownerSwallowed
        }
        held[button] = nil
        return .passed
    }

    public func dragged(_ button: Int) -> Drag {
        guard held[button] != nil else { return .passed }
        return drag?.button == button ? .dragMoved : .swallowed
    }

    public mutating func buttonUp(_ button: Int, modifiers: Modifiers) -> Release {
        guard let press = held.removeValue(forKey: button) else { return .passed }
        var release = Release(swallow: true)
        if let drag, drag.button == button {
            release.endedDrag = drag
            self.drag = nil
        }
        if !isSuspended, press.generation == generation, let binding = press.release,
           binding.modifiers == modifiers || (press.armed && modifiers.isSubset(of: binding.modifiers)) {
            release.fired = binding
            release.region = press.region
        }
        return release
    }

    // MARK: Scroll

    public mutating func scroll(_ sample: ScrollSample, queries: Queries) -> Scroll {
        beginGestureIfNeeded(for: sample)
        defer {
            if sample.momentum == .ended {
                gesture = Gesture()
            } else if sample.phase == .ended || sample.phase == .cancelled {
                gesture.fingersLifted = true
            }
        }
        // The glide belongs to whoever had the gesture, and never presses a button itself: the
        // modifiers are usually up by then, and a flick must not run a binding a dozen more times.
        if sample.momentum != .none { return Scroll(swallow: gesture.claimed) }
        guard let (button, distance) = sample.direction else { return Scroll(swallow: gesture.claimed) }
        guard !isSuspended, let target = scrollTarget(button, sample: sample, queries: queries) else {
            return Scroll(swallow: gesture.claimed, button: button)
        }
        guard sample.isContinuous else { return Scroll(swallow: true, clicks: 1, button: button, target: target) }
        gesture.claimed = true
        if gesture.button != button {
            gesture.button = button
            gesture.travelled = 0
        }
        gesture.travelled += distance
        let whole = Int(gesture.travelled / scrollPointsPerClick)
        gesture.travelled -= Double(whole) * scrollPointsPerClick
        return Scroll(swallow: true, clicks: min(whole, Self.maxClicksPerEvent), button: button, target: target)
    }

    private mutating func beginGestureIfNeeded(for sample: ScrollSample) {
        defer { gesture.lastEvent = sample.timestamp }
        guard sample.isContinuous else {
            gesture = Gesture()
            return
        }
        guard sample.momentum == .none else { return }
        let gap = gesture.lastEvent.map { sample.timestamp - $0 > Self.phaselessGestureGap } ?? true
        if sample.phase == .began || sample.phase == .mayBegin || gesture.fingersLifted
            || (sample.phase == .none && gap) {
            gesture = Gesture()
        }
    }

    private func scrollTarget(_ button: Int, sample: ScrollSample, queries: Queries) -> ScrollTarget? {
        if let (applicable, region) = applicableBindings(button, at: sample.location, modifiers: sample.modifiers,
                                                         queries: queries) {
            return .binding(applicable[0], region: region)
        }
        // Plain scrolling is the bulk of all scroll events and nothing the owner acts on.
        if !sample.modifiers.isEmpty, queries.shouldSwallowMouseDown(button, sample.location, sample.modifiers) {
            return .owner
        }
        return nil
    }

    /// The bindings for this button and exactly these modifiers that count where the pointer is. The
    /// owner is only asked when some binding could apply at all.
    private func applicableBindings(_ button: Int, at location: CGPoint, modifiers: Modifiers,
                                    queries: Queries) -> ([MouseBinding], PointerRegion)? {
        let candidates = bindings.filter { $0.button == button && $0.modifiers == modifiers }
        guard !candidates.isEmpty, let region = queries.region(location) else { return nil }
        let applicable = candidates.filter { $0.applies(in: region) }
        return applicable.isEmpty ? nil : (applicable, region)
    }
}
