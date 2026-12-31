import RingModel
import Testing
@testable import RingLang

/// Parses config text from an in-memory file system holding `files` besides it.
func parseConfig(_ text: String, files: [String: String] = [:],
                 path: String = "/Users/test/.config/ring/config") -> ConfigParseResult {
    ConfigParser.parse(text, path: path, fileSystem: .inMemory(files))
}

@Test func defaultsMatchRingsChoices() {
    let config = Config()
    #expect(config.focusOnWindowActivation == .smart)
    #expect(config.focusFollowsMouse == false)
    #expect(config.defaultBorder == BorderSetting(style: .pixel, width: 2))
    #expect(config.defaultFloatingBorder == BorderSetting(style: .pixel, width: 2))
    #expect(config.modes.map(\.name) == ["default"])
    #expect(config.tilingDrag == [.modifier, .titlebar])
    #expect(config.colors.focused.childBorder == Color(hex: "#285577"))
    #expect(config.hideMethod == .auto && !config.startAtLogin)
    #expect(config.workspaceScope == .global)
}

@Test func emptyAndCommentOnlyConfigs() {
    let result = parseConfig("""

        # just a comment
           # indented comment
        \t
        """)
    #expect(result.errors.isEmpty && result.warnings.isEmpty)
    #expect(result.config.files == ["/Users/test/.config/ring/config"])
}

@Test func everyTopLevelDirective() throws {
    let result = parseConfig("""
        font pango:Menlo 11
        floating_modifier Mod4+Shift
        floating_minimum_size 100 x 80
        floating_maximum_size -1x-1
        default_orientation vertical
        workspace_layout tabbed
        title_align center
        default_border normal 3
        default_floating_border none
        hide_edge_borders smart_no_gaps
        smart_borders no_gaps
        smart_gaps inverse_outer
        gaps inner 8
        gaps outer 4px
        gaps horizontal 6
        gaps top 20
        focus_follows_mouse yes
        mouse_warping none
        popup_during_fullscreen leave_fullscreen
        focus_wrapping workspace
        workspace_auto_back_and_forth yes
        workspace_scope output
        force_display_urgency_hint 750 ms
        focus_on_window_activation urgent
        show_marks no
        tiling_drag titlebar
        ipc-socket ~/.ring.sock
        ipc_kill_timeout 2000
        restart_state /tmp/ring-restart
        exec --no-startup-id open -a Mail
        exec_always echo started
        client.background #101010
        output * reserve top 28
        output "DELL U2720Q" reserve left 10 px
        on workspace exec ~/bin/notify-workspace
        on shutdown exec say bye
        start_at_login yes
        hide_method corner
        """)
    #expect(result.errors.isEmpty, "\(result.errors)")
    #expect(result.warnings.isEmpty, "\(result.warnings)")
    let config = result.config
    #expect(config.font == "pango:Menlo 11")
    #expect(config.floatingModifier == [.command, .shift])
    #expect(config.floatingMinimumSize == SizeSetting(width: 100, height: 80))
    #expect(config.floatingMaximumSize == SizeSetting(width: -1, height: -1))
    #expect(config.defaultOrientation == .vertical)
    #expect(config.workspaceLayout == .tabbed)
    #expect(config.titleAlign == .center)
    #expect(config.defaultBorder == BorderSetting(style: .normal, width: 3))
    #expect(config.defaultFloatingBorder == BorderSetting(style: .none, width: 0))
    #expect(config.hideEdgeBorders == .smartNoGaps)
    #expect(config.smartBorders == .noGaps)
    #expect(config.smartGaps == .inverseOuter)
    #expect(config.gaps == Gaps(inner: 8, top: 20, right: 6, bottom: 4, left: 6))
    #expect(config.focusFollowsMouse)
    #expect(config.mouseWarping == .none)
    #expect(config.popupDuringFullscreen == .leaveFullscreen)
    #expect(config.focusWrapping == .workspace)
    #expect(config.workspaceAutoBackAndForth)
    #expect(config.workspaceScope == .output)
    #expect(config.forceDisplayUrgencyHint == 750)
    #expect(config.focusOnWindowActivation == .urgent)
    #expect(!config.showMarks)
    #expect(config.tilingDrag == [.titlebar])
    #expect(config.ipcSocket == "~/.ring.sock")
    #expect(config.ipcKillTimeout == 2000)
    #expect(config.restartState == "/tmp/ring-restart")
    #expect(config.exec.map(\.command) == ["open -a Mail", "echo started"])
    #expect(config.exec.map(\.noStartupID) == [true, false])
    #expect(config.exec.map(\.always) == [false, true])
    #expect(config.exec[0].location == SourceLocation(file: "/Users/test/.config/ring/config", line: 30))
    #expect(config.colors.background == Color(hex: "#101010"))
    #expect(config.reserved == ["*": Gaps(top: 28), "DELL U2720Q": Gaps(left: 10)])
    #expect(config.eventHooks.map(\.event) == [.workspace, .shutdown])
    #expect(config.eventHooks.map(\.command) == ["~/bin/notify-workspace", "say bye"])
    #expect(config.startAtLogin)
    #expect(config.hideMethod == .corner)
}

