import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Why a name after `bindsym` or a number after `bindcode` has no key.
public enum KeymapError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Nothing was written where the key belongs.
    case empty
    /// A real key that can never be a binding here, such as `Caps_Lock` or a modifier key.
    case notBindable(name: String, reason: String)
    /// A key X11 has and macOS does not deliver as a key code, such as `XF86AudioMute`.
    case unsupported(name: String, reason: String)
    /// Not a keysym this keymap knows.
    case unknownKey(name: String)
    /// A character no selected layout types and that has no US ANSI position either.
    case noKeyForCharacter(String, layout: String)
    /// `bindcode` was not given a virtual key code.
    case invalidKeyCode(String)

    public var description: String {
        switch self {
        case .empty:
            return "no key given"
        case .notBindable(let name, let reason):
            return "'\(name)' cannot be bound: \(reason)"
        case .unsupported(let name, let reason):
            return "'\(name)' is not supported: \(reason)"
        case .unknownKey(let name):
            return "unknown key '\(name)'"
        case .noKeyForCharacter(let character, let layout):
            return "no key types '\(character)' on the \(layout) layout, and it has no US ANSI position"
        case .invalidKeyCode(let text):
            return "'\(text)' is not a macOS virtual key code (a number from 0 to 65535)"
        }
    }
}

/// A key a config named, as the virtual key code the tap matches on.
public struct ResolvedKey: Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        /// A key bound by name, the same on every layout: `Return`, `F5`, `KP_1`.
        case named
        /// The key that types the character on the active layout. `shifted` is true when only its Shift
        /// level does (`exclam` is Shift+1 on US, `1` is Shift+& on AZERTY). The key code is the same
        /// either way; whether Shift must be held is up to the binding's modifiers, which are matched
        /// exactly as written.
        case layout(shifted: Bool)
        /// The active layout cannot type it; this is its key on the user's Latin layout.
        case asciiLayout(shifted: Bool)
        /// No selected layout types it; this is its key on a US ANSI keyboard.
        case ansiPosition
        /// `bindcode`: the number as written.
        case keyCode
    }

    public var keyCode: CGKeyCode
    public var origin: Origin
    /// Set when the key was found somewhere other than the active layout, in words fit for a config warning.
    public var note: String?

    public init(keyCode: CGKeyCode, origin: Origin, note: String? = nil) {
        self.keyCode = keyCode
        self.origin = origin
        self.note = note
    }

    /// True when the active layout has no key for the character and a stand-in position was used.
    public var isFallback: Bool {
        switch origin {
        case .asciiLayout, .ansiPosition: return true
        case .named, .layout, .keyCode: return false
        }
    }
}

/// Names to key codes and back, through the keyboard layout that is active now.
///
/// The table is rebuilt when the input source changes; `onLayoutChange` then tells the owner, whose
/// bindings hold key codes resolved against the old layout and need resolving again. Main thread only.
public final class Keymap {
    public private(set) var layout: KeyboardLayout
    public private(set) var asciiLayout: KeyboardLayout?
    /// Called on the main thread after the layout tables changed. Not called when the input source
    /// changed to one that types the same characters on the same keys.
    public var onLayoutChange: ((KeyboardLayout) -> Void)?

    private let source: KeyboardLayoutSource

    public init(source: KeyboardLayoutSource = SystemKeyboardLayoutSource()) {
        self.source = source
        layout = source.currentLayout()
        asciiLayout = source.asciiCapableLayout()
        source.setChangeHandler { [weak self] in self?.reload() }
    }

    deinit {
        source.setChangeHandler(nil)
    }

    /// Reads the layout again. Returns whether anything changed, having told `onLayoutChange` if so.
    @discardableResult
    public func reload() -> Bool {
        let current = source.currentLayout()
        let ascii = source.asciiCapableLayout()
        guard current != layout || ascii != asciiLayout else { return false }
        layout = current
        asciiLayout = ascii
        onLayoutChange?(current)
        return true
    }

    // MARK: Names to key codes

