import ApplicationServices

/// Why a request stopped. Mapped onto `AXFailure` where the request completes.
enum Fault: Error, Equatable {
    /// No answer within the timeout, or no connection to the app. Nothing else is asked of the app in this request.
    case cannotComplete
    /// The element is no longer valid. A cached window element is looked up again when this comes back.
    case invalidElement
    case notTrusted
    case windowNotFound
    case noCloseButton
    /// The app turned the request down with another error.
    case refused(Int32)

    var failure: AXFailure {
        switch self {
        case .cannotComplete: .cannotComplete
        case .invalidElement, .windowNotFound: .windowNotFound
        case .notTrusted: .notTrusted
        case .noCloseButton: .noCloseButton
        case .refused(let code): .accessibility(code: code)
        }
    }
}

/// The Accessibility calls this package makes, each one a synchronous message to another process bounded by
/// `timeout`. Only ever used on an app's worker queue.
///
/// Every call throws the three errors after which asking again is pointless (`Fault.cannotComplete`,
/// `.invalidElement`, `.notTrusted`) and reports anything else, such as an attribute the element does not have,
/// as an absent value, so callers read what they can and stop only when the app or the element is gone.
struct AXCalls {
    let timeout: Float

    /// Bounds how long calls to `element` may block. Every element is passed through here before its first use:
    /// the timeout belongs to the element object, and a new object, even one equal to a prepared element, waits
    /// Accessibility's default.
    func prepare(_ element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, timeout)
    }

    /// Throws for the errors that end a request.
    static func check(_ error: AXError) throws {
        switch error {
        case .cannotComplete: throw Fault.cannotComplete
        case .invalidUIElement: throw Fault.invalidElement
        case .apiDisabled: throw Fault.notTrusted
        default: break
        }
    }

    func value(_ element: AXUIElement, _ attribute: String) throws -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        try Self.check(error)
        return error == .success ? value : nil
    }

    /// Several attributes in one message. Nil where the element has no such value.
    func values(_ element: AXUIElement, _ attributes: [String]) throws -> [CFTypeRef?] {
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            element, attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values)
        try Self.check(error)
        guard error == .success, let answers = values as? [AnyObject], answers.count == attributes.count else {
            // An app that does not answer the combined request is asked one attribute at a time.
            return try attributes.map { try value(element, $0) }
        }
        return try answers.map { answer in
            if CFGetTypeID(answer) == CFNullGetTypeID() { return nil }
            // A value the element could not give comes back as the error, wrapped. Those that mean the app or
            // the element is gone end the request like they would have alone.
            if CFGetTypeID(answer) == AXValueGetTypeID(), AXValueGetType(answer as! AXValue) == .axError {
                var code = AXError.success
                if AXValueGetValue(answer as! AXValue, .axError, &code) { try Self.check(code) }
                return nil
            }
            return answer
        }
    }

    /// An attribute whose value is another element, prepared for use.
    func element(_ element: AXUIElement, _ attribute: String) throws -> AXUIElement? {
        Self.element(try value(element, attribute)).map { prepare($0); return $0 }
    }

    func elements(_ element: AXUIElement, _ attribute: String) throws -> [AXUIElement] {
        guard let list = try value(element, attribute) as? [AnyObject] else { return [] }
        return list.compactMap { item in Self.element(item).map { prepare($0); return $0 } }
    }

    /// The WindowServer id of the window `element` is. Nil when it is not a window with one.
    func windowID(of element: AXUIElement) throws -> CGWindowID? {
        var id: CGWindowID = 0
        let error = _AXUIElementGetWindow(element, &id)
        try Self.check(error)
        return error == .success && id != 0 ? id : nil
    }

    func isSettable(_ element: AXUIElement, _ attribute: String) throws -> Bool {
        var settable: DarwinBoolean = false
        let error = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
        try Self.check(error)
        return error == .success && settable.boolValue
    }

    /// Returns the app's answer when it is not one that ends the request, for callers that care whether a
    /// write was accepted.
    @discardableResult
    func set(_ element: AXUIElement, _ attribute: String, _ value: CFTypeRef) throws -> AXError {
        let error = AXUIElementSetAttributeValue(element, attribute as CFString, value)
        try Self.check(error)
        return error
    }

    @discardableResult
    func perform(_ element: AXUIElement, _ action: String) throws -> AXError {
        let error = AXUIElementPerformAction(element, action as CFString)
        try Self.check(error)
        return error
    }

    static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func point(_ value: CFTypeRef?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    static func size(_ value: CFTypeRef?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    static func value(_ point: CGPoint) -> AXValue {
        var point = point
        return AXValueCreate(.cgPoint, &point)!
    }

    static func value(_ size: CGSize) -> AXValue {
        var size = size
        return AXValueCreate(.cgSize, &size)!
    }
}

/// Nanoseconds on the clock that requests and timeouts are compared on.
func uptimeNanoseconds() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds
}

/// Nanoseconds in `seconds`, for comparing with `uptimeNanoseconds()`.
func nanoseconds(_ seconds: TimeInterval) -> UInt64 {
    UInt64(max(0, seconds) * 1e9)
}

/// Runs `body` on the main queue, on the main actor.
func onMain(_ body: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(body) }
}
