import Foundation
import RingModel
import Testing
@testable import RingLang

@Test func variablesAreReplacedLongestFirst() {
    let result = parseConfig("""
        set $mod Mod4
        set $ws1 "1: www"
        set $ws10 "10: misc"
        bindsym $mod+1 workspace $ws1
        bindsym $MOD+0 workspace $ws10
        bindsym $mod+t exec $term
        set $term open -na Terminal
        set_from_resource $bg i3wm.background #222222
        set_from_resource $empty i3wm.nothing
        client.background $bg
        """)
    #expect(result.errors.isEmpty, "\(result.errors)")
    let commands = result.config.bindings.map(\.command)
    #expect(commands == ["workspace \"1: www\"", "workspace \"10: misc\"", "exec open -na Terminal"])
    #expect(result.config.bindings[1].modifiers == [.command])
    #expect(result.config.bindings[0].commands.commands == [.workspace(.name("1: www"), noAutoBackAndForth: false)])
    #expect(result.config.colors.background == Color(hex: "#222222"))
}

@Test func variableRulesFollowI3() {
    var variables = ConfigVariables()
    variables.set("$a", "1")
    variables.set("$abc", "3")
    variables.set("$ab", "2")
    #expect(variables.entries.map(\.name) == ["$abc", "$ab", "$a"])
    #expect(variables.substitute("$a $ab $abc $abcd") == "1 2 3 3d")
    // Replacement is textual and not recursive.
    variables.set("$x", "$a")
    #expect(variables.substitute("$x") == "$a")
    // Redefining keeps one entry with the new value.
    variables.set("$a", "one")
    #expect(variables.value(of: "$a") == "one" && variables.entries.count == 4)
    #expect(variables.substitute("no variables here") == "no variables here")
    #expect(variables.substitute("ünïcode $ab ✓") == "ünïcode 2 ✓")
}

@Test func malformedVariablesAreErrors() {
    let result = parseConfig("""
        set mod Mod4
        set $lonely
        set_from_resource nodollar res fallback
        set $ok yes
        """)
    #expect(result.errors.map(\.line) == [1, 2, 3])
    #expect(result.errors[0].message == "Malformed variable assignment, name has to start with $")
    #expect(result.errors[0].column == 5)
    #expect(result.errors[1].message == "Malformed variable assignment, need a value")
    #expect(result.errors[2].message == "Malformed variable assignment, name has to start with $")
}

@Test func lineContinuations() {
    let result = parseConfig("""
        bindsym Mod1+x \\
            exec echo one \\
        two
        # a comment ending in a backslash \\
        bindsym Mod1+y kill
        bindsym Mod1+z focus \\
        sideways
        bindsym Mod1+w exec echo \\
        bindsym Mod1+v kill
        """)
    #expect(result.config.bindings.map(\.command) == ["exec echo one two", "kill", "exec echo bindsym Mod1+v kill"])
    #expect(result.config.bindings.map(\.location.line) == [1, 5, 8])
    #expect(result.errors.map(\.line) == [6])
    #expect(result.errors.first?.lineText == "bindsym Mod1+z focus sideways")
}

@Test func crlfLineEndings() {
    let result = parseConfig("bindsym Mod1+x kill\r\ngaps inner 4\r\n")
    #expect(result.errors.isEmpty)
    #expect(result.config.gaps.inner == 4 && result.config.bindings.count == 1)
}

@Test func includesResolveRelativeHomeAndGlobs() {
    let files = [
        "/Users/test/.config/ring/bindings.conf": "bindsym $mod+q kill\nset $child child-value",
        "/Users/test/.config/ring/conf.d/20-gaps.conf": "gaps inner 6",
        "/Users/test/.config/ring/conf.d/10-rules.conf": "for_window [class=\"x\"] floating enable",
        "/Users/test/.config/ring/conf.d/notes.txt": "this is not config",
        "/Users/test/shared.conf": "focus_follows_mouse yes",
    ]
    let result = parseConfig("""
        include bindings.conf
        include conf.d/*.conf
        include ~/shared.conf
        include missing.conf
        set $mod Mod1
        bindsym $mod+c exec $child
        """, files: files)
    #expect(result.errors.isEmpty, "\(result.errors)")
    #expect(result.warnings.map(\.message) == ["include: no file matches \"missing.conf\""])
    #expect(result.config.files == [
        "/Users/test/.config/ring/config",
        "/Users/test/.config/ring/bindings.conf",
        "/Users/test/.config/ring/conf.d/10-rules.conf",
        "/Users/test/.config/ring/conf.d/20-gaps.conf",
        "/Users/test/shared.conf",
    ])
    // The included file sees the parent's variables, even those set after the include line.
    #expect(result.config.bindings.first?.modifiers == [.option])
    // The parent cannot see a variable the included file defines: i3's documented limitation.
    #expect(result.config.bindings.last?.command == "exec $child")
    #expect(result.config.gaps.inner == 6)
    #expect(result.config.forWindow.count == 1)
    #expect(result.config.focusFollowsMouse)
}

