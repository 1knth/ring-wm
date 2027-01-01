import AppKit
import Carbon.HIToolbox
import CoreGraphics
import RingPrivate
import RingTrace
import Foundation

/// What the tap tells its owner, always asynchronously on the main queue, in the order it happened.
public enum InputEvent: Equatable, Sendable {
    /// A key binding fired: on its key down, on an auto-repeat, or on its key up for `--release`.
    case keyBinding(KeyBinding)
    /// A mouse binding fired, on the press or for `--release` on the release. `region` is where the
    /// press was. A scroll binding fires once per wheel notch (per `scrollPointsPerClick` on a trackpad).
    case mouseBinding(MouseBinding, location: CGPoint, region: PointerRegion)
    /// Any mouse button went down, with what became of it. Sent for every press, swallowed or not, and
    /// before the `mouseBinding` or `dragBegan` the press caused.
    case mouseDown(MouseDown)
    /// Scrolling the owner claimed through `shouldSwallowMouseDown` (only ever asked with modifiers held).
    case scroll(ScrollStep)
    /// A `floating_modifier` drag the owner claimed through `shouldBeginDrag`.
    case dragBegan(DragButton, location: CGPoint)
    /// The newest pointer location of the drag. At most one is pending at a time; a newer location
    /// replaces it, so a slow main thread sees fewer, never stale, moves.
    case dragMoved(DragButton, location: CGPoint)
    case dragEnded(DragButton, location: CGPoint)
    /// The left button came up. Sent for every left release, swallowed or not, so the owner can notice
    /// the end of a native window move or resize.
    case leftMouseUp(location: CGPoint)
    /// The pointer moved (`focus_follows_mouse`), throttled to `mouseMoveInterval`. Only while
    /// `reportsMouseMoves` is on.
    case mouseMoved(location: CGPoint)
    case trackpadSwipe(TrackpadSwipeDirection)
}

public struct MouseDown: Equatable, Sendable {
    /// The X11 number, see `MouseButton`.
    public var button: Int
    public var location: CGPoint
    public var modifiers: Modifiers
    /// 1 for a single click, 2 for the second of a double click, and so on.
    public var clickCount: Int
    public var outcome: PointerMatcher.Press

    public init(button: Int, location: CGPoint, modifiers: Modifiers, clickCount: Int, outcome: PointerMatcher.Press) {
        self.button = button
        self.location = location
        self.modifiers = modifiers
        self.clickCount = clickCount
        self.outcome = outcome
    }

    /// Whether the app under the pointer never saw it.
    public var swallowed: Bool { outcome.swallow }
}

public struct ScrollStep: Equatable, Sendable {
    /// 4 up, 5 down, 6 left, 7 right.
    public var button: Int
    /// Button presses this event is worth, at least 1.
    public var clicks: Int
    public var location: CGPoint
    public var modifiers: Modifiers

    public init(button: Int, clicks: Int, location: CGPoint, modifiers: Modifiers) {
        self.button = button
        self.clicks = clicks
        self.location = location
        self.modifiers = modifiers
    }
}

/// The keyboard and mouse tap: one active session-level event tap on the main run loop that swallows
/// what bindings and the owner claim and reports everything else the window manager needs.
///
/// Inside the tap callback it only decides: the key and pointer matchers and the owner's synchronous
/// queries (which must answer from memory) say whether an event is swallowed. Everything the owner acts
/// on is queued and delivered through `onEvent` on the main queue after the callback returned.
///
/// Events this process posted itself pass untouched: they match no binding and are not user activity.
///
/// Main thread only: configure it, start it and read it there. The callback runs there too.
public final class InputTap {
    /// Where time and the main queue come from. Tests replace it to run deliveries and timers by hand.
    public struct Environment {
        /// Seconds on a steady clock.
        public var now: () -> TimeInterval
        /// Runs work on the main queue after the current callback returned.
        public var async: (@escaping () -> Void) -> Void
        /// Runs work on the main queue after a delay in seconds.
        public var asyncAfter: (TimeInterval, @escaping () -> Void) -> Void
        /// Whether a key is physically down, to clean up after macOS disabled the tap and events were lost.
        public var isKeyDown: (CGKeyCode) -> Bool
        /// The same for a mouse button, by X11 number.
        public var isButtonDown: (Int) -> Bool
        public var gestureTouches: (CGEvent) -> [TrackpadTouchSample]?
        public var hasPressedMouseButtons: () -> Bool

