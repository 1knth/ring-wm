import ApplicationServices
import RingPolicy

// Finding and describing window elements. Everything here runs on the app's worker.
extension AXApplication {
    func cachedElement(_ window: CGWindowID) -> AXUIElement? {
        lock.withLock { elements[window] }
    }

    /// Makes `element` the cached element of `window`.
    func remember(_ element: AXUIElement, as window: CGWindowID) {
        lock.withLock {
            elements[window] = element
            windowIDs[element] = window
        }
    }

    /// Forgets an element the app said is no longer valid, if it is still the one cached. Its window id stays
    /// known while it carries notifications, so its destruction can still be reported.
    func dropStaleElement(_ element: AXUIElement, of window: CGWindowID) {
        lock.withLock {
            counters.staleElements += 1
            if let cached = elements[window], CFEqual(cached, element) { elements[window] = nil }
            if let observed = tracked[window], CFEqual(observed, element) { return }
            windowIDs[element] = nil
        }
    }

    /// The window id of `element`, which becomes the cached element of that window. Nil when the element is not
    /// a window or is gone.
    func identify(_ element: AXUIElement) throws -> CGWindowID? {
        // The timeout belongs to the element object, not to what it names: an object the app just handed over
        // for a known element waits Accessibility's default until it is prepared.
        calls.prepare(element)
        let known = lock.withLock { () -> CGWindowID? in
            guard let window = windowIDs[element] else { return nil }
            if elements[window].map({ !CFEqual($0, element) }) ?? true { elements[window] = element }
            return window
        }
        if let known { return known }
        do {
            guard let window = try calls.windowID(of: element) else { return nil }
            remember(element, as: window)
            return window
        } catch Fault.invalidElement {
            return nil
        }
    }

    /// Runs `body` with the element of `window`, looking it up first when it is not cached (unless the caller
    /// just did), and once more when the cached one has gone stale: an app can give a window that lives on a new
    /// element, as Slack does when a window is reopened.
    func withElement<Value>(
        _ window: CGWindowID, alreadyLocated: Bool = false, _ body: (AXUIElement) throws -> Value
    ) throws -> Value {
        var element = cachedElement(window)
        if element == nil, !alreadyLocated {
            try locate([window])
            element = cachedElement(window)
        }
        guard let first = element else { throw Fault.windowNotFound }
        do {
            return try body(first)
        } catch Fault.invalidElement {
            dropStaleElement(first, of: window)
            try locate([window])
            guard let second = cachedElement(window), !CFEqual(second, first) else { throw Fault.windowNotFound }
            return try body(second)
        }
    }

    /// Looks up the elements of `windows` and caches them, with everything else found on the way. Tries the
    /// app's window list, then its main and focused window, then a remote-token sweep. Returns the windows found.
    @discardableResult
    func locate(_ windows: Set<CGWindowID>) throws -> Set<CGWindowID> {
        lock.withLock { counters.elementLookups += 1 }
        let stages = configuration.lookupStages
        var missing = windows
        if stages.contains(.windowList), !missing.isEmpty {
            for element in try calls.elements(application, kAXWindowsAttribute) {
                if let window = try identify(element) { missing.remove(window) }
            }
        }
        if stages.contains(.mainAndFocused), !missing.isEmpty {
            let named = try calls.values(application, [kAXMainWindowAttribute, kAXFocusedWindowAttribute])
            for element in named.compactMap(AXCalls.element) {
                if let window = try identify(element) { missing.remove(window) }
            }
        }
        if stages.contains(.remoteTokens), !missing.isEmpty {
            for (window, element) in try sweep(for: missing) {
                remember(element, as: window)
                missing.remove(window)
            }
        }
        return windows.subtracting(missing)
    }

    /// Tries element ids by remote token until every window in `wanted` is found or the ids run out, and returns
    /// every window found on the way. Skipped, returning nothing, when the last full sweep was too recent.
    func sweep(for wanted: Set<CGWindowID>) throws -> [CGWindowID: AXUIElement] {
        if let last = lastFullSweepAt, uptimeNanoseconds() - last < nanoseconds(configuration.remoteTokenSweepInterval) {
            return [:]
        }
        lock.withLock { counters.remoteTokenSweeps += 1 }
        var found: [CGWindowID: AXUIElement] = [:]
        var missing = wanted
        let attributes = [kAXRoleAttribute, kAXSubroleAttribute] as CFArray
        for elementID in 0..<configuration.remoteTokenLimit {
            if elementID % 1024 == 1023, lock.withLock({ phase != .running }) { return found }
            guard let element = RemoteToken.element(pid: pid, elementID: elementID) else { continue }
            calls.prepare(element)
            var values: CFArray?
            let startedAt = uptimeNanoseconds()
            switch AXUIElementCopyMultipleAttributeValues(element, attributes, [], &values) {
            case .success:
                break
            case .apiDisabled:
                throw Fault.notTrusted
            case .cannotComplete:
                // Most ids name nothing and fail at once; one that took the whole timeout means the app hung.
                if uptimeNanoseconds() - startedAt >= nanoseconds(configuration.messagingTimeout * 0.5) {
                    throw Fault.cannotComplete
                }
                continue
            default:
                continue
            }
            let names = (values as? [Any])?.map { $0 as? String ?? "" } ?? []
            guard names.count == 2, WindowClassifier.isWindow(role: names[0], subrole: names[1]) else { continue }
            var window: CGWindowID = 0
            guard _AXUIElementGetWindow(element, &window) == .success, window != 0, found[window] == nil else {
                continue
            }
            found[window] = element
            missing.remove(window)
            if missing.isEmpty { return found }
        }
        lastFullSweepAt = uptimeNanoseconds()
        return found
    }