@Test func includeCyclesAreCut() {
    let files = [
        "/cfg/a.conf": "include b.conf\ngaps inner 1",
        "/cfg/b.conf": "include a.conf\ninclude ../cfg/./b.conf\ninclude /cfg/main\ngaps outer 2",
    ]
    let result = parseConfig("include a.conf\ninclude a.conf\nbindsym Mod1+x kill", files: files, path: "/cfg/main")
    #expect(result.errors.isEmpty)
    #expect(result.config.files == ["/cfg/main", "/cfg/a.conf", "/cfg/b.conf"])
    #expect(result.config.gaps == Gaps(inner: 1, top: 2, right: 2, bottom: 2, left: 2))
    #expect(result.config.bindings.count == 1)
}

@Test func errorsInIncludedFilesNameThatFile() {
    let files = ["/cfg/extra.conf": "gaps inner 4\nbogus directive\nmode \"m\" {"]
    let result = parseConfig("include extra.conf\nbindsym Mod1+x kill", files: files, path: "/cfg/main")
    #expect(result.errors.map(\.file) == ["/cfg/extra.conf", "/cfg/extra.conf"])
    #expect(result.errors.map(\.line) == [2, 3])
    #expect(result.errors[1].message.hasPrefix("The mode block is not closed"))
    // The included file's open block does not swallow the parent's next line.
    #expect(result.config.bindings.count == 1)
}

@Test func parseFileReadsThroughTheFileSystem() {
    let fileSystem = ConfigFileSystem.inMemory(["/Users/test/.config/ring/config": "gaps inner 3"])
    let result = ConfigParser.parseFile(at: "~/.config/ring/config", fileSystem: fileSystem)
    #expect(result.errors.isEmpty && result.config.gaps.inner == 3)
    let missing = ConfigParser.parseFile(at: "/nowhere/config", fileSystem: fileSystem)
    #expect(missing.errors.map(\.message) == ["Could not read the config file"])
}

@Test func liveFileSystemGlobsAndReads() throws {
    let directory = NSTemporaryDirectory() + "ringlang-\(UInt32.random(in: 0...UInt32.max))"
    try FileManager.default.createDirectory(atPath: directory + "/conf.d", withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: directory) }
    try "gaps inner 9\ninclude conf.d/*".write(toFile: directory + "/config", atomically: true, encoding: .utf8)
    try "gaps outer 1".write(toFile: directory + "/conf.d/b", atomically: true, encoding: .utf8)
    try "bindsym Mod4+x kill".write(toFile: directory + "/conf.d/a", atomically: true, encoding: .utf8)
    let result = ConfigParser.parseFile(at: directory + "/config")
    #expect(result.errors.isEmpty, "\(result.errors)")
    #expect(result.config.gaps == Gaps(inner: 9, top: 1, right: 1, bottom: 1, left: 1))
    #expect(result.config.files.map { ($0 as NSString).lastPathComponent } == ["config", "a", "b"])
}

// MARK: - TreeSettings