@Test func directiveVariants() {
    func config(_ line: String) -> Config {
        let result = parseConfig(line)
        #expect(result.errors.isEmpty, "\(line): \(result.errors)")
        return result.config
    }
    #expect(config("new_window pixel").defaultBorder == BorderSetting(style: .pixel, width: 2))
    #expect(config("new_window 1pixel").defaultBorder == BorderSetting(style: .pixel, width: 1))
    #expect(config("new_float normal 4 px").defaultFloatingBorder == BorderSetting(style: .normal, width: 4))
    #expect(config("default_border none").defaultBorder == BorderSetting(style: .none, width: 0))
    #expect(config("hide_edge_borders yes").hideEdgeBorders == .vertical)
    #expect(config("hide_edge_borders both").hideEdgeBorders == .both)
    #expect(config("smart_borders on").smartBorders == .on)
    #expect(config("smart_gaps off").smartGaps == .off)
    #expect(config("focus_wrapping force").focusWrapping == .force)
    #expect(config("focus_wrapping no").focusWrapping == .no)
    #expect(config("force_focus_wrapping yes").focusWrapping == .force)
    #expect(config("force_focus_wrapping no").focusWrapping == .yes)
    #expect(config("tiling_drag off").tilingDrag == [])
    #expect(config("tiling_drag modifier titlebar modifier").tilingDrag == [.modifier, .titlebar])
    #expect(config("workspace_layout stacking").workspaceLayout == .stacked)
    #expect(config("floating_modifier Mod1").floatingModifier == [.option])
    #expect(config("floating_modifier Ctrl + Alt").floatingModifier == [.control, .option])
    #expect(config("ipc_socket /tmp/x").ipcSocket == "/tmp/x")
    #expect(config("gaps vertical 3").gaps == Gaps(top: 3, bottom: 3))
    #expect(config("gaps right 1\ngaps bottom 2\ngaps left 3").gaps == Gaps(right: 1, bottom: 2, left: 3))
    #expect(config("start_at_login off").startAtLogin == false)
    #expect(config("tab_bars no").tabBars == false)
    #expect(config("tab_bars no").treeSettings.tabBars == false)
    #expect(config("tab_bars yes").tabBars)
    #expect(config("tab_bars yes").treeSettings.tabBars)
    #expect(Config().treeSettings.tabBars == false)
    #expect(config("workspace_scope global").workspaceScope == .global)
    #expect(config("workspace_scope output").workspaceScope == .output)
    #expect(config("workspace_scope output").treeSettings.workspaceScope == .output)
    #expect(Config().treeSettings.workspaceScope == .global)
    #expect(parseConfig("workspace_scope monitor").errors.count == 1)
    #expect(config("workspace_layout accordion").workspaceLayout == .accordion)
    #expect(config("accordion_padding 45").accordionPadding == 45)
    #expect(config("accordion_padding 45").treeSettings.accordionPadding == 45)
    #expect(config("accordion_padding 0").accordionPadding == 0)
    #expect(Config().treeSettings.accordionPadding == 30)
    let negativePadding = parseConfig("accordion_padding -10")
    #expect(negativePadding.errors.count == 1)
    #expect(negativePadding.errors[0].message.contains("non-negative"))
    #expect(negativePadding.config.accordionPadding == 30)
    #expect(parseConfig("accordion_padding wide").errors.count == 1)
    #expect(parseConfig("accordion_padding 30 extra").errors.count == 1)
    #expect(config("focus_on_window_activation none").focusOnWindowActivation == .none)
    #expect(config("FONT pango:Menlo 9").font == "pango:Menlo 9")
}

