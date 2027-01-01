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
    public var allowedPointerRects: [CGRect] = []
    var warpCursor: (CGPoint) -> Void = {
        _ = CGWarpMouseCursorPosition($0)
        _ = CGAssociateMouseAndMouseCursorPosition(1)
    }
    var onStopped: (() -> Void)?
    var createPort: (EventTap) -> CFMachPort? = { tap in
        CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                          options: tap.mode == .active ? .defaultTap : .listenOnly,
                          eventsOfInterest: tap.eventMask, callback: eventTapCallback,
                          userInfo: Unmanaged.passUnretained(tap).toOpaque())
    }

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
        guard let port = createPort(self) else { return false }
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

    public static func clampPoint(_ point: CGPoint, to rects: [CGRect]) -> CGPoint {
        guard !rects.isEmpty else { return point }
        for rect in rects where rect.width > 0 && rect.height > 0 {
            if rect.contains(point) { return point }
        }
        var best = point
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for rect in rects where rect.width > 0 && rect.height > 0 {
            let maxX = max(rect.minX, rect.maxX - 1)
            let maxY = max(rect.minY, rect.maxY - 1)
            let clamped = CGPoint(
                x: min(max(point.x, rect.minX), maxX),
                y: min(max(point.y, rect.minY), maxY)
            )
            let dx = point.x - clamped.x
            let dy = point.y - clamped.y
            let distSq = dx * dx + dy * dy
            if distSq < bestDistance {
                bestDistance = distSq
                best = clamped
            }
        }
        return best
    }

    private static func isPointerEvent(_ type: CGEventType) -> Bool {
        switch type {
        case .mouseMoved,
             .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
             .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
             .scrollWheel:
            true
        default:
            false
        }
    }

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
        if mode == .active, !allowedPointerRects.isEmpty, Self.isPointerEvent(type) {
            let location = event.location
            let clamped = Self.clampPoint(location, to: allowedPointerRects)
            if clamped != location {
                event.location = clamped
                warpCursor(clamped)
            }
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
