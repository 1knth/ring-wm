import AppKit
@preconcurrency import ApplicationServices

/// One app, as seen through Accessibility.
///
/// Every Accessibility call is a synchronous message to the app, answered on its main thread: late when the app
/// is busy, never when it hangs. So each `AXApplication` has a worker, a serial queue on which all calls to its
/// app run, each bounded by `AXConfiguration.messagingTimeout`. A hung app stalls its own worker and nothing else.
///
/// Requests can be made from any thread and return at once. Completions and events arrive on the main queue.
/// Coordinates are global points with a top-left origin, as Accessibility uses them.
///
/// Get one from `AXRegistry.application(for:)`.
public final class AXApplication: @unchecked Sendable {
    public typealias Completion<Value> = @MainActor (Result<Value, AXFailure>) -> Void

    public let pid: pid_t

    enum Phase {
        case running
        /// Stopped by the registry: nothing more is sent to the app and no callback is made.
        case stopped
        /// The process exited: every request fails with `.applicationTerminated`.
        case terminated
    }

    let configuration: AXConfiguration
    let calls: AXCalls
    let queue: DispatchQueue
    /// The application element.
    let application: AXUIElement
    /// Hands an event to the registry, on the main thread. Nil for an application that was stopped at birth.
    let emit: (@MainActor (AXEvent) -> Void)?
    let assistiveTechnologyIsRunning: @Sendable () -> Bool

    // Shared by callers, the worker and the main thread. Guarded by `lock`, which is never held across a call
    // to the app.
    let lock = NSLock()
    var phase = Phase.running
    /// Window elements by window id, and back. An element's window never changes, but a window's element can.
    var elements: [CGWindowID: AXUIElement] = [:]
    var windowIDs: [AXUIElement: CGWindowID] = [:]
    /// The element that carries each described window's notifications, or will once the observer is up.
    var tracked: [CGWindowID: AXUIElement] = [:]
    var writes = PendingWrites<Completion<AXFrameResult>>()
    var drainScheduled = false
    var pendingUrgentWork = 0
    var pendingTracks: [(CGWindowID, AXUIElement)] = []
    var pendingRemovals: [(AXObserver, AXUIElement)] = []
    var housekeepingScheduled = false
    var counters = AXStatistics()
    /// Set on the worker once every application notification is registered; cleared by `stop` and `terminate`.
    var observer: AXObserver?
    var routeToken: UInt = 0

    // Used on the worker only.
    /// When the app last failed to answer in time. Requests made before this fail without being sent.
    var unansweredAt: UInt64 = 0
    /// When the last sweep that tried every element id ended.
    var lastFullSweepAt: UInt64?
    /// Enhanced User Interface was on, is off for frame writes, and has to be turned on again.
    var owesEnhancedUI = false
    var enhancedUICheckedInBurst = false
    var enhancedUIRetryScheduled = false
    var enhancedUIRestoreWork: DispatchWorkItem?
    /// An observer that is being registered, kept between attempts.
    var candidateObserver: AXObserver?
    var isRegisteringObserver = false

    // Used on the main thread only.
    var sequencer = EventSequencer<AXEvent>()

    init(
        pid: pid_t, configuration: AXConfiguration, stopped: Bool = false,
        emit: (@MainActor (AXEvent) -> Void)?
    ) {
        self.pid = pid
        self.configuration = configuration
        self.emit = emit
        assistiveTechnologyIsRunning = configuration.assistiveTechnologyIsRunning ?? {
            AssistiveTechnology.shared.isRunning
        }
        calls = AXCalls(timeout: Float(configuration.messagingTimeout))
        queue = DispatchQueue(label: "ring.ax.\(pid)", qos: .userInteractive)
        application = AXUIElementCreateApplication(pid)
        calls.prepare(application)
        guard !stopped else {
            phase = .stopped
            return
        }
        routeToken = ObserverRoutes.shared.add(self)
        queue.async { [self] in startObserving() }
    }

    deinit {
        ObserverRoutes.shared.remove(routeToken)
    }

    /// What this worker has done so far.
    public var statistics: AXStatistics {
        lock.withLock { counters }
    }

    /// Whether the app's notifications are registered. `AXEvent.Kind.observingStarted` announces the moment it
    /// becomes true.
    public var isObserving: Bool {
        lock.withLock { observer != nil }
    }

    // MARK: Windows

    /// Every window the app reports: its window list, plus its main and focused window when the list leaves
    /// them out, as Electron apps can. Windows on Spaces that are not on screen are not in it. Each window listed
    /// is tracked: its notifications are delivered from now on.
    public func listWindows(completion: @escaping Completion<[AXWindowFacts]>) {
        submit(completion) { [self] in try listedWindows() }
    }

