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

@Suite(.serialized)
@MainActor
struct BorderCustomizerPanelTests {
init() { _ = NSApplication.shared }

private func allViews<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
    var result: [T] = []
    if let match = view as? T { result.append(match) }
    for subview in view.subviews { result += allViews(of: type, in: subview) }
    return result
}

private func segmentLabels(_ control: NSSegmentedControl) -> [String] {
    (0..<control.segmentCount).map { control.label(forSegment: $0) ?? "" }
}

private func segmentedControl(in root: NSView, labels: [String]) throws -> NSSegmentedControl {
    try #require(allViews(of: NSSegmentedControl.self, in: root).first { segmentLabels($0) == labels })
}

private func solveLayout(_ panel: NSPanel) throws -> NSView {
    let contentView = try #require(panel.contentView)
    panel.updateConstraintsIfNeeded()
    panel.layoutIfNeeded()
    contentView.needsLayout = true
    contentView.updateConstraintsForSubtreeIfNeeded()
    contentView.layoutSubtreeIfNeeded()
    panel.layoutIfNeeded()
    return contentView
}

private func assertNoClippedControls(in root: NSView) {
    for control in allViews(of: NSControl.self, in: root) {
        if control.isHiddenOrHasHiddenAncestor { continue }
        let frameInRoot = control.convert(control.bounds, to: root)
        let info = "\(type(of: control)) frame=\(frameInRoot)"
        #expect(frameInRoot.width > 0, "\(info)")
        #expect(frameInRoot.height > 0, "\(info)")
        #expect(frameInRoot.minX >= root.bounds.minX - 0.5, "\(info)")
        #expect(frameInRoot.maxX <= root.bounds.maxX + 0.5, "\(info)")
        #expect(frameInRoot.minY >= root.bounds.minY - 0.5, "\(info)")
        #expect(frameInRoot.maxY <= root.bounds.maxY + 0.5, "\(info)")
    }
}

@Test func borderCustomizerPanelHasCleanHeaderTabsAndZeroHeightJump() throws {
    let customizer = BorderCustomizer(
        onApply: { _, _, _, _ in },
        onWrite: { _, _ in true },
        showsPanel: false
    )
    let panel = customizer.ensurePanel()
    #expect(panel.title == "Window Borders")
    let contentView = try solveLayout(panel)
    #expect(contentView.frame.height >= contentView.fittingSize.height)

    let labels = allViews(of: NSTextField.self, in: contentView)
    #expect(labels.contains { $0.stringValue == "Enable Borders" })
    let badge = try #require(labels.first { $0.stringValue == "Experimental" })
    #expect(badge.textColor == .systemYellow)

    let tabControl = try segmentedControl(in: contentView, labels: ["Basic", "Advanced"])
    let thicknessControl = try segmentedControl(in: contentView, labels: ["1 pt", "2 pt", "3 pt", "4 pt"])

    let popups = allViews(of: NSPopUpButton.self, in: contentView)
    let floatingPopup = try #require(popups.first { $0.itemTitles.contains("Match Tiled") })
    #expect(floatingPopup.itemTitles == ["Match Tiled", "Off", "Custom Width"])

    let loaded = ConfigLoader.parse(
        "[borders]\nstyle = \"pixel\"\nwidth = 6\nfloating_style = \"pixel\"\nfloating_width = 16\n",
        path: "/tmp/ring.toml",
        fileSystem: .inMemory([:])
    )
    customizer.present(snapshot: .init(loaded: loaded, containerBorders: [:]), anchor: nil)
    _ = try solveLayout(panel)

    let basicFrameHeight = panel.frame.height
    assertNoClippedControls(in: contentView)
    #expect(!thicknessControl.isHiddenOrHasHiddenAncestor)
    #expect(floatingPopup.isHiddenOrHasHiddenAncestor)

    tabControl.selectedSegment = 1
    _ = tabControl.sendAction(tabControl.action, to: tabControl.target)
    _ = try solveLayout(panel)

    #expect(panel.frame.height == basicFrameHeight)
    #expect(thicknessControl.isHiddenOrHasHiddenAncestor)
    #expect(!floatingPopup.isHiddenOrHasHiddenAncestor)
    assertNoClippedControls(in: contentView)

    tabControl.selectedSegment = 0
    _ = tabControl.sendAction(tabControl.action, to: tabControl.target)
    _ = try solveLayout(panel)
    #expect(panel.frame.height == basicFrameHeight)
    assertNoClippedControls(in: contentView)

    customizer.flushAndClose()
}