@Test func treeSettingsFromConfig() {
    let result = parseConfig("""
        set $mod Mod1
        default_orientation horizontal
        workspace_layout stacking
        default_border normal 3
        default_floating_border pixel 1
        hide_edge_borders smart
        smart_borders on
        smart_gaps on
        gaps inner 10
        gaps outer 5
        workspace 2 gaps inner 0
        workspace 2 gaps left 40
        workspace 1 output HDMI-1 eDP-1
        output * reserve top 30
        focus_wrapping no
        workspace_auto_back_and_forth yes
        workspace_scope output
        popup_during_fullscreen ignore
        floating_minimum_size 100 x 50
        floating_maximum_size 1000 x 800
        title_align right
        show_marks no
        font pango:Menlo 10
        """)
    #expect(result.errors.isEmpty)
    let settings = result.config.treeSettings
    #expect(settings.defaultOrientation == .horizontal)
    #expect(settings.workspaceLayout == .stacked)
    #expect(settings.defaultBorderStyle == .normal && settings.defaultBorderWidth == 3)
    #expect(settings.defaultFloatingBorderStyle == .pixel && settings.defaultFloatingBorderWidth == 1)
    #expect(settings.hideEdgeBorders == .smart)
    #expect(settings.smartBorders == .on && settings.smartGaps == .on)
    #expect(settings.gaps == Gaps(inner: 10, top: 5, right: 5, bottom: 5, left: 5))
    #expect(settings.workspaceGaps == ["2": Gaps(inner: 0, top: 5, right: 5, bottom: 5, left: 40)])
    #expect(settings.workspaceAssignments == [.init(workspace: "1", outputs: ["HDMI-1", "eDP-1"])])
    #expect(settings.reserved == ["*": Gaps(top: 30)])
    #expect(settings.focusWrapping == .no)
    #expect(settings.workspaceAutoBackAndForth)
    #expect(settings.workspaceScope == .output)
    #expect(settings.popupDuringFullscreen == .ignore)
    #expect(settings.floatingMinimumSize == CGSize(width: 100, height: 50))
    #expect(settings.floatingMaximumSize == CGSize(width: 1000, height: 800))
    #expect(settings.titleAlign == .right)
    #expect(!settings.showMarks)
    #expect(settings.titleBarHeight == 22)
    #expect(Config().treeSettings == TreeSettings())
}

@Test func titleBarHeightFollowsTheFont() {
    #expect(Config.titleBarHeight(font: nil) == 22)
    #expect(Config.titleBarHeight(font: "pango:monospace 8") == 18)
    #expect(Config.titleBarHeight(font: "pango:SF Pro Text, Menlo 13") == 26)
    #expect(Config.titleBarHeight(font: "pango:Menlo 16px") == 24)
    #expect(Config.titleBarHeight(font: "-misc-fixed-medium-r-normal--13-120-75-75-C-70-iso10646-1") == 22)
    #expect(Config.titleBarHeight(font: "pango:Menlo") == 22)
}

@Test func bindingWorkspaceNamesLikeI3() {
    let result = parseConfig("""
        set $ws3 "3: mail"
        bindsym Mod1+1 workspace 1
        bindsym Mod1+2 workspace number 2
        bindsym Mod1+3 workspace number $ws3
        bindsym Mod1+4 workspace --no-auto-back-and-forth 4
        bindsym Mod1+5 workspace --no-auto-back-and-forth number 5: five
        bindsym Mod1+6 WORKSPACE "6"; exec echo
        bindsym Mod1+n workspace next
        bindsym Mod1+p workspace prev_on_output
        bindsym Mod1+b workspace back_and_forth
        bindsym Mod1+c workspace current
        bindsym Mod1+i workspace __i3_scratch
        bindsym Mod1+Shift+1 move container to workspace 1
        bindsym Mod1+7 exec echo workspace 7
        bindsym Mod1+8 workspace 1
        mode "other" {
            bindsym 9 workspace 9
        }
        """)
    #expect(result.errors.isEmpty, "\(result.errors)")
    #expect(result.config.treeSettings.bindingWorkspaceNames == ["1", "2", "3: mail", "4", "5: five", "6", "1"])
}

// MARK: - The default config and a real one