@Test func ignoredDirectivesWarn() {
    let result = parseConfig("""
        force_xinerama yes
        fake-outputs 1024x768+0+0
        disable_randr15 yes
        font -misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1
        focus_follows_mouse maybe
        """)
    #expect(result.errors.isEmpty)
    #expect(result.warnings.map(\.line) == [1, 2, 3, 4, 5])
    #expect(result.warnings[0].message == "force_xinerama has no effect on macOS and is ignored")
    #expect(result.warnings[3].message.hasPrefix("X core fonts do not exist on macOS"))
    #expect(result.warnings[4].message == "\"maybe\" is not a boolean (yes/no); taken as no")
    #expect(result.warnings.allSatisfy { $0.severity == .warning })
}

@Test func errorsAreCollectedWithLinesAndParsingGoesOn() throws {
    let result = parseConfig("""
        font pango:Menlo 10
        nonsense here
        gaps inner lots
        bindsym Mod1+x focus sideways
        default_orientation diagonal
        client.focused #4c7899 #285577 white
        focus_on_window_activation always
        exec_always echo ok
        """)
    #expect(result.errors.map(\.line) == [2, 3, 4, 5, 6, 7])
    #expect(result.config.font == "pango:Menlo 10")
    #expect(result.config.exec.map(\.command) == ["echo ok"])

    let unknown = result.errors[0]
    #expect(unknown.message.hasPrefix("Expected one of these tokens: <end>, '#', 'set ', 'set\t', 'set_from_resource'"))
    #expect(unknown.column == 1)
    #expect(unknown.lineText == "nonsense here")
    #expect(unknown.file == "/Users/test/.config/ring/config")
    #expect(unknown.description.contains("config:2:1: error: Expected one of these tokens"))

    #expect(result.errors[1].message == "Expected one of these tokens: <number>")
    #expect(result.errors[1].column == 12)
    #expect(result.errors[2].message.hasPrefix("Invalid command \"focus sideways\": Expected one of these tokens: 'left'"))
    #expect(result.errors[2].column == 22)
    #expect(result.errors[3].message == "Expected one of these tokens: 'horizontal', 'vertical', 'auto'")
    #expect(result.errors[4].message == "Invalid colour \"white\" (expected #rrggbb or #rrggbbaa)")
    #expect(result.errors[4].column == 32)
    #expect(result.errors[5].message.hasPrefix("Unknown focus_on_window_activation mode \"always\""))
    #expect(result.config.bindings.isEmpty)
}

@Test func trailingTokensAfterADirectiveAreErrors() {
    let result = parseConfig("default_orientation horizontal extra\ntitle_align left")
    #expect(result.errors.count == 1)
    #expect(result.errors[0].column == 32)
    #expect(result.config.defaultOrientation == .horizontal)
    #expect(result.config.titleAlign == .left)
}