@Test func borderCustomizerSwitchTogglesBordersAndRestoresLastTiledWidth() throws {
    var applied: [BorderCustomization] = []
    let customizer = BorderCustomizer(
        onApply: { updated, _, _, _ in applied.append(updated) },
        onWrite: { _, _ in true },
        showsPanel: false
    )
    let loaded = ConfigLoader.parse(
        "[borders]\nstyle = \"none\"\nfloating_style = \"none\"\n",
        path: "/tmp/ring.toml",
        fileSystem: .inMemory([:])
    )
    let panel = customizer.ensurePanel()
    let contentView = try #require(panel.contentView)
    customizer.present(snapshot: .init(loaded: loaded, containerBorders: [:]), anchor: nil)

    let enableSwitch = try #require(allViews(of: NSSwitch.self, in: contentView).first)
    let tabControl = try segmentedControl(in: contentView, labels: ["Basic", "Advanced"])
    let thicknessControl = try segmentedControl(in: contentView, labels: ["1 pt", "2 pt", "3 pt", "4 pt"])

    #expect(enableSwitch.state == .off)
    #expect(!thicknessControl.isEnabled)
    #expect(tabControl.isEnabled)
    let card = try #require(
        sequence(first: thicknessControl as NSView, next: \.superview).first { abs($0.alphaValue - 0.45) < 0.01 }
    )

    enableSwitch.state = .on
    _ = enableSwitch.sendAction(enableSwitch.action, to: enableSwitch.target)
    #expect(applied.last?.defaultBorder == BorderSetting(style: .pixel, width: 2))
    #expect(thicknessControl.isEnabled)
    #expect(thicknessControl.selectedSegment == 1)
    #expect(card.alphaValue == 1)

    thicknessControl.selectedSegment = 3
    _ = thicknessControl.sendAction(thicknessControl.action, to: thicknessControl.target)
    #expect(applied.last?.defaultBorder == BorderSetting(style: .pixel, width: 4))

    enableSwitch.state = .off
    _ = enableSwitch.sendAction(enableSwitch.action, to: enableSwitch.target)
    #expect(applied.last?.defaultBorder == BorderSetting(style: .none, width: 0))
    #expect(!thicknessControl.isEnabled)
    #expect(tabControl.isEnabled)

    enableSwitch.state = .on
    _ = enableSwitch.sendAction(enableSwitch.action, to: enableSwitch.target)
    #expect(applied.last?.defaultBorder == BorderSetting(style: .pixel, width: 4))
    #expect(thicknessControl.selectedSegment == 3)

    customizer.flushAndClose()
}

