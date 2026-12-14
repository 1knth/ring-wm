import CoreGraphics
@testable import RingInput
import Testing

@Suite struct KeymapNamedKeyTests {
    let keymap = Keymap(source: FakeLayoutSource(.ansi))

    /// Every named key from the brief, with the virtual key code it must resolve to, written out by hand.
    static let expected: [(String, CGKeyCode)] = [
        ("Return", 36), ("Enter", 36), ("Escape", 53), ("Esc", 53), ("Tab", 48), ("space", 49),
        ("BackSpace", 51), ("Delete", 117), ("Insert", 114), ("Help", 114), ("Home", 115), ("End", 119),
        ("Prior", 116), ("Page_Up", 116), ("Next", 121), ("Page_Down", 121),
        ("Left", 123), ("Right", 124), ("Up", 126), ("Down", 125),
        ("F1", 122), ("F2", 120), ("F3", 99), ("F4", 118), ("F5", 96), ("F6", 97), ("F7", 98), ("F8", 100),
        ("F9", 101), ("F10", 109), ("F11", 103), ("F12", 111), ("F13", 105), ("F14", 107), ("F15", 113),
        ("F16", 106), ("F17", 64), ("F18", 79), ("F19", 80), ("F20", 90),
        ("KP_0", 82), ("KP_1", 83), ("KP_2", 84), ("KP_3", 85), ("KP_4", 86), ("KP_5", 87), ("KP_6", 88),
        ("KP_7", 89), ("KP_8", 91), ("KP_9", 92),
        ("KP_Enter", 76), ("KP_Add", 69), ("KP_Subtract", 78), ("KP_Multiply", 67), ("KP_Divide", 75),
        ("KP_Decimal", 65), ("KP_Equal", 81),
        ("Menu", 110), ("Clear", 71), ("Print", 105), ("Scroll_Lock", 107), ("Pause", 113),
    ]

    @Test func everyNamedKeyResolves() throws {
        for (name, code) in Self.expected {
            let key = try keymap.resolve(keysym: name)
            #expect(key.keyCode == code, "\(name)")
            #expect(key.origin == .named, "\(name)")
            #expect(key.note == nil, "\(name)")
            #expect(!key.isFallback, "\(name)")
        }
    }

    @Test func namedKeysIgnoreCaseAndSurroundingSpace() throws {
        #expect(try keymap.resolve(keysym: "return").keyCode == 36)
        #expect(try keymap.resolve(keysym: "ESCAPE").keyCode == 53)
        #expect(try keymap.resolve(keysym: "kp_add").keyCode == 69)
        #expect(try keymap.resolve(keysym: " Tab ").keyCode == 48)
    }

    @Test func namedKeysDoNotDependOnTheLayout() throws {
        let german = Keymap(source: FakeLayoutSource(Layouts.qwertz))
        let russian = Keymap(source: FakeLayoutSource(Layouts.cyrillic))
        for (name, code) in Self.expected {
            #expect(try german.resolve(keysym: name).keyCode == code)
            #expect(try russian.resolve(keysym: name).keyCode == code)
        }
    }

    @Test func capsLockIsNotBindable() {
        for name in ["Caps_Lock", "caps_lock", "Shift_Lock"] {
            #expect {
                try keymap.resolve(keysym: name)
            } throws: { error in
                guard case .notBindable(let reported, let reason) = error as? KeymapError else { return false }
                return reported == name && reason.contains("Caps Lock")
            }
        }
    }

    @Test func modifierKeysAreNotBindableAsKeys() {
        for name in ["Shift_L", "Control_R", "Alt_L", "Super_L", "Meta_R", "ISO_Level3_Shift"] {
            #expect(throws: KeymapError.notBindable(name: name, reason: KeyNames.modifierReason)) {
                try keymap.resolve(keysym: name)
            }
        }
    }

    @Test func mediaKeysAreUnsupportedWithAReason() {
        for name in ["XF86AudioMute", "XF86AudioRaiseVolume", "XF86AudioLowerVolume", "XF86AudioPlay",
                     "XF86AudioNext", "XF86MonBrightnessUp", "XF86MonBrightnessDown"] {
            #expect {
                try keymap.resolve(keysym: name)
            } throws: { error in
                guard case .unsupported(let reported, let reason) = error as? KeymapError else { return false }
                return reported == name && reason.contains("system-defined events")
            }
        }
        #expect {
            try keymap.resolve(keysym: "XF86Calculator")
        } throws: { error in
            guard case .unsupported(_, let reason) = error as? KeymapError else { return false }
            return reason.contains("bindcode")
        }
    }

    @Test func unknownAndEmptyNames() {
        #expect(throws: KeymapError.unknownKey(name: "Hyperdrive")) { try keymap.resolve(keysym: "Hyperdrive") }
        #expect(throws: KeymapError.empty) { try keymap.resolve(keysym: "") }
        #expect(throws: KeymapError.empty) { try keymap.resolve(keysym: "   ") }
    }

    @Test func errorsDescribeThemselves() {
        #expect(KeymapError.unknownKey(name: "Foo").description == "unknown key 'Foo'")
        #expect(KeymapError.invalidKeyCode("x").description.contains("virtual key code"))
        #expect(KeymapError.noKeyForCharacter("€", layout: "US ANSI").description.contains("US ANSI"))
    }
}