@Test func clientColours() {
    let result = parseConfig("""
        client.focused #111111 #222222 #333333
        client.focused_inactive #111111 #222222 #333333 #444444
        client.unfocused #111111 #222222 #333333 #444444 #555555
        client.urgent #11111180 #222222 #333333 #444444 #555555
        client.placeholder #000000 #0c0c0c #ffffff #000000 #0c0c0c
        client.focused_tab_title #aaaaaa #bbbbbb #cccccc
        """)
    #expect(result.errors.isEmpty && result.warnings.isEmpty)
    let colors = result.config.colors
    #expect(colors.focused.border == Color(hex: "#111111"))
    #expect(colors.focused.indicator == Color(hex: "#2e9ef4"), "indicator keeps its default")
    #expect(colors.focused.childBorder == Color(hex: "#222222"), "child border defaults to the background")
    #expect(colors.focusedInactive.indicator == Color(hex: "#444444"))
    #expect(colors.unfocused.childBorder == Color(hex: "#555555"))
    #expect(colors.urgent.border == Color(red: 0x11, green: 0x11, blue: 0x11, alpha: 0x80))
    #expect(colors.urgent.border.description == "#11111180")
    #expect(colors.focusedTabTitle?.background == Color(hex: "#bbbbbb"))

    let warned = parseConfig("client.focused_tab_title #aaaaaa #bbbbbb #cccccc #dddddd")
    #expect(warned.warnings.map(\.message) == ["indicator and child_border colors have no effect for client.focused_tab_title"])
    #expect(Color(hex: "#12345") == nil && Color(hex: "123456") == nil && Color(hex: "#gggggg") == nil)
}

@Test func forWindowNoFocusAndAssign() throws {
    let result = parseConfig("""
        for_window [class="Pavucontrol"] floating enable
        for_window [app_id="^com\\.apple\\.calculator$" title="Calc"] floating enable, border none
        for_window [window_role="pop-up"] "floating enable"
        no_focus [window_role="pop-up"]
        assign [class="Firefox"] → 2
        assign [class="Mail"] workspace 3: mail
        assign [class="Slack"] number 4
        assign [class="Spotify"] → workspace number 9: music
        assign [class="Music"] output HDMI-1
        assign [class="TV"] → output "DELL U2720Q"
        """)
    #expect(result.errors.isEmpty, "\(result.errors)")
    let config = result.config
    #expect(config.forWindow.count == 3)
    #expect(config.forWindow[0].criteria.description == "[class=\"Pavucontrol\"]")
    #expect(config.forWindow[1].criteria.criteria.first == .appID(.value(try CriteriaRegex("^com\\.apple\\.calculator$"))))
    #expect(config.forWindow[1].commands.commands == [.floating(.enable), .border(.none, width: nil)])
    #expect(config.forWindow[2].command == "floating enable")
    #expect(config.noFocus.map(\.description) == ["[window_role=\"pop-up\"]"])
    #expect(config.assignments.map(\.target) == [
        .workspace("2"), .workspace("3: mail"), .workspaceNumber("4"), .workspaceNumber("9: music"),
        .output("HDMI-1"), .output("DELL U2720Q"),
    ])
}

@Test func ruleErrors() {
    let result = parseConfig("""
        for_window [] floating enable
        for_window [class="x"] float
        assign [] 2
        assign [floating] 2
        assign [class="x"] number two
        no_focus []
        for_window [class="("] floating enable
        for_window class=x floating enable
        """)
    #expect(result.errors.map(\.line) == [1, 2, 3, 4, 5, 6, 7, 8])
    #expect(result.errors[0].message == "Match is empty, ignoring this for_window statement")
    #expect(result.errors[1].message.hasPrefix("Invalid command \"float\""))
    #expect(result.errors[2].message == "Match is empty, ignoring this assignment")
    #expect(result.errors[3].message == "Assignments using window mode (floating/tiling) are not supported")
    #expect(result.errors[4].message == "Could not parse initial part of \"two\" as a number.")
    #expect(result.errors[5].message == "Match is empty, ignoring this no_focus statement")
    #expect(result.errors[6].message == "Invalid regular expression \"(\"")
    #expect(result.errors[6].column == 19)
    #expect(result.errors[7].message == "Expected one of these tokens: '['")
    #expect(result.config.forWindow.isEmpty && result.config.assignments.isEmpty && result.config.noFocus.isEmpty)
}

