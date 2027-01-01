import CoreGraphics
import RingInput
import Foundation

// MARK: Key codes, written out as numbers so the tests do not share the implementation's constants.

enum Code {
    static let a: CGKeyCode = 0x00
    static let s: CGKeyCode = 0x01
    static let h: CGKeyCode = 0x04
    static let z: CGKeyCode = 0x06
    static let x: CGKeyCode = 0x07
    static let q: CGKeyCode = 0x0C
    static let w: CGKeyCode = 0x0D
    static let r: CGKeyCode = 0x0F
    static let y: CGKeyCode = 0x10
    static let one: CGKeyCode = 0x12
    static let two: CGKeyCode = 0x13
    static let seven: CGKeyCode = 0x1A
    static let l: CGKeyCode = 0x25
    static let j: CGKeyCode = 0x26
    static let k: CGKeyCode = 0x28
    static let tab: CGKeyCode = 0x30
    static let returnKey: CGKeyCode = 0x24
    static let escape: CGKeyCode = 0x35
    static let left: CGKeyCode = 0x7B
    static let right: CGKeyCode = 0x7C
    static let f5: CGKeyCode = 0x60
}

// MARK: Layouts

/// A layout source the tests control: the current and Latin layouts are set by hand and the change
/// handler is called on request, as the system calls it on an input source change.
final class FakeLayoutSource: KeyboardLayoutSource {
    var current: KeyboardLayout
    var ascii: KeyboardLayout?
    private(set) var handler: (() -> Void)?

    init(_ current: KeyboardLayout, ascii: KeyboardLayout? = nil) {
        self.current = current
        self.ascii = ascii
    }

    func currentLayout() -> KeyboardLayout { current }
    func asciiCapableLayout() -> KeyboardLayout? { ascii }
    func setChangeHandler(_ handler: (() -> Void)?) { self.handler = handler }

    func switchTo(_ layout: KeyboardLayout, ascii: KeyboardLayout? = nil) {
        current = layout
        self.ascii = ascii
        handler?()
    }
}

enum Layouts {
    /// German Mac (QWERTZ), on the keys it differs from US ANSI.
    static let qwertz = KeyboardLayout.ansi.replacing(identifier: "test.qwertz", name: "German", [
        0x10: ("z", "Z"), 0x06: ("y", "Y"),
        0x12: ("1", "!"), 0x13: ("2", "\""), 0x14: ("3", "§"), 0x15: ("4", "$"), 0x17: ("5", "%"),
        0x16: ("6", "&"), 0x1A: ("7", "/"), 0x1C: ("8", "("), 0x19: ("9", ")"), 0x1D: ("0", "="),
        0x1B: ("ß", "?"), 0x18: ("´", "`"), 0x21: ("ü", "Ü"), 0x1E: ("+", "*"), 0x29: ("ö", "Ö"),
        0x27: ("ä", "Ä"), 0x2A: ("#", "'"), 0x2B: (",", ";"), 0x2F: (".", ":"), 0x2C: ("-", "_"),
        0x32: ("<", ">"), 0x0A: ("^", "°"),
    ])

    /// French Mac (AZERTY), on the keys it differs from US ANSI.
    static let azerty = KeyboardLayout.ansi.replacing(identifier: "test.azerty", name: "French", [
        0x0C: ("a", "A"), 0x00: ("q", "Q"), 0x0D: ("z", "Z"), 0x06: ("w", "W"), 0x29: ("m", "M"),
        0x2E: (",", "?"), 0x2B: (";", "."), 0x2F: (":", "/"), 0x2C: ("=", "+"),
        0x12: ("&", "1"), 0x13: ("é", "2"), 0x14: ("\"", "3"), 0x15: ("'", "4"), 0x17: ("(", "5"),
        0x16: ("§", "6"), 0x1A: ("è", "7"), 0x1C: ("!", "8"), 0x19: ("ç", "9"), 0x1D: ("à", "0"),
        0x1B: (")", "°"), 0x18: ("-", "_"), 0x21: ("^", "¨"), 0x1E: ("$", "*"), 0x27: ("ù", "%"),
        0x2A: ("`", "£"), 0x32: ("<", ">"), 0x0A: ("@", "#"),
    ])

    /// A layout with no Latin letters at all, like Russian.
    static let cyrillic = KeyboardLayout(identifier: "test.cyrillic", name: "Russian", unshifted: [
        0x00: "ф", 0x01: "ы", 0x04: "р", 0x06: "я", 0x07: "ч", 0x0C: "й", 0x0D: "ц", 0x10: "н",
        0x12: "1", 0x13: "2", 0x29: "ж", 0x1B: "-",
    ], shifted: [
        0x00: "Ф", 0x01: "Ы", 0x04: "Р", 0x06: "Я", 0x07: "Ч", 0x0C: "Й", 0x0D: "Ц", 0x10: "Н",
        0x12: "!", 0x13: "\"", 0x29: "Ж", 0x1B: "_",
    ])
}

// MARK: The tap's environment, run by hand