@Suite struct KeymapBindcodeTests {
    let keymap = Keymap(source: FakeLayoutSource(.ansi))

    @Test func numbersAreUsedAsIs() throws {
        #expect(try keymap.resolve(bindcode: "36") == ResolvedKey(keyCode: 36, origin: .keyCode))
        #expect(try keymap.resolve(bindcode: "0").keyCode == 0)
        #expect(try keymap.resolve(bindcode: "0x7b").keyCode == 0x7B)
        #expect(try keymap.resolve(bindcode: "0X24").keyCode == 0x24)
        #expect(try keymap.resolve(bindcode: " 93 ").keyCode == 93)
        #expect(try keymap.resolve(bindcode: CGKeyCode(10)).keyCode == 10)
    }

    @Test func invalidNumbersAreRejected() {
        for text in ["", "abc", "-1", "65536", "0x", "12.5", "0xZZ"] {
            #expect(throws: KeymapError.invalidKeyCode(text)) { try keymap.resolve(bindcode: text) }
        }
    }

    @Test func codesThatNeverArriveAsKeyPressesAreRejected() {
        // Caps Lock and the modifier keys only ever report flag changes.
        for code: CGKeyCode in [57, 55, 54, 56, 60, 58, 61, 59, 62, 63] {
            #expect {
                try keymap.resolve(bindcode: code)
            } throws: { error in
                guard case .notBindable = error as? KeymapError else { return false }
                return true
            }
        }
    }
}

@Suite struct KeymapCharacterTests {
    @Test func ansiCharactersByNameAndLiteral() throws {
        let keymap = Keymap(source: FakeLayoutSource(.ansi))
        let expected: [(String, CGKeyCode)] = [
            ("a", 0x00), ("z", 0x06), ("q", 0x0C), ("l", 0x25), ("0", 0x1D), ("1", 0x12), ("9", 0x19),
            ("minus", 0x1B), ("-", 0x1B), ("equal", 0x18), ("=", 0x18), ("comma", 0x2B), (",", 0x2B),
            ("period", 0x2F), (".", 0x2F), ("slash", 0x2C), ("/", 0x2C), ("backslash", 0x2A), ("\\", 0x2A),
            ("semicolon", 0x29), (";", 0x29), ("apostrophe", 0x27), ("'", 0x27), ("grave", 0x32), ("`", 0x32),
            ("bracketleft", 0x21), ("[", 0x21), ("bracketright", 0x1E), ("]", 0x1E),
        ]
        for (name, code) in expected {
            let key = try keymap.resolve(keysym: name)
            #expect(key.keyCode == code, "\(name)")
            #expect(key.origin == .layout(shifted: false), "\(name)")
            #expect(key.note == nil, "\(name)")
        }
    }

    @Test func everyLetterAndDigitResolvesOnAnsi() throws {
        let keymap = Keymap(source: FakeLayoutSource(.ansi))
        for character in "abcdefghijklmnopqrstuvwxyz0123456789" {
            let key = try keymap.resolve(keysym: String(character))
            #expect(KeyboardLayout.ansi.character(for: key.keyCode) == String(character))
        }
    }