@Test func defaultConfigParsesCleanly() throws {
    let result = parseConfig(defaultConfig)
    #expect(result.errors.isEmpty, "\(result.errors)")
    #expect(result.warnings.isEmpty, "\(result.warnings)")
    let config = result.config
    #expect(config.floatingModifier == [.option])
    #expect(config.gaps.inner == 8)
    #expect(config.defaultBorder == BorderSetting(style: .none, width: 0))
    #expect(config.defaultFloatingBorder == BorderSetting(style: .none, width: 0))
    #expect(!config.focusFollowsMouse)
    #expect(config.workspaceScope == .output)
    #expect(config.modes.map(\.name) == ["default", "resize", "monitor", "service"])
    #expect(config.mode(named: "resize")?.bindings.count == 11)
    #expect(config.mode(named: "monitor")?.bindings.count == 29)
    #expect(config.treeSettings.bindingWorkspaceNames == (1...10).map(String.init))
    let byKey = Dictionary(config.bindings.map { ($0.keyDescription, $0.commands.commands) },
                           uniquingKeysWith: { first, _ in first })
    #expect(byKey["Mod1+Return"] == [.exec("open -na Terminal", noStartupID: false)])
    #expect(byKey["Mod1+Shift+q"] == [.kill(.window)])
    #expect(byKey["Mod1+h"] == [.focus(.direction(.left))])
    #expect(byKey["Mod1+Shift+l"] == [.moveDirection(.right, nil)])
    for key in ["Mod1+Left", "Mod1+Down", "Mod1+Up", "Mod1+Right",
                "Mod1+Shift+Left", "Mod1+Shift+Down", "Mod1+Shift+Up", "Mod1+Shift+Right"] {
        #expect(byKey[key] == nil)
    }
    #expect(byKey["Mod1+b"] == [.split(.horizontal)])
    #expect(byKey["Mod1+v"] == [.split(.vertical)])
    #expect(byKey["Mod1+comma"] == [.layoutToggle(.cycle([.accordion, .tabbed]))])
    #expect(byKey["Mod1+period"] == nil)
    #expect(byKey["Mod1+slash"] == [.layoutToggle(.split)])
    #expect(byKey["Mod1+e"] == nil)
    #expect(byKey["Mod1+f"] == [.fullscreen(.toggle, global: false)])
    #expect(byKey["Mod1+Shift+f"] == [.floating(.toggle)])
    #expect(byKey["Mod1+Shift+space"] == nil)
    #expect(byKey["Mod1+space"] == [.focus(.modeToggle)])
    #expect(byKey["Mod1+a"] == [.focus(.parent)])
    #expect(byKey["Mod1+0"] == [.workspace(.number("10"), noAutoBackAndForth: false)])
    #expect(byKey["Mod1+Shift+0"] == [.moveToWorkspace(.number("10"), noAutoBackAndForth: false)])
    #expect(byKey["Mod1+Tab"] == [.workspace(.backAndForth, noAutoBackAndForth: false)])
    #expect(byKey["Mod1+Shift+minus"] == [.moveToScratchpad])
    #expect(byKey["Mod1+minus"] == [.scratchpadShow])
    #expect(byKey["Mod1+r"] == [.mode("resize")])
    #expect(byKey["Mod1+grave"] == [.mode("monitor")])
    let monitorByKey = Dictionary((config.mode(named: "monitor")?.bindings ?? []).map { ($0.keyDescription, $0.commands.commands) },
                                  uniquingKeysWith: { first, _ in first })
    #expect(monitorByKey["1"] == [.focus(.output([.name("1")])), .mode("default")])
    #expect(monitorByKey["4"] == [.focus(.output([.name("4")])), .mode("default")])
    #expect(monitorByKey["Shift+2"] == [.moveToOutput([.name("2")]), .mode("default")])
    #expect(monitorByKey["Tab"] == [.focus(.output([.next])), .mode("default")])
    #expect(monitorByKey["Shift+Tab"] == [.moveWorkspaceToOutput([.next]), .mode("default")])
    #expect(monitorByKey["h"] == [.focus(.output([.direction(.left)])), .mode("default")])
    #expect(monitorByKey["Shift+Right"] == [.moveToOutput([.direction(.right)]), .mode("default")])
    #expect(monitorByKey["Escape"] == [.mode("default")])
    #expect(monitorByKey["Return"] == [.mode("default")])
    #expect(monitorByKey["Mod1+grave"] == [.mode("default")])
    #expect(byKey["Mod1+Shift+c"] == [.reload])
    #expect(byKey["Mod1+Shift+r"] == [.restart])
    #expect(byKey["Mod1+Shift+e"] == [.exit])
    #expect(config.forWindow.allSatisfy { $0.commands.commands == [.floating(.enable)] })
    #expect(config.forWindow.first?.criteria.description == "[app_id=\"^com\\\\.apple\\\\.systempreferences$\"]")
    let settings = MatchCandidate(conID: 1, windowID: 1, appName: "System Settings",
                                  bundleID: "com.apple.systempreferences")
    #expect(config.forWindow.contains { $0.criteria.matches(settings, focused: nil) })
}