    /// What the app says about one window, which is tracked from now on. Reaches windows on Spaces that are not
    /// on screen too, when the app has handed their element out before.
    public func describeWindow(_ window: CGWindowID, completion: @escaping Completion<AXWindowFacts>) {
        describeWindows([window]) { results in
            completion(results[window] ?? .failure(.windowNotFound))
        }
    }

    /// `describeWindow` for several windows at once. Those that have to be searched for are searched for
    /// together, which matters for windows on other Spaces: finding them is slow, and one pass finds them all.
    public func describeWindows(
        _ windows: [CGWindowID],
        completion: @escaping @MainActor ([CGWindowID: Result<AXWindowFacts, AXFailure>]) -> Void
    ) {
        let requestedAt = uptimeNanoseconds()
        queue.async { [self] in
            var results: [CGWindowID: Result<AXWindowFacts, AXFailure>] = [:]
            switch lock.withLock({ phase }) {
            case .stopped: return
            case .terminated:
                for window in windows { results[window] = .failure(.applicationTerminated) }
            case .running:
                let unknown = lock.withLock { Set(windows.filter { elements[$0] == nil }) }
                let named = attempt(requestedAt: requestedAt) {
                    if !unknown.isEmpty { try self.locate(unknown) }
                    return try self.mainAndFocusedWindow()
                }
                for window in windows {
                    results[window] = named.flatMap { named in
                        self.attempt(requestedAt: requestedAt) {
                            try self.withElement(window, alreadyLocated: true) { element in
                                let facts = try self.describe(window, element, main: named.main, focused: named.focused)
                                self.track(window, element)
                                return facts
                            }
                        }
                    }
                }
            }
            deliver { completion(results) }
        }
    }

    public func describeWindowsForWM(
        _ windows: [CGWindowID],
        checkFullScreenButton: Bool = true,
        completion: @escaping @MainActor ([CGWindowID: Result<AXWindowFacts, AXFailure>]) -> Void
    ) {
        let requestedAt = uptimeNanoseconds()
        lock.withLock { pendingUrgentWork += 1 }
        queue.async { [self] in
            defer {
                let runHousekeeping = lock.withLock { () -> Bool in
                    pendingUrgentWork -= 1
                    return pendingUrgentWork == 0 && writes.isEmpty && (!pendingTracks.isEmpty || !pendingRemovals.isEmpty)
                }
                if runHousekeeping { scheduleHousekeeping() }
            }
            var results: [CGWindowID: Result<AXWindowFacts, AXFailure>] = [:]
            var toTrack: [(CGWindowID, AXUIElement)] = []
            switch lock.withLock({ phase }) {
            case .stopped: return
            case .terminated:
                for window in windows { results[window] = .failure(.applicationTerminated) }
            case .running:
                let unknown = lock.withLock { Set(windows.filter { elements[$0] == nil }) }
                let located = attempt(requestedAt: requestedAt) {
                    if !unknown.isEmpty { try self.locate(unknown) }
                }
                for window in windows {
                    results[window] = located.flatMap { _ in
                        self.attempt(requestedAt: requestedAt) {
                            try self.withElement(window, alreadyLocated: true) { element in
                                let facts = try self.describeForWM(window, element, checkFullScreenButton: checkFullScreenButton)
                                toTrack.append((window, element))
                                return facts
                            }
                        }
                    }
                }
            }
            deliver { completion(results) }
            if !toTrack.isEmpty {
                enqueueHousekeepingTracks(toTrack)
            }
        }
    }

    /// The window the app would give the keyboard to. Nil when it has none.
    public func focusedWindow(completion: @escaping Completion<CGWindowID?>) {
        submit(completion) { [self] in try windowID(named: kAXFocusedWindowAttribute) }
    }

    /// The app's main window. Nil when it has none.
    public func mainWindow(completion: @escaping Completion<CGWindowID?>) {
        submit(completion) { [self] in try windowID(named: kAXMainWindowAttribute) }
    }

    /// The window's title alone, for when a title change is reported: one message instead of the dozen a
    /// full description takes.
    public func title(of window: CGWindowID, completion: @escaping Completion<String>) {
        submit(completion) { [self] in
            try withElement(window) { try calls.value($0, kAXTitleAttribute) as? String ?? "" }
        }
    }