    @Test func shiftedCharactersReportTheShiftLevel() throws {
        let keymap = Keymap(source: FakeLayoutSource(.ansi))
        #expect(try keymap.resolve(keysym: "exclam") == ResolvedKey(keyCode: Code.one, origin: .layout(shifted: true)))
        #expect(try keymap.resolve(keysym: "!").keyCode == Code.one)
        #expect(try keymap.resolve(keysym: "plus") == ResolvedKey(keyCode: 0x18, origin: .layout(shifted: true)))
        #expect(try keymap.resolve(keysym: "Q") == ResolvedKey(keyCode: Code.q, origin: .layout(shifted: true)))
    }

    @Test func capitalNamesFindTheLetterKey() throws {
        let keymap = Keymap(source: FakeLayoutSource(Layouts.qwertz))
        #expect(try keymap.resolve(keysym: "Adiaeresis").keyCode == 0x27)
        #expect(try keymap.resolve(keysym: "Ü").keyCode == 0x21)
    }

    @Test func qwertzBindsTheKeyThatTypesTheCharacter() throws {
        let keymap = Keymap(source: FakeLayoutSource(Layouts.qwertz))
        #expect(try keymap.resolve(keysym: "z") == ResolvedKey(keyCode: Code.y, origin: .layout(shifted: false)))
        #expect(try keymap.resolve(keysym: "y") == ResolvedKey(keyCode: Code.z, origin: .layout(shifted: false)))
        #expect(try keymap.resolve(keysym: "minus").keyCode == 0x2C)
        #expect(try keymap.resolve(keysym: "-").keyCode == 0x2C)
        #expect(try keymap.resolve(keysym: "adiaeresis") == ResolvedKey(keyCode: 0x27, origin: .layout(shifted: false)))
        #expect(try keymap.resolve(keysym: "ä").keyCode == 0x27)
        #expect(try keymap.resolve(keysym: "ssharp").keyCode == 0x1B)
        #expect(try keymap.resolve(keysym: "numbersign").keyCode == 0x2A)
        #expect(try keymap.resolve(keysym: "asciicircum") == ResolvedKey(keyCode: 0x0A, origin: .layout(shifted: false)))
        #expect(try keymap.resolve(keysym: "dead_acute").keyCode == 0x18)
        // Only on the Shift level: the shifted key is used, and the result says so.
        #expect(try keymap.resolve(keysym: "slash") == ResolvedKey(keyCode: Code.seven, origin: .layout(shifted: true)))
        #expect(try keymap.resolve(keysym: "semicolon") == ResolvedKey(keyCode: 0x2B, origin: .layout(shifted: true)))
        #expect(try keymap.resolve(keysym: "equal") == ResolvedKey(keyCode: 0x1D, origin: .layout(shifted: true)))
        #expect(try keymap.resolve(keysym: "section") == ResolvedKey(keyCode: 0x14, origin: .layout(shifted: true)))
    }

    @Test func azertyBindsTheKeyThatTypesTheCharacter() throws {
        let keymap = Keymap(source: FakeLayoutSource(Layouts.azerty))
        #expect(try keymap.resolve(keysym: "a").keyCode == Code.q)
        #expect(try keymap.resolve(keysym: "q").keyCode == Code.a)
        #expect(try keymap.resolve(keysym: "z").keyCode == Code.w)
        #expect(try keymap.resolve(keysym: "w").keyCode == Code.z)
        #expect(try keymap.resolve(keysym: "m").keyCode == 0x29)
        #expect(try keymap.resolve(keysym: "ampersand") == ResolvedKey(keyCode: Code.one, origin: .layout(shifted: false)))
        #expect(try keymap.resolve(keysym: "eacute").keyCode == Code.two)
        // Digits are on the Shift level of the number row.
        #expect(try keymap.resolve(keysym: "1") == ResolvedKey(keyCode: Code.one, origin: .layout(shifted: true)))
        #expect(try keymap.resolve(keysym: "0") == ResolvedKey(keyCode: 0x1D, origin: .layout(shifted: true)))
        #expect(try keymap.resolve(keysym: "at").keyCode == 0x0A)
    }