@Test func workspaceDirectives() {
    let result = parseConfig("""
        gaps inner 10
        workspace 1 output HDMI-1 eDP-1
        workspace "2: web" output "DELL U2720Q"
        workspace 3 output
        workspace 1 gaps inner 0
        workspace 1 gaps top 30
        workspace "2: web" gaps outer 5
        workspace 1 output DP-2
        """)
    #expect(result.errors.map(\.line) == [8])
    #expect(result.errors.first?.message == "You have a duplicate workspace assignment for workspace \"1\"")
    let config = result.config
    #expect(config.workspaceOutputs == [
        .init(workspace: "1", outputs: ["HDMI-1", "eDP-1"]),
        .init(workspace: "2: web", outputs: ["DELL U2720Q"]),
    ])
    #expect(config.workspaceGaps == [
        WorkspaceGaps(workspace: "1", inner: 0, top: 30),
        WorkspaceGaps(workspace: "2: web", top: 5, right: 5, bottom: 5, left: 5),
    ])
}

@Test func bindingsAndModifiers() throws {
    let result = parseConfig("""
        bindsym Mod1+Return exec open -na Terminal
        bindsym Mod4+Shift+q kill
        bindsym Control+Mod1+Left focus left
        bindsym Ctrl+Alt+Option+Opt+h focus left
        bindsym Cmd+Command+Super+Win+j focus down
        bindsym --release --no-repeat Mod1+x exec screenshot
        bindsym --locked --to-code XF86AudioMute exec mute
        bindsym --whole-window --border --exclude-titlebar Mod1+button3 floating toggle
        bindsym button2 kill
        bindcode Mod1+36 exec open -na Terminal
        bind 49 focus mode_toggle
        bindcode button5 workspace next
        bindsym Mod1+Shift+e "exec echo \\"bye\\""
        """)
    #expect(result.errors.isEmpty, "\(result.errors)")
    let bindings = result.config.bindings
    #expect(bindings.count == 13)
    #expect(bindings[0].trigger == .keysym("Return") && bindings[0].modifiers == [.option])
    #expect(bindings[0].commands.commands == [.exec("open -na Terminal", noStartupID: false)])
    #expect(bindings[1].modifiers == [.command, .shift])
    #expect(bindings[1].keyDescription == "Mod4+Shift+q")
    #expect(bindings[2].modifiers == [.control, .option])
    #expect(bindings[3].modifiers == [.control, .option])
    #expect(bindings[4].modifiers == [.command])
    #expect(bindings[5].options == [.release, .noRepeat])
    #expect(bindings[6].options == [.locked, .toCode] && bindings[6].modifiers.isEmpty)
    #expect(bindings[7].trigger == .button(3) && bindings[7].isMouse)
    #expect(bindings[7].options == [.wholeWindow, .border, .excludeTitlebar])
    #expect(bindings[8].trigger == .button(2) && bindings[8].modifiers.isEmpty)
    #expect(bindings[9].trigger == .keycode(36) && bindings[9].modifiers == [.option])
    #expect(bindings[10].trigger == .keycode(49))
    #expect(bindings[11].trigger == .button(5))
    #expect(bindings[12].command == "exec echo \"bye\"")
    #expect(bindings[12].location.line == 13)
}

@Test func bindingErrors() {
    let result = parseConfig("""
        bindsym Mod2+x kill
        bindsym Mode_switch+x kill
        bindsym Hyper+x kill
        bindsym $mod+x kill
        bindsym Mod1+ kill
        bindcode Mod1+abc kill
        bindsym buttonx kill
        bindsym Mod1+y
        bindsym Mod1+z exec
        """)
    #expect(result.errors.map(\.line) == [1, 2, 3, 4, 5, 6, 7, 8, 9])
    #expect(result.errors[0].message.hasPrefix("macOS has no Mod2 modifier"))
    #expect(result.errors[1].message.hasPrefix("macOS has no Mode_switch modifier"))
    #expect(result.errors[2].message.hasPrefix("Unknown modifier \"Hyper\""))
    #expect(result.errors[3].message == "Unknown modifier \"$mod\": the variable is not defined")
    #expect(result.errors[4].message == "Missing key name in \"Mod1+\"")
    #expect(result.errors[5].message == "Could not parse \"abc\" as an input code")
    #expect(result.errors[6].message == "Could not parse \"buttonx\" as a mouse button")
    #expect(result.errors[7].message.hasPrefix("Expected one of these tokens: '--release', '--border'"))
    #expect(result.errors[8].message.hasPrefix("Invalid command \"exec\""))
    #expect(result.errors[8].column == 20)
    #expect(result.config.bindings.isEmpty)
    #expect(parseConfig("floating_modifier Mod3").errors.first?.message.hasPrefix("macOS has no Mod3 modifier") == true)
}

