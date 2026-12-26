import AppKit
import CoreGraphics
import Foundation
import RingLang
import RingModel
import Testing
@testable import RingApp

@Test func patcherReturnsOriginalTextWhenNothingChanged() {
    let source = """
    set $mod Mod1
    default_border none
    smart_borders off
    """
    let loaded = ConfigLoader.parse(source, path: "/config", fileSystem: .inMemory([:]))
    let current = BorderCustomization(config: loaded.config)
    #expect(BorderConfigPatcher.patch(source, from: current, to: current) == source)
}

@Test func patcherUpdatesExistingDirectivesAndPreservesRestOfConfig() {
    let source = """
    # header comment
    set $mod Mod1

    default_border none
    default_floating_border none
    smart_borders off

    gaps inner 8
    bindsym $mod+1 workspace number 1

    mode "service" {
        default_border pixel 99
        bindsym Escape reload; mode "default"
    }
    """
    let loaded = ConfigLoader.parse(source, path: "/config", fileSystem: .inMemory([:]))
    let original = BorderCustomization(config: loaded.config)
    var updated = original
    updated.defaultBorder = BorderSetting(style: .pixel, width: 3)
    updated.smartBorders = .on

    let patched = BorderConfigPatcher.patch(source, from: original, to: updated)
    #expect(patched.contains("default_border pixel 3\n"))
    #expect(patched.contains("default_floating_border none\n"))
    #expect(patched.contains("smart_borders on\n"))
    #expect(patched.contains("# header comment\n"))
    #expect(patched.contains("gaps inner 8\n"))
    #expect(patched.contains("    default_border pixel 99\n"))
    #expect(!patched.contains("client.focused"))
    #expect(!patched.contains("hide_edge_borders"))

    let reparsed = ConfigLoader.parse(patched, path: "/config", fileSystem: .inMemory([:]))
    #expect(reparsed.config.defaultBorder == BorderSetting(style: .pixel, width: 3))
    #expect(reparsed.config.defaultFloatingBorder == BorderSetting(style: .none, width: 0))
    #expect(reparsed.config.smartBorders == .on)
}

@Test func patcherInsertsMissingDirectivesNearBorderBlockAndRoundTrips() {
    let source = """
    # config
    default_border none
    default_floating_border none
    gaps inner 8
    """
    let loaded = ConfigLoader.parse(source, path: "/config", fileSystem: .inMemory([:]))
    let original = BorderCustomization(config: loaded.config)
    var updated = original
    updated.defaultBorder = BorderSetting(style: .pixel, width: 2)
    updated.smartBorders = .on
    updated.hideEdgeBorders = .both
    updated.focused.childBorder = Color(red: 0x89, green: 0xb4, blue: 0xfa)
    updated.focused.indicator = Color(red: 0xa6, green: 0xe3, blue: 0xa1, alpha: 0x80)
    updated.unfocused.childBorder = Color(red: 0x31, green: 0x32, blue: 0x44)
    updated.unfocused.indicator = Color(red: 0x31, green: 0x32, blue: 0x44)

    let patched = BorderConfigPatcher.patch(source, from: original, to: updated)
    let lines = patched.components(separatedBy: "\n")
    let borderIndex = lines.firstIndex(of: "default_floating_border none")
    let gapsIndex = lines.firstIndex(of: "gaps inner 8")
    let focusedIndex = lines.firstIndex { $0.hasPrefix("client.focused ") }
    #expect(borderIndex != nil && gapsIndex != nil && focusedIndex != nil)
    if let borderIndex, let gapsIndex, let focusedIndex {
        #expect(focusedIndex > borderIndex && focusedIndex < gapsIndex)
    }

    let reparsed = ConfigLoader.parse(patched, path: "/config", fileSystem: .inMemory([:]))
    #expect(reparsed.errors.isEmpty)
    #expect(BorderCustomization(config: reparsed.config) == updated)
}