    @Test func missingCharacterFallsBackToTheAnsiPositionAndSaysSo() throws {
        let keymap = Keymap(source: FakeLayoutSource(Layouts.qwertz))
        // A German Mac types [ with Option, which is not a level the keymap reads.
        let key = try keymap.resolve(keysym: "bracketleft")
        #expect(key.keyCode == 0x21)
        #expect(key.origin == .ansiPosition)
        #expect(key.isFallback)
        let note = try #require(key.note)
        #expect(note.contains("German"))
        #expect(note.contains("bracketleft"))
        #expect(note.contains("US ANSI"))
    }

    @Test func nonLatinLayoutUsesTheLatinLayoutBeforeAnsi() throws {
        let keymap = Keymap(source: FakeLayoutSource(Layouts.cyrillic, ascii: Layouts.qwertz))
        let z = try keymap.resolve(keysym: "z")
        #expect(z.keyCode == Code.y)
        #expect(z.origin == .asciiLayout(shifted: false))
        #expect(z.isFallback)
        #expect(try #require(z.note).contains("German"))
        // A character the active layout has still comes from it.
        #expect(try keymap.resolve(keysym: "ж") == ResolvedKey(keyCode: 0x29, origin: .layout(shifted: false)))
        // Neither layout types [ unshifted or shifted: US ANSI position.
        #expect(try keymap.resolve(keysym: "[").origin == .ansiPosition)
    }

    @Test func nonLatinLayoutWithoutLatinLayoutUsesAnsi() throws {
        let keymap = Keymap(source: FakeLayoutSource(Layouts.cyrillic))
        let h = try keymap.resolve(keysym: "h")
        #expect(h.keyCode == Code.h)
        #expect(h.origin == .ansiPosition)
    }

    @Test func characterWithNoKeyAnywhereIsAnError() {
        let keymap = Keymap(source: FakeLayoutSource(.ansi))
        #expect(throws: KeymapError.noKeyForCharacter("€", layout: "US ANSI")) { try keymap.resolve(keysym: "€") }
        #expect(throws: KeymapError.noKeyForCharacter("EuroSign", layout: "US ANSI")) {
            try keymap.resolve(keysym: "EuroSign")
        }
    }

    @Test func unicodeKeysyms() throws {
        let keymap = Keymap(source: FakeLayoutSource(Layouts.qwertz))
        #expect(try keymap.resolve(keysym: "U+00E4").keyCode == 0x27)
        #expect(try keymap.resolve(keysym: "U00F6").keyCode == 0x29)
        #expect(try keymap.resolve(keysym: "u00fc").keyCode == 0x21)
        #expect(throws: KeymapError.unknownKey(name: "U+ZZZZ")) { try keymap.resolve(keysym: "U+ZZZZ") }
    }

    @Test func anySingleUnicodeCharacterOnTheLayout() throws {
        let keymap = Keymap(source: FakeLayoutSource(Layouts.azerty))
        #expect(try keymap.resolve(keysym: "ù").keyCode == 0x27)
        #expect(try keymap.resolve(keysym: "£") == ResolvedKey(keyCode: 0x2A, origin: .layout(shifted: true)))
        // Decomposed é (e + combining acute) is the same character.
        #expect(try keymap.resolve(keysym: "e\u{301}").keyCode == Code.two)
    }

    @Test func layoutTablesDropKeysBoundByName() {
        let layout = KeyboardLayout(identifier: "t", name: "t",
                                    unshifted: [36: "\r", 82: "0", 0x00: "a", 0x01: "\u{7}"], shifted: [:])
        #expect(layout.unshifted == [0x00: "a"])
        #expect(layout.key(typing: "0") == nil)
    }

    @Test func duplicateCharacterPrefersTheKeyEveryKeyboardHas() {
        // 0x0A is the ISO key next to Left Shift; a key every keyboard has wins.
        let layout = KeyboardLayout(identifier: "t", name: "t", unshifted: [0x0A: "<", 0x32: "<"], shifted: [:])
        #expect(layout.key(typing: "<")?.keyCode == 0x32)
        let lowerWins = KeyboardLayout(identifier: "t", name: "t", unshifted: [0x2C: "-", 0x1B: "-"], shifted: [:])
        #expect(lowerWins.key(typing: "-")?.keyCode == 0x1B)
    }
}