@Test func borderCustomizerThicknessChipsAndCustomWidthStepper() throws {
    var applied: [BorderCustomization] = []
    let customizer = BorderCustomizer(
        onApply: { updated, _, _, _ in applied.append(updated) },
        onWrite: { _, _ in true },
        showsPanel: false
    )
    let loaded = ConfigLoader.parse(
        "[borders]\nstyle = \"pixel\"\nwidth = 6\n",
        path: "/tmp/ring.toml",
        fileSystem: .inMemory([:])
    )
    let panel = customizer.ensurePanel()
    let contentView = try #require(panel.contentView)
    customizer.present(snapshot: .init(loaded: loaded, containerBorders: [:]), anchor: nil)

    let thicknessControl = try segmentedControl(in: contentView, labels: ["1 pt", "2 pt", "3 pt", "4 pt"])
    let thicknessStepper = try #require(allViews(of: NSStepper.self, in: contentView).first {
        !$0.isHiddenOrHasHiddenAncestor
    })
    let readout = try #require(allViews(of: NSTextField.self, in: contentView).first {
        $0.stringValue == "6 pt"
    })

    #expect(thicknessControl.selectedSegment == -1)
    #expect(!readout.isHidden)
    #expect(thicknessStepper.doubleValue == 6)

    thicknessControl.selectedSegment = 0
    _ = thicknessControl.sendAction(thicknessControl.action, to: thicknessControl.target)
    #expect(applied.last?.defaultBorder == BorderSetting(style: .pixel, width: 1))
    #expect(thicknessControl.selectedSegment == 0)
    #expect(readout.isHidden)

    thicknessControl.selectedSegment = 2
    _ = thicknessControl.sendAction(thicknessControl.action, to: thicknessControl.target)
    #expect(applied.last?.defaultBorder == BorderSetting(style: .pixel, width: 3))
    #expect(thicknessStepper.doubleValue == 3)

    thicknessStepper.doubleValue = 7
    _ = thicknessStepper.sendAction(thicknessStepper.action, to: thicknessStepper.target)
    #expect(applied.last?.defaultBorder == BorderSetting(style: .pixel, width: 7))
    #expect(thicknessControl.selectedSegment == -1)
    #expect(!readout.isHidden)
    #expect(readout.stringValue == "7 pt")

    customizer.flushAndClose()
}

@Test func borderCustomizerPresetsApplyColorsAndHighlightActive() throws {
    var applied: [BorderCustomization] = []
    let customizer = BorderCustomizer(
        onApply: { updated, _, _, _ in applied.append(updated) },
        onWrite: { _, _ in true },
        showsPanel: false
    )
    let loaded = ConfigLoader.parse(
        "[borders]\nstyle = \"pixel\"\nwidth = 2\n",
        path: "/tmp/ring.toml",
        fileSystem: .inMemory([:])
    )
    let panel = customizer.ensurePanel()
    let contentView = try #require(panel.contentView)
    customizer.present(snapshot: .init(loaded: loaded, containerBorders: [:]), anchor: nil)

    let buttons = allViews(of: NSButton.self, in: contentView)
    let teal = try #require(buttons.first { $0.toolTip == "Teal" })
    let blue = try #require(buttons.first { $0.toolTip == "Blue" })
    let white = try #require(buttons.first { $0.toolTip == "White" })
    let amber = try #require(buttons.first { $0.toolTip == "Amber" })
    let mint = try #require(buttons.first { $0.toolTip == "Mint" })

    _ = teal.sendAction(teal.action, to: teal.target)
    #expect(applied.last?.focused.childBorder == Color(red: 0x00, green: 0x8c, blue: 0xb4))
    #expect(applied.last?.unfocused.childBorder == Color(red: 0x44, green: 0x44, blue: 0x44))
    #expect(teal.state == .on)
    #expect(blue.state == .off)

    _ = white.sendAction(white.action, to: white.target)
    #expect(applied.last?.focused.childBorder == Color(red: 0xff, green: 0xff, blue: 0xff))
    #expect(applied.last?.unfocused.childBorder == Color(red: 0x48, green: 0x48, blue: 0x4a))
    #expect(white.state == .on)
    #expect(teal.state == .off)

    _ = amber.sendAction(amber.action, to: amber.target)
    #expect(applied.last?.focused.childBorder == Color(red: 0xff, green: 0x9f, blue: 0x0a))
    #expect(applied.last?.unfocused.childBorder == Color(red: 0x3a, green: 0x3a, blue: 0x3c))
    #expect(amber.state == .on)
    #expect(white.state == .off)

    _ = mint.sendAction(mint.action, to: mint.target)
    #expect(applied.last?.focused.childBorder == Color(red: 0x30, green: 0xd1, blue: 0x58))
    #expect(applied.last?.unfocused.childBorder == Color(red: 0x3a, green: 0x3a, blue: 0x3c))
    #expect(mint.state == .on)

    _ = blue.sendAction(blue.action, to: blue.target)
    #expect(applied.last?.focused.childBorder == Color(red: 0x0a, green: 0x84, blue: 0xff))
    #expect(applied.last?.unfocused.childBorder == Color(red: 0x3a, green: 0x3a, blue: 0x3c))
    #expect(blue.state == .on)
    #expect(mint.state == .off)

    customizer.flushAndClose()
}