/// A typical i3 config as people run it: the stock i3-config-wizard output plus the customisations that
/// show up in most dotfiles repositories.
let realWorldConfig = #"""
# i3 config file (v4)
#
# Please see https://i3wm.org/docs/userguide.html for a complete reference!

set $mod Mod4

# Font for window titles. Will also be used by the bar unless a different font
# is used in the bar {} block below.
font pango:DejaVu Sans Mono 10

# Start XDG autostart .desktop files using dex. See also
# https://wiki.archlinux.org/index.php/XDG_Autostart
exec --no-startup-id dex --autostart --environment i3

# xss-lock grabs a logind suspend inhibit lock and will use i3lock to lock the
# screen before suspend. Use loginctl lock-session to lock your screen.
exec --no-startup-id xss-lock --transfer-sleep-lock -- i3lock --nofork

# NetworkManager is the most popular way to manage wireless networks on Linux,
# and nm-applet is a desktop environment-independent system tray GUI for it.
exec --no-startup-id nm-applet

# Use pactl to adjust volume in PulseAudio.
set $refresh_i3status killall -SIGUSR1 i3status
bindsym XF86AudioRaiseVolume exec --no-startup-id pactl set-sink-volume @DEFAULT_SINK@ +10% && $refresh_i3status
bindsym XF86AudioLowerVolume exec --no-startup-id pactl set-sink-volume @DEFAULT_SINK@ -10% && $refresh_i3status
bindsym XF86AudioMute exec --no-startup-id pactl set-sink-mute @DEFAULT_SINK@ toggle && $refresh_i3status
bindsym XF86AudioMicMute exec --no-startup-id pactl set-source-mute @DEFAULT_SOURCE@ toggle && $refresh_i3status

# Use Mouse+$mod to drag floating windows to their wanted position
floating_modifier $mod

# move tiling windows via drag & drop by left-clicking into the title bar,
# or left-clicking anywhere into the window while holding the floating modifier.
tiling_drag modifier titlebar

# start a terminal
bindsym $mod+Return exec i3-sensible-terminal

# kill focused window
bindsym $mod+Shift+q kill

# start dmenu (a program launcher)
bindsym $mod+d exec --no-startup-id dmenu_run
# A more modern dmenu replacement is rofi:
# bindcode $mod+40 exec "rofi -modi drun,run -show drun"

# change focus
bindsym $mod+j focus left
bindsym $mod+k focus down
bindsym $mod+l focus up
bindsym $mod+semicolon focus right

# alternatively, you can use the cursor keys:
bindsym $mod+Left focus left
bindsym $mod+Down focus down
bindsym $mod+Up focus up
bindsym $mod+Right focus right

# move focused window
bindsym $mod+Shift+j move left
bindsym $mod+Shift+k move down
bindsym $mod+Shift+l move up
bindsym $mod+Shift+semicolon move right

# alternatively, you can use the cursor keys:
bindsym $mod+Shift+Left move left
bindsym $mod+Shift+Down move down
bindsym $mod+Shift+Up move up
bindsym $mod+Shift+Right move right

# split in horizontal orientation
bindsym $mod+h split h

# split in vertical orientation
bindsym $mod+v split v

# enter fullscreen mode for the focused container
bindsym $mod+f fullscreen toggle

# change container layout (stacked, tabbed, toggle split)
bindsym $mod+s layout stacking
bindsym $mod+w layout tabbed
bindsym $mod+e layout toggle split

# toggle tiling / floating
bindsym $mod+Shift+space floating toggle

# change focus between tiling / floating windows
bindsym $mod+space focus mode_toggle

# focus the parent container
bindsym $mod+a focus parent

# focus the child container
#bindsym $mod+d focus child