@Test func duplicateBindingsAreErrors() {
    let result = parseConfig("""
        bindsym Mod1+q kill
        bindsym Mod1+Q exec other
        bindsym --release Mod1+q exec released
        bindsym Shift+Mod1+r reload
        bindsym Mod1+Shift+r restart
        bindcode 12 kill
        bindcode 12 exit
        bindsym button3 kill
        bindcode button3 kill
        mode "resize" {
            bindsym Mod1+q mode default
            bindsym Mod1+q mode default
        }
        """)
    #expect(result.errors.map(\.line) == [2, 5, 7, 9, 12])
    #expect(result.errors[0].message.hasPrefix("Duplicate keybinding Mod1+Q in mode \"default\" (first bound at "))
    #expect(result.errors[0].message.hasSuffix("config:1)"))
    #expect(result.errors[0].lineText == "bindsym Mod1+Q exec other")
    #expect(result.errors[4].message.hasPrefix("Duplicate keybinding Mod1+q in mode \"resize\""))
    #expect(result.config.bindings.map(\.command) == ["kill", "exec released", "reload", "kill", "kill"])
    #expect(result.config.mode(named: "resize")?.bindings.count == 1)
}

@Test func modeBlocks() throws {
    let result = parseConfig("""
        set $mod Mod1
        mode "resize" {
            # comment inside
            bindsym h resize shrink width 10 px or 10 ppt
            bindsym Escape mode "default"
        }
        mode --pango_markup "<b>launch</b>"
        {
            bindsym f exec open -a Finder, mode default
        }
        mode "default" {
            bindsym x kill
        }
        mode "resize" {
            bindsym l resize grow width 10 px or 10 ppt
        }
        bindsym $mod+r mode "resize"
        """)
    #expect(result.errors.map(\.line) == [11])
    #expect(result.errors[0].message == "You cannot use the name default for your mode")
    let config = result.config
    #expect(config.modes.map(\.name) == ["default", "resize", "<b>launch</b>"])
    #expect(config.mode(named: "resize")?.bindings.map(\.trigger) == [.keysym("h"), .keysym("Escape"), .keysym("l")])
    #expect(config.mode(named: "<b>launch</b>")?.pangoMarkup == true)
    #expect(config.mode(named: "<b>launch</b>")?.bindings.first?.commands.commands
        == [.exec("open -a Finder", noStartupID: false), .mode("default")])
    #expect(config.bindings.map(\.command) == ["mode \"resize\""])
}

@Test func modeAndBarBlockErrors() {
    let unclosed = parseConfig("""
        mode "resize" {
            bindsym h resize shrink width
        """)
    #expect(unclosed.errors.map(\.line) == [1])
    #expect(unclosed.errors[0].message == "The mode block is not closed: expected '}' before the end of the file")
    #expect(unclosed.config.mode(named: "resize")?.bindings.count == 1)

    let badLine = parseConfig("""
        mode "resize" {
            gaps inner 3
            bindsym h resize shrink width
        }
        """)
    #expect(badLine.errors.map(\.line) == [2])
    #expect(badLine.errors[0].message == "Expected one of these tokens: <end>, '#', 'set', 'bindsym', 'bindcode', 'bind', '}'")
    #expect(badLine.config.mode(named: "resize")?.bindings.count == 1)

    let noBrace = parseConfig("""
        mode "resize" x
        bindsym Mod1+h focus left
        }
        """)
    #expect(noBrace.errors.map(\.line) == [1, 3])
    #expect(noBrace.errors[0].message == "Expected one of these tokens: <end>, '{'")
    #expect(noBrace.config.bindings.count == 1, "after the error the parser is back at the top level, as in i3")

    let unclosedBar = parseConfig("bar {\n  position top\n")
    #expect(unclosedBar.errors.first?.message == "The bar block is not closed: expected '}' before the end of the file")
    #expect(unclosedBar.config.bars.first?.id == "bar-0")
}

