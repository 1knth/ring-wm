import CoreGraphics

/// The owner's name for a binding. The tap hands it back when the binding fires and never looks inside.
/// A delivery queued just before a mode switch arrives just after it, so identifiers should be unique
/// across every set the owner installs, not only within one.
public struct BindingID: RawRepresentable, Hashable, Sendable, ExpressibleByIntegerLiteral, CustomStringConvertible {
    public var rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: Int) {
        self.rawValue = rawValue
    }

    public init(integerLiteral value: Int) {
        self.rawValue = value
    }

    public var description: String {
        "#\(rawValue)"
    }
}

/// `bindsym [--release] <modifiers>+<key>` or `bindcode`, resolved to a virtual key code.
public struct KeyBinding: Hashable, Sendable {
    public struct Flags: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8

        public init(rawValue: UInt8) {
            self.rawValue = rawValue
        }

        /// `--release`: fire when the key comes up instead of when it goes down.
        public static let onRelease = Flags(rawValue: 1 << 0)
        /// Fire once per press; holding the key does not repeat the command.
        public static let noRepeat = Flags(rawValue: 1 << 1)
    }

    public var keyCode: CGKeyCode
    public var modifiers: Modifiers
    public var flags: Flags
    public var id: BindingID

    public init(keyCode: CGKeyCode, modifiers: Modifiers = [], flags: Flags = [], id: BindingID) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.flags = flags
        self.id = id
    }

    public var onRelease: Bool { flags.contains(.onRelease) }
    public var noRepeat: Bool { flags.contains(.noRepeat) }
}

/// Mouse buttons by their X11 numbers, which is what `bindsym button<n>` counts in.
public enum MouseButton {
    public static let left = 1
    public static let middle = 2
    public static let right = 3
    public static let scrollUp = 4
    public static let scrollDown = 5
    public static let scrollLeft = 6
    public static let scrollRight = 7
    public static let back = 8
    public static let forward = 9

    /// Buttons 4 to 7 are the wheel; they arrive as scroll events and have no press and release of their own.
    public static func isScroll(_ number: Int) -> Bool {
        (scrollUp...scrollRight).contains(number)
    }

    /// The X11 number for a Quartz button number (0 left, 1 right, 2 middle, 3 back, 4 forward, …).
    public static func number(forQuartzButton button: Int) -> Int {
        switch button {
        case 0: return left
        case 1: return right
        case 2: return middle
        default: return button + 5
        }
    }

    /// The Quartz button number for an X11 one, nil for the wheel and for numbers that are not buttons.
    public static func quartzButton(for number: Int) -> Int? {
        switch number {
        case left: return 0
        case right: return 1
        case middle: return 2
        case let other where other >= back: return other - 5
        default: return nil
        }
    }

    /// `button1`…`button<n>` as a config writes it, whatever its case; nil for anything else.
    public static func number(named name: String) -> Int? {
        let lowered = name.lowercased()
        guard lowered.hasPrefix("button") else { return nil }
        let digits = lowered.dropFirst("button".count)
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
              let number = Int(digits), number >= 1 else { return nil }
        return number
    }
}

/// What the pointer is over, as far as mouse bindings care. Only the owner knows; the tap asks it.
public enum PointerRegion: Hashable, Sendable {
    /// The title bar (or tab) of a managed window.
    case titlebar
    /// The border of a managed window.
    case border
    /// Inside a managed window.
    case content
    /// The desktop: no window at all. i3 runs `--whole-window` bindings on the root window too.
    case root
}

/// `bindsym [--release] [--border] [--whole-window] [--exclude-titlebar] <modifiers>+button<n>`.
public struct MouseBinding: Hashable, Sendable {
    public struct Flags: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8

        public init(rawValue: UInt8) {
            self.rawValue = rawValue
        }

        public static let onRelease = Flags(rawValue: 1 << 0)
        public static let wholeWindow = Flags(rawValue: 1 << 1)
        public static let border = Flags(rawValue: 1 << 2)
        public static let excludeTitlebar = Flags(rawValue: 1 << 3)
    }

    /// X11 button number, see `MouseButton`.
    public var button: Int
    public var modifiers: Modifiers
    public var flags: Flags
    public var id: BindingID

    public init(button: Int, modifiers: Modifiers = [], flags: Flags = [], id: BindingID) {
        self.button = button
        self.modifiers = modifiers
        self.flags = flags
        self.id = id
    }

    public var onRelease: Bool { flags.contains(.onRelease) }

    /// i3's rule for where a mouse binding counts: on the title bar unless `--exclude-titlebar`, inside
    /// the window and on the desktop only with `--whole-window`, on the border only with `--border`.
    public func applies(in region: PointerRegion) -> Bool {
        switch region {
        case .titlebar: return !flags.contains(.excludeTitlebar)
        case .content, .root: return flags.contains(.wholeWindow)
        case .border: return flags.contains(.border)
        }
    }
}

/// Everything that is bound at one moment: one mode of one config. Replaced as a whole.
public struct BindingSet: Equatable, Sendable {
    public var keys: [KeyBinding]
    public var mouse: [MouseBinding]

    public init(keys: [KeyBinding] = [], mouse: [MouseBinding] = []) {
        self.keys = keys
        self.mouse = mouse
    }

    public static let empty = BindingSet()
}
