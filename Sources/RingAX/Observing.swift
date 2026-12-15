@preconcurrency import ApplicationServices
import Foundation

/// Notifications registered on the application element.
let applicationNotifications: [(name: String, kind: AXEvent.Kind)] = [
    (kAXFocusedWindowChangedNotification, .focusedWindowChanged),
    (kAXMainWindowChangedNotification, .mainWindowChanged),
    (kAXWindowCreatedNotification, .windowCreated),
    (kAXApplicationActivatedNotification, .applicationActivated),
    (kAXApplicationDeactivatedNotification, .applicationDeactivated),
    (kAXApplicationHiddenNotification, .applicationHidden),
    (kAXApplicationShownNotification, .applicationShown),
]

/// Notifications registered on each tracked window.
let windowNotifications: [(name: String, kind: AXEvent.Kind)] = [
    (kAXTitleChangedNotification, .titleChanged),
    (kAXWindowMiniaturizedNotification, .windowMiniaturized),
    (kAXWindowDeminiaturizedNotification, .windowDeminiaturized),
    (kAXUIElementDestroyedNotification, .windowDestroyed),
    (kAXWindowMovedNotification, .windowMoved),
    (kAXWindowResizedNotification, .windowResized),
]

private let notificationKinds: [String: AXEvent.Kind] = Dictionary(
    uniqueKeysWithValues: (applicationNotifications + windowNotifications).map { ($0.name, $0.kind) })

/// Maps the number an `AXObserver` callback carries to the application it is for, held weakly, so a callback
/// that arrives after the application is gone finds nothing rather than a dangling pointer.
final class ObserverRoutes: @unchecked Sendable {
    static let shared = ObserverRoutes()

    private struct Route {
        weak var application: AXApplication?
    }

    private let lock = NSLock()
    private var routes: [UInt: Route] = [:]
    private var next: UInt = 1

    func add(_ application: AXApplication) -> UInt {
        lock.withLock {
            let token = next
            next += 1
            routes[token] = Route(application: application)
            return token
        }
    }

    func remove(_ token: UInt) {
        lock.withLock { _ = routes.removeValue(forKey: token) }
    }

    func application(for token: UInt) -> AXApplication? {
        lock.withLock { routes[token]?.application }
    }
}

/// Every observer's callback. Runs on the main thread: observers' run loop sources are attached to the main
/// run loop.
private func observerCallback(
    _ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?
) {
    guard let application = ObserverRoutes.shared.application(for: UInt(bitPattern: refcon)) else { return }
    MainActor.assumeIsolated {
        application.received(notification as String, from: element)
    }
}

/// An app's answer to a registration that is worth asking again: it is still launching, or busy.
private struct NotReady: Error {}

extension AXApplication {
    private var refcon: UnsafeMutableRawPointer? {
        UnsafeMutableRawPointer(bitPattern: routeToken)
    }

    // MARK: Registration, on the worker

    /// Registers for the app's notifications, retrying with backoff while the app does not answer.
    func startObserving() {
        let shouldDefer = lock.withLock { phase == .running && (pendingUrgentWork > 0 || !writes.isEmpty) }
        if shouldDefer {
            queue.async { [self] in startObserving() }
            return
        }
        guard !isRegisteringObserver, lock.withLock({ phase == .running && observer == nil }) else { return }
        isRegisteringObserver = true
        registerObserver(attempt: 0, deadline: uptimeNanoseconds() + nanoseconds(configuration.observerRetryWindow))
    }

    private func registerObserver(attempt: Int, deadline: UInt64) {
        guard lock.withLock({ phase == .running }) else {
            isRegisteringObserver = false
            candidateObserver = nil
            return
        }
        do {
            let observer = try candidateObserver ?? makeObserver()
            candidateObserver = observer
            for notification in applicationNotifications {
                try add(notification.name, on: application, to: observer)
            }
            candidateObserver = nil
            isRegisteringObserver = false
            // From here on, windows described are registered as they are tracked; those tracked before now are
            // registered here. Stopped meanwhile, the observer is dropped instead, which ends its registrations.
            let waiting = lock.withLock { () -> [(CGWindowID, AXUIElement)]? in
                guard phase == .running else { return nil }
                self.observer = observer
                return tracked.map { ($0.key, $0.value) }
            }
            guard let waiting else { return }
            for (window, element) in waiting where !registerWindow(observer, element) {
                lock.withLock {
                    if let observed = tracked[window], CFEqual(observed, element) { tracked[window] = nil }
                }
            }
            onMain { [self] in attach(observer) }
        } catch is NotReady where uptimeNanoseconds() < deadline {
            let delay = min(0.05 * pow(2, Double(attempt)), 1)
            queue.asyncAfter(deadline: .now() + delay) { [self] in
                registerObserver(attempt: attempt + 1, deadline: deadline)
            }
        } catch {
            isRegisteringObserver = false
            candidateObserver = nil
            onMain { [self] in publish(AXEvent(kind: .observingFailed, pid: pid)) }
        }
    }