# Define names for default workspaces for which we configure key bindings later on.
# We use variables to avoid repeating the names in multiple places.
set $ws1 "1:  web"
set $ws2 "2:  code"
set $ws3 "3"
set $ws4 "4"
set $ws5 "5"
set $ws6 "6"
set $ws7 "7"
set $ws8 "8"
set $ws9 "9"
set $ws10 "10"

# switch to workspace
bindsym $mod+1 workspace number $ws1
bindsym $mod+2 workspace number $ws2
bindsym $mod+3 workspace number $ws3
bindsym $mod+4 workspace number $ws4
bindsym $mod+5 workspace number $ws5
bindsym $mod+6 workspace number $ws6
bindsym $mod+7 workspace number $ws7
bindsym $mod+8 workspace number $ws8
bindsym $mod+9 workspace number $ws9
bindsym $mod+0 workspace number $ws10

# move focused container to workspace
bindsym $mod+Shift+1 move container to workspace number $ws1
bindsym $mod+Shift+2 move container to workspace number $ws2
bindsym $mod+Shift+3 move container to workspace number $ws3
bindsym $mod+Shift+4 move container to workspace number $ws4
bindsym $mod+Shift+5 move container to workspace number $ws5
bindsym $mod+Shift+6 move container to workspace number $ws6
bindsym $mod+Shift+7 move container to workspace number $ws7
bindsym $mod+Shift+8 move container to workspace number $ws8
bindsym $mod+Shift+9 move container to workspace number $ws9
bindsym $mod+Shift+0 move container to workspace number $ws10

bindsym $mod+Tab workspace back_and_forth
bindsym $mod+Ctrl+Right workspace next
bindsym $mod+Ctrl+Left workspace prev
bindsym $mod+x move workspace to output right
bindsym $mod+Shift+x [urgent=latest] focus
bindsym $mod+Shift+minus move scratchpad
bindsym $mod+minus scratchpad show
bindsym $mod+Shift+b border toggle
bindsym --release button2 kill
bindsym --whole-window $mod+button2 kill

# reload the configuration file
bindsym $mod+Shift+c reload
# restart i3 inplace (preserves your layout/session, can be used to upgrade i3)
bindsym $mod+Shift+r restart
# exit i3 (logs you out of your X session)
bindsym $mod+Shift+e exec "i3-nagbar -t warning -m 'You pressed the exit shortcut. Do you really want to exit i3? This will end your X session.' -B 'Yes, exit i3' 'i3-msg exit'"

# resize window (you can also use the mouse for that)
mode "resize" {
        # These bindings trigger as soon as you enter the resize mode

        # Pressing left will shrink the window’s width.
        # Pressing right will grow the window’s width.
        # Pressing up will shrink the window’s height.
        # Pressing down will grow the window’s height.
        bindsym j resize shrink width 10 px or 10 ppt
        bindsym k resize grow height 10 px or 10 ppt
        bindsym l resize shrink height 10 px or 10 ppt
        bindsym semicolon resize grow width 10 px or 10 ppt

        # same bindings, but for the arrow keys
        bindsym Left resize shrink width 10 px or 10 ppt
        bindsym Down resize grow height 10 px or 10 ppt
        bindsym Up resize shrink height 10 px or 10 ppt
        bindsym Right resize grow width 10 px or 10 ppt

        # back to normal: Enter or Escape or $mod+r
        bindsym Return mode "default"
        bindsym Escape mode "default"
        bindsym $mod+r mode "default"
}

bindsym $mod+r mode "resize"

set $mode_system System (l) lock, (e) logout, (s) suspend, (r) reboot, (Shift+s) shutdown
mode "$mode_system" {
    bindsym l exec --no-startup-id i3exit lock, mode "default"
    bindsym e exec --no-startup-id i3exit logout, mode "default"
    bindsym s exec --no-startup-id i3exit suspend, mode "default"
    bindsym r exec --no-startup-id i3exit reboot, mode "default"
    bindsym Shift+s exec --no-startup-id i3exit shutdown, mode "default"

    # back to normal: Enter or Escape
    bindsym Return mode "default"
    bindsym Escape mode "default"
}
bindsym $mod+Pause mode "$mode_system"