/// Time, the main queue and timers the test steps through, and the physical key and button state.
final class ManualEnvironment {
    var time: TimeInterval = 1000
    var keysDown: Set<CGKeyCode> = []
    var buttonsDown: Set<Int> = []
    var pressedMouseButtons = false
    var gestureTouches: ((CGEvent) -> [TrackpadTouchSample]?)?
    private var queue: [() -> Void] = []
    private var timers: [(at: TimeInterval, order: Int, work: () -> Void)] = []
    private var timerCount = 0

    var environment: InputTap.Environment {
        InputTap.Environment(
            now: { [unowned self] in time },
            async: { [unowned self] work in queue.append(work) },
            asyncAfter: { [unowned self] delay, work in
                timerCount += 1
                timers.append((time + max(0, delay), timerCount, work))
            },
            isKeyDown: { [unowned self] in keysDown.contains($0) },
            isButtonDown: { [unowned self] in buttonsDown.contains($0) },
            gestureTouches: { [unowned self] event in gestureTouches?(event) },
            hasPressedMouseButtons: { [unowned self] in pressedMouseButtons })
    }

    var pendingAsync: Int { queue.count }
    var pendingTimers: [TimeInterval] { timers.map(\.at).sorted() }

    /// Runs the main queue until it is empty, as the main thread would once the callback returned.
    func runQueue() {
        while !queue.isEmpty {
            queue.removeFirst()()
        }
    }

    /// Fires the timers due now without running the main queue.
    func fireDueTimers() {
        while let next = timers.filter({ $0.at <= time }).min(by: { ($0.at, $0.order) < ($1.at, $1.order) }) {
            timers.removeAll { $0.order == next.order }
            next.work()
        }
    }

    /// Moves the clock on, fires the timers that came due in order, and runs the queue.
    func advance(by seconds: TimeInterval) {
        let target = time + seconds
        while let next = timers.filter({ $0.at <= target }).min(by: { ($0.at, $0.order) < ($1.at, $1.order) }) {
            timers.removeAll { $0.order == next.order }
            time = max(time, next.at)
            next.work()
            runQueue()
        }
        time = target
        runQueue()
    }
}

/// Collects what the tap delivers.
final class Recorder {
    var events: [InputEvent] = []

    func take() -> [InputEvent] {
        defer { events.removeAll() }
        return events
    }
}

func makeTap(_ manual: ManualEnvironment, _ recorder: Recorder) -> InputTap {
    let tap = InputTap(mode: .active, environment: manual.environment)
    tap.onEvent = { recorder.events.append($0) }
    return tap
}

// MARK: Synthetic events. Built and handed to the tap's handler directly; never posted.

enum Synth {
    /// An event built in this process carries its PID, and the tap passes the process's own events
    /// untouched; a PID of 0 is what hardware events carry.
    static func fromHardware(_ event: CGEvent) -> CGEvent {
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        return event
    }

    static func key(_ keyCode: CGKeyCode, down: Bool, flags: CGEventFlags = [], isRepeat: Bool = false) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: down)!
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        return fromHardware(event)
    }

    static func mouse(_ type: CGEventType, at point: CGPoint, flags: CGEventFlags = [], quartzButton: UInt32 = 0,
                      clickCount: Int64 = 1) -> CGEvent {
        let button = CGMouseButton(rawValue: quartzButton) ?? .left
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)!
        event.flags = flags
        event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(quartzButton))
        event.setIntegerValueField(.mouseEventClickState, value: clickCount)
        return fromHardware(event)
    }

    /// A notched wheel: whole lines.
    static func wheel(vertical: Int32 = 0, horizontal: Int32 = 0, at point: CGPoint = .zero, flags: CGEventFlags = []) -> CGEvent {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: vertical,
                            wheel2: horizontal, wheel3: 0)!
        event.location = point
        event.flags = flags
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
        return fromHardware(event)
    }

    /// A trackpad: points, with gesture and momentum phases.
    static func trackpad(vertical: Int = 0, horizontal: Int = 0, phase: Int64 = 2, momentum: Int64 = 0,
                         at point: CGPoint = .zero, flags: CGEventFlags = []) -> CGEvent {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                            wheel1: Int32(vertical), wheel2: Int32(horizontal), wheel3: 0)!
        event.location = point
        event.flags = flags
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(vertical))
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(horizontal))
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        return fromHardware(event)
    }
}

extension InputTap {
    /// Hands a built event to the handler as the tap callback would.
    @discardableResult
    func feed(_ event: CGEvent) -> Bool {
        handle(event.type, event)
    }

    @discardableResult
    func press(_ keyCode: CGKeyCode, _ flags: CGEventFlags = []) -> Bool {
        feed(Synth.key(keyCode, down: true, flags: flags))
    }

    @discardableResult
    func repeatKey(_ keyCode: CGKeyCode, _ flags: CGEventFlags = []) -> Bool {
        feed(Synth.key(keyCode, down: true, flags: flags, isRepeat: true))
    }

    @discardableResult
    func release(_ keyCode: CGKeyCode, _ flags: CGEventFlags = []) -> Bool {
        feed(Synth.key(keyCode, down: false, flags: flags))
    }
}