    private func makeObserver() throws -> AXObserver {
        var observer: AXObserver?
        let error = AXObserverCreate(pid, observerCallback, &observer)
        guard error == .success, let observer else { throw Fault.refused(error.rawValue) }
        return observer
    }

    /// Adds one notification. One the element does not support is skipped; one already there is fine.
    private func add(_ notification: String, on element: AXUIElement, to observer: AXObserver) throws {
        let startedAt = uptimeNanoseconds()
        switch AXObserverAddNotification(observer, element, notification as CFString, refcon) {
        case .success, .notificationAlreadyRegistered, .notificationUnsupported:
            return
        case .cannotComplete:
            noteUnanswered(since: startedAt)
            throw NotReady()
        case .notImplemented:
            // What an app answers before its Accessibility support is up.
            throw NotReady()
        case .invalidUIElement:
            throw Fault.invalidElement
        case .apiDisabled:
            throw Fault.notTrusted
        case let error:
            throw Fault.refused(error.rawValue)
        }
    }

    /// Registers a window's notifications. False when the window did not take them; it is tried again the next
    /// time it is described.
    private func registerWindow(_ observer: AXObserver, _ element: AXUIElement) -> Bool {
        do {
            for notification in windowNotifications {
                try add(notification.name, on: element, to: observer)
            }
            return true
        } catch {
            return false
        }
    }

    /// Starts delivering `window`'s notifications, from `element`, if it is not already. A window whose element
    /// changed moves its notifications to the new element.
    func track(_ window: CGWindowID, _ element: AXUIElement) {
        let (previous, observer) = lock.withLock { (tracked[window], self.observer) }
        if let previous, CFEqual(previous, element) { return }
        guard let observer else {
            // Registered when the observer is up.
            lock.withLock {
                tracked[window] = element
                windowIDs[element] = window
            }
            return
        }
        if let previous {
            removeWindowNotifications(observer, previous)
            lock.withLock { if windowIDs[previous] == window { windowIDs[previous] = nil } }
        }
        guard registerWindow(observer, element) else {
            lock.withLock { tracked[window] = nil }
            return
        }
        lock.withLock {
            tracked[window] = element
            windowIDs[element] = window
        }
    }

    func enqueueHousekeepingTracks(_ items: [(CGWindowID, AXUIElement)]) {
        lock.withLock { pendingTracks.append(contentsOf: items) }
        scheduleHousekeeping()
    }

    func enqueueHousekeepingRemoval(_ observer: AXObserver, _ element: AXUIElement) {
        lock.withLock { pendingRemovals.append((observer, element)) }
        scheduleHousekeeping()
    }

    func scheduleHousekeepingIfPending() {
        let needed = lock.withLock { phase == .running && (!pendingTracks.isEmpty || !pendingRemovals.isEmpty) }
        if needed { scheduleHousekeeping() }
    }

