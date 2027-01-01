import Foundation
import RingLang
import RingModel
import Testing

@Test func defaultTomlConfigParsesCleanlyAndMatchesExpectedDefaults() throws {
    let result = TomlConfigParser.parse(defaultTomlConfig, path: "/Users/test/.config/ring/ring.toml")
    #expect(result.errors.isEmpty)
    #expect(result.warnings.isEmpty)

    let config = result.config
    #expect(config.files == ["/Users/test/.config/ring/ring.toml"])
    #expect(config.floatingModifier == .option)
    #expect(config.focusFollowsMouse == false)
    #expect(config.workspaceScope == .output)
    #expect(config.accordionPadding == 30)
    #expect(config.treeSettings.accordionPadding == 30)
    #expect(config.gaps == Gaps(inner: 8, top: 0, right: 0, bottom: 0, left: 0))
    #expect(config.defaultBorder == BorderSetting(style: .none, width: 0))
    #expect(config.defaultFloatingBorder == BorderSetting(style: .none, width: 0))

    let defaultBindings = Dictionary(uniqueKeysWithValues: config.bindings.map { ($0.keyDescription, $0.commands.description) })
    #expect(defaultBindings["Mod1+h"] == "focus left")
    #expect(defaultBindings["Mod1+Shift+l"] == "move right")
    for key in ["Mod1+Left", "Mod1+Down", "Mod1+Up", "Mod1+Right",
                "Mod1+Shift+Left", "Mod1+Shift+Down", "Mod1+Shift+Up", "Mod1+Shift+Right"] {
        #expect(defaultBindings[key] == nil)
    }
    #expect(defaultBindings["Mod1+comma"] == "layout toggle accordion tabbed")
    #expect(defaultBindings["Mod1+period"] == nil)
    #expect(defaultBindings["Mod1+slash"] == "layout toggle split")
    #expect(defaultBindings["Mod1+e"] == nil)
    #expect(defaultBindings["Mod1+Shift+f"] == "floating toggle")
    #expect(defaultBindings["Mod1+Shift+space"] == nil)
    #expect(defaultBindings["Mod1+Tab"] == "workspace back_and_forth")
    #expect(defaultBindings["Mod1+r"] == "mode resize")
    #expect(defaultBindings["Mod1+grave"] == "mode monitor")
    #expect(defaultBindings["Mod1+Shift+minus"] == "move scratchpad")
    #expect(defaultBindings["Mod1+minus"] == "scratchpad show")

    let resize = try #require(config.mode(named: "resize"))
    #expect(resize.bindings.contains { $0.keyDescription == "h" && $0.commands.description == "resize shrink width 10 px or 10 ppt" })
    #expect(resize.bindings.contains { $0.keyDescription == "Left" && $0.commands.description == "resize shrink width 10 px or 10 ppt" })
    #expect(resize.bindings.contains { $0.keyDescription == "Escape" && $0.commands.description == "mode default" })

    let monitor = try #require(config.mode(named: "monitor"))
    #expect(monitor.bindings.contains { $0.keyDescription == "1" && $0.commands.description == "focus output 1; mode default" })
    #expect(monitor.bindings.contains { $0.keyDescription == "Shift+1" && $0.commands.description == "move container to output 1; mode default" })
    #expect(monitor.bindings.contains { $0.keyDescription == "Tab" && $0.commands.description == "focus output next; mode default" })
    #expect(monitor.bindings.contains { $0.keyDescription == "Shift+Tab" && $0.commands.description == "move workspace to output next; mode default" })
    #expect(monitor.bindings.contains { $0.keyDescription == "Shift+Right" && $0.commands.description == "move container to output right; mode default" })

    #expect(config.forWindow.count == 6)
    let calculator = MatchCandidate(conID: 1, windowID: 10, appName: "Calculator", bundleID: "com.apple.calculator")
    let fakeCalculator = MatchCandidate(conID: 2, windowID: 11, appName: "Other", bundleID: "com.apple.calculator.extra")
    #expect(config.forWindow.contains { $0.criteria.matches(calculator, focused: nil) && $0.commands.description == "floating enable" })
    #expect(!config.forWindow.contains { $0.criteria.matches(fakeCalculator, focused: nil) })
}