@Suite struct KeymapLayoutChangeTests {
    @Test func layoutChangeRebuildsAndTellsTheOwner() throws {
        let source = FakeLayoutSource(.ansi)
        let keymap = Keymap(source: source)
        var told: [String] = []
        keymap.onLayoutChange = { told.append($0.identifier) }
        #expect(try keymap.resolve(keysym: "z").keyCode == Code.z)

        source.switchTo(Layouts.qwertz)
        #expect(told == ["test.qwertz"])
        #expect(keymap.layout == Layouts.qwertz)
        #expect(try keymap.resolve(keysym: "z").keyCode == Code.y)

        // A notification that changes nothing does not bother the owner.
        source.switchTo(Layouts.qwertz)
        #expect(told == ["test.qwertz"])

        source.switchTo(Layouts.cyrillic, ascii: Layouts.qwertz)
        #expect(told == ["test.qwertz", "test.cyrillic"])
        #expect(keymap.asciiLayout == Layouts.qwertz)
    }

    @Test func keymapStopsListeningWhenReleased() {
        let source = FakeLayoutSource(.ansi)
        var keymap: Keymap? = Keymap(source: source)
        #expect(source.handler != nil)
        keymap = nil
        #expect(keymap == nil)
        #expect(source.handler == nil)
    }

    @Test func reloadReportsWhetherAnythingChanged() {
        let source = FakeLayoutSource(.ansi)
        let keymap = Keymap(source: source)
        #expect(!keymap.reload())
        source.current = Layouts.azerty
        #expect(keymap.reload())
        #expect(!keymap.reload())
    }
}

@Suite struct KeymapDisplayTests {
    let ansi = Keymap(source: FakeLayoutSource(.ansi))

    @Test func displayStrings() {
        #expect(ansi.displayString(keyCode: Code.h, modifiers: [.option, .shift]) == "⌥⇧H")
        #expect(ansi.displayString(keyCode: Code.returnKey, modifiers: .option) == "⌥Return")
        #expect(ansi.displayString(keyCode: Code.left, modifiers: [.command, .control]) == "⌃⌘Left")
        #expect(ansi.displayString(keyCode: 116, modifiers: [.control, .option, .shift, .command]) == "⌃⌥⇧⌘Page Up")
        #expect(ansi.displayString(keyCode: Code.f5) == "F5")
        #expect(ansi.displayString(keyCode: 0x1B, modifiers: .command) == "⌘-")
        #expect(ansi.displayString(keyCode: 83) == "Keypad 1")
        #expect(ansi.displayString(keyCode: 49) == "Space")
    }

    @Test func displayFollowsTheLayout() {
        let german = Keymap(source: FakeLayoutSource(Layouts.qwertz))
        #expect(german.displayString(keyCode: Code.y, modifiers: .option) == "⌥Z")
        // ß has no single capital on its key cap.
        #expect(german.label(for: 0x1B) == "ß")
        #expect(german.label(for: 0x27) == "Ä")
    }

    @Test func keysWithoutACharacterShowTheirCode() {
        #expect(ansi.label(for: 0x34) == "Key 52")
        #expect(ansi.keysymName(for: 0x34) == nil)
        #expect(ansi.configString(keyCode: 0x34, modifiers: .command) == "bindcode Mod4+52")
    }

    @Test func configStrings() {
        #expect(ansi.configString(keyCode: Code.h, modifiers: [.option, .shift]) == "bindsym Mod1+Shift+h")
        #expect(ansi.configString(keyCode: Code.returnKey, modifiers: .command) == "bindsym Mod4+Return")
        #expect(ansi.configString(keyCode: 0x1B) == "bindsym minus")
        #expect(ansi.configString(keyCode: 0x27, modifiers: .control) == "bindsym Ctrl+apostrophe")
        #expect(ansi.keysymName(for: 116) == "Prior")
        let german = Keymap(source: FakeLayoutSource(Layouts.qwertz))
        #expect(german.keysymName(for: 0x27) == "adiaeresis")
        #expect(german.keysymName(for: Code.y) == "z")
    }

    @Test func namesRoundTripThroughTheKeymap() throws {
        for layout in [KeyboardLayout.ansi, Layouts.qwertz, Layouts.azerty] {
            let keymap = Keymap(source: FakeLayoutSource(layout))
            for (keyCode, _) in layout.unshifted {
                guard let name = keymap.keysymName(for: keyCode) else { continue }
                #expect(try keymap.resolve(keysym: name).keyCode == keyCode, "\(layout.name) \(name)")
            }
        }
    }
}