@Test func borderCustomizerDoneFlushesPendingWriteClosesAndShowsConfigFilename() throws {
    var writes: [(path: String, text: String)] = []
    let customizer = BorderCustomizer(
        onApply: { _, _, _, _ in },
        onWrite: { path, text in
            writes.append((path, text))
            return true
        },
        showsPanel: false
    )

    let tomlLoaded = ConfigLoader.parse(
        "[borders]\nstyle = \"pixel\"\nwidth = 2\n",
        path: "/Users/test/.config/ring/ring.toml",
        fileSystem: .inMemory([:])
    )
    let panel = customizer.ensurePanel()
    let contentView = try #require(panel.contentView)
    customizer.present(snapshot: .init(loaded: tomlLoaded, containerBorders: [:]), anchor: nil)

    #expect(!(panel.firstResponder is NSTextField))
    #expect(!(panel.firstResponder is NSTextView))

    let statusLabels = { allViews(of: NSTextField.self, in: contentView).map(\.stringValue) }
    #expect(statusLabels().contains("Saved to ring.toml"))

    let thicknessControl = try segmentedControl(in: contentView, labels: ["1 pt", "2 pt", "3 pt", "4 pt"])
    thicknessControl.selectedSegment = 2
    _ = thicknessControl.sendAction(thicknessControl.action, to: thicknessControl.target)

    #expect(writes.isEmpty)
    #expect(statusLabels().contains("Saving…"))

    let doneButton = try #require(allViews(of: NSButton.self, in: contentView).first { $0.title == "Done" })
    #expect(doneButton.bezelColor == .controlAccentColor)
    _ = doneButton.sendAction(doneButton.action, to: doneButton.target)

    #expect(writes.count == 1)
    #expect(writes.first?.path == "/Users/test/.config/ring/ring.toml")
    #expect(writes.first?.text.contains("width = 3") == true)
    #expect(!customizer.isPresented && !panel.isVisible)
    #expect(statusLabels().contains("Saved to ring.toml"))

    let i3Loaded = ConfigLoader.parse(
        "default_border pixel 2\n",
        path: "/Users/test/.config/ring/config",
        fileSystem: .inMemory([:])
    )
    customizer.present(snapshot: .init(loaded: i3Loaded, containerBorders: [:]), anchor: nil)
    #expect(statusLabels().contains("Saved to config"))
    #expect(!(panel.firstResponder is NSTextField))
    #expect(!(panel.firstResponder is NSTextView))
    customizer.flushAndClose()

    let failingCustomizer = BorderCustomizer(
        onApply: { _, _, _, _ in },
        onWrite: { _, _ in false },
        showsPanel: false
    )
    let failingPanel = failingCustomizer.ensurePanel()
    let failingContent = try #require(failingPanel.contentView)
    failingCustomizer.present(snapshot: .init(loaded: tomlLoaded, containerBorders: [:]), anchor: nil)
    let failingThickness = try segmentedControl(in: failingContent, labels: ["1 pt", "2 pt", "3 pt", "4 pt"])
    failingThickness.selectedSegment = 3
    _ = failingThickness.sendAction(failingThickness.action, to: failingThickness.target)
    failingCustomizer.flushAndClose()
    #expect(allViews(of: NSTextField.self, in: failingContent).map(\.stringValue).contains("Could not save"))
}