    /// The key for what a config wrote after `bindsym`: a keysym name (`Return`, `KP_Add`, `minus`,
    /// `adiaeresis`, `U+00E4`) or a literal character (`a`, `-`, `ä`). Names are matched whatever their case.
    public func resolve(keysym text: String) throws(KeymapError) -> ResolvedKey {
        let name = text.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw .empty }
        if name.count == 1 { return try resolve(character: name, writtenAs: name) }
        if let rejection = KeyNames.rejection(of: name) { throw rejection }
        let lowered = name.lowercased()
        if let key = KeyNames.namedByName[lowered] {
            return ResolvedKey(keyCode: key.keyCode, origin: .named)
        }
        if let character = KeyNames.characterByName[lowered] ?? Self.unicodeKeysym(lowered) {
            return try resolve(character: character, writtenAs: name)
        }
        throw .unknownKey(name: name)
    }

    /// The key for what a config wrote after `bindcode`: a macOS virtual key code, decimal or `0x` hex.
    public func resolve(bindcode text: String) throws(KeymapError) -> ResolvedKey {
        let digits = text.trimmingCharacters(in: .whitespaces)
        let lowered = digits.lowercased()
        let value = lowered.hasPrefix("0x") ? Int(lowered.dropFirst(2), radix: 16) : Int(digits)
        guard let value, let keyCode = CGKeyCode(exactly: value) else { throw .invalidKeyCode(text) }
        return try resolve(bindcode: keyCode)
    }

    public func resolve(bindcode keyCode: CGKeyCode) throws(KeymapError) -> ResolvedKey {
        if keyCode == KeyNames.capsLockKeyCode {
            throw .notBindable(name: "bindcode \(keyCode)", reason: KeyNames.capsLockReason)
        }
        if KeyNames.modifierKeyCodes.contains(keyCode) {
            throw .notBindable(name: "bindcode \(keyCode)", reason: KeyNames.modifierReason)
        }
        return ResolvedKey(keyCode: keyCode, origin: .keyCode)
    }

    /// X11's Unicode keysyms: `U+00E4`, `U00E4`, `u20ac`.
    private static func unicodeKeysym(_ lowered: String) -> String? {
        guard lowered.hasPrefix("u") else { return nil }
        var hex = lowered.dropFirst()
        if hex.hasPrefix("+") { hex = hex.dropFirst() }
        guard (4...6).contains(hex.count), let value = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(value)
        else { return nil }
        return String(Character(scalar))
    }

    /// The spellings of a character worth looking for: itself, then the other case, because `A` is
    /// bound to the key that types `a` and `É` to the key that types `é`.
    private static func spellings(of character: String) -> [String] {
        var result = [character]
        for variant in [character.lowercased(), character.uppercased()] where !result.contains(variant) {
            result.append(variant)
        }
        return result
    }

    private static func key(typing character: String, on layout: KeyboardLayout) -> (keyCode: CGKeyCode, shifted: Bool)? {
        for spelling in spellings(of: character) {
            if let key = layout.key(typing: spelling) { return key }
        }
        return nil
    }

    private func resolve(character: String, writtenAs name: String) throws(KeymapError) -> ResolvedKey {
        if let key = Self.key(typing: character, on: layout) {
            return ResolvedKey(keyCode: key.keyCode, origin: .layout(shifted: key.shifted))
        }
        if let asciiLayout, let key = Self.key(typing: character, on: asciiLayout) {
            return ResolvedKey(keyCode: key.keyCode, origin: .asciiLayout(shifted: key.shifted),
                               note: "the \(layout.name) layout has no '\(name)' key; bound where it is on \(asciiLayout.name)")
        }
        if let key = Self.key(typing: character, on: .ansi) {
            return ResolvedKey(keyCode: key.keyCode, origin: .ansiPosition,
                               note: "the \(layout.name) layout has no '\(name)' key; bound to its US ANSI position")
        }
        throw .noKeyForCharacter(name, layout: layout.name)
    }

    // MARK: Key codes to names

    /// What menus and logs show for a key: `⌥⇧H`, `⌥Return`, `⌃⌘Page Up`. Modifiers come in menu
    /// order, then the name of a named key or the capital of what the key types on the active layout.
    public func displayString(keyCode: CGKeyCode, modifiers: Modifiers = []) -> String {
        modifiers.symbols + label(for: keyCode)
    }

    /// The key alone, as `displayString` shows it.
    public func label(for keyCode: CGKeyCode) -> String {
        if let key = KeyNames.namedByKeyCode[keyCode] { return key.label }
        guard let character = character(for: keyCode) else { return "Key \(keyCode)" }
        let capital = character.uppercased()
        // "ß" would become "SS", which is not what the key cap says.
        return capital.count == character.count ? capital : character
    }

    /// The name to write after `bindsym` for this key: the keysym of a named key, a letter or digit as
    /// itself, other characters by keysym name where one exists. Nil when only `bindcode` can name it.
    public func keysymName(for keyCode: CGKeyCode) -> String? {
        if let key = KeyNames.namedByKeyCode[keyCode] { return key.names[0] }
        guard let character = character(for: keyCode) else { return nil }
        return KeyNames.nameByCharacter[character] ?? character
    }

    /// `bindsym Mod1+Shift+h` in config form, or `bindcode Mod1+93` for a key without a name.
    public func configString(keyCode: CGKeyCode, modifiers: Modifiers = []) -> String {
        let prefix = modifiers.isEmpty ? "" : modifiers.configString + "+"
        if let name = keysymName(for: keyCode) { return "bindsym \(prefix)\(name)" }
        return "bindcode \(prefix)\(keyCode)"
    }

    private func character(for keyCode: CGKeyCode) -> String? {
        layout.character(for: keyCode) ?? asciiLayout?.character(for: keyCode) ?? KeyboardLayout.ansi.character(for: keyCode)
    }
}
