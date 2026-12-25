import CoreGraphics
import RingLang
import RingModel
import Foundation
import Testing
@testable import RingApp

private func output(_ name: String, primary: Bool = false) -> OutputInfo {
    OutputInfo(name: name, uuid: name, frame: .zero, visibleFrame: .zero, isPrimary: primary, scale: 2)
}

private func gaps(top: Int) -> Gaps { Gaps(inner: 0, top: top, right: 0, bottom: 0, left: 0) }

@Test func defaultPathFollowsXDG() {
    #expect(ConfigLoader.defaultPath(environment: [:], home: "/Users/a") == "/Users/a/.config/ring/config")
    #expect(ConfigLoader.defaultPath(environment: ["XDG_CONFIG_HOME": "/x"], home: "/Users/a") == "/x/ring/config")
    #expect(ConfigLoader.defaultPath(environment: ["XDG_CONFIG_HOME": ""], home: "/Users/a") == "/Users/a/.config/ring/config")
}

@Test func pathsAreMadeAbsolute() {
    #expect(ConfigLoader.absolute("/etc/x", home: "/h", directory: "/d") == "/etc/x")
    #expect(ConfigLoader.absolute("~/x", home: "/h", directory: "/d") == "/h/x")
    #expect(ConfigLoader.absolute("x/y", home: "/h", directory: "/d") == "/d/x/y")
}

@Test func reserveEntriesFindTheirOutputs() {
    let outputs = [output("Built-in Retina Display", primary: true), output("DELL S3422DWG"), output("VG242Y P")]
    let entries = ["built-in": gaps(top: 9), "dell": gaps(top: 42), "nothing": gaps(top: 1)]
    let resolved = ConfigLoader.reserved(entries, outputs: outputs)
    #expect(resolved == ["Built-in Retina Display": gaps(top: 9), "DELL S3422DWG": gaps(top: 42)])
}

@Test func reserveEntriesPreferTheMostSpecificName() {
    let outputs = [output("DELL U2720Q"), output("DELL U2720Q (2)"), output("LG", primary: true)]
    let entries = ["*": gaps(top: 1), "dell": gaps(top: 2), "DELL U2720Q (2)": gaps(top: 3), "primary": gaps(top: 4)]
    let resolved = ConfigLoader.reserved(entries, outputs: outputs)
    #expect(resolved["*"] == gaps(top: 1))
    #expect(resolved["DELL U2720Q"] == gaps(top: 2))
    #expect(resolved["DELL U2720Q (2)"] == gaps(top: 3))
    #expect(resolved["LG"] == gaps(top: 4))
}

@Test func fontsAreSizedForTheScreen() {
    #expect(ConfigLoader.font(nil).family == "system")
    #expect(ConfigLoader.font(nil).size == 11)
    // Points at 96 dpi are a third larger on screen.
    #expect(ConfigLoader.font("pango:monospace 9").family == "monospace")
    #expect(ConfigLoader.font("pango:monospace 9").size == 12)
    #expect(ConfigLoader.font("pango:DejaVu Sans Mono 10").family == "DejaVu Sans Mono")
    #expect(ConfigLoader.font("pango:DejaVu Sans Mono 10").size == 13.5)
    #expect(ConfigLoader.font("pango:Helvetica Neue Bold 13px").family == "Helvetica Neue")
    #expect(ConfigLoader.font("pango:Helvetica Neue Bold 13px").size == 13)
    #expect(ConfigLoader.font("Menlo").family == "Menlo")
}

@Test func themeComesFromTheConfig() {
    let loaded = ConfigLoader.parse("""
        client.focused #ff0000 #00ff00 #0000ff #ffff00 #00ffff80
        client.focused_tab_title #111111 #222222 #333333
        title_align center
        font pango:Menlo 9
        """, path: "/config", fileSystem: .inMemory([:]))
    #expect(loaded.errors.isEmpty)
    let theme = loaded.theme
    #expect(theme.focused.border == RGBA(red: 1, green: 0, blue: 0, alpha: 1))
    #expect(theme.focused.indicator == RGBA(red: 1, green: 1, blue: 0, alpha: 1))
    #expect(theme.focused.childBorder == RGBA(red: 0, green: 1, blue: 1, alpha: 128.0 / 255))
    #expect(theme.focusedTabTitle?.background == RGBA.hex(0x222222))
    #expect(theme.unfocused == Theme().unfocused)
    #expect(theme.titleAlign == .center)
    #expect(theme.font == "Menlo")
    #expect(theme.fontSize == 12)
}