@Test func barBlocks() throws {
    let result = parseConfig("""
        bar {
            status_command i3status -c ~/.i3status.conf
            i3bar_command i3bar --transparency
            socket_path /tmp/i3-ipc.sock
            mode hide
            hidden_state show
            modifier Mod1+Shift
            position top
            output HDMI-1
            output eDP-1
            tray_output primary
            tray_padding 4 px
            font pango:Menlo 9
            separator_symbol " | "
            workspace_buttons no
            workspace_min_width 40 px
            strip_workspace_numbers yes
            strip_workspace_name no
            binding_mode_indicator no
            verbose yes
            height 24
            padding 2px 4px
            bindsym button4 workspace prev
            bindsym --release button3 exec menu
            # a comment
            colors {
                background #000000
                statusline #ffffff
                separator #666666
                focused_background #111111
                focused_statusline #eeeeee
                focused_separator #777777
                focused_workspace  #4c7899 #285577 #ffffff
                active_workspace   #333333 #5f676a #ffffff
                inactive_workspace #333333 #222222 #888888
                urgent_workspace   #2f343a #900000 #ffffff
                binding_mode       #ffffff #900000
            }
        }
        bar
        {
            id top-bar
            modifier none
            padding 1 2 3
        }
        bar {
            padding 1 2 3 4
            wheel_up_cmd workspace prev
        }
        """)
    #expect(result.errors.isEmpty, "\(result.errors)")
    #expect(result.warnings.map(\.message) == ["wheel_up_cmd is deprecated; use \"bindsym button4 <command>\" instead"])
    let bars = result.config.bars
    #expect(bars.map(\.id) == ["bar-0", "top-bar", "bar-2"])
    let bar = bars[0]
    #expect(bar.statusCommand == "i3status -c ~/.i3status.conf")
    #expect(bar.i3barCommand == "i3bar --transparency")
    #expect(bar.socketPath == "/tmp/i3-ipc.sock")
    #expect(bar.mode == .hide && bar.hiddenState == .show)
    #expect(bar.modifier == [.option, .shift])
    #expect(bar.position == .top)
    #expect(bar.outputs == ["HDMI-1", "eDP-1"])
    #expect(bar.trayOutputs == ["primary"] && bar.trayPadding == 4)
    #expect(bar.font == "pango:Menlo 9")
    #expect(bar.separatorSymbol == " | ")
    #expect(!bar.workspaceButtons && bar.workspaceMinWidth == 40)
    #expect(bar.stripWorkspaceNumbers && !bar.stripWorkspaceName)
    #expect(!bar.bindingModeIndicator && bar.verbose)
    #expect(bar.height == 24)
    #expect(bar.padding == BarConfig.Padding(top: 2, right: 4, bottom: 2, left: 4))
    #expect(bar.bindings == [.init(button: 4, release: false, command: "workspace prev"),
                             .init(button: 3, release: true, command: "exec menu")])
    #expect(bar.colors.focusedBackground == Color(hex: "#111111"))
    #expect(bar.colors.focusedSeparator == Color(hex: "#777777"))
    #expect(bar.colors.urgentWorkspace.background == Color(hex: "#900000"))
    // The old two-colour form is text, then background; the border keeps its default.
    #expect(bar.colors.bindingMode == BarColorClass(border: Color(hex: "#2f343a")!, background: Color(hex: "#900000")!,
                                                    text: Color(hex: "#ffffff")!))
    #expect(bars[1].modifier.isEmpty)
    #expect(bars[1].padding == BarConfig.Padding(top: 1, right: 2, bottom: 3, left: 2))
    #expect(bars[2].padding == BarConfig.Padding(top: 1, right: 2, bottom: 3, left: 4))
    #expect(bars[2].bindings == [.init(button: 4, release: false, command: "workspace prev")])
}