/// The real Text Input Sources layout. Whatever layout this Mac has, a character key must resolve to
/// a key that types that character on it, or be marked as a fallback.
@Suite struct SystemLayoutTests {
    @MainActor @Test func currentLayoutResolvesCharacterKeys() throws {
        let source = SystemKeyboardLayoutSource()
        let layout = source.currentLayout()
        #expect(!layout.identifier.isEmpty)
        #expect(!layout.unshifted.isEmpty)
        let keymap = Keymap(source: source)
        let names = Array("abcdefghijklmnopqrstuvwxyz0123456789").map(String.init)
            + ["minus", "equal", "comma", "period", "slash", "backslash", "semicolon", "apostrophe", "grave",
               "bracketleft", "bracketright", "-", "=", ";"]
        for name in names {
            let key = try keymap.resolve(keysym: name)
            let character = KeyNames.characterByName[name.lowercased()] ?? name
            switch key.origin {
            case .layout(let shifted):
                let typed = try #require(keymap.layout.character(for: key.keyCode, shifted: shifted), "\(name)")
                #expect(typed.lowercased() == character.lowercased(), "\(name) on \(layout.name)")
                #expect(key.note == nil)
            case .asciiLayout, .ansiPosition:
                #expect(key.note != nil, "\(name)")
            case .named, .keyCode:
                Issue.record("\(name) resolved as \(key.origin)")
            }
        }
        // Named keys are the same on every layout.
        #expect(try keymap.resolve(keysym: "Return").keyCode == 36)
    }

    @MainActor @Test func systemSourceRegistersAndRemovesItsObserver() {
        let source = SystemKeyboardLayoutSource()
        var keymap: Keymap? = Keymap(source: source)
        #expect(keymap?.layout == source.currentLayout())
        keymap = nil
        #expect(keymap == nil)
        // Setting and clearing the handler again must be harmless.
        source.setChangeHandler {}
        source.setChangeHandler(nil)
    }
}

@Suite struct ModifiersTests {
    @Test func flagsReduceToTheFourModifiers() {
        #expect(Modifiers(CGEventFlags.maskCommand) == .command)
        #expect(Modifiers([.maskControl, .maskAlternate, .maskShift, .maskCommand]) == [.control, .option, .shift, .command])
        // Caps lock, fn, the numeric-pad and help bits and the device-side bits are not modifiers.
        let noisy: CGEventFlags = [.maskControl, .maskAlphaShift, .maskSecondaryFn, .maskNumericPad, .maskHelp,
                                   .maskNonCoalesced, CGEventFlags(rawValue: 0x0000_0001 | 0x0000_2000)]
        #expect(Modifiers(noisy) == .control)
        #expect(Modifiers([.maskAlphaShift, .maskSecondaryFn, .maskNumericPad]).isEmpty)
    }

    @Test func eventFlagsRoundTrip() {
        let all: Modifiers = [.control, .option, .shift, .command]
        #expect(Modifiers(all.eventFlags) == all)
        #expect(Modifiers.option.eventFlags == .maskAlternate)
    }

    @Test func configNames() {
        #expect(Modifiers(name: "Mod4") == .command)
        #expect(Modifiers(name: "super") == .command)
        #expect(Modifiers(name: "Cmd") == .command)
        #expect(Modifiers(name: "Mod1") == .option)
        #expect(Modifiers(name: "Alt") == .option)
        #expect(Modifiers(name: "Ctrl") == .control)
        #expect(Modifiers(name: "control") == .control)
        #expect(Modifiers(name: "SHIFT") == .shift)
        #expect(Modifiers(name: "Mod2") == nil)
        #expect(Modifiers(name: "Mod5") == nil)
        #expect(Modifiers(name: "Hyper") == nil)
    }

    @Test func symbolsAndConfigStringsInMenuOrder() {
        let all: Modifiers = [.command, .shift, .option, .control]
        #expect(all.symbols == "⌃⌥⇧⌘")
        #expect(all.configString == "Ctrl+Mod1+Shift+Mod4")
        #expect(Modifiers().description == "none")
        #expect(Modifiers.shift.description == "Shift")
    }
}
