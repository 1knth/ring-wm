import CoreGraphics
import Foundation

/// One session-level Quartz event tap on the main run loop. It does the plumbing only: create, enable,
/// re-enable when macOS turns it off, tear down. What to do with each event is the handler's.
/// Main thread only.
public final class EventTap {
    public enum Mode: Sendable {
        /// Sees events before apps and may swallow them. Needs Accessibility.
        case active
        /// Sees copies; whatever the handler returns, every event goes on.
        case listenOnly
    }

    /// Given each event of interest; returns true to swallow it (ignored in `listenOnly` mode). Runs
    /// inside the tap callback, which macOS times out after about a second: it must not do slow work.
    /// Also given `tapDisabledByTimeout` and `tapDisabledByUserInput` after the tap was switched back
    /// on, since events in between may have been lost; the return value is ignored for those.
    public typealias Handler = (CGEventType, CGEvent) -> Bool

    public let mode: Mode
    public let eventMask: CGEventMask

    public var shouldReenable: (() -> Bool)?
    var onStopped: (() -> Void)?

    private let handler: Handler
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    public init(mode: Mode, events: [CGEventType], handler: @escaping Handler) {
        self.mode = mode
        // The tap-disabled pseudo types are delivered whatever the mask says and have no bit of their own.
        eventMask = events.filter { $0.rawValue < 64 }
            .reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        self.handler = handler
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        port != nil
    }

    /// Whether the tap exists and macOS has it switched on.
    public var isEnabled: Bool {
        port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
    }

    /// Creates the tap and adds it to the main run loop. False when macOS refused, which means the
    /// permission is missing (Accessibility for `active`); the caller tries again later. True when it
    /// is already running.
    @discardableResult
    public func start() -> Bool {
        if port != nil { return true }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: mode == .active ? .defaultTap : .listenOnly,
                                           eventsOfInterest: eventMask, callback: eventTapCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.port = port
        self.source = source
        return true
    }

    /// Removes the tap. Events in flight pass on untouched.
    public func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        source = nil
        port = nil
    }

    /// The callback body: nil swallows the event. Internal so tests can call it with events they built.
    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if shouldReenable?() ?? true {
                if let port { CGEvent.tapEnable(tap: port, enable: true) }
                _ = handler(type, event)
            } else {
                stop()
                onStopped?()
            }
            return Unmanaged.passUnretained(event)
        }
        let swallow = handler(type, event)
        return swallow && mode == .active ? nil : Unmanaged.passUnretained(event)
    }
}

private func eventTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<EventTap>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}