# Appearance
default_border pixel 2
default_floating_border normal
hide_edge_borders smart
gaps inner 10
gaps outer 0
smart_gaps on
smart_borders on
focus_follows_mouse no
mouse_warping none
popup_during_fullscreen smart
workspace_auto_back_and_forth yes
focus_on_window_activation urgent
show_marks yes

# Window rules
for_window [class="Pavucontrol"] floating enable
for_window [class="(?i)gnome-calculator"] floating enable, resize set 400 500, move position center
for_window [window_role="pop-up"] floating enable
for_window [window_role="task_dialog"] floating enable
for_window [window_type="dialog"] floating enable
for_window [class=".*"] border pixel 2
for_window [urgent=latest] focus
for_window [title="Picture-in-Picture"] sticky enable
no_focus [window_role="pop-up"]
assign [class="Firefox"] → $ws1
assign [class="Code"] $ws2
assign [class="Spotify"] number 9
workspace $ws1 output HDMI-1 eDP-1
workspace 10 output eDP-1

# class                 border  backgr. text    indicator child_border
client.focused          #4C7899 #285577 #FFFFFF #2E9EF4   #285577
client.focused_inactive #333333 #5F676A #FFFFFF #484E50   #5F676A
client.unfocused        #333333 #222222 #888888 #292D2E   #222222
client.urgent           #2F343A #900000 #FFFFFF #900000   #900000
client.placeholder      #000000 #0C0C0C #FFFFFF #000000   #0C0C0C
client.background       #FFFFFF

# Start i3bar to display a workspace bar (plus the system information i3status
# finds out, if available)
bar {
        status_command i3status
        position top
        tray_output primary
        colors {
                background #222222
                statusline #dddddd
                separator  #666666
                focused_workspace  #4c7899 #285577 #ffffff
                active_workspace   #333333 #5f676a #ffffff
                inactive_workspace #333333 #222222 #888888
                urgent_workspace   #2f343a #900000 #ffffff
                binding_mode       #2f343a #900000 #ffffff
        }
}

exec_always --no-startup-id ~/.config/polybar/launch.sh
"""#

@Test func realWorldConfigParsesWithoutErrors() throws {
    let result = parseConfig(realWorldConfig)
    #expect(result.errors.isEmpty, "\(result.errors.map(\.description).joined(separator: "\n"))")
    #expect(result.warnings.isEmpty, "\(result.warnings)")
    let config = result.config
    #expect(config.modes.map(\.name) == ["default", "resize",
                                         "System (l) lock, (e) logout, (s) suspend, (r) reboot, (Shift+s) shutdown"])
    #expect(config.bindings.count == 67)
    #expect(config.mode(named: "resize")?.bindings.count == 11)
    #expect(config.forWindow.count == 8)
    #expect(config.assignments.map(\.target) == [.workspace("1:  web"), .workspace("2:  code"), .workspaceNumber("9")])
    #expect(config.workspaceOutputs.map(\.workspace) == ["1:  web", "10"])
    #expect(config.exec.count == 4 && config.exec.last?.always == true)
    #expect(config.bars.count == 1 && config.bars[0].colors.background == Color(hex: "#222222"))
    #expect(config.colors.focused.childBorder == Color(hex: "#285577"))
    #expect(config.tilingDrag == [.modifier, .titlebar])
    let volume = config.bindings.first { $0.trigger == .keysym("XF86AudioRaiseVolume") }
    #expect(volume?.command == "exec --no-startup-id pactl set-sink-volume @DEFAULT_SINK@ +10% && killall -SIGUSR1 i3status")
    let exit = config.bindings.first { $0.keyDescription == "Mod4+Shift+e" }
    guard case .exec(let nagbar, false)? = exit?.commands.commands.first else {
        Issue.record("the exit binding is not an exec")
        return
    }
    #expect(nagbar.hasPrefix("i3-nagbar -t warning -m 'You pressed the exit shortcut."))
    let system = config.bindings.first { $0.keyDescription == "Mod4+Pause" }
    #expect(system?.commands.commands == [.mode("System (l) lock, (e) logout, (s) suspend, (r) reboot, (Shift+s) shutdown")])
    #expect(config.treeSettings.bindingWorkspaceNames == ["1:  web", "2:  code", "3", "4", "5", "6", "7", "8", "9", "10"])
}
