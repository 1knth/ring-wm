import Carbon.HIToolbox
import CoreGraphics

/// A key that is the same on every layout and is bound by name.
struct NamedKey {
    let keyCode: CGKeyCode
    /// The X11 keysym first, then the aliases a config may also write.
    let names: [String]
    /// How menus show it.
    let label: String

    init(_ keyCode: Int, _ names: [String], _ label: String) {
        self.keyCode = CGKeyCode(keyCode)
        self.names = names
        self.label = label
    }
}

/// The fixed half of the keymap: what does not depend on the keyboard layout.
enum KeyNames {
    static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]

    static let keypadDigits = [
        kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
        kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
    ]

    /// PC keyboards send F13 to F15 for the three keys right of F12, so their X11 names land there.
    private static let functionKeyAliases = [13: "Print", 14: "Scroll_Lock", 15: "Pause"]

    static let named: [NamedKey] = {
        var keys = [
            NamedKey(kVK_Return, ["Return", "Enter"], "Return"),
            NamedKey(kVK_Escape, ["Escape", "Esc"], "Escape"),
            NamedKey(kVK_Tab, ["Tab"], "Tab"),
            NamedKey(kVK_Space, ["space"], "Space"),
            NamedKey(kVK_Delete, ["BackSpace"], "Backspace"),
            NamedKey(kVK_ForwardDelete, ["Delete"], "Delete"),
            NamedKey(kVK_Help, ["Insert", "Help"], "Insert"),
            NamedKey(kVK_Home, ["Home"], "Home"),
            NamedKey(kVK_End, ["End"], "End"),
            NamedKey(kVK_PageUp, ["Prior", "Page_Up"], "Page Up"),
            NamedKey(kVK_PageDown, ["Next", "Page_Down"], "Page Down"),
            NamedKey(kVK_LeftArrow, ["Left"], "Left"),
            NamedKey(kVK_RightArrow, ["Right"], "Right"),
            NamedKey(kVK_UpArrow, ["Up"], "Up"),
            NamedKey(kVK_DownArrow, ["Down"], "Down"),
            NamedKey(kVK_ContextualMenu, ["Menu"], "Menu"),
            NamedKey(kVK_JIS_Eisu, ["Eisu_toggle"], "Eisu"),
            NamedKey(kVK_JIS_Kana, ["Hiragana_Katakana"], "Kana"),
            NamedKey(kVK_ANSI_KeypadEnter, ["KP_Enter"], "Keypad Enter"),
            NamedKey(kVK_ANSI_KeypadPlus, ["KP_Add"], "Keypad +"),
            NamedKey(kVK_ANSI_KeypadMinus, ["KP_Subtract"], "Keypad -"),
            NamedKey(kVK_ANSI_KeypadMultiply, ["KP_Multiply"], "Keypad *"),
            NamedKey(kVK_ANSI_KeypadDivide, ["KP_Divide"], "Keypad /"),
            NamedKey(kVK_ANSI_KeypadDecimal, ["KP_Decimal"], "Keypad ."),
            NamedKey(kVK_ANSI_KeypadEquals, ["KP_Equal"], "Keypad ="),
            NamedKey(kVK_JIS_KeypadComma, ["KP_Separator"], "Keypad ,"),
            NamedKey(kVK_ANSI_KeypadClear, ["Clear", "Num_Lock"], "Clear"),
        ]
        for (index, keyCode) in functionKeys.enumerated() {
            let number = index + 1
            keys.append(NamedKey(keyCode, ["F\(number)"] + [functionKeyAliases[number]].compactMap { $0 }, "F\(number)"))
        }
        for (digit, keyCode) in keypadDigits.enumerated() {
            keys.append(NamedKey(keyCode, ["KP_\(digit)"], "Keypad \(digit)"))
        }
        return keys
    }()

    /// Lowercased name to key. X11 keysyms are case-sensitive, but no two of these differ only by case,
    /// so `return` and `RETURN` are accepted as well.
    static let namedByName: [String: NamedKey] = {
        var result: [String: NamedKey] = [:]
        for key in named {
            for name in key.names { result[name.lowercased()] = key }
        }
        return result
    }()

    static let namedByKeyCode: [CGKeyCode: NamedKey] = {
        Dictionary(named.map { ($0.keyCode, $0) }, uniquingKeysWith: { first, _ in first })
    }()

    /// The keys that report through `flagsChanged` rather than key down and up.
    static let modifierKeyCodes: Set<CGKeyCode> = Set([
        kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
        kVK_Control, kVK_RightControl, kVK_Function,
    ].map { CGKeyCode($0) })

    static let capsLockKeyCode = CGKeyCode(kVK_CapsLock)

    /// Key codes whose `UCKeyTranslate` output is not a character to bind: every named key, the keypad
    /// (bound as `KP_*`, and its digits must not shadow the number row), modifiers, and the media codes.
    static let nonCharacterKeyCodes: Set<CGKeyCode> = {
        var codes = Set(named.map(\.keyCode))
        codes.formUnion(modifierKeyCodes)
        codes.insert(capsLockKeyCode)
        codes.formUnion([kVK_VolumeUp, kVK_VolumeDown, kVK_Mute].map { CGKeyCode($0) })
        return codes
    }()

    /// The virtual key codes a keyboard can send as a character key.
    static let characterKeyCodes: [CGKeyCode] = (0..<128).map { CGKeyCode($0) }.filter { !nonCharacterKeyCodes.contains($0) }

    /// X11 keysym names for characters, the name a config uses first. `apostrophe` and `quoteright` are
    /// the same key; the first spelling listed for a character is the one shown back to the user.
    static let characterNames: [(name: String, character: String)] = [
        ("exclam", "!"), ("quotedbl", "\""), ("numbersign", "#"), ("dollar", "$"), ("percent", "%"),
        ("ampersand", "&"), ("apostrophe", "'"), ("quoteright", "'"), ("parenleft", "("), ("parenright", ")"),
        ("asterisk", "*"), ("plus", "+"), ("comma", ","), ("minus", "-"), ("period", "."), ("slash", "/"),
        ("colon", ":"), ("semicolon", ";"), ("less", "<"), ("equal", "="), ("greater", ">"), ("question", "?"),
        ("at", "@"), ("bracketleft", "["), ("backslash", "\\"), ("bracketright", "]"), ("asciicircum", "^"),
        ("underscore", "_"), ("grave", "`"), ("quoteleft", "`"), ("braceleft", "{"), ("bar", "|"),
        ("braceright", "}"), ("asciitilde", "~"),
        ("exclamdown", "¡"), ("cent", "¢"), ("sterling", "£"), ("currency", "¤"), ("yen", "¥"),
        ("brokenbar", "¦"), ("section", "§"), ("diaeresis", "¨"), ("copyright", "©"), ("ordfeminine", "ª"),
        ("guillemotleft", "«"), ("notsign", "¬"), ("registered", "®"), ("macron", "¯"), ("degree", "°"),
        ("plusminus", "±"), ("twosuperior", "²"), ("threesuperior", "³"), ("acute", "´"), ("mu", "µ"),
        ("paragraph", "¶"), ("periodcentered", "·"), ("cedilla", "¸"), ("onesuperior", "¹"),
        ("masculine", "º"), ("guillemotright", "»"), ("onequarter", "¼"), ("onehalf", "½"),
        ("threequarters", "¾"), ("questiondown", "¿"), ("multiply", "×"), ("division", "÷"),
        ("agrave", "à"), ("aacute", "á"), ("acircumflex", "â"), ("atilde", "ã"), ("adiaeresis", "ä"),
        ("aring", "å"), ("ae", "æ"), ("ccedilla", "ç"), ("egrave", "è"), ("eacute", "é"),
        ("ecircumflex", "ê"), ("ediaeresis", "ë"), ("igrave", "ì"), ("iacute", "í"), ("icircumflex", "î"),
        ("idiaeresis", "ï"), ("eth", "ð"), ("ntilde", "ñ"), ("ograve", "ò"), ("oacute", "ó"),
        ("ocircumflex", "ô"), ("otilde", "õ"), ("odiaeresis", "ö"), ("oslash", "ø"), ("ugrave", "ù"),
        ("uacute", "ú"), ("ucircumflex", "û"), ("udiaeresis", "ü"), ("yacute", "ý"), ("thorn", "þ"),
        ("ssharp", "ß"), ("ydiaeresis", "ÿ"), ("oe", "œ"), ("EuroSign", "€"),
        // A dead key is bound as the accent it types on its own, which is what the layout table holds for it.
        ("dead_grave", "`"), ("dead_acute", "´"), ("dead_circumflex", "^"), ("dead_tilde", "~"),
        ("dead_diaeresis", "¨"), ("dead_cedilla", "¸"), ("dead_macron", "¯"), ("dead_abovering", "°"),
    ]

    /// Lowercased keysym name to character. `Adiaeresis` and `adiaeresis` are the same key either way.
    static let characterByName: [String: String] = {
        Dictionary(characterNames.map { ($0.name.lowercased(), $0.character) }, uniquingKeysWith: { first, _ in first })
    }()

    static let nameByCharacter: [String: String] = {
        Dictionary(characterNames.map { ($0.character, $0.name) }, uniquingKeysWith: { first, _ in first })
    }()

    /// The US ANSI layout: where a character's key is when the active layout cannot type it.
    static let ansi: [(keyCode: Int, unshifted: String, shifted: String)] = [
        (kVK_ANSI_A, "a", "A"), (kVK_ANSI_B, "b", "B"), (kVK_ANSI_C, "c", "C"), (kVK_ANSI_D, "d", "D"),
        (kVK_ANSI_E, "e", "E"), (kVK_ANSI_F, "f", "F"), (kVK_ANSI_G, "g", "G"), (kVK_ANSI_H, "h", "H"),
        (kVK_ANSI_I, "i", "I"), (kVK_ANSI_J, "j", "J"), (kVK_ANSI_K, "k", "K"), (kVK_ANSI_L, "l", "L"),
        (kVK_ANSI_M, "m", "M"), (kVK_ANSI_N, "n", "N"), (kVK_ANSI_O, "o", "O"), (kVK_ANSI_P, "p", "P"),
        (kVK_ANSI_Q, "q", "Q"), (kVK_ANSI_R, "r", "R"), (kVK_ANSI_S, "s", "S"), (kVK_ANSI_T, "t", "T"),
        (kVK_ANSI_U, "u", "U"), (kVK_ANSI_V, "v", "V"), (kVK_ANSI_W, "w", "W"), (kVK_ANSI_X, "x", "X"),
        (kVK_ANSI_Y, "y", "Y"), (kVK_ANSI_Z, "z", "Z"),
        (kVK_ANSI_1, "1", "!"), (kVK_ANSI_2, "2", "@"), (kVK_ANSI_3, "3", "#"), (kVK_ANSI_4, "4", "$"),
        (kVK_ANSI_5, "5", "%"), (kVK_ANSI_6, "6", "^"), (kVK_ANSI_7, "7", "&"), (kVK_ANSI_8, "8", "*"),
        (kVK_ANSI_9, "9", "("), (kVK_ANSI_0, "0", ")"),
        (kVK_ANSI_Minus, "-", "_"), (kVK_ANSI_Equal, "=", "+"), (kVK_ANSI_LeftBracket, "[", "{"),
        (kVK_ANSI_RightBracket, "]", "}"), (kVK_ANSI_Backslash, "\\", "|"), (kVK_ANSI_Semicolon, ";", ":"),
        (kVK_ANSI_Quote, "'", "\""), (kVK_ANSI_Comma, ",", "<"), (kVK_ANSI_Period, ".", ">"),
        (kVK_ANSI_Slash, "/", "?"), (kVK_ANSI_Grave, "`", "~"), (kVK_ISO_Section, "§", "±"),
    ]

    private static let modifierKeysyms: Set<String> = [
        "shift_l", "shift_r", "control_l", "control_r", "alt_l", "alt_r", "meta_l", "meta_r",
        "super_l", "super_r", "hyper_l", "hyper_r", "iso_level3_shift", "iso_level5_shift", "mode_switch",
    ]

    private static let mediaPrefixes = ["xf86audio", "xf86monbrightness", "xf86kbdbrightness"]

    static let capsLockReason = "Caps Lock is a lock state on macOS and never arrives as a key press"
    static let modifierReason = "modifier keys report as flag changes, not key presses; use it as a modifier of another key"

    /// Why a name can never be bound here, for the names that are real keys elsewhere.
    static func rejection(of name: String) -> KeymapError? {
        let lowered = name.lowercased()
        if lowered == "caps_lock" || lowered == "shift_lock" {
            return .notBindable(name: name, reason: capsLockReason)
        }
        if modifierKeysyms.contains(lowered) {
            return .notBindable(name: name, reason: modifierReason)
        }
        if mediaPrefixes.contains(where: lowered.hasPrefix) {
            return .unsupported(name: name, reason: "macOS delivers media and brightness keys as system-defined events, not key codes, so they cannot be bound")
        }
        if lowered.hasPrefix("xf86") {
            return .unsupported(name: name, reason: "XF86 keys have no macOS key code by name; if the key sends one, bind it with bindcode")
        }
        return nil
    }
}
