import CoreGraphics
import Foundation

/// A Quartz event reduced to what ring reads from it. Decoding does no system calls, so the tap does
/// it inside its callback and tests do it on events they build themselves.
public enum DecodedEvent: Equatable, Sendable {
    /// A key down (`isRepeat` for auto-repeat) or up.
    case key(keyCode: CGKeyCode, isDown: Bool, isRepeat: Bool, modifiers: Modifiers)
    /// A modifier, Caps Lock or fn key went down or up. `flags` is the whole new state.
    case flagsChanged(keyCode: CGKeyCode, modifiers: Modifiers, flags: CGEventFlags)
    /// A mouse button went down or up. `button` is the X11 number, see `MouseButton`.
    case button(button: Int, isDown: Bool, location: CGPoint, modifiers: Modifiers, clickCount: Int)
    /// The pointer moved with a button held.
    case dragged(button: Int, location: CGPoint, modifiers: Modifiers)
    /// The pointer moved with no button held.
    case moved(location: CGPoint, modifiers: Modifiers)
    case scroll(ScrollSample)
    /// macOS turned the tap off: it took too long (`byTimeout`) or user input did.
    case tapDisabled(byTimeout: Bool)
    /// Anything else (tablet, gesture, system-defined): the tap passes it on untouched.
    case other(rawType: UInt32)

    /// `timestamp` goes into scroll samples; it is the caller's steady clock, in seconds.
    public init(type: CGEventType, event: CGEvent, timestamp: TimeInterval = 0) {
        let modifiers = Modifiers(event.flags)
        switch type {
        case .keyDown, .keyUp:
            self = .key(keyCode: Self.keyCode(of: event), isDown: type == .keyDown,
                        isRepeat: type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                        modifiers: modifiers)
        case .flagsChanged:
            self = .flagsChanged(keyCode: Self.keyCode(of: event), modifiers: modifiers, flags: event.flags)
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp:
            let isDown = type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown
            self = .button(button: Self.button(of: type, event), isDown: isDown, location: event.location,
                           modifiers: modifiers,
                           clickCount: Int(event.getIntegerValueField(.mouseEventClickState)))
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            self = .dragged(button: Self.button(of: type, event), location: event.location, modifiers: modifiers)
        case .mouseMoved:
            self = .moved(location: event.location, modifiers: modifiers)
        case .scrollWheel:
            self = .scroll(Self.scrollSample(event, modifiers: modifiers, timestamp: timestamp))
        case .tapDisabledByTimeout:
            self = .tapDisabled(byTimeout: true)
        case .tapDisabledByUserInput:
            self = .tapDisabled(byTimeout: false)
        default:
            self = .other(rawType: type.rawValue)
        }
    }

    private static func keyCode(of event: CGEvent) -> CGKeyCode {
        CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
    }

    /// Left and right by event type, which is authoritative; every other button by its number.
    private static func button(of type: CGEventType, _ event: CGEvent) -> Int {
        switch type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged:
            return MouseButton.left
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged:
            return MouseButton.right
        default:
            let quartz = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            // An "other" event that claims to be button 0 or 1 is still not left or right.
            return MouseButton.number(forQuartzButton: max(quartz, 2))
        }
    }

    private static func scrollSample(_ event: CGEvent, modifiers: Modifiers, timestamp: TimeInterval) -> ScrollSample {
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let vertical: Double
        let horizontal: Double
        if isContinuous {
            // Whole points: the window server keeps these fields as integers.
            vertical = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1))
            horizontal = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2))
        } else {
            vertical = lines(event, integer: .scrollWheelEventDeltaAxis1, fixed: .scrollWheelEventFixedPtDeltaAxis1)
            horizontal = lines(event, integer: .scrollWheelEventDeltaAxis2, fixed: .scrollWheelEventFixedPtDeltaAxis2)
        }
        return ScrollSample(location: event.location, modifiers: modifiers, vertical: vertical, horizontal: horizontal,
                            isContinuous: isContinuous,
                            phase: .init(scrollPhase: event.getIntegerValueField(.scrollWheelEventScrollPhase)),
                            momentum: .init(momentumPhase: event.getIntegerValueField(.scrollWheelEventMomentumPhase)),
                            timestamp: timestamp)
    }

    /// Whole lines when the wheel reports them; the fractional value when acceleration left less than one.
    private static func lines(_ event: CGEvent, integer: CGEventField, fixed: CGEventField) -> Double {
        let whole = event.getIntegerValueField(integer)
        return whole != 0 ? Double(whole) : event.getDoubleValueField(fixed)
    }
}

extension DecodedEvent: CustomStringConvertible {
    public var description: String {
        switch self {
        case .key(let keyCode, let isDown, let isRepeat, let modifiers):
            return "key \(isDown ? (isRepeat ? "repeat" : "down") : "up") code=\(keyCode) mods=\(modifiers)"
        case .flagsChanged(let keyCode, let modifiers, let flags):
            return "flags code=\(keyCode) mods=\(modifiers) raw=0x\(String(flags.rawValue, radix: 16))"
        case .button(let button, let isDown, let location, let modifiers, let clickCount):
            return "button\(button) \(isDown ? "down" : "up") at=\(Self.format(location)) mods=\(modifiers) clicks=\(clickCount)"
        case .dragged(let button, let location, let modifiers):
            return "button\(button) dragged at=\(Self.format(location)) mods=\(modifiers)"
        case .moved(let location, let modifiers):
            return "moved at=\(Self.format(location)) mods=\(modifiers)"
        case .scroll(let sample):
            let button = sample.direction.map { "button\($0.button)" } ?? "none"
            return "scroll \(button) v=\(sample.vertical) h=\(sample.horizontal) continuous=\(sample.isContinuous) "
                + "phase=\(sample.phase) momentum=\(sample.momentum) at=\(Self.format(sample.location)) mods=\(sample.modifiers)"
        case .tapDisabled(let byTimeout):
            return "tap disabled by \(byTimeout ? "timeout" : "user input")"
        case .other(let rawType):
            return "event type \(rawType)"
        }
    }

    private static func format(_ point: CGPoint) -> String {
        "(\(Int(point.x.rounded())),\(Int(point.y.rounded())))"
    }
}