@Test func tomlConfigSupportsAllTopLevelSettingsGapsBordersOutputsAndModes() throws {
    let source = #"""
    # Top-level config
    mod = "Cmd"
    start_at_login = true
    focus_follows_mouse = true
    workspace_auto_back_and_forth = true
    workspace_scope = "global"
    hide_method = "stage"
    floating_modifier = "$mod+Shift"
    workspace_layout = "tabbed"
    default_orientation = "vertical"
    focus_wrapping = "workspace"
    tiling_drag = ["modifier"]
    exec = "open -a Raycast"
    exec_always = [
        "sketchybar --reload",
        "echo ready",
    ]
    ipc_socket = "/tmp/ring-custom.sock"

    [gaps]
    inner = 10
    outer = 6
    top = 12
    horizontal = 14
    smart = "inverse_outer"

    [borders]
    style = "pixel"
    width = 3
    floating_style = "normal"
    floating_width = 4
    smart = "no_gaps"
    hide_edge = "both"
    focused = "#89b4fa"
    unfocused = "#313244"
    inactive = "#45475a"
    urgent = "#f38ba8"
    indicator = "#a6e3a180"

    [output."DELL C2422HE".reserve]
    top = 34
    bottom = 10

    [output.primary]
    reserve = { left = 4, right = 8 }

    [workspace_output]
    "1" = "primary"
    "2" = ["DELL C2422HE", "primary"]

    [keys]
    "$mod+h" = "focus left"
    "Alt+Shift+1" = ["move container to workspace number 1", "workspace number 1"]

    [mode.launch]
    "t" = ['exec open -na Terminal', 'mode "default"']
    "Escape" = 'mode "default"'
    """#

    let result = TomlConfigParser.parse(source, path: "/tmp/ring.toml")
    #expect(result.errors.isEmpty)
    #expect(result.warnings.isEmpty)

    let config = result.config
    #expect(config.startAtLogin == true)
    #expect(config.focusFollowsMouse == true)
    #expect(config.workspaceAutoBackAndForth == true)
    #expect(config.workspaceScope == .global)
    #expect(config.hideMethod == .stage)
    #expect(config.floatingModifier == [.command, .shift])
    #expect(config.workspaceLayout == .tabbed)
    #expect(config.defaultOrientation == .vertical)
    #expect(config.focusWrapping == .workspace)
    #expect(config.tilingDrag == [.modifier])
    #expect(config.exec.map(\.command) == ["open -a Raycast", "sketchybar --reload", "echo ready"])
    #expect(config.exec.map(\.always) == [false, true, true])
    #expect(config.ipcSocket == "/tmp/ring-custom.sock")

    #expect(config.gaps == Gaps(inner: 10, top: 12, right: 14, bottom: 6, left: 14))
    #expect(config.smartGaps == .inverseOuter)

    #expect(config.defaultBorder == BorderSetting(style: .pixel, width: 3))
    #expect(config.defaultFloatingBorder == BorderSetting(style: .normal, width: 4))
    #expect(config.smartBorders == .noGaps)
    #expect(config.hideEdgeBorders == .both)
    #expect(config.colors.focused.childBorder == Color(hex: "#89b4fa"))
    #expect(config.colors.focused.indicator == Color(hex: "#a6e3a180"))
    #expect(config.colors.unfocused.childBorder == Color(hex: "#313244"))
    #expect(config.colors.focusedInactive.childBorder == Color(hex: "#45475a"))
    #expect(config.colors.urgent.childBorder == Color(hex: "#f38ba8"))

    #expect(config.reserved["DELL C2422HE"] == Gaps(inner: 0, top: 34, right: 0, bottom: 10, left: 0))
    #expect(config.reserved["primary"] == Gaps(inner: 0, top: 0, right: 8, bottom: 0, left: 4))

    #expect(config.workspaceOutputs == [
        TreeSettings.WorkspaceAssignment(workspace: "1", outputs: ["primary"]),
        TreeSettings.WorkspaceAssignment(workspace: "2", outputs: ["DELL C2422HE", "primary"]),
    ])

    #expect(config.bindings[0].keyDescription == "Mod4+h")
    #expect(config.bindings[0].commands.description == "focus left")
    #expect(config.bindings[1].keyDescription == "Mod1+Shift+1")
    #expect(config.bindings[1].commands.description == "move container to workspace number 1; workspace number 1")
    #expect(config.bindings.contains { $0.keyDescription == "Mod4+Shift+semicolon" && $0.commands.description == "mode service" })
    #expect(config.mode(named: "service") != nil)

    let launch = try #require(config.mode(named: "launch"))
    #expect(launch.bindings.count == 2)
    #expect(launch.bindings[0].keyDescription == "t")
    #expect(launch.bindings[0].commands.description == "exec open -na Terminal; mode default")
}

@Test func tomlConfigSupportsRulesWithExactAndRegexCriteriaAndAllActions() {
    let source = #"""
    tiling_drag = false

    [borders]
    style = "pixel"

    [[rule]]
    app_id = "com.apple.calculator"
    floating = true

    [[rule]]
    app_id = ["com.mitchellh.ghostty", "^com\\.apple\\.Text.*$"]
    title = "Scratch"
    window_role = "AXWindow"
    window_type = "normal"
    border = "pixel 1"
    command = ["sticky enable", "move scratchpad"]

    [[rule]]
    app_id = "com.tinyspeck.slackmacgap"
    workspace = "3"

    [[rule]]
    app_id = "com.apple.Music"
    workspace = "media"
    output = "DELL"
    """#

    let result = TomlConfigParser.parse(source, path: "/tmp/rules.toml")
    #expect(result.errors.isEmpty)

    let config = result.config
    #expect(config.tilingDrag.isEmpty)
    #expect(config.defaultBorder == BorderSetting(style: .pixel, width: 2))

    let calc = MatchCandidate(conID: 1, windowID: 1, bundleID: "com.apple.calculator")
    let calcPrefix = MatchCandidate(conID: 2, windowID: 2, bundleID: "com.apple.calculator2")
    let calcRules = config.forWindow.filter { $0.criteria.matches(calc, focused: nil) }
    #expect(calcRules.map(\.commands.description) == ["floating enable"])
    #expect(config.forWindow.filter { $0.criteria.matches(calcPrefix, focused: nil) }.isEmpty)

    let ghostty = MatchCandidate(conID: 3, windowID: 3, bundleID: "com.mitchellh.ghostty", title: "Scratch", role: "AXWindow", windowType: .normal)
    let textEdit = MatchCandidate(conID: 4, windowID: 4, bundleID: "com.apple.TextEdit", title: "Scratch", role: "AXWindow", windowType: .normal)
    #expect(config.forWindow.filter { $0.criteria.matches(ghostty, focused: nil) }.map(\.commands.description)
            == ["border pixel 1", "sticky enable; move scratchpad"])
    #expect(config.forWindow.filter { $0.criteria.matches(textEdit, focused: nil) }.map(\.commands.description)
            == ["border pixel 1", "sticky enable; move scratchpad"])

    let slack = MatchCandidate(conID: 5, windowID: 5, bundleID: "com.tinyspeck.slackmacgap")
    #expect(config.assignments.first { $0.criteria.matches(slack, focused: nil) }?.target == .workspaceNumber("3"))

    let music = MatchCandidate(conID: 6, windowID: 6, bundleID: "com.apple.Music")
    let musicAssignments = config.assignments.filter { $0.criteria.matches(music, focused: nil) }.map(\.target)
    #expect(musicAssignments == [.workspace("media"), .output("DELL")])
}

@Test func tomlConfigReportsDiagnosticsWithAccurateLineNumbers() {
    let source = """
    unknown_key = true
    workspace_scope = "invalid"

    [gaps]
    inner = "not-a-number"

    [borders]
    focused = "not-a-color"

    [keys]
    "Bogus+h" = "focus left"
    "Alt+h" = "not a real command"
    "Alt+j" = "focus down"
    "Alt+J" = "focus up"

    [mode.default]
    "x" = "kill"
    """

    let result = TomlConfigParser.parse(source, path: "/tmp/bad.toml")
    let byLine = Dictionary(grouping: result.errors, by: \.line)

    #expect(byLine[1]?.first?.message.contains("unknown_key") == true)
    #expect(byLine[2]?.first?.message.contains("workspace_scope") == true)
    #expect(byLine[5]?.first?.message.contains("integer") == true)
    #expect(byLine[8]?.first?.message.contains("color") == true)
    #expect(byLine[11]?.first?.message.contains("Bogus") == true)
    #expect(byLine[12]?.first?.message.contains("Invalid command") == true)
    #expect(byLine[14]?.first?.message.contains("Duplicate keybinding") == true)
    #expect(byLine[16]?.first?.message.contains("default") == true)
    #expect(result.errors.allSatisfy { $0.file == "/tmp/bad.toml" && !$0.lineText.isEmpty })
}

@Test func tomlParserHandlesDirectKeysWithoutModAndStringEscapes() {
    let source = #"""
    # Comments and multi-line arrays with trailing commas
    exec = [
        "echo \"hello\\nworld\"",
        'literal \path\ stays raw',
    ]

    [keys]
    "Alt+h" = "focus left"
    "Return" = "nop ok"
    """#

    let result = TomlConfigParser.parse(source, path: "/tmp/direct.toml")
    #expect(result.errors.isEmpty)
    #expect(result.config.exec.map(\.command) == ["echo \"hello\\nworld\"", #"literal \path\ stays raw"#])
    #expect(Array(result.config.bindings.prefix(2)).map(\.keyDescription) == ["Mod1+h", "Return"])
}

@Test func tomlConfigNormalizesWhitespaceAndMultiWordModValues() {
    let padded = """
    mod = " Alt "
    floating_modifier = "$mod"

    [keys]
    "$mod+h" = "focus left"
    """
    let paddedResult = TomlConfigParser.parse(padded, path: "/tmp/padded.toml")
    #expect(paddedResult.errors.isEmpty)
    #expect(paddedResult.config.floatingModifier == .option)
    #expect(paddedResult.config.bindings.first?.keyDescription == "Mod1+h")

    let multi = """
    mod = "Alt Ctrl"

    [keys]
    "$mod+h" = "focus left"
    """
    let multiResult = TomlConfigParser.parse(multi, path: "/tmp/multi.toml")
    #expect(multiResult.errors.isEmpty)
    #expect(multiResult.config.bindings.first?.keyDescription == "Mod1+Control+h")
    #expect(multiResult.config.bindings.contains { $0.keyDescription == "Mod1+Control+Shift+semicolon" })
}

@Test func tomlParserHandlesTrailingBackslashUnicodeAndArrayRecoveryEdgeCases() {
    let trailingBackslash = "exec = \"bad\\\nfocus_follows_mouse = true\n"
    let recoveryResult = TomlConfigParser.parse(trailingBackslash, path: "/tmp/backslash.toml")
    #expect(recoveryResult.errors.count == 1)
    #expect(recoveryResult.errors[0].line == 1)
    #expect(recoveryResult.config.focusFollowsMouse == true)

    let trailingBackslashCRLF = "exec = \"bad\\\r\nfocus_follows_mouse = true\r\n"
    let crlfResult = TomlConfigParser.parse(trailingBackslashCRLF, path: "/tmp/backslash-crlf.toml")
    #expect(crlfResult.errors.count == 1)
    #expect(crlfResult.errors[0].line == 1)
    #expect(crlfResult.config.focusFollowsMouse == true)

    let signedUnicode = #"""
    exec = "\u+041"
    ipc_socket = "\U+0000041"
    """#
    let signedResult = TomlConfigParser.parse(signedUnicode, path: "/tmp/unicode-bad.toml")
    #expect(signedResult.errors.count == 2)
    #expect(signedResult.errors[0].line == 1)
    #expect(signedResult.errors[1].line == 2)

    let validUnicode = #"""
    exec = "\u0041\U0001F600"
    """#
    let validResult = TomlConfigParser.parse(validUnicode, path: "/tmp/unicode-ok.toml")
    #expect(validResult.errors.isEmpty)
    #expect(validResult.config.exec.map(\.command) == ["A😀"])

    let arrayRecovery = #"""
    exec = [
        bad_token,
        "contains ] bracket",
        'literal ] bracket', # ] in comment
    ]
    focus_follows_mouse = true
    """#
    let arrayResult = TomlConfigParser.parse(arrayRecovery, path: "/tmp/array-recover.toml")
    #expect(arrayResult.errors.count == 1)
    #expect(arrayResult.errors[0].line == 2)
    #expect(arrayResult.config.focusFollowsMouse == true)
}

@Test func tomlConfigParsesAndValidatesAccordionSettings() {
    let valid = TomlConfigParser.parse("""
        workspace_layout = "accordion"
        accordion_padding = 42
        """, path: "/tmp/accordion.toml")
    #expect(valid.errors.isEmpty)
    #expect(valid.config.workspaceLayout == .accordion)
    #expect(valid.config.accordionPadding == 42)
    #expect(valid.config.treeSettings.accordionPadding == 42)

    let zero = TomlConfigParser.parse("accordion_padding = 0\n", path: "/tmp/accordion-zero.toml")
    #expect(zero.errors.isEmpty)
    #expect(zero.config.accordionPadding == 0)

    let negative = TomlConfigParser.parse("accordion_padding = -5\n", path: "/tmp/accordion-neg.toml")
    #expect(negative.errors.count == 1)
    #expect(negative.errors[0].message.contains("non-negative"))
    #expect(negative.config.accordionPadding == 30)

    let wrongType = TomlConfigParser.parse("accordion_padding = \"30\"\n", path: "/tmp/accordion-str.toml")
    #expect(wrongType.errors.count == 1)
    #expect(wrongType.errors[0].message.contains("integer"))
    #expect(wrongType.config.accordionPadding == 30)
}

@Test func tomlConfigReadsTheAnimationDuration() {
    #expect(TomlConfigParser.parse("").config.animationDuration == 0)
    #expect(TomlConfigParser.parse("animation_duration = 150").config.animationDuration == 150)
    #expect(TomlConfigParser.parse("animation_duration = 1000").config.animationDuration == 1000)
    #expect(TomlConfigParser.parse("animation_duration = 1001").errors.count == 1)
    #expect(TomlConfigParser.parse("animation_duration = -1").errors.count == 1)
    #expect(TomlConfigParser.parse("animation_duration = \"150\"").errors.count == 1)
}

@Test func tomlConfigParsesAndValidatesTrackpadSwipeSettings() {
    let defaults = TomlConfigParser.parse("", path: "/tmp/default.toml")
    #expect(defaults.errors.isEmpty)
    #expect(defaults.config.trackpadSwipe == .threeFinger)
    #expect(defaults.config.trackpadSwipeNatural == true)
    #expect(defaults.config.trackpadSwipeWrap == false)

    let custom = TomlConfigParser.parse("""
        trackpad_swipe = "4-finger"
        trackpad_swipe_natural = false
        trackpad_swipe_wrap = true
        """, path: "/tmp/swipe.toml")
    #expect(custom.errors.isEmpty)
    #expect(custom.config.trackpadSwipe == .fourFinger)
    #expect(custom.config.trackpadSwipeNatural == false)
    #expect(custom.config.trackpadSwipeWrap == true)

    let off = TomlConfigParser.parse("trackpad_swipe = \"OFF\"\n", path: "/tmp/off.toml")
    #expect(off.errors.isEmpty)
    #expect(off.config.trackpadSwipe == .off)

    let invalidValue = TomlConfigParser.parse("trackpad_swipe = \"2-finger\"\n", path: "/tmp/bad.toml")
    #expect(invalidValue.errors.count == 1)
    #expect(invalidValue.errors[0].message.contains("trackpad_swipe"))
    #expect(invalidValue.config.trackpadSwipe == .threeFinger)

    let wrongTypes = TomlConfigParser.parse("""
        trackpad_swipe = 3
        trackpad_swipe_natural = "yes"
        trackpad_swipe_wrap = 1
        """, path: "/tmp/types.toml")
    #expect(wrongTypes.errors.count == 3)
    #expect(wrongTypes.config.trackpadSwipe == .threeFinger)
    #expect(wrongTypes.config.trackpadSwipeNatural == true)
    #expect(wrongTypes.config.trackpadSwipeWrap == false)
}


@Test func defaultTomlConfigIncludesServiceModeJoinBindings() throws {
    let result = TomlConfigParser.parse(defaultTomlConfig, path: "/tmp/default.toml")
    #expect(result.errors.isEmpty)
    #expect(result.config.bindings.contains { $0.keyDescription == "Mod1+Shift+semicolon" && $0.commands.description == "mode service" })
    let service = try #require(result.config.mode(named: "service"))
    #expect(service.bindings.contains { $0.keyDescription == "h" && $0.commands.description == "join left; mode default" })
    #expect(service.bindings.contains { $0.keyDescription == "j" && $0.commands.description == "join down; mode default" })
    #expect(service.bindings.contains { $0.keyDescription == "k" && $0.commands.description == "join up; mode default" })
    #expect(service.bindings.contains { $0.keyDescription == "l" && $0.commands.description == "join right; mode default" })
    #expect(service.bindings.contains { $0.keyDescription == "Mod1+Shift+h" && $0.commands.description == "join left; mode default" })
    #expect(service.bindings.contains { $0.keyDescription == "Escape" && $0.commands.description == "reload; mode default" })
}

@Test func tomlConfigUnionsDefaultBindingsAndRespectsOverridesUnbindsAndOptOut() throws {
    let custom = #"""
    mod = "Cmd"

    [keys]
    "$mod+h" = "focus prev"
    "$mod+Shift+q" = false

    [mode.service]
    "h" = "nop"
    "Escape" = false

    [mode]
    monitor = false
    """#
    let result = TomlConfigParser.parse(custom, path: "/tmp/union.toml")
    #expect(result.errors.isEmpty)
    let keys = Dictionary(uniqueKeysWithValues: result.config.bindings.map { ($0.keyDescription, $0.commands.description) })
    #expect(keys["Mod4+h"] == "focus prev")
    #expect(keys["Mod4+Shift+q"] == nil)
    #expect(keys["Mod4+l"] == "focus right")
    #expect(keys["Mod4+Shift+semicolon"] == "mode service")
    #expect(result.config.mode(named: "monitor") == nil)
    #expect(result.config.mode(named: "resize") != nil)

    let service = try #require(result.config.mode(named: "service"))
    let serviceKeys = Dictionary(uniqueKeysWithValues: service.bindings.map { ($0.keyDescription, $0.commands.description) })
    #expect(serviceKeys["h"] == "nop")
    #expect(serviceKeys["Escape"] == nil)
    #expect(serviceKeys["l"] == "join right; mode default")
    #expect(serviceKeys["Mod4+Shift+l"] == "join right; mode default")

    let optOut = TomlConfigParser.parse("""
    inherit_default_keys = false

    [keys]
    "Alt+h" = "focus left"
    """, path: "/tmp/optout.toml")
    #expect(optOut.errors.isEmpty)
    #expect(optOut.config.bindings.map(\.keyDescription) == ["Mod1+h"])
    #expect(optOut.config.modes.count == 1)
}
