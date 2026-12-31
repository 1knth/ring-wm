// InputProbe: prints what ring's event tap sees, for diagnosing bindings by hand.
//
// It installs a listen-only tap: every event goes on to the apps unchanged, nothing is swallowed.
// Run it from a terminal that has Accessibility (or Input Monitoring) permission; Ctrl-C quits.

import CoreGraphics
import RingInput
import Foundation

let usage = """
    usage: InputProbe [--moves]

    Prints each key, modifier, mouse button and scroll event the window server delivers to a
    session event tap, decoded the way ring reads it: the key code, the key's name on the current
    layout, the bindsym line that would match, and the modifiers. Listen-only: nothing is swallowed.

      --moves   also print pointer moves and drags (many lines)
    """

let arguments = Set(CommandLine.arguments.dropFirst())
if arguments.contains("-h") || arguments.contains("--help") {
    print(usage)
    exit(0)
}
let unknown = arguments.subtracting(["--moves"])
guard unknown.isEmpty else {
    FileHandle.standardError.write(Data("InputProbe: unknown argument \(unknown.sorted().joined(separator: " "))\n\(usage)\n".utf8))
    exit(2)
}
let printsMoves = arguments.contains("--moves")

// One line per event, also when piped into a file or another program.
setvbuf(stdout, nil, _IOLBF, 0)

let keymap = Keymap()
keymap.onLayoutChange = { layout in
    print("layout changed: \(layout.name) (\(layout.identifier))")
}

func describeKey(_ keyCode: CGKeyCode, _ modifiers: Modifiers) -> String {
    "\(keymap.displayString(keyCode: keyCode, modifiers: modifiers))  [\(keymap.configString(keyCode: keyCode, modifiers: modifiers))]"
}

func line(_ type: CGEventType, _ event: CGEvent) -> String? {
    if type == InputTap.gestureEventType, !printsMoves { return nil }
    let decoded = DecodedEvent(type: type, event: event, timestamp: ProcessInfo.processInfo.systemUptime)
    switch decoded {
    case .key(let keyCode, let isDown, let isRepeat, let modifiers):
        let what = isDown ? (isRepeat ? "repeat" : "down  ") : "up    "
        return "key \(what) code=\(keyCode)  \(describeKey(keyCode, modifiers))"
    case .flagsChanged(let keyCode, let modifiers, let flags):
        let symbols = modifiers.isEmpty ? "-" : modifiers.symbols
        return "flags       code=\(keyCode)  mods=\(symbols) (\(modifiers))  raw=0x\(String(flags.rawValue, radix: 16))"
    case .moved, .dragged:
        return printsMoves ? decoded.description : nil
    case .button, .scroll, .tapDisabled, .other:
        return decoded.description
    }
}

let events: [CGEventType] = InputTap.tappedEvents + [.flagsChanged]
let tap = EventTap(mode: .listenOnly, events: events) { type, event in
    if let text = line(type, event) { print(text) }
    // Ignored for a listen-only tap; said anyway so the probe never asks for a swallow.
    return false
}

guard tap.start() else {
    FileHandle.standardError.write(Data("""
        InputProbe: could not create the event tap. Give the terminal running this Accessibility or \
        Input Monitoring permission in System Settings > Privacy & Security, then run it again.

        """.utf8))
    exit(1)
}

let secureInput = SecureInputMonitor()
secureInput.onChange = { enabled in
    print(enabled ? "secure input ON: key events no longer reach event taps" : "secure input off")
}
secureInput.start()

print("InputProbe: listening (listen-only, nothing is swallowed). Layout: \(keymap.layout.name) (\(keymap.layout.identifier)). Ctrl-C quits.")
if secureInput.isEnabled {
    let holder = SecureInput.holderProcessID.map { " (pid \($0))" } ?? ""
    print("secure input is ON\(holder): key events will not show until it is turned off")
}

let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
signal(SIGINT, SIG_IGN)
interrupt.setEventHandler {
    tap.stop()
    print("\nInputProbe: stopped")
    exit(0)
}
interrupt.resume()

RunLoop.main.run()