        public init(now: @escaping () -> TimeInterval,
                    async: @escaping (@escaping () -> Void) -> Void,
                    asyncAfter: @escaping (TimeInterval, @escaping () -> Void) -> Void,
                    isKeyDown: @escaping (CGKeyCode) -> Bool,
                    isButtonDown: @escaping (Int) -> Bool,
                    gestureTouches: @escaping (CGEvent) -> [TrackpadTouchSample]? = Environment.extractGestureTouches,
                    hasPressedMouseButtons: @escaping () -> Bool = { NSEvent.pressedMouseButtons != 0 }) {
            self.now = now
            self.async = async
            self.asyncAfter = asyncAfter
            self.isKeyDown = isKeyDown
            self.isButtonDown = isButtonDown
            self.gestureTouches = gestureTouches
            self.hasPressedMouseButtons = hasPressedMouseButtons
        }

        public static func extractGestureTouches(_ event: CGEvent) -> [TrackpadTouchSample]? {
            var touches = [RNTouch](repeating: RNTouch(), count: 16)
            let count = rn_gesture_touches(event, &touches, touches.count)
            guard count != RNTouchesNotReported else { return nil }
            return touches.prefix(count).map { TrackpadTouchSample(id: Int($0.finger), x: $0.x, y: $0.y) }
        }