    /// How many tabs the window's native tab bar shows, 0 when it has no tab bar. Every window of a native
    /// tab group reports the group's tabs, so a count of two or more says the window is one tab among others.
    public func tabCount(of window: CGWindowID, completion: @escaping Completion<Int>) {
        submit(completion) { [self] in
            try withElement(window) { element in
                for child in try calls.elements(element, kAXChildrenAttribute) {
                    guard (try calls.value(child, kAXRoleAttribute) as? String) == "AXTabGroup" else { continue }
                    return try calls.elements(child, kAXTabsAttribute).count
                }
                return 0
            }
        }
    }

    /// Drops what is cached for a window that is gone: its element and its notifications, after the requests
    /// already made, and a frame or position write still waiting for it, which fails with `.windowNotFound`.
    public func forgetWindow(_ window: CGWindowID) {
        let dropped = lock.withLock { phase == .running ? writes.take(window)?.completion : nil }
        if let dropped {
            deliver { dropped(.failure(.windowNotFound)) }
        }
        queue.async { [self] in
            let (observed, observer) = lock.withLock { () -> (AXUIElement?, AXObserver?) in
                elements[window] = nil
                windowIDs = windowIDs.filter { $0.value != window }
                pendingTracks.removeAll { $0.0 == window }
                return (tracked.removeValue(forKey: window), self.observer)
            }
            guard let observed, let observer, lock.withLock({ phase == .running }) else { return }
            enqueueHousekeepingRemoval(observer, observed)
        }
    }

    // MARK: Frames

    public func setFrame(_ frame: CGRect, of window: CGWindowID, currentFrame: CGRect? = nil,
                         completion: Completion<AXFrameResult>? = nil) {
        enqueue(.frame(frame, current: currentFrame), for: window, completion)
    }

    /// Moves a window without touching its size. Coalesced with `setFrame`: the newest request for a window
    /// wins, whichever kind it is.
    public func setPosition(_ origin: CGPoint, of window: CGWindowID, completion: Completion<AXFrameResult>? = nil) {
        enqueue(.position(origin), for: window, completion)
    }

    public func glide(_ origin: CGPoint, of window: CGWindowID) {
        enqueue(.glide(origin), for: window, nil)
    }

    // MARK: Window actions

    /// Brings the window to the front of its app's windows. Does not activate the app.
    public func raise(_ window: CGWindowID, completion: Completion<Void>? = nil) {
        submit(completion) { [self] in
            try withElement(window) { try accepted(calls.perform($0, kAXRaiseAction)) }
        }
    }

    /// Makes the window its app's main and focused window, so it has the keyboard when the app is active.
    /// Does not activate the app. Fails only when the app accepts neither.
    public func makeMainAndFocused(_ window: CGWindowID, completion: Completion<Void>? = nil) {
        submit(completion) { [self] in
            try withElement(window) { element in
                let main = try calls.set(element, kAXMainAttribute, kCFBooleanTrue)
                let focused = try calls.set(element, kAXFocusedAttribute, kCFBooleanTrue)
                if main != .success { try accepted(focused) }
            }
        }
    }

    /// Presses the window's close button. Fails with `.noCloseButton` when it has none or the one it has is
    /// disabled. The app may still keep the window open, to ask about unsaved changes for one.
    public func close(_ window: CGWindowID, completion: Completion<Void>? = nil) {
        submit(completion) { [self] in
            try withElement(window) { element in
                guard let button = try calls.element(element, kAXCloseButtonAttribute) else { throw Fault.noCloseButton }
                do {
                    guard (try calls.value(button, kAXEnabledAttribute) as? Bool) != false else {
                        throw Fault.noCloseButton
                    }
                    try accepted(calls.perform(button, kAXPressAction))
                } catch Fault.invalidElement {
                    // The button went away under us; the window element itself may be fine.
                    throw Fault.noCloseButton
                }
            }
        }
    }

    public func setMinimized(_ minimized: Bool, of window: CGWindowID, completion: Completion<Void>? = nil) {
        set(kAXMinimizedAttribute, to: minimized, of: window, completion)
    }

    /// Enters or leaves native full screen, where the window gets a Space of its own.
    public func setNativeFullscreen(_ fullscreen: Bool, of window: CGWindowID, completion: Completion<Void>? = nil) {
        set(AXAttribute.fullScreen, to: fullscreen, of: window, completion)
    }

    // MARK: Application actions

    /// Hides the app or, with `false`, shows it again without activating it.
    public func setHidden(_ hidden: Bool, completion: Completion<Void>? = nil) {
        submit(completion) { [self] in
            try accepted(calls.set(application, kAXHiddenAttribute, hidden ? kCFBooleanTrue : kCFBooleanFalse))
        }
    }