@Test func barErrors() {
    let result = parseConfig("""
        bar {
            position middle
            bindsym Mod1+x kill
            bindsym button1 frobnicate
            colors {
                background black
                focused_workspace #4c7899 #285577 #ffffff #000000
                frobnicate #000000
            }
            padding 1 2 3 4 5
            bindsym button4 nop
            bindsym button4 nop
        }
        """)
    #expect(result.errors.map(\.line) == [2, 3, 4, 6, 7, 8, 10, 12])
    #expect(result.errors[0].message == "Expected one of these tokens: 'top', 'bottom'")
    #expect(result.errors[1].message == "Expected \"button<n>\" in a bar binding, got \"Mod1+x\"")
    #expect(result.errors[2].message.hasPrefix("Invalid command \"frobnicate\""))
    #expect(result.errors[3].message == "Invalid colour \"black\" (expected #rrggbb or #rrggbbaa)")
    #expect(result.errors[4].message == "Expected one of these tokens: <end>")
    #expect(result.errors[5].message.hasPrefix("Expected one of these tokens: <end>, '#', 'set', 'background'"))
    #expect(result.errors[6].message == "Expected one of these tokens: 'px', <end>")
    #expect(result.errors[7].message == "Duplicate bar binding for button4")
    #expect(result.config.bars.count == 1)
}


@Test func legacyConfigReadsAndValidatesAnimationDuration() {
    #expect(ConfigParser.parse("").config.animationDuration == 0)
    #expect(ConfigParser.parse("animation_duration 150\n").config.animationDuration == 150)
    #expect(ConfigParser.parse("animation_duration 1000\n").config.animationDuration == 1000)
    #expect(ConfigParser.parse("animation_duration 1001\n").errors.count == 1)
    #expect(ConfigParser.parse("animation_duration -1\n").errors.count == 1)
}

@Test func legacyConfigReadsAndValidatesTrackpadSwipeSettings() {
    let defaults = ConfigParser.parse("")
    #expect(defaults.errors.isEmpty)
    #expect(defaults.config.trackpadSwipe == .threeFinger)
    #expect(defaults.config.trackpadSwipeNatural == true)
    #expect(defaults.config.trackpadSwipeWrap == false)

    let custom = ConfigParser.parse("""
        trackpad_swipe 4-finger
        trackpad_swipe_natural no
        trackpad_swipe_wrap yes
        """)
    #expect(custom.errors.isEmpty)
    #expect(custom.config.trackpadSwipe == .fourFinger)
    #expect(custom.config.trackpadSwipeNatural == false)
    #expect(custom.config.trackpadSwipeWrap == true)

    let off = ConfigParser.parse("trackpad_swipe off\ntrackpad_swipe_natural true\ntrackpad_swipe_wrap false\n")
    #expect(off.errors.isEmpty)
    #expect(off.config.trackpadSwipe == .off)
    #expect(off.config.trackpadSwipeNatural == true)
    #expect(off.config.trackpadSwipeWrap == false)

    let invalid = ConfigParser.parse("""
        trackpad_swipe 2-finger
        trackpad_swipe_natural maybe
        trackpad_swipe_wrap bogus
        trackpad_swipe 3-finger extra
        """)
    #expect(invalid.errors.count == 4)
    #expect(invalid.errors[0].message.contains("trackpad_swipe"))
    #expect(invalid.errors[1].message.contains("trackpad_swipe_natural"))
    #expect(invalid.errors[2].message.contains("trackpad_swipe_wrap"))
    #expect(invalid.config.trackpadSwipe == .threeFinger)
    #expect(invalid.config.trackpadSwipeNatural == true)
    #expect(invalid.config.trackpadSwipeWrap == false)
}
