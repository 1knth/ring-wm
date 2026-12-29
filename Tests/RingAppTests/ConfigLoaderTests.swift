import CoreGraphics
import RingIPC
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
    #expect(ConfigLoader.defaultTomlPath(environment: [:], home: "/Users/a") == "/Users/a/.config/ring/ring.toml")
    #expect(ConfigLoader.legacyConfigPath(environment: [:], home: "/Users/a") == "/Users/a/.config/ring/config")
    #expect(ConfigLoader.defaultPath(environment: [:], home: "/Users/a") == "/Users/a/.config/ring/ring.toml")
    #expect(ConfigLoader.defaultPath(environment: ["XDG_CONFIG_HOME": "/x"], home: "/Users/a") == "/x/ring/ring.toml")
    #expect(ConfigLoader.defaultPath(environment: ["XDG_CONFIG_HOME": ""], home: "/Users/a") == "/Users/a/.config/ring/ring.toml")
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

@Test func themeComesFromTheConfig() {
    let loaded = ConfigLoader.parse("""
        client.focused #ff0000 #00ff00 #0000ff #ffff00 #00ffff80
        client.focused_tab_title #111111 #222222 #333333
        title_align center
        font pango:Menlo 9
        """, path: "/config", fileSystem: .inMemory([:]))
    #expect(loaded.errors.isEmpty)
    let theme = loaded.theme
    #expect(theme.focused.indicator == RGBA(red: 1, green: 1, blue: 0, alpha: 1))
    #expect(theme.focused.childBorder == RGBA(red: 0, green: 1, blue: 1, alpha: 128.0 / 255))
    #expect(theme.unfocused == Theme().unfocused)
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

    let loadedToml = ConfigLoader.parse(defaultTomlConfig, path: "/ring.toml", fileSystem: .inMemory([:]))
    #expect(loadedToml.errors.isEmpty)
    #expect(loadedToml.warnings.isEmpty)
    #expect(loadedToml.problems.isEmpty)
    #expect(ConfigLoader.mentionedWorkspaces(loadedToml.config).prefix(3) == ["1", "2", "3"])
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

@Test func loadCreatesRingTomlWhenDirectoryIsEmptyAndPreservesEdits() throws {
    let root = NSTemporaryDirectory() + "ring-config-loader-\(UUID().uuidString)"
    let tomlPath = root + "/ring/ring.toml"
    let legacyPath = root + "/ring/config"
    defer { try? FileManager.default.removeItem(atPath: root) }

    let environment = ["XDG_CONFIG_HOME": root]
    let created = ConfigLoader.load(path: nil, environment: environment)
    #expect(created.errors.isEmpty)
    #expect(created.path == tomlPath)
    #expect(FileManager.default.fileExists(atPath: tomlPath))
    #expect(!FileManager.default.fileExists(atPath: legacyPath))
    #expect(try String(contentsOfFile: tomlPath, encoding: .utf8) == defaultTomlConfig)

    let custom = """
        mod = "Cmd"

        [gaps]
        inner = 17

        [keys]
        "$mod+w" = "layout tabbed"
        """
    try custom.write(toFile: tomlPath, atomically: true, encoding: .utf8)

    let preserved = ConfigLoader.load(path: nil, environment: environment)
    #expect(preserved.errors.isEmpty)
    #expect(preserved.path == tomlPath)
    #expect(preserved.text == custom)
    #expect(preserved.config.gaps.inner == 17)
    #expect(preserved.config.bindings.first?.keyDescription == "Mod4+w")
    #expect(preserved.config.bindings.contains { $0.keyDescription == "Mod4+Shift+semicolon" })
    #expect(try String(contentsOfFile: tomlPath, encoding: .utf8) == custom)
}

@Test func loadPreservesExistingLegacyI3ConfigWithoutCreatingRingToml() throws {
    let root = NSTemporaryDirectory() + "ring-config-legacy-\(UUID().uuidString)"
    let dir = root + "/ring"
    let legacyPath = dir + "/config"
    let tomlPath = dir + "/ring.toml"
    defer { try? FileManager.default.removeItem(atPath: root) }

    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let legacyContent = """
        set $mod Mod4
        gaps inner 13
        bindsym $mod+w layout tabbed
        """
    try legacyContent.write(toFile: legacyPath, atomically: true, encoding: .utf8)

    let loaded = ConfigLoader.load(path: nil, environment: ["XDG_CONFIG_HOME": root])
    #expect(loaded.errors.isEmpty)
    #expect(loaded.path == legacyPath)
    #expect(loaded.config.gaps.inner == 13)
    #expect(loaded.config.bindings.map(\.keyDescription) == ["Mod4+w"])
    #expect(!FileManager.default.fileExists(atPath: tomlPath))
    #expect(try String(contentsOfFile: legacyPath, encoding: .utf8) == legacyContent)
}

@Test func loadPrefersRingTomlWhenBothExistAndDispatchesExplicitPaths() throws {
    let root = NSTemporaryDirectory() + "ring-config-both-\(UUID().uuidString)"
    let dir = root + "/ring"
    let legacyPath = dir + "/config"
    let tomlPath = dir + "/ring.toml"
    let customToml = root + "/custom.TOML"
    let customConf = root + "/custom.conf"
    defer { try? FileManager.default.removeItem(atPath: root) }

    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    try "gaps inner 5\n".write(toFile: legacyPath, atomically: true, encoding: .utf8)
    try "[gaps]\ninner = 21\n".write(toFile: tomlPath, atomically: true, encoding: .utf8)
    try "[gaps]\ninner = 33\n".write(toFile: customToml, atomically: true, encoding: .utf8)
    try "gaps inner 44\n".write(toFile: customConf, atomically: true, encoding: .utf8)

    let preferred = ConfigLoader.load(path: nil, environment: ["XDG_CONFIG_HOME": root])
    #expect(preferred.errors.isEmpty)
    #expect(preferred.path == tomlPath)
    #expect(preferred.config.gaps.inner == 21)

    let explicitToml = ConfigLoader.load(path: customToml)
    #expect(explicitToml.errors.isEmpty)
    #expect(explicitToml.config.gaps.inner == 33)

    let explicitConf = ConfigLoader.load(path: customConf)
    #expect(explicitConf.errors.isEmpty)
    #expect(explicitConf.config.gaps.inner == 44)
}

@Test func socketPathPrecedence() {
    var config = Config()
    config.ipcSocket = "~/custom.sock"
    let defaultEnv = ["TMPDIR": "/tmp/ring-test-sock"]
    let defaultSocket = IPCSocketPath.defaultPath(environment: defaultEnv)

    #expect(
        ConfigLoader.socketPath(
            for: config,
            environment: ["RINGSOCK": "/from-ring.sock", "I3SOCK": "/from-i3.sock"]
        ) == "/from-ring.sock"
    )
    #expect(
        ConfigLoader.socketPath(
            for: config,
            environment: ["RINGSOCK": "", "I3SOCK": "/from-i3.sock"]
        ) == "/from-i3.sock"
    )
    #expect(
        ConfigLoader.socketPath(
            for: config,
            environment: ["RINGSOCK": "", "I3SOCK": ""]
        ) == ConfigLoader.absolute("~/custom.sock")
    )
    #expect(
        ConfigLoader.socketPath(
            for: Config(),
            environment: defaultEnv.merging(["RINGSOCK": "", "I3SOCK": ""]) { _, new in new }
        ) == defaultSocket
    )
}
