import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// What each character key types on one keyboard layout, plain and with Shift.
public struct KeyboardLayout: Equatable, Sendable {
    /// The input source ID, such as `com.apple.keylayout.German`.
    public let identifier: String
    /// The name the system shows for it.
    public let name: String
    public let unshifted: [CGKeyCode: String]
    public let shifted: [CGKeyCode: String]

    private let unshiftedKeys: [String: CGKeyCode]
    private let shiftedKeys: [String: CGKeyCode]

    /// Entries for keys that are bound by name (Return, the keypad, …) and entries that are not printable
    /// characters are dropped, so a table read straight off `UCKeyTranslate` can be passed in as it is.
    public init(identifier: String, name: String, unshifted: [CGKeyCode: String], shifted: [CGKeyCode: String]) {
        self.identifier = identifier
        self.name = name
        self.unshifted = unshifted.filter(Self.isBindable)
        self.shifted = shifted.filter(Self.isBindable)
        self.unshiftedKeys = Self.keysByCharacter(self.unshifted)
        self.shiftedKeys = Self.keysByCharacter(self.shifted)
    }

    /// The key that types `character`: on the plain level if any key does, otherwise with Shift.
    public func key(typing character: String) -> (keyCode: CGKeyCode, shifted: Bool)? {
        if let keyCode = unshiftedKeys[character] { return (keyCode, false) }
        if let keyCode = shiftedKeys[character] { return (keyCode, true) }
        return nil
    }

    public func character(for keyCode: CGKeyCode, shifted: Bool = false) -> String? {
        (shifted ? self.shifted : unshifted)[keyCode]
    }

    /// A copy with some keys typing something else. Layouts differ from one another in a handful of
    /// keys, so this is how a test or a caller describes one.
    public func replacing(identifier: String, name: String,
                          _ keys: [CGKeyCode: (unshifted: String, shifted: String)]) -> KeyboardLayout {
        var unshifted = self.unshifted
        var shifted = self.shifted
        for (keyCode, characters) in keys {
            unshifted[keyCode] = characters.unshifted
            shifted[keyCode] = characters.shifted
        }
        return KeyboardLayout(identifier: identifier, name: name, unshifted: unshifted, shifted: shifted)
    }

    /// US ANSI, the positions `bindsym` falls back to when the active layout has no key for a character.
    public static let ansi = KeyboardLayout(
        identifier: "ring.ansi", name: "US ANSI",
        unshifted: Dictionary(uniqueKeysWithValues: KeyNames.ansi.map { (CGKeyCode($0.keyCode), $0.unshifted) }),
        shifted: Dictionary(uniqueKeysWithValues: KeyNames.ansi.map { (CGKeyCode($0.keyCode), $0.shifted) }))

    private static func isBindable(_ entry: (key: CGKeyCode, value: String)) -> Bool {
        guard !KeyNames.nonCharacterKeyCodes.contains(entry.key), !entry.value.isEmpty else { return false }
        return entry.value.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .privateUse, .surrogate, .unassigned, .spaceSeparator, .lineSeparator,
                 .paragraphSeparator:
                return false
            default:
                return true
            }
        }
    }

    /// When two keys type the same character the lower key code wins, the ISO and JIS extra keys last:
    /// a key every keyboard has is the better one to bind.
    private static func keysByCharacter(_ table: [CGKeyCode: String]) -> [String: CGKeyCode] {
        let extraKeys: Set<CGKeyCode> = [CGKeyCode(kVK_ISO_Section), CGKeyCode(kVK_JIS_Yen), CGKeyCode(kVK_JIS_Underscore)]
        let ordered = table.keys.sorted { first, second in
            (extraKeys.contains(first) ? 1 : 0, first) < (extraKeys.contains(second) ? 1 : 0, second)
        }
        var result: [String: CGKeyCode] = [:]
        for keyCode in ordered {
            if let character = table[keyCode], result[character] == nil { result[character] = keyCode }
        }
        return result
    }
}

/// Where the keymap gets its layout from. The system one reads Text Input Sources; tests inject tables.
public protocol KeyboardLayoutSource: AnyObject {
    /// The layout keys are typed through right now.
    func currentLayout() -> KeyboardLayout
    /// The Latin layout the user last used, when the current one is not it (Cyrillic, Greek, …): the
    /// place to look for `h` before giving up on the user's own layouts. Nil when there is no other.
    func asciiCapableLayout() -> KeyboardLayout?
    /// Calls `handler` on the main thread whenever the selected input source changes. One handler at a
    /// time; nil stops the calls.
    func setChangeHandler(_ handler: (() -> Void)?)
}

/// The layouts macOS has selected, read with `UCKeyTranslate`. Main thread only, as Text Input Sources is.
public final class SystemKeyboardLayoutSource: NSObject, KeyboardLayoutSource {
    private var changeHandler: (() -> Void)?

    public override init() {
        super.init()
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    public func currentLayout() -> KeyboardLayout {
        if let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(), let layout = Self.layout(of: source) {
            return layout
        }
        // An input source without Unicode layout data: use the Latin one, then the built-in table.
        if let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let layout = Self.layout(of: source) {
            return layout
        }
        return .ansi
    }

    public func asciiCapableLayout() -> KeyboardLayout? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              Self.string(kTISPropertyInputSourceID, of: source) != Self.string(kTISPropertyInputSourceID, of: current)
        else { return nil }
        return Self.layout(of: source)
    }

    public func setChangeHandler(_ handler: (() -> Void)?) {
        let center = DistributedNotificationCenter.default()
        let name = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        if changeHandler != nil { center.removeObserver(self, name: name, object: nil) }
        changeHandler = handler
        // A window manager is never the active app, and the default behaviour holds distributed
        // notifications back until it is.
        if handler != nil {
            center.addObserver(self, selector: #selector(inputSourceChanged), name: name, object: nil,
                               suspensionBehavior: .deliverImmediately)
        }
    }

    @objc private func inputSourceChanged() {
        changeHandler?()
    }

    private static func string(_ property: CFString, of source: TISInputSource) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, property) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    private static func layout(of source: TISInputSource) -> KeyboardLayout? {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        let keyboardType = UInt32(LMGetKbdType())
        var unshifted: [CGKeyCode: String] = [:]
        var shifted: [CGKeyCode: String] = [:]
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            for keyCode in KeyNames.characterKeyCodes {
                unshifted[keyCode] = translate(layout, keyCode: keyCode, shift: false, keyboardType: keyboardType)
                shifted[keyCode] = translate(layout, keyCode: keyCode, shift: true, keyboardType: keyboardType)
            }
        }
        guard !unshifted.isEmpty else { return nil }
        let identifier = string(kTISPropertyInputSourceID, of: source) ?? "unknown"
        return KeyboardLayout(identifier: identifier, name: string(kTISPropertyLocalizedName, of: source) ?? identifier,
                              unshifted: unshifted, shifted: shifted)
    }

    /// What the key shows on its cap: a dead key gives its accent instead of waiting for the next key.
    private static func translate(_ layout: UnsafePointer<UCKeyboardLayout>, keyCode: CGKeyCode, shift: Bool,
                                  keyboardType: UInt32) -> String? {
        var deadKeyState: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let modifierKeyState = shift ? UInt32(shiftKey >> 8) & 0xFF : 0
        let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), modifierKeyState, keyboardType,
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState, characters.count,
                                    &length, &characters)
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: characters, count: length)
    }
}