        public static var live: Environment {
            Environment(
                now: { ProcessInfo.processInfo.systemUptime },
                async: { DispatchQueue.main.async(execute: $0) },
                asyncAfter: { delay, work in
                    if delay > 0 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                    } else {
                        DispatchQueue.main.async(execute: work)
                    }
                },
                isKeyDown: { CGEventSource.keyState(.hidSystemState, key: $0) },
                isButtonDown: { number in
                    guard let quartz = MouseButton.quartzButton(for: number),
                          let button = CGMouseButton(rawValue: UInt32(quartz)) else { return false }
                    return CGEventSource.buttonState(.hidSystemState, button: button)
                })
        }
    }

    public static let gestureEventType = CGEventType(rawValue: 29)!

    /// The events the tap asks for. Modifier changes are not among them: every event carries the flags.
    public static let tappedEvents: [CGEventType] = [
        .keyDown, .keyUp,
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
        .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        .mouseMoved, .scrollWheel,
    ]

    // MARK: Owner hooks

    /// Every notification, on the main queue.
    public var onEvent: ((InputEvent) -> Void)?
    /// What is under a point, for mouse bindings. Asked inside the callback, only when a binding for the
    /// button and modifiers exists. Nil means nothing bindings apply to.
    public var pointerRegion: (CGPoint) -> PointerRegion? = { _ in nil }
    /// Whether a `floating_modifier` press at this point starts a move (left) or resize (right) drag.
    /// Asked inside the callback.
    public var shouldBeginDrag: (DragButton, CGPoint) -> Bool = { _, _ in false }
    /// Whether the owner takes this press for itself, or this scroll (buttons 4 to 7, only asked with
    /// modifiers held). Asked inside the callback, after mouse bindings and the drag passed on it.
    public var shouldSwallowMouseDown: (Int, CGPoint, Modifiers) -> Bool = { _, _, _ in false }
    public var onGestureTapFailed: (() -> Void)?
    public var shouldReenable: (() -> Bool)? {
        get { tap.shouldReenable }
        set {
            tap.shouldReenable = newValue
            gestureTap.shouldReenable = newValue
        }
    }

    public var allowedPointerRects: [CGRect] {
        get { tap.allowedPointerRects }
        set { tap.allowedPointerRects = newValue }
    }

    // MARK: Configuration

    /// While true no binding matches, no drag begins and the owner is not asked: every new event passes
    /// through, but the tap stays installed. Keys and buttons already swallowed stay swallowed to their release.
    public var isSuspended: Bool {
        get { keys.isSuspended }
        set {
            keys.isSuspended = newValue
            pointer.isSuspended = newValue
            if newValue { trackpadSwipe.reset() }
            syncGestureTap()
        }
    }

    public var trackpadSwipeFingers: Int {
        get { trackpadSwipe.fingers }
        set {
            trackpadSwipe.fingers = newValue
            trackpadSwipe.reset()
            reportedGestureTapFailure = false
            syncGestureTap()
        }
    }

    public var trackpadSwipeNatural: Bool {
        get { trackpadSwipe.natural }
        set {
            trackpadSwipe.natural = newValue
            trackpadSwipe.reset()
        }
    }

    /// `floating_modifier`. Empty turns the drag off.
    public var dragModifier: Modifiers {
        get { pointer.dragModifier }
        set { pointer.dragModifier = newValue }
    }

    /// `focus_follows_mouse`: report pointer moves. Off drops any move not delivered yet.
    public var reportsMouseMoves = false {
        didSet {
            guard !reportsMouseMoves else { return }
            throttle.reset()
            moveFlushToken &+= 1
        }
    }

    /// The shortest time between two `mouseMoved` notifications, in seconds. 50 ms unless set.
    public var mouseMoveInterval: TimeInterval {
        get { throttle.interval }
        set { throttle.interval = max(0, newValue) }
    }

    /// How far a trackpad scroll travels per scroll button press.
    public var scrollPointsPerClick: Double {
        get { pointer.scrollPointsPerClick }
        set { pointer.scrollPointsPerClick = max(1, newValue) }
    }

    public let mode: EventTap.Mode

    // MARK: State

    public private(set) var bindings = BindingSet.empty
    public private(set) var activity = UserActivity()
    /// The `floating_modifier` drag in progress.
    public var activeDrag: DragButton? { pointer.drag }
    /// Keys whose down was swallowed and whose up has not come.
    public var swallowedKeys: Set<CGKeyCode> { keys.swallowedKeys }
    /// Buttons whose press was swallowed and whose release has not come.
    public var swallowedButtons: Set<Int> { pointer.swallowedButtons }

    private let environment: Environment
    private var keys = KeyMatcher()
    private var pointer = PointerMatcher()
    private var pressedButtons: Set<Int> = []
    private var trackpadSwipe = TrackpadSwipeRecognizer(fingers: 0)
    private var reportedGestureTapFailure = false
    private var throttle = MoveThrottle(interval: 0.05)
    private var moveFlushToken = 0
    private var lastLocation = CGPoint.zero
    private var outbox: [InputEvent] = []
    /// Where the `dragMoved` waiting in `outbox` is, so a newer location replaces it.
    private var pendingDragMove: Int?
    private var drainScheduled = false
    private let ownProcessID = Int64(getpid())
    let tap: EventTap
    let gestureTap: EventTap

    /// Lets the tap's handler reach the `InputTap` without keeping it alive.
    private final class Relay {
        weak var target: InputTap?
    }

    /// `mode` is `.active` for the window manager; `.listenOnly` sees the same events and reports the
    /// same notifications but cannot swallow anything (diagnostics, tests).
    public init(mode: EventTap.Mode = .active, environment: Environment = .live) {
        let relay = Relay()
        self.mode = mode
        self.environment = environment
        tap = EventTap(mode: mode, events: Self.tappedEvents) { type, event in
            relay.target?.handle(type, event) ?? false
        }
        gestureTap = EventTap(mode: .listenOnly, events: [Self.gestureEventType]) { type, event in
            relay.target?.handleGestureTap(type, event)
            return false
        }
        tap.onStopped = {
            relay.target?.stop()
        }
        gestureTap.onStopped = {
            relay.target?.trackpadSwipe.reset()
        }
        relay.target = self
    }

    deinit {
        tap.stop()
        gestureTap.stop()
    }

    // MARK: Lifecycle

    public var isRunning: Bool { tap.isRunning }
    public var isEnabled: Bool { tap.isEnabled }
    public var isGestureTapRunning: Bool { gestureTap.isEnabled }

    private var wantsGestureTap: Bool {
        tap.isRunning && trackpadSwipe.fingers > 0 && !isSuspended
    }

    private func syncGestureTap(retryFailed: Bool = true) {
        guard wantsGestureTap else {
            gestureTap.stop()
            reportedGestureTapFailure = false
            return
        }
        if gestureTap.isRunning, !gestureTap.isEnabled {
            gestureTap.stop()
            trackpadSwipe.reset()
        }
        guard !gestureTap.isRunning, retryFailed || !reportedGestureTapFailure else { return }
        if gestureTap.start() {
            reportedGestureTapFailure = false
        } else if !reportedGestureTapFailure {
            reportedGestureTapFailure = true
            onGestureTapFailed?()
        }
    }

    public func checkGestureTap() {
        syncGestureTap(retryFailed: false)
    }

    public func resetTrackpadSwipe() {
        trackpadSwipe.reset()
        reportedGestureTapFailure = false
        if gestureTap.isRunning {
            gestureTap.stop()
        }
        syncGestureTap()
    }

    /// Installs the tap on the main run loop. False when macOS refused (no Accessibility permission
    /// yet); call again later. True when it is already running.
    @discardableResult
    public func start() -> Bool {
        guard tap.start() else { return false }
        syncGestureTap()
        return true
    }

    /// Removes the tap. Held keys and buttons are forgotten, since their releases will not be seen, and a
    /// drag in progress is reported ended where the pointer was last seen.
    public func stop() {
        tap.stop()
        gestureTap.stop()
        reportedGestureTapFailure = false
        if let drag = pointer.drag { post(.dragEnded(drag, location: lastLocation)) }
        keys.reset()
        pointer.reset()
        pressedButtons.removeAll()
        trackpadSwipe.reset()
        throttle.reset()
        moveFlushToken &+= 1
    }

    // MARK: Control

    /// Installs the bindings of one mode in one step (mode switch, config reload). Keys and buttons held
    /// now stay swallowed until released but fire nothing from either set.
    public func setBindings(_ set: BindingSet) {
        bindings = set
        keys.replaceBindings(set.keys)
        pointer.replaceBindings(set.mouse)
    }

    /// Stops reporting the drag in progress, without `dragEnded`. Its remaining events are still
    /// swallowed: the app never saw the press.
    public func cancelDrag() {
        pointer.cancelDrag()
    }

    /// Whether Command-Tab was pressed within the last `window` seconds.
    public func commandTabHappened(within window: TimeInterval) -> Bool {
        activity.commandTab(within: window, of: environment.now())
    }

    /// Whether any key or mouse button went down within the last `window` seconds.
    public func userInputHappened(within window: TimeInterval) -> Bool {
        activity.input(within: window, of: environment.now())
    }

    /// Key events do not reach the tap while this is on, so key bindings are quiet. Asks the system now.
    public var isSecureInputEnabled: Bool {
        SecureInput.isEnabled
    }

    // MARK: The callback

    /// Decides one event: true swallows it. This is the tap callback's whole body; tests call it with
    /// events they built and never posted.
    @discardableResult
    public func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let isTapNotice = type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
        if !isTapNotice, event.getIntegerValueField(.eventSourceUnixProcessID) == ownProcessID { return false }
        let now = environment.now()
        switch DecodedEvent(type: type, event: event, timestamp: now) {
        case .key(let keyCode, let isDown, let isRepeat, let modifiers):
            let swallow = key(keyCode, isDown: isDown, isRepeat: isRepeat, modifiers: modifiers, at: now)
            if swallow, isDown, Trace.isOn {
                Trace.begin("key", eventTime: event.timestamp)
                Trace.mark("tap")
            }
            return swallow
        case .button(let button, true, let location, let modifiers, let clickCount):
            return buttonDown(button, at: location, modifiers: modifiers, clickCount: clickCount, time: now)
        case .button(let button, false, let location, let modifiers, _):
            return buttonUp(button, at: location, modifiers: modifiers)
        case .dragged(let button, let location, _):
            lastLocation = location
            pressedButtons.insert(button)
            trackpadSwipe.cancelActiveGesture()
            switch pointer.dragged(button) {
            case .passed:
                return false
            case .swallowed:
                return true
            case .dragMoved:
                if let drag = pointer.drag { post(.dragMoved(drag, location: location)) }
                return true
            }
        case .moved(let location, _):
            lastLocation = location
            if !pressedButtons.isEmpty, !environment.hasPressedMouseButtons() {
                pressedButtons.removeAll()
            }
            if reportsMouseMoves { recordMove(location, at: now) }
            return false
        case .scroll(let sample):
            return scroll(sample)
        case .tapDisabled:
            recoverLostEvents()
            return false
        case .flagsChanged, .other:
            return false
        }
    }

    private func key(_ keyCode: CGKeyCode, isDown: Bool, isRepeat: Bool, modifiers: Modifiers, at now: TimeInterval) -> Bool {
        let decision: KeyMatcher.Decision
        if isDown {
            activity.lastKeyDown = now
            if keyCode == CGKeyCode(kVK_Tab), modifiers.contains(.command) { activity.lastCommandTab = now }
            decision = keys.keyDown(keyCode, modifiers: modifiers, isRepeat: isRepeat)
        } else {
            decision = keys.keyUp(keyCode, modifiers: modifiers)
        }
        if let fired = decision.fired { post(.keyBinding(fired)) }
        return decision.swallow
    }

    private func buttonDown(_ button: Int, at location: CGPoint, modifiers: Modifiers, clickCount: Int,
                            time: TimeInterval) -> Bool {
        activity.lastMouseDown = time
        lastLocation = location
        pressedButtons.insert(button)
        trackpadSwipe.cancelActiveGesture()
        // A press of a button ring still thinks is held means its release was lost.
        if let stale = pointer.forgetButton(button) { post(.dragEnded(stale, location: location)) }
        let press = pointer.buttonDown(button, at: location, modifiers: modifiers, queries: queries)
        post(.mouseDown(MouseDown(button: button, location: location, modifiers: modifiers,
                                  clickCount: clickCount, outcome: press)))
        switch press {
        case .binding(let fired?, let region):
            post(.mouseBinding(fired, location: location, region: region))
        case .dragBegan(let drag):
            post(.dragBegan(drag, location: location))
        case .binding(nil, _), .ownerSwallowed, .passed:
            break
        }
        return press.swallow
    }

    private func buttonUp(_ button: Int, at location: CGPoint, modifiers: Modifiers) -> Bool {
        lastLocation = location
        pressedButtons.remove(button)
        let release = pointer.buttonUp(button, modifiers: modifiers)
        if let drag = release.endedDrag { post(.dragEnded(drag, location: location)) }
        if let fired = release.fired, let region = release.region {
            post(.mouseBinding(fired, location: location, region: region))
        }
        if button == MouseButton.left { post(.leftMouseUp(location: location)) }
        return release.swallow
    }

    private func scroll(_ sample: ScrollSample) -> Bool {
        lastLocation = sample.location
        let result = pointer.scroll(sample, queries: queries)
        if result.clicks > 0, let button = result.button, let target = result.target {
            switch target {
            case .binding(let binding, let region):
                for _ in 0..<result.clicks {
                    post(.mouseBinding(binding, location: sample.location, region: region))
                }
            case .owner:
                post(.scroll(ScrollStep(button: button, clicks: result.clicks, location: sample.location,
                                        modifiers: sample.modifiers)))
            }
        }
        return result.swallow
    }

    private var queries: PointerMatcher.Queries {
        PointerMatcher.Queries(region: pointerRegion, shouldBeginDrag: shouldBeginDrag,
                               shouldSwallowMouseDown: shouldSwallowMouseDown)
    }

    func handleGestureTap(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            trackpadSwipe.reset()
            return
        }
        guard type == Self.gestureEventType,
              event.getIntegerValueField(.eventSourceUnixProcessID) != ownProcessID,
              trackpadSwipe.fingers > 0, !isSuspended,
              let touches = environment.gestureTouches(event) else { return }
        let buttonsPressed = environment.hasPressedMouseButtons()
            || !pressedButtons.isEmpty
            || activeDrag != nil
            || !swallowedButtons.isEmpty
        if let direction = trackpadSwipe.process(touches: touches, now: environment.now(), buttonsPressed: buttonsPressed) {
            post(.trackpadSwipe(direction))
        }
    }

    /// macOS disabled the tap for a moment, so ups and releases may have gone by unseen: drop whatever
    /// is no longer physically held, so it does not stay swallowed or keep a drag open.
    private func recoverLostEvents() {
        trackpadSwipe.reset()
        pressedButtons = pressedButtons.filter { environment.isButtonDown($0) }
        for keyCode in keys.swallowedKeys where !environment.isKeyDown(keyCode) {
            keys.forgetKey(keyCode)
        }
        for button in pointer.swallowedButtons where !environment.isButtonDown(button) {
            if let drag = pointer.forgetButton(button) { post(.dragEnded(drag, location: lastLocation)) }
        }
    }

    // MARK: Delivery

    private func recordMove(_ location: CGPoint, at now: TimeInterval) {
        guard let delay = throttle.record(location, at: now) else { return }
        let token = moveFlushToken
        environment.asyncAfter(delay) { [weak self] in
            guard let self, token == self.moveFlushToken else { return }
            if let location = self.throttle.flush(at: self.environment.now()) {
                self.post(.mouseMoved(location: location))
            }
        }
    }

    private func post(_ event: InputEvent) {
        switch event {
        case .dragMoved:
            if let index = pendingDragMove {
                outbox[index] = event
                return
            }
            pendingDragMove = outbox.count
        case .dragBegan, .dragEnded:
            // A move must never be merged across the start or end of a drag.
            pendingDragMove = nil
        default:
            break
        }
        outbox.append(event)
        guard !drainScheduled else { return }
        drainScheduled = true
        environment.async { [weak self] in self?.drain() }
    }

    private func drain() {
        drainScheduled = false
        let events = outbox
        outbox.removeAll()
        pendingDragMove = nil
        for event in events {
            if case .mouseMoved = event, !reportsMouseMoves { continue }
            onEvent?(event)
        }
    }
}