@Test func patcherHandlesLegacyAliasesContinuationsDuplicatesAndBarBlocks() {
    let source = """
    new_window pixel 1
    new_float normal \\
        2
    bar {
        colors {
            focused_workspace #111111 #222222 #333333
        }
    }
    default_border pixel 4
    """
    let loaded = ConfigLoader.parse(source, path: "/config", fileSystem: .inMemory([:]))
    let original = BorderCustomization(config: loaded.config)
    var updated = original
    updated.defaultBorder = BorderSetting(style: .none, width: 0)
    updated.defaultFloatingBorder = BorderSetting(style: .pixel, width: 3)

    let patched = BorderConfigPatcher.patch(source, from: original, to: updated)
    let reparsed = ConfigLoader.parse(patched, path: "/config", fileSystem: .inMemory([:]))
    #expect(reparsed.errors.isEmpty)
    #expect(reparsed.config.defaultBorder == BorderSetting(style: .none, width: 0))
    #expect(reparsed.config.defaultFloatingBorder == BorderSetting(style: .pixel, width: 3))
    #expect(patched.contains("focused_workspace #111111 #222222 #333333"))
}

@Test func applyBordersUpdatesExistingWindowsAndRestoresOnRevert() {
    let source = "default_border none\ndefault_floating_border none\nsmart_borders off\n"
    let h = Harness(config: source)
    let app = h.desktop.launch("Ghostty")
    let tiled = h.desktop.open(app, "tiled")
    let floating = h.desktop.open(app, "floating", frame: CGRect(x: 100, y: 100, width: 400, height: 300)) {
        $0.subrole = "AXDialog"
    }
    h.start()

    let tiledCon = h.wm.tree.con(window: tiled)!
    let floatingCon = h.wm.tree.con(window: floating)!
    floatingCon.borderStyle = .pixel
    floatingCon.borderWidth = 7
    #expect(tiledCon.borderStyle == .none)
    #expect(tiledCon.borderWidth == -1)

    let saved = h.wm.captureContainerBorders()
    let baseline = BorderCustomization(config: h.wm.config)
    var updated = baseline
    updated.defaultBorder = BorderSetting(style: .pixel, width: 4)
    updated.defaultFloatingBorder = BorderSetting(style: .normal, width: 2)
    updated.smartBorders = .on
    updated.focused.childBorder = Color(red: 0xff, green: 0x55, blue: 0x00)

    var updatedLoaded = h.wm.loaded
    updatedLoaded.config = updated.applied(to: h.wm.config)
    h.wm.applyBorders(updated, previous: baseline, loaded: updatedLoaded)
    h.settle()

    #expect(tiledCon.borderStyle == .pixel)
    #expect(tiledCon.borderWidth == -1)
    #expect(floatingCon.borderStyle == .normal)
    #expect(floatingCon.borderWidth == -1)
    #expect(h.wm.tree.settings.defaultBorderWidth == 4)
    #expect(h.wm.tree.settings.smartBorders == .on)
    #expect(h.wm.theme.focused.childBorder == RGBA(red: 1, green: 0x55 / 255.0, blue: 0, alpha: 1))

    var revertedLoaded = h.wm.loaded
    revertedLoaded.config = baseline.applied(to: h.wm.config)
    h.wm.applyBorders(baseline, previous: updated, loaded: revertedLoaded, restoreBorders: saved)
    h.settle()

    #expect(tiledCon.borderStyle == .none)
    #expect(tiledCon.borderWidth == -1)
    #expect(floatingCon.borderStyle == .pixel)
    #expect(floatingCon.borderWidth == 7)
    #expect(h.wm.tree.settings.smartBorders == .off)
}

@Test func borderCustomizationDefaultsMatchStarterConfig() {
    let loaded = ConfigLoader.parse(defaultConfig, path: "/config", fileSystem: .inMemory([:]))
    #expect(BorderCustomization.defaults == BorderCustomization(config: loaded.config))
    let loadedToml = ConfigLoader.parse(defaultTomlConfig, path: "/ring.toml", fileSystem: .inMemory([:]))
    #expect(BorderCustomization.defaults == BorderCustomization(config: loadedToml.config))
    #expect(BorderCustomization.defaults.defaultBorder == BorderSetting(style: .none, width: 0))
    #expect(BorderCustomization.defaults.defaultFloatingBorder == BorderSetting(style: .none, width: 0))
}

