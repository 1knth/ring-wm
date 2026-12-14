import CoreGraphics

/// The modifiers a binding can name. The left and right key of a pair are one modifier.
public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let control = Modifiers(rawValue: 1 << 0)
    public static let option = Modifiers(rawValue: 1 << 1)
    public static let shift = Modifiers(rawValue: 1 << 2)
    public static let command = Modifiers(rawValue: 1 << 3)

    /// In the order macOS draws them in menus.
    private static let table: [(modifier: Modifiers, flag: CGEventFlags, symbol: String, configName: String)] = [
        (.control, .maskControl, "⌃", "Ctrl"),
        (.option, .maskAlternate, "⌥", "Mod1"),
        (.shift, .maskShift, "⇧", "Shift"),
        (.command, .maskCommand, "⌘", "Mod4"),
    ]

    /// The four modifiers out of an event's flags. Caps lock, fn, the numeric-pad and help flags and the
    /// left/right device bits are dropped, so `Ctrl+Left` matches however the keyboard reports the arrow key.
    public init(_ flags: CGEventFlags) {
        self = Self.table.reduce(into: []) { result, entry in
            if flags.contains(entry.flag) { result.insert(entry.modifier) }
        }
    }

    public var eventFlags: CGEventFlags {
        Self.table.reduce(into: []) { result, entry in
            if contains(entry.modifier) { result.insert(entry.flag) }
        }
    }

    /// `⌃⌥⇧⌘`, each present modifier in menu order.
    public var symbols: String {
        Self.table.filter { contains($0.modifier) }.map(\.symbol).joined()
    }

    /// The i3 spelling, `Ctrl+Mod1+Shift+Mod4`; empty for no modifiers. `Mod1` is Option and `Mod4` Command.
    public var configString: String {
        Self.table.filter { contains($0.modifier) }.map(\.configName).joined(separator: "+")
    }

    /// One modifier from the name a config uses, whatever its case: `Shift`, `Ctrl`/`Control`,
    /// `Mod1`/`Alt`/`Option`/`Opt`, `Mod4`/`Super`/`Cmd`/`Command`/`Win`. Nil for anything else,
    /// including the X11 modifiers macOS has no key for (`Mod2`, `Mod3`, `Mod5`).
    public init?(name: String) {
        switch name.lowercased() {
        case "shift": self = .shift
        case "ctrl", "control": self = .control
        case "mod1", "alt", "option", "opt": self = .option
        case "mod4", "super", "cmd", "command", "win": self = .command
        default: return nil
        }
    }
}

extension Modifiers: CustomStringConvertible {
    public var description: String {
        isEmpty ? "none" : configString
    }
}