    func scheduleHousekeeping() {
        let shouldSchedule = lock.withLock { () -> Bool in
            guard phase == .running, !housekeepingScheduled else { return false }
            housekeepingScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        queue.async { [self] in drainHousekeeping() }
    }

    private func drainHousekeeping() {
        let shouldYield = lock.withLock { () -> Bool in
            guard phase == .running else {
                housekeepingScheduled = false
                return false
            }
            if pendingUrgentWork > 0 || !writes.isEmpty {
                housekeepingScheduled = false
                return true
            }
            return false
        }
        if shouldYield { return }

        let nextTrack = lock.withLock { () -> (CGWindowID, AXUIElement)? in
            guard phase == .running, !pendingTracks.isEmpty else { return nil }
            return pendingTracks.removeFirst()
        }
        if let (window, element) = nextTrack {
            track(window, element)
            let more = lock.withLock { () -> Bool in
                guard phase == .running else {
                    housekeepingScheduled = false
                    return false
                }
                if pendingUrgentWork > 0 || !writes.isEmpty || (pendingTracks.isEmpty && pendingRemovals.isEmpty) {
                    housekeepingScheduled = false
                    return false
                }
                return true
            }
            if more { queue.async { [self] in drainHousekeeping() } }
            return
        }

        let nextRemoval = lock.withLock { () -> (AXObserver, AXUIElement)? in
            guard phase == .running, !pendingRemovals.isEmpty else {
                housekeepingScheduled = false
                return nil
            }
            return pendingRemovals.removeFirst()
        }
        guard let (observer, element) = nextRemoval else { return }
        removeWindowNotifications(observer, element)
        let more = lock.withLock { () -> Bool in
            guard phase == .running else {
                housekeepingScheduled = false
                return false
            }
            if pendingUrgentWork > 0 || !writes.isEmpty || (pendingTracks.isEmpty && pendingRemovals.isEmpty) {
                housekeepingScheduled = false
                return false
            }
            return true
        }
        if more { queue.async { [self] in drainHousekeeping() } }
    }

    func removeWindowNotifications(_ observer: AXObserver, _ element: AXUIElement) {
        for notification in windowNotifications {
            if AXObserverRemoveNotification(observer, element, notification.name as CFString) == .cannotComplete {
                return
            }
        }
    }

    /// After `stop`: removes the notifications the app was asked for, giving up at the first that is not
    /// answered, and gives Enhanced User Interface back if frame writes had it off.
    func retire(_ observer: AXObserver?, _ observed: [AXUIElement]) {
        candidateObserver = nil
        restoreEnhancedUI(evenIfStopped: true)
        guard let observer else { return }
        for notification in applicationNotifications {
            if AXObserverRemoveNotification(observer, application, notification.name as CFString) == .cannotComplete {
                return
            }
        }
        for element in observed {
            removeWindowNotifications(observer, element)
        }
    }

    // MARK: Delivery, on the main thread

    @MainActor func attach(_ observer: AXObserver) {
        guard lock.withLock({ phase == .running && self.observer === observer }) else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        publish(AXEvent(kind: .observingStarted, pid: pid))
    }

    @MainActor func detach(_ observer: AXObserver) {
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    /// An observer callback.
    @MainActor func received(_ notification: String, from element: AXUIElement) {
        guard let kind = notificationKinds[notification], lock.withLock({ phase == .running }) else { return }
        switch kind {
        case .titleChanged, .windowMiniaturized, .windowDeminiaturized, .windowMoved, .windowResized:
            // Registered on a window whose id was remembered then.
            guard let window = lock.withLock({ windowIDs[element] }) else { return }
            publish(AXEvent(kind: kind, pid: pid, windowID: window))
        case .windowDestroyed:
            // The element no longer answers; its id was remembered when it was registered.
            guard let window = lock.withLock({ windowIDs[element] }) else { return }
            destroyed(element, of: window)
            publish(AXEvent(kind: kind, pid: pid, windowID: window))
        case .focusedWindowChanged, .mainWindowChanged, .windowCreated:
            if let window = lock.withLock({ windowIDs[element] }) {
                publish(AXEvent(kind: kind, pid: pid, windowID: window))
            } else {
                identifyThenPublish(kind, element)
            }
        default:
            publish(AXEvent(kind: kind, pid: pid))
        }
    }

    /// Delivers an event in the order the app sent it.
    @MainActor func publish(_ event: AXEvent) {
        guard lock.withLock({ phase == .running }) else { return }
        for ready in sequencer.append(event) {
            emit?(ready)
        }
    }

    /// Asks the app, on the worker, which window a new element is, and delivers the event then. Events from the
    /// app that arrive meanwhile wait behind it.
    @MainActor private func identifyThenPublish(_ kind: AXEvent.Kind, _ element: AXUIElement) {
        let ticket = sequencer.reserve()
        let receivedAt = uptimeNanoseconds()
        queue.async { [self] in
            guard lock.withLock({ phase == .running }) else { return }
            let window = try? attempt(requestedAt: receivedAt) { try identify(element) }.get()
            onMain { [self] in
                guard lock.withLock({ phase == .running }) else { return }
                for ready in sequencer.resolve(ticket, with: AXEvent(kind: kind, pid: pid, windowID: window)) {
                    emit?(ready)
                }
            }
        }
    }

    /// Drops what was cached for a destroyed element. The window may live on with a new element.
    @MainActor private func destroyed(_ element: AXUIElement, of window: CGWindowID) {
        let observer = lock.withLock { () -> AXObserver? in
            windowIDs[element] = nil
            if let cached = elements[window], CFEqual(cached, element) { elements[window] = nil }
            guard let observed = tracked[window], CFEqual(observed, element) else { return nil }
            tracked[window] = nil
            return self.observer
        }
        guard let observer else { return }
        enqueueHousekeepingRemoval(observer, element)
    }
}