@MainActor
@Test func borderCustomizerPanelMarksBordersExperimentalAndFitsContent() throws {
    let customizer = BorderCustomizer(
        onApply: { _, _, _, _ in },
        onWrite: { _, _ in true }
    )
    let panel = customizer.ensurePanel()
    #expect(panel.title == "Window Borders (Experimental)")
    let contentView = try #require(panel.contentView)
    contentView.layoutSubtreeIfNeeded()
    #expect(contentView.frame.width == 320)
    #expect(contentView.frame.height >= contentView.fittingSize.height)

    func allTextFields(in view: NSView) -> [NSTextField] {
        var result: [NSTextField] = []
        if let field = view as? NSTextField { result.append(field) }
        for subview in view.subviews { result += allTextFields(in: subview) }
        return result
    }

    let note = try #require(allTextFields(in: contentView).first { $0.stringValue.contains("Experimental") })
    #expect(note.textColor == .secondaryLabelColor)
    #expect(note.alignmentRect(forFrame: note.frame).width <= 288)
    #expect(note.frame.height >= 24)

    func allControls<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        var result: [T] = []
        if let match = view as? T { result.append(match) }
        for subview in view.subviews { result += allControls(of: type, in: subview) }
        return result
    }

    let segmented = try #require(allControls(of: NSSegmentedControl.self, in: contentView).first)
    #expect((0..<segmented.segmentCount).map { segmented.label(forSegment: $0) } == ["None", "Pixel"])

    let popups = allControls(of: NSPopUpButton.self, in: contentView)
    let floatingPopup = try #require(popups.first { $0.itemTitles.contains("Match Tiled") })
    #expect(floatingPopup.itemTitles == ["Match Tiled", "None", "Pixel"])

    let loaded = ConfigLoader.parse("default_border normal 3\ndefault_floating_border pixel 16\n", path: "", fileSystem: .inMemory([:]))
    customizer.present(snapshot: .init(loaded: loaded, containerBorders: [:]), anchor: nil)
    #expect(segmented.selectedSegment == 1)
    #expect(floatingPopup.indexOfSelectedItem == 2)
    let stepper = try #require(allControls(of: NSStepper.self, in: contentView).first)
    #expect(stepper.maxValue == 16)
    #expect(stepper.doubleValue == 16)
    customizer.flushAndClose()
}

@Test func tomlPatcherUpdatesAndInsertsInsideBordersSectionAndPreservesRest() {
    let source = """
    # ring.toml header
    mod = "Alt"

    [gaps]
    inner = 8

    # border settings
    [borders]
    style = "none"
    floating_style = "none"

    [[rule]]
    app_id = [
        "com.apple.calculator",
    ]
    floating = true

    [keys]
    "$mod+1" = "workspace number 1"
    """

    let loaded = ConfigLoader.parse(source, path: "/Users/test/.config/ring/ring.toml")
    #expect(loaded.errors.isEmpty)
    let original = BorderCustomization(config: loaded.config)
    #expect(BorderConfigPatcher.patch(source, path: loaded.path, from: original, to: original) == source)

    var updated = original
    updated.defaultBorder = BorderSetting(style: .pixel, width: 3)
    updated.defaultFloatingBorder = BorderSetting(style: .pixel, width: 2)
    updated.smartBorders = .on
    updated.hideEdgeBorders = .both
    updated.focused.childBorder = Color(red: 0x89, green: 0xb4, blue: 0xfa)
    updated.focused.indicator = Color(red: 0xa6, green: 0xe3, blue: 0xa1, alpha: 0x80)
    updated.unfocused.childBorder = Color(red: 0x31, green: 0x32, blue: 0x44)
    updated.unfocused.indicator = Color(red: 0x31, green: 0x32, blue: 0x44)
    updated.focusedInactive.childBorder = Color(red: 0x45, green: 0x47, blue: 0x5a)
    updated.focusedInactive.indicator = Color(red: 0x45, green: 0x47, blue: 0x5a)

    let patched = BorderConfigPatcher.patch(source, path: loaded.path, from: original, to: updated)
    #expect(patched.contains("# ring.toml header\n"))
    #expect(patched.contains("# border settings\n"))
    #expect(patched.contains("style = \"pixel\"\n"))
    #expect(patched.contains("width = 3\n"))
    #expect(patched.contains("floating_style = \"pixel\"\n"))
    #expect(patched.contains("floating_width = 2\n"))
    #expect(patched.contains("smart = \"on\"\n"))
    #expect(patched.contains("hide_edge = \"both\"\n"))
    #expect(patched.contains("focused = \"#89b4fa\"\n"))
    #expect(patched.contains("indicator = \"#a6e3a180\"\n"))
    #expect(patched.contains("[[rule]]\n"))
    #expect(patched.contains("\"$mod+1\" = \"workspace number 1\""))

    let reparsed = ConfigLoader.parse(patched, path: loaded.path)
    #expect(reparsed.errors.isEmpty)
    #expect(BorderCustomization(config: reparsed.config) == updated)
}