@Test func borderCustomizerHandlesLegacyNormalBorderConfigAsEnabled() throws {
    let customizer = BorderCustomizer(
        onApply: { _, _, _, _ in },
        onWrite: { _, _ in true },
        showsPanel: false
    )
    let panel = customizer.ensurePanel()
    let contentView = try #require(panel.contentView)

    let bareNormal = ConfigLoader.parse("default_border normal\n", path: "", fileSystem: .inMemory([:]))
    customizer.present(snapshot: .init(loaded: bareNormal, containerBorders: [:]), anchor: nil)

    let enableSwitch = try #require(allViews(of: NSSwitch.self, in: contentView).first)
    let thicknessControl = try segmentedControl(in: contentView, labels: ["1 pt", "2 pt", "3 pt", "4 pt"])
    #expect(enableSwitch.state == .on)
    #expect(thicknessControl.isEnabled)
    customizer.flushAndClose()

    let loaded = ConfigLoader.parse(
        "default_border normal 3\ndefault_floating_border pixel 16\n",
        path: "",
        fileSystem: .inMemory([:])
    )
    customizer.present(snapshot: .init(loaded: loaded, containerBorders: [:]), anchor: nil)
    #expect(enableSwitch.state == .on)
    #expect(thicknessControl.selectedSegment == 2)

    let tabControl = try segmentedControl(in: contentView, labels: ["Basic", "Advanced"])
    tabControl.selectedSegment = 1
    _ = tabControl.sendAction(tabControl.action, to: tabControl.target)

    let floatingPopup = try #require(allViews(of: NSPopUpButton.self, in: contentView).first {
        $0.itemTitles.contains("Match Tiled")
    })
    #expect(floatingPopup.indexOfSelectedItem == 2)
    let floatingStepper = try #require(allViews(of: NSStepper.self, in: contentView).first {
        !$0.isHiddenOrHasHiddenAncestor
    })
    #expect(floatingStepper.maxValue == 16)
    #expect(floatingStepper.doubleValue == 16)
    customizer.flushAndClose()
}

@Test func borderCustomizerWindowWillCloseCommitsPendingHexEdit() throws {
    var writes: [(path: String, text: String)] = []
    var applied: [BorderCustomization] = []
    let customizer = BorderCustomizer(
        onApply: { updated, _, _, _ in applied.append(updated) },
        onWrite: { path, text in
            writes.append((path, text))
            return true
        },
        showsPanel: false
    )
    let loaded = ConfigLoader.parse(
        "[borders]\nstyle = \"pixel\"\nwidth = 2\nfocused = \"#008cb4\"\n",
        path: "/Users/test/.config/ring/ring.toml",
        fileSystem: .inMemory([:])
    )
    let panel = customizer.ensurePanel()
    let contentView = try #require(panel.contentView)
    customizer.present(snapshot: .init(loaded: loaded, containerBorders: [:]), anchor: nil)

    let focusedField = try #require(allViews(of: NSTextField.self, in: contentView).first {
        $0.isEditable && $0.stringValue == "#008cb4"
    })
    #expect(panel.makeFirstResponder(focusedField))
    let editor = try #require(focusedField.currentEditor())
    editor.string = "ff5500"

    panel.close()

    #expect(applied.last?.focused.childBorder == Color(red: 0xff, green: 0x55, blue: 0x00))
    #expect(writes.count == 1)
    #expect(writes.first?.text.contains("focused = \"#ff5500\"") == true)
    #expect(focusedField.stringValue == "#ff5500")
}

@Test func borderCustomizerDisablingBordersClearsCustomFloatingBorders() throws {
    var applied: [BorderCustomization] = []
    let customizer = BorderCustomizer(
        onApply: { updated, _, _, _ in applied.append(updated) },
        onWrite: { _, _ in true },
        showsPanel: false
    )
    let panel = customizer.ensurePanel()
    let contentView = try #require(panel.contentView)
    let enableSwitch = try #require(allViews(of: NSSwitch.self, in: contentView).first)

    let loaded = ConfigLoader.parse(
        "[borders]\nstyle = \"pixel\"\nwidth = 3\nfloating_style = \"pixel\"\nfloating_width = 8\n",
        path: "/tmp/ring.toml",
        fileSystem: .inMemory([:])
    )
    customizer.present(snapshot: .init(loaded: loaded, containerBorders: [:]), anchor: nil)
    #expect(enableSwitch.state == .on)

    enableSwitch.state = .off
    _ = enableSwitch.sendAction(enableSwitch.action, to: enableSwitch.target)
    #expect(applied.last?.defaultBorder == BorderSetting(style: .none, width: 0))
    #expect(applied.last?.defaultFloatingBorder == BorderSetting(style: .none, width: 0))
    #expect(enableSwitch.state == .off)
    customizer.flushAndClose()

    let floatingOnly = ConfigLoader.parse(
        "[borders]\nstyle = \"none\"\nfloating_style = \"pixel\"\nfloating_width = 5\n",
        path: "/tmp/ring.toml",
        fileSystem: .inMemory([:])
    )
    customizer.present(snapshot: .init(loaded: floatingOnly, containerBorders: [:]), anchor: nil)
    #expect(enableSwitch.state == .on)

    enableSwitch.state = .off
    _ = enableSwitch.sendAction(enableSwitch.action, to: enableSwitch.target)
    #expect(applied.last?.defaultBorder == BorderSetting(style: .none, width: 0))
    #expect(applied.last?.defaultFloatingBorder == BorderSetting(style: .none, width: 0))
    #expect(enableSwitch.state == .off)
    customizer.flushAndClose()
}