    /// The app's main and focused windows.
    func mainAndFocusedWindow() throws -> (main: CGWindowID?, focused: CGWindowID?) {
        let named = try calls.values(application, [kAXMainWindowAttribute, kAXFocusedWindowAttribute])
        return (try AXCalls.element(named[0]).flatMap(identify), try AXCalls.element(named[1]).flatMap(identify))
    }

    /// The window an application attribute names.
    func windowID(named attribute: String) throws -> CGWindowID? {
        guard let element = try calls.element(application, attribute) else { return nil }
        return try identify(element)
    }

    /// Every window the app lists, with its main and focused window, described and tracked.
    func listedWindows() throws -> [AXWindowFacts] {
        let listed = try calls.elements(application, kAXWindowsAttribute)
        let named = try calls.values(application, [kAXMainWindowAttribute, kAXFocusedWindowAttribute])
            .map(AXCalls.element)
        var order: [CGWindowID] = []
        var found: [CGWindowID: AXUIElement] = [:]
        for element in listed + named.compactMap({ $0 }) {
            guard let window = try identify(element), found[window] == nil else { continue }
            order.append(window)
            found[window] = element
        }
        let main = try named[0].flatMap(identify)
        let focused = try named[1].flatMap(identify)
        var windows: [AXWindowFacts] = []
        for window in order {
            guard let element = found[window] else { continue }
            do {
                windows.append(try describe(window, element, main: main, focused: focused))
                track(window, element)
            } catch Fault.invalidElement {
                // Closed while the list was read.
                continue
            }
        }
        return windows
    }

    /// Reads what a window says about itself.
    func describe(
        _ window: CGWindowID, _ element: AXUIElement, main: CGWindowID?, focused: CGWindowID?
    ) throws -> AXWindowFacts {
        let attributes = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXIdentifierAttribute,
            kAXMinimizedAttribute, AXAttribute.fullScreen, kAXModalAttribute, kAXPositionAttribute, kAXSizeAttribute,
            kAXCloseButtonAttribute, kAXZoomButtonAttribute, kAXMinimizeButtonAttribute, kAXFullScreenButtonAttribute,
        ]
        let values = try calls.values(element, attributes)
        var facts = AXWindowFacts(windowID: window)
        facts.role = values[0] as? String
        facts.subrole = values[1] as? String
        facts.title = values[2] as? String
        facts.identifier = values[3] as? String
        facts.isMinimized = values[4] as? Bool ?? false
        facts.isFullScreen = values[5] as? Bool ?? false
        facts.isModal = values[6] as? Bool ?? false
        if let origin = AXCalls.point(values[7]), let size = AXCalls.size(values[8]) {
            facts.frame = CGRect(origin: origin, size: size)
        }
        facts.closeButton = try buttonState(values[9])
        facts.zoomButton = try buttonState(values[10])
        facts.minimizeButton = try buttonState(values[11])
        facts.fullScreenButton = try buttonState(values[12])
        facts.isPositionSettable = try calls.isSettable(element, kAXPositionAttribute)
        facts.isSizeSettable = try calls.isSettable(element, kAXSizeAttribute)
        facts.isMain = main == window
        facts.isFocused = focused == window
        return facts
    }

    private static let wmDescribeAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXIdentifierAttribute,
        kAXModalAttribute, kAXPositionAttribute, kAXSizeAttribute,
        kAXCloseButtonAttribute, kAXZoomButtonAttribute, kAXMinimizeButtonAttribute, kAXFullScreenButtonAttribute,
    ]

    func describeForWM(
        _ window: CGWindowID, _ element: AXUIElement, checkFullScreenButton: Bool
    ) throws -> AXWindowFacts {
        let values = try calls.values(element, Self.wmDescribeAttributes)
        var facts = AXWindowFacts(windowID: window)
        facts.role = values[0] as? String
        facts.subrole = values[1] as? String
        facts.title = values[2] as? String
        facts.identifier = values[3] as? String
        facts.isModal = values[4] as? Bool ?? false
        if let origin = AXCalls.point(values[5]), let size = AXCalls.size(values[6]) {
            facts.frame = CGRect(origin: origin, size: size)
        }
        facts.closeButton = AXCalls.element(values[7]) != nil ? .enabled : .missing
        facts.zoomButton = AXCalls.element(values[8]) != nil ? .enabled : .missing
        facts.minimizeButton = AXCalls.element(values[9]) != nil ? .enabled : .missing
        facts.isPositionSettable = try calls.isSettable(element, kAXPositionAttribute)
        facts.isSizeSettable = try calls.isSettable(element, kAXSizeAttribute)
        if checkFullScreenButton && facts.subrole == "AXStandardWindow" && facts.isPositionSettable && facts.isSizeSettable {
            facts.fullScreenButton = try buttonState(values[10])
        } else {
            facts.fullScreenButton = AXCalls.element(values[10]) != nil ? .enabled : .missing
        }
        return facts
    }

    private func buttonState(_ value: CFTypeRef?) throws -> AXButtonState {
        guard let button = AXCalls.element(value) else { return .missing }
        calls.prepare(button)
        do {
            return try calls.value(button, kAXEnabledAttribute) as? Bool == false ? .disabled : .enabled
        } catch Fault.invalidElement {
            return .missing
        }
    }
}