@Test func tomlPatcherAppendsBordersSectionWhenMissing() {
    let source = """
    mod = "Alt"

    [gaps]
    inner = 8
    """

    let loaded = ConfigLoader.parse(source, path: "/tmp/ring.toml")
    #expect(loaded.errors.isEmpty)
    let original = BorderCustomization(config: loaded.config)
    var updated = original
    updated.defaultBorder = BorderSetting(style: .pixel, width: 4)
    updated.smartBorders = .noGaps

    let patched = BorderConfigPatcher.patch(source, path: loaded.path, from: original, to: updated)
    #expect(patched.contains("\n\n[borders]\n"))
    #expect(patched.contains("width = 4\n"))
    #expect(patched.contains("smart = \"no_gaps\""))

    let reparsed = ConfigLoader.parse(patched, path: loaded.path)
    #expect(reparsed.errors.isEmpty)
    #expect(BorderCustomization(config: reparsed.config) == updated)
}

@Test func tomlPatcherMigratesTopLevelDottedBordersKeys() {
    let source = """
    mod = "Alt"
    borders.style = "none"
    borders.focused = "#89b4fa"

    [gaps]
    inner = 8
    """

    let loaded = TomlConfigParser.parse(source, path: "/tmp/ring.toml")
    #expect(loaded.errors.isEmpty)
    let original = BorderCustomization(config: loaded.config)
    var updated = original
    updated.defaultBorder = BorderSetting(style: .pixel, width: 3)

    let patched = BorderConfigPatcher.patch(source, path: "/tmp/ring.toml", from: original, to: updated)
    #expect(!patched.contains("borders.style"))
    #expect(!patched.contains("borders.focused"))
    #expect(patched.contains("[borders]\n"))

    let reparsed = TomlConfigParser.parse(patched, path: "/tmp/ring.toml")
    #expect(reparsed.errors.isEmpty)
    #expect(BorderCustomization(config: reparsed.config) == updated)
    #expect(reparsed.config.defaultBorder == BorderSetting(style: .pixel, width: 3))
    #expect(reparsed.config.colors.focused.childBorder == Color(hex: "#89b4fa"))
}

@Test func tomlPatcherMigratesTopLevelInlineBordersTable() {
    let source = """
    mod = "Alt"
    borders = { style = "none", focused = "#89b4fa" }

    [gaps]
    inner = 8
    """

    let loaded = TomlConfigParser.parse(source, path: "/tmp/ring.toml")
    #expect(loaded.errors.isEmpty)
    let original = BorderCustomization(config: loaded.config)
    var updated = original
    updated.defaultBorder = BorderSetting(style: .pixel, width: 2)
    updated.smartBorders = .on

    let patched = BorderConfigPatcher.patch(source, path: "/tmp/ring.toml", from: original, to: updated)
    #expect(!patched.contains("borders = {"))
    #expect(patched.contains("[borders]\n"))

    let reparsed = TomlConfigParser.parse(patched, path: "/tmp/ring.toml")
    #expect(reparsed.errors.isEmpty)
    #expect(BorderCustomization(config: reparsed.config) == updated)
    #expect(reparsed.config.defaultBorder == BorderSetting(style: .pixel, width: 2))
    #expect(reparsed.config.smartBorders == .on)
    #expect(reparsed.config.colors.focused.childBorder == Color(hex: "#89b4fa"))
}