    /// Registers for the app's notifications again after `.observingFailed`. Does nothing while they are
    /// registered or being registered.
    public func retryObserving() {
        queue.async { [self] in startObserving() }
    }

    // MARK: Lifecycle, driven by the registry

    /// Ends all work for the app: nothing more is sent to it, except removing the notifications it was asked
    /// for, and no completion or event is delivered, not even for requests already made. Called on the main
    /// thread, that holds from the moment this returns.
    @MainActor func stop() {
        let (wasStopped, observer, observed) = lock.withLock { () -> (Bool, AXObserver?, [AXUIElement]) in
            guard phase != .stopped else { return (true, nil, []) }
            phase = .stopped
            _ = writes.takeAll()
            pendingTracks.removeAll()
            pendingRemovals.removeAll()
            defer { self.observer = nil }
            return (false, self.observer, Array(tracked.values))
        }
        guard !wasStopped else { return }
        sequencer.removeAll()
        if let observer { detach(observer) }
        queue.async { [self] in retire(observer, observed) }
    }

    /// The process is gone. Requests waiting or still to come fail with `.applicationTerminated`, and no event
    /// is delivered from now on.
    @MainActor func terminate() {
        let (observer, pending) = lock.withLock { () -> (AXObserver?, [Completion<AXFrameResult>]) in
            guard phase == .running else { return (nil, []) }
            phase = .terminated
            pendingTracks.removeAll()
            pendingRemovals.removeAll()
            defer { self.observer = nil }
            return (self.observer, writes.takeAll().compactMap(\.entry.completion))
        }
        sequencer.removeAll()
        if let observer { detach(observer) }
        for completion in pending {
            deliver { completion(.failure(.applicationTerminated)) }
        }
    }

    // MARK: Request plumbing

    /// Runs `work` on the worker and hands its result to `completion` on the main queue.
    func submit<Value>(_ completion: Completion<Value>?, _ work: @escaping () throws -> Value) {
        let requestedAt = uptimeNanoseconds()
        queue.async { [self] in
            let result: Result<Value, AXFailure>
            switch lock.withLock({ phase }) {
            case .stopped: return
            case .terminated: result = .failure(.applicationTerminated)
            case .running: result = attempt(requestedAt: requestedAt, work)
            }
            if let completion {
                deliver { completion(result) }
            }
        }
    }

    /// Runs one request's calls to the app. On the worker.
    ///
    /// A request made before the app last timed out is not sent: it waited behind the call that timed out, the
    /// app has most likely not recovered, and trying would cost another full timeout for each request in line.
    /// The caller hears `.cannotComplete` and can ask again; that request is sent.
    func attempt<Value>(requestedAt: UInt64, _ work: () throws -> Value) -> Result<Value, AXFailure> {
        guard requestedAt > unansweredAt else { return .failure(.cannotComplete) }
        let startedAt = uptimeNanoseconds()
        do {
            return .success(try work())
        } catch Fault.cannotComplete {
            noteUnanswered(since: startedAt)
            return .failure(.cannotComplete)
        } catch let fault as Fault {
            return .failure(fault.failure)
        } catch {
            return .failure(.accessibility(code: AXError.failure.rawValue))
        }
    }

    /// Records that the app did not answer, if the failed call waited long enough to have timed out. An app
    /// with no Accessibility connection at all fails at once, and that says nothing about requests in line.
    func noteUnanswered(since startedAt: UInt64) {
        let now = uptimeNanoseconds()
        if now - startedAt >= nanoseconds(configuration.messagingTimeout * 0.5) {
            unansweredAt = now
        }
    }

    /// Calls back on the main queue, unless the worker has been stopped by then.
    func deliver(_ callback: @escaping @MainActor () -> Void) {
        onMain { [self] in
            guard lock.withLock({ phase != .stopped }) else { return }
            callback()
        }
    }

    /// Turns an app's refusal of a write or an action into a failure.
    func accepted(_ error: AXError) throws {
        if error != .success { throw Fault.refused(error.rawValue) }
    }

    private func set(_ attribute: String, to value: Bool, of window: CGWindowID, _ completion: Completion<Void>?) {
        submit(completion) { [self] in
            try withElement(window) { try accepted(calls.set($0, attribute, value ? kCFBooleanTrue : kCFBooleanFalse)) }
        }
    }
}

/// Attribute names the SDK has no constant for.
enum AXAttribute {
    static let fullScreen = "AXFullScreen"
    static let enhancedUserInterface = "AXEnhancedUserInterface"
}