@Test func borderCustomizerNormalizesUnchangedValidHexInput() throws {
    var applyCount = 0
    let customizer = BorderCustomizer(
        onApply: { _, _, _, _ in applyCount += 1 },
        onWrite: { _, _ in true },
        showsPanel: false
    )
    let loaded = ConfigLoader.parse(
        "[borders]\nstyle = \"pixel\"\nwidth = 2\nfocused = \"#008cb4\"\n",
        path: "/tmp/ring.toml",
        fileSystem: .inMemory([:])
    )
    let panel = customizer.ensurePanel()
    let contentView = try #require(panel.contentView)
    customizer.present(snapshot: .init(loaded: loaded, containerBorders: [:]), anchor: nil)

    let focusedField = try #require(allViews(of: NSTextField.self, in: contentView).first {
        $0.isEditable && $0.stringValue == "#008cb4"
    })
    focusedField.stringValue = "008cb4"
    _ = focusedField.sendAction(focusedField.action, to: focusedField.target)
    #expect(focusedField.stringValue == "#008cb4")
    #expect(applyCount == 0)

    focusedField.stringValue = " 008CB4 "
    customizer.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: focusedField))
    #expect(focusedField.stringValue == "#008cb4")
    #expect(applyCount == 0)

    customizer.flushAndClose()
}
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


@Test func animationDurationPatcherUpdatesTomlAndLegacyConfigsCleanly() {
    let toml = """
    mod = "Alt"
    workspace_scope = "output"

    [borders]
    style = "pixel"
    """
    let enabled = BorderConfigPatcher.patchAnimationDuration(toml, path: "/tmp/ring.toml", duration: 160)
    let parsedEnabled = TomlConfigParser.parse(enabled, path: "/tmp/ring.toml")
    #expect(parsedEnabled.errors.isEmpty)
    #expect(parsedEnabled.config.animationDuration == 160)
    #expect(enabled.contains("workspace_scope = \"output\"\nanimation_duration = 160"))

    let disabled = BorderConfigPatcher.patchAnimationDuration(enabled, path: "/tmp/ring.toml", duration: 0)
    let parsedDisabled = TomlConfigParser.parse(disabled, path: "/tmp/ring.toml")
    #expect(parsedDisabled.errors.isEmpty)
    #expect(parsedDisabled.config.animationDuration == 0)
    #expect(disabled.components(separatedBy: "animation_duration").count == 2)

    let legacy = """
    # header
    set $mod Mod1
    mode "service" {
        bindsym Escape reload
    }
    """
    let legacyOn = BorderConfigPatcher.patchAnimationDuration(legacy, path: "/tmp/config", duration: 160)
    let parsedLegacyOn = ConfigParser.parse(legacyOn)
    #expect(parsedLegacyOn.errors.isEmpty)
    #expect(parsedLegacyOn.config.animationDuration == 160)

    let legacyOff = BorderConfigPatcher.patchAnimationDuration(legacyOn, path: "/tmp/config", duration: 0)
    let parsedLegacyOff = ConfigParser.parse(legacyOff)
    #expect(parsedLegacyOff.errors.isEmpty)
    #expect(parsedLegacyOff.config.animationDuration == 0)
    #expect(legacyOff.components(separatedBy: "animation_duration").count == 2)
}