@Test func mentionedWorkspacesComeFromEveryCommandAndRule() {
    let loaded = ConfigLoader.parse("""
        bindsym Mod1+1 exec true; workspace number 1
        bindsym Mod1+2 workspace 2:web
        bindsym Mod1+Shift+3 move container to workspace number 3
        bindsym Mod1+Tab workspace back_and_forth
        mode "m" {
            bindsym x workspace number 1; mode "default"
            bindsym y workspace scratch
        }
        assign [class="Slack"] workspace chat
        workspace 9 output primary
        """, path: "/config", fileSystem: .inMemory([:]))
    #expect(loaded.errors.isEmpty)
    // 3 is only ever a place windows are sent to.
    #expect(ConfigLoader.mentionedWorkspaces(loaded.config) == ["1", "2:web", "scratch", "chat", "9"])
}

@Test func theDefaultConfigLoadsCleanly() {
    let loaded = ConfigLoader.parse(defaultConfig, path: "/config", fileSystem: .inMemory([:]))
    #expect(loaded.errors.isEmpty)
    #expect(loaded.warnings.isEmpty)
    #expect(loaded.problems.isEmpty)
    #expect(ConfigLoader.mentionedWorkspaces(loaded.config).prefix(3) == ["1", "2", "3"])
}

@Test func rulesMatchNewWindows() throws {
    let loaded = ConfigLoader.parse("""
        for_window [app_id="^com\\.apple\\.systempreferences$"] floating enable
        for_window [class="Ghostty" title="^scratch$"] move scratchpad, sticky enable
        assign [class="Slack"] workspace 4
        assign [class="Music"] output DELL
        no_focus [window_role="AXDialog"]
        """, path: "/config", fileSystem: .inMemory([:]))
    #expect(loaded.errors.isEmpty)
    let config = loaded.config
    let settings = MatchCandidate(conID: 1, windowID: 10, appName: "System Settings", bundleID: "com.apple.systempreferences")
    #expect(config.forWindowCommands(for: settings, focused: nil).map(\.description) == ["floating enable"])
    let scratch = MatchCandidate(conID: 2, windowID: 11, appName: "Ghostty", bundleID: "com.mitchellh.ghostty", title: "scratch")
    #expect(config.forWindowCommands(for: scratch, focused: nil).map(\.description) == ["move scratchpad, sticky enable"])
    let other = MatchCandidate(conID: 3, windowID: 12, appName: "Ghostty", bundleID: "com.mitchellh.ghostty", title: "~")
    #expect(config.forWindowCommands(for: other, focused: nil).isEmpty)
    #expect(config.assignment(for: MatchCandidate(conID: 4, windowID: 13, appName: "Slack"), focused: nil) == .workspace("4"))
    #expect(config.assignment(for: MatchCandidate(conID: 5, windowID: 14, appName: "Music"), focused: nil) == .output("DELL"))
    #expect(config.assignment(for: other, focused: nil) == nil)
    #expect(config.deniesFocus(to: MatchCandidate(conID: 6, windowID: 15, role: "AXDialog"), focused: nil))
    #expect(!config.deniesFocus(to: other, focused: nil))
}

@Test func loadPreservesExistingConfigAndWritesDefaultOnlyWhenMissing() throws {
    let root = NSTemporaryDirectory() + "ring-config-loader-\(UUID().uuidString)"
    let configPath = root + "/ring/config"
    defer { try? FileManager.default.removeItem(atPath: root) }

    let environment = ["XDG_CONFIG_HOME": root]
    let created = ConfigLoader.load(path: nil, environment: environment)
    #expect(created.errors.isEmpty)
    #expect(created.path == configPath)
    #expect(try String(contentsOfFile: configPath, encoding: .utf8) == defaultConfig)

    let custom = """
        set $mod Mod4
        gaps inner 17
        bindsym $mod+w layout tabbed
        """
    try custom.write(toFile: configPath, atomically: true, encoding: .utf8)

    let preserved = ConfigLoader.load(path: nil, environment: environment)
    #expect(preserved.errors.isEmpty)
    #expect(preserved.path == configPath)
    #expect(preserved.text == custom)
    #expect(preserved.config.gaps.inner == 17)
    #expect(preserved.config.bindings.map(\.keyDescription) == ["Mod4+w"])
    #expect(try String(contentsOfFile: configPath, encoding: .utf8) == custom)
}
