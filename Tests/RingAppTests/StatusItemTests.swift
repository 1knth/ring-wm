import AppKit
import Testing
@testable import RingApp

private func renderBitmap(_ image: NSImage) throws -> NSBitmapImageRep {
    let width = Int(image.size.width * 2)
    let height = Int(image.size.height * 2)
    let bitmap = try #require(NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ))
    bitmap.size = image.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(origin: .zero, size: image.size))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap
}

private func alpha(in bitmap: NSBitmapImageRep, at point: NSPoint) -> CGFloat {
    let x = min(max(Int(round(point.x * 2)), 0), bitmap.pixelsWide - 1)
    let y = min(max(bitmap.pixelsHigh - 1 - Int(round(point.y * 2)), 0), bitmap.pixelsHigh - 1)
    return bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0
}

@MainActor
@Test func statusPresentationReflectsRunStateAndViewModes() throws {
    var state = StatusSnapshot(
        runState: .running,
        workspaces: [
            .init(name: "1", output: "Main", isVisible: true, isFocused: true, isUrgent: false),
            .init(name: "2", output: "Main", isVisible: false, isFocused: false, isUrgent: false),
            .init(name: "3", output: "Main", isVisible: false, isFocused: false, isUrgent: false),
        ],
        focusedOutput: "Main",
        mode: "resize",
        version: "1.0"
    )

    let all = StatusItem.presentation(for: state, viewMode: .allWorkspaces)
    #expect(all.image == nil)
    #expect(all.attributedTitle.string == "1 2 3  resize")

    let active = StatusItem.presentation(for: state, viewMode: .activeWorkspace)
    #expect(active.image == nil)
    #expect(active.attributedTitle.string == "1  resize")

    let badge = StatusItem.presentation(for: state, viewMode: .workspaceBadge)
    let badgeImage = try #require(badge.image)
    #expect(badgeImage.isTemplate)
    #expect(badgeImage.size == NSSize(width: 15, height: 16))
    #expect(badge.attributedTitle.string == " resize")
    let badgeBitmap = try renderBitmap(badgeImage)
    #expect(alpha(in: badgeBitmap, at: NSPoint(x: 2, y: 8)) > 0.9)
    var minCenterAlpha: CGFloat = 1
    for x in 8...22 {
        for y in 8...24 {
            minCenterAlpha = min(minCenterAlpha, badgeBitmap.colorAt(x: x, y: y)?.alphaComponent ?? 1)
        }
    }
    #expect(minCenterAlpha < 0.05)

    var wideState = state
    wideState.workspaces[0].name = "10"
    let wideBadge = try #require(StatusItem.presentation(for: wideState, viewMode: .workspaceBadge).image)
    #expect(wideBadge.size.width > 15)

    state.mode = "default"
    let dots = StatusItem.presentation(for: state, viewMode: .dots)
    let dotsImage = try #require(dots.image)
    #expect(dotsImage.isTemplate)
    #expect(dotsImage.size == NSSize(width: 34, height: 16))
    #expect(dots.attributedTitle.string.isEmpty)
    let dotsBitmap = try renderBitmap(dotsImage)
    #expect(alpha(in: dotsBitmap, at: NSPoint(x: 7, y: 8)) > 0.9)
    #expect(alpha(in: dotsBitmap, at: NSPoint(x: 17, y: 8)) > 0.2)
    #expect(alpha(in: dotsBitmap, at: NSPoint(x: 17, y: 8)) < 0.6)

    let icon = StatusItem.presentation(for: state, viewMode: .iconOnly)
    let iconImage = try #require(icon.image)
    #expect(iconImage.isTemplate)
    #expect(iconImage.size == NSSize(width: 16, height: 16))
    #expect(icon.attributedTitle.string.isEmpty)
    let activeIconBitmap = try renderBitmap(iconImage)
    #expect(alpha(in: activeIconBitmap, at: NSPoint(x: 8, y: 8)) < 0.05)
    #expect(alpha(in: activeIconBitmap, at: NSPoint(x: 8, y: 14.25)) > 0.8)

    state.runState = .stopped
    let stoppedText = StatusItem.presentation(for: state, viewMode: .allWorkspaces)
    #expect(stoppedText.image == nil)
    #expect(stoppedText.attributedTitle.string == "ring")
    #expect((stoppedText.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor) == .secondaryLabelColor)

    let stoppedIcon = StatusItem.presentation(for: state, viewMode: .iconOnly)
    let dimmedImage = try #require(stoppedIcon.image)
    #expect(stoppedIcon.attributedTitle.string.isEmpty)
    let dimmedBitmap = try renderBitmap(dimmedImage)
    #expect(alpha(in: dimmedBitmap, at: NSPoint(x: 8, y: 14.25)) > 0.2)
    #expect(alpha(in: dimmedBitmap, at: NSPoint(x: 8, y: 14.25)) < 0.6)

    state.warnings = ["Another ring is already running"]
    #expect(StatusItem.presentation(for: state, viewMode: .allWorkspaces).attributedTitle.string == "ring !")
    #expect(StatusItem.presentation(for: state, viewMode: .iconOnly).attributedTitle.string == " !")

    state.runState = .stopping
    state.warnings = []
    #expect(StatusItem.presentation(for: state, viewMode: .activeWorkspace).attributedTitle.string == "ring")
}

@MainActor
@Test func statusMenuSwitchesViewModeAndPersistsPreference() throws {
    let suite = "ring.tests.status-item.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let state = StatusSnapshot(runState: .running, version: "1.0")
    let statusItem = StatusItem(
        snapshot: { state },
        run: { _ in },
        openBorders: { _ in },
        toggleRunning: {},
        quit: {},
        defaults: defaults,
        attachToStatusBar: false
    )
    #expect(statusItem.viewMode == .allWorkspaces)

    let menu = NSMenu()
    statusItem.menuNeedsUpdate(menu)
    let appearanceMenu = try #require(menu.items.first { $0.title == "Appearance" }?.submenu)
    let viewMenu = try #require(appearanceMenu.items.first { $0.title == "Menu Bar" }?.submenu)
    #expect(viewMenu.items.map(\.title) == StatusItem.ViewMode.allCases.map(\.title))
    #expect(viewMenu.items.first { $0.title == "All Workspaces" }?.state == .on)

    let iconItem = try #require(viewMenu.items.first { $0.title == "Icon Only" })
    let target = try #require(iconItem.target as? NSObject)
    let selector = try #require(iconItem.action)
    _ = target.perform(selector, with: iconItem)
    #expect(statusItem.viewMode == .iconOnly)

    statusItem.menuNeedsUpdate(menu)
    let refreshedAppearanceMenu = try #require(menu.items.first { $0.title == "Appearance" }?.submenu)
    let refreshedViewMenu = try #require(refreshedAppearanceMenu.items.first { $0.title == "Menu Bar" }?.submenu)
    #expect(refreshedViewMenu.items.first { $0.title == "Icon Only" }?.state == .on)
    #expect(refreshedViewMenu.items.first { $0.title == "All Workspaces" }?.state == .off)

    let restored = StatusItem(
        snapshot: { state },
        run: { _ in },
        openBorders: { _ in },
        toggleRunning: {},
        quit: {},
        defaults: defaults,
        attachToStatusBar: false
    )
    #expect(restored.viewMode == .iconOnly)
}

@MainActor
@Test func statusMenuTogglesBetweenStopStoppingAndStart() throws {
    let suite = "ring.tests.status-toggle.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    var state = StatusSnapshot(
        runState: .running,
        workspaces: [
            .init(name: "1", output: "Main", isVisible: true, isFocused: true, isUrgent: false),
        ],
        focusedOutput: "Main",
        configPath: "/tmp/config",
        version: "1.0"
    )
    var commands: [String] = []
    var toggleCalls = 0
    var shortcutsCalls = 0
    var quitCalls = 0

    let statusItem = StatusItem(
        snapshot: { state },
        run: { commands.append($0) },
        openBorders: { _ in },
        toggleRunning: { toggleCalls += 1 },
        showShortcuts: { shortcutsCalls += 1 },
        quit: { quitCalls += 1 },
        defaults: defaults,
        attachToStatusBar: false
    )

    func trigger(_ item: NSMenuItem) throws {
        let target = try #require(item.target as? NSObject)
        let selector = try #require(item.action)
        _ = target.perform(selector, with: item)
    }

    let menu = NSMenu()
    statusItem.menuNeedsUpdate(menu)
    let runningTitles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    #expect(runningTitles == [
        "Workspace 1",
        "Layout",
        "Window",
        "Keyboard Shortcuts…",
        "Appearance",
        "Misc",
        "Pause Tiling",
        "Restart ring",
        "Quit ring",
    ])

    let runningAppearance = try #require(menu.items.first { $0.title == "Appearance" }?.submenu)
    let layoutMenu = try #require(menu.items.first { $0.title == "Layout" }?.submenu)
    #expect(layoutMenu.items.filter { !$0.isSeparatorItem }.map(\.title) == [
        "Split Horizontally",
        "Split Vertically",
        "Tabbed",
        "Accordion",
        "Toggle Split",
    ])
    #expect(runningAppearance.items.filter { !$0.isSeparatorItem }.map(\.title) == [
        "Borders (Experimental)…",
        "Window Animations (Experimental)",
        "Menu Bar",
        "Open Config",
        "Reload Config",
    ])
    let shortcutsItem = try #require(menu.items.first { $0.title == "Keyboard Shortcuts…" })
    #expect(shortcutsItem.isEnabled)
    try trigger(shortcutsItem)
    #expect(shortcutsCalls == 1)

    let runningMisc = try #require(menu.items.first { $0.title == "Misc" }?.submenu)
    #expect(runningMisc.items.filter { !$0.isSeparatorItem }.map(\.title) == [
        "Check for Updates…",
        "Show Log",
        "ring 1.0",
    ])
    #expect(runningMisc.items.first { $0.title == "ring 1.0" }?.isEnabled == false)

    let pauseItem = try #require(menu.items.first { $0.title == "Pause Tiling" })
    #expect(pauseItem.isEnabled)
    try trigger(pauseItem)
    #expect(toggleCalls == 1)
    #expect(commands.isEmpty)

    let restartItem = try #require(menu.items.first { $0.title == "Restart ring" })
    #expect(restartItem.isEnabled)
    try trigger(restartItem)
    #expect(commands == ["restart"])
    commands.removeAll()

    state.runState = .stopping
    statusItem.menuNeedsUpdate(menu)
    let stoppingTitles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    #expect(stoppingTitles == [
        "Stopping ring…",
        "Keyboard Shortcuts…",
        "Appearance",
        "Misc",
        "Quit ring",
    ])
    let stoppingItem = try #require(menu.items.first { $0.title == "Stopping ring…" })
    #expect(!stoppingItem.isEnabled)
    let stoppingAppearance = try #require(menu.items.first { $0.title == "Appearance" }?.submenu)
    #expect(stoppingAppearance.items.filter { !$0.isSeparatorItem }.map(\.title) == [
        "Borders (Experimental)…",
        "Window Animations (Experimental)",
        "Menu Bar",
        "Open Config",
    ])
    let stoppingMisc = try #require(menu.items.first { $0.title == "Misc" }?.submenu)
    #expect(stoppingMisc.items.filter { !$0.isSeparatorItem }.map(\.title) == [
        "Check for Updates…",
        "Show Log",
        "ring 1.0",
    ])

    state.runState = .stopped
    state.warnings = ["Another ring is already running"]
    statusItem.menuNeedsUpdate(menu)
    let stoppedTitles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    #expect(stoppedTitles == [
        "Another ring is already running",
        "Start ring",
        "Keyboard Shortcuts…",
        "Appearance",
        "Misc",
        "Quit ring",
    ])
    let stoppedShortcutsItem = try #require(menu.items.first { $0.title == "Keyboard Shortcuts…" })
    #expect(stoppedShortcutsItem.isEnabled)
    try trigger(stoppedShortcutsItem)
    #expect(shortcutsCalls == 2)
    let stoppedAppearance = try #require(menu.items.first { $0.title == "Appearance" }?.submenu)
    #expect(stoppedAppearance.items.filter { !$0.isSeparatorItem }.map(\.title) == [
        "Borders (Experimental)…",
        "Window Animations (Experimental)",
        "Menu Bar",
        "Open Config",
    ])
    let stoppedMisc = try #require(menu.items.first { $0.title == "Misc" }?.submenu)
    #expect(stoppedMisc.items.filter { !$0.isSeparatorItem }.map(\.title) == [
        "Check for Updates…",
        "Show Log",
        "ring 1.0 (stopped)",
    ])

    let startItem = try #require(menu.items.first { $0.title == "Start ring" })
    #expect(startItem.isEnabled)
    try trigger(startItem)
    #expect(toggleCalls == 2)

    let quitItem = try #require(menu.items.first { $0.title == "Quit ring" })
    #expect(quitItem.isEnabled)
    try trigger(quitItem)
    #expect(quitCalls == 1)
    #expect(commands.isEmpty)
}

@MainActor
@Test func statusMenuExposesSingleDynamicUpdateItemAndGrantAccess() throws {
    let suite = "ring.tests.status-updates.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    var state = StatusSnapshot(runState: .running, warnings: ["Accessibility is not granted"], needsAccessibility: true, version: "0.3", updateState: .idle)
    var updateCalls = 0
    var grantCalls = 0
    let statusItem = StatusItem(
        snapshot: { state },
        run: { _ in },
        openBorders: { _ in },
        toggleRunning: {},
        grantAccess: { grantCalls += 1 },
        updateAction: { updateCalls += 1 },
        quit: {},
        defaults: defaults,
        attachToStatusBar: false
    )

    func trigger(_ item: NSMenuItem) throws {
        let target = try #require(item.target as? NSObject)
        let selector = try #require(item.action)
        _ = target.perform(selector, with: item)
    }

    let menu = NSMenu()
    statusItem.menuNeedsUpdate(menu)
    let grantItem = try #require(menu.items.first { $0.title == "Grant Access…" })
    #expect(grantItem.isEnabled)
    try trigger(grantItem)
    #expect(grantCalls == 1)

    #expect(!menu.items.contains { $0.title == "Check for Updates…" })
    #expect(!menu.items.contains { $0.title.hasPrefix("Download & Update") })
    let idleMisc = try #require(menu.items.first { $0.title == "Misc" }?.submenu)
    let checkItem = try #require(idleMisc.items.first { $0.title == "Check for Updates…" })
    #expect(checkItem.isEnabled)
    try trigger(checkItem)
    #expect(updateCalls == 1)

    let release = RemoteRelease(
        tagName: "v0.4",
        version: try #require(ReleaseVersion("0.4")),
        releaseURL: try #require(URL(string: "https://github.com/1knth/ring-wm/releases/tag/v0.4")),
        assetName: "Ring-0.4.dmg",
        downloadURL: try #require(URL(string: "https://github.com/1knth/ring-wm/releases/download/v0.4/Ring-0.4.dmg")),
        sha256: nil
    )
    state.needsAccessibility = false
    state.warnings = []
    state.updateState = .available(release)
    statusItem.menuNeedsUpdate(menu)
    #expect(!menu.items.contains { $0.title == "Grant Access…" })
    let availableMain = try #require(menu.items.first { $0.title == "Update to v0.4…" })
    #expect(availableMain.isEnabled)
    let miscIndex = try #require(menu.items.firstIndex { $0.title == "Misc" })
    #expect(menu.items[miscIndex + 1].title == "Update to v0.4…")
    let availableMisc = try #require(menu.items[miscIndex].submenu)
    let availableSubmenuItem = try #require(availableMisc.items.first { $0.title == "Update to v0.4…" })
    #expect(availableSubmenuItem.isEnabled)
    #expect(!availableMisc.items.contains { $0.title == "Check for Updates…" })
    try trigger(availableMain)
    #expect(updateCalls == 2)
    try trigger(availableSubmenuItem)
    #expect(updateCalls == 3)

    state.updateState = .checking
    statusItem.menuNeedsUpdate(menu)
    #expect(!menu.items.contains { $0.title == "Checking for Updates…" })
    let checkingMisc = try #require(menu.items.first { $0.title == "Misc" }?.submenu)
    let checkingItem = try #require(checkingMisc.items.first { $0.title == "Checking for Updates…" })
    #expect(!checkingItem.isEnabled)

    state.updateState = .downloading(release)
    statusItem.menuNeedsUpdate(menu)
    let downloadingMain = try #require(menu.items.first { $0.title == "Downloading v0.4…" })
    #expect(!downloadingMain.isEnabled)
    let downloadingMisc = try #require(menu.items.first { $0.title == "Misc" }?.submenu)
    let downloadingSubmenuItem = try #require(downloadingMisc.items.first { $0.title == "Downloading v0.4…" })
    #expect(!downloadingSubmenuItem.isEnabled)
    #expect(!downloadingMisc.items.contains { $0.title == "Check for Updates…" })

    state.updateState = .installing(release)
    statusItem.menuNeedsUpdate(menu)
    let installingMain = try #require(menu.items.first { $0.title == "Installing v0.4…" })
    #expect(!installingMain.isEnabled)
    let installingMisc = try #require(menu.items.first { $0.title == "Misc" }?.submenu)
    let installingSubmenuItem = try #require(installingMisc.items.first { $0.title == "Installing v0.4…" })
    #expect(!installingSubmenuItem.isEnabled)

    state.runState = .stopped
    state.updateState = .available(release)
    statusItem.menuNeedsUpdate(menu)
    let stoppedUpdateMain = try #require(menu.items.first { $0.title == "Update to v0.4…" })
    #expect(stoppedUpdateMain.isEnabled)
    let stoppedMisc = try #require(menu.items.first { $0.title == "Misc" }?.submenu)
    #expect(stoppedMisc.items.contains { $0.title == "Update to v0.4…" })

    state.runState = .running
    state.updateState = .upToDate("v0.3")
    statusItem.menuNeedsUpdate(menu)
    #expect(!menu.items.contains { $0.title == "Check for Updates…" })
    #expect(!menu.items.contains { $0.title.hasPrefix("Up to date") })
    let upToDateMisc = try #require(menu.items.first { $0.title == "Misc" }?.submenu)
    let recheckItem = try #require(upToDateMisc.items.first { $0.title == "Check for Updates…" })
    #expect(recheckItem.isEnabled)
    #expect(!upToDateMisc.items.contains { $0.title.hasPrefix("Up to date") })
}

@MainActor
@Test func statusMenuWrapsLongWarningsAndConfigErrors() throws {
    let suite = "ring.tests.status-wrapping.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let shortWarning = "Short warning"
    let longError = "line 42: bindsym command exceeds normal menu width because it repeats arguments across many tokens in one config entry"
    let state = StatusSnapshot(
        runState: .running,
        configErrors: [longError],
        warnings: [shortWarning, WindowManager.otherDesktopWindowsWarning],
        version: "1.0"
    )
    let statusItem = StatusItem(
        snapshot: { state },
        run: { _ in },
        openBorders: { _ in },
        toggleRunning: {},
        quit: {},
        defaults: defaults,
        attachToStatusBar: false
    )

    let menu = NSMenu()
    statusItem.menuNeedsUpdate(menu)

    let shortItem = try #require(menu.items.first { $0.title == shortWarning })
    let shortView = try #require(shortItem.view)

    let warningItem = try #require(menu.items.first { $0.title == WindowManager.otherDesktopWindowsWarning })
    #expect(!warningItem.isEnabled)
    let warningView = try #require(warningItem.view)
    #expect(warningView.frame.width > 0)
    #expect(warningView.frame.width <= 280)
    #expect(warningView.frame.height > shortView.frame.height)

    let errorItem = try #require(menu.items.first { $0.title == "  " + longError })
    #expect(!errorItem.isEnabled)
    let errorView = try #require(errorItem.view)
    #expect(errorView.frame.width > 0)
    #expect(errorView.frame.width <= 280)
    #expect(errorView.frame.height > shortView.frame.height)

    let miscMenu = try #require(menu.items.first { $0.title == "Misc" }?.submenu)
    let versionItem = try #require(miscMenu.items.first { $0.title == "ring 1.0" })
    #expect(!versionItem.isEnabled)
    #expect(versionItem.view == nil)
}

@MainActor
@Test func statusMenuAdaptsBetweenSingleAndMultiMonitorSetups() throws {
    let suite = "ring.tests.status-monitors.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    var state = StatusSnapshot(
        runState: .running,
        outputs: [
            .init(index: 1, name: "Built-in Retina Display", isFocused: true),
        ],
        workspaces: [
            .init(name: "1", output: "Built-in Retina Display", isVisible: true, isFocused: true, isUrgent: false),
            .init(name: "2", output: "Built-in Retina Display", isVisible: false, isFocused: false, isUrgent: false),
        ],
        focusedOutput: "Built-in Retina Display",
        version: "1.0"
    )
    var commands: [String] = []
    let statusItem = StatusItem(
        snapshot: { state },
        run: { commands.append($0) },
        openBorders: { _ in },
        toggleRunning: {},
        quit: {},
        defaults: defaults,
        attachToStatusBar: false
    )

    func trigger(_ item: NSMenuItem) throws {
        let target = try #require(item.target as? NSObject)
        let selector = try #require(item.action)
        _ = target.perform(selector, with: item)
    }

    let menu = NSMenu()
    statusItem.menuNeedsUpdate(menu)
    #expect(!menu.items.contains { $0.title.hasPrefix("Monitor 1") })
    #expect(menu.items.first { $0.title == "Monitor" } == nil)
    let singleWindowMenu = try #require(menu.items.first { $0.title == "Window" }?.submenu)
    #expect(!singleWindowMenu.items.contains { $0.title.hasPrefix("Move to Monitor") })
    let singleWs2 = try #require(menu.items.first { $0.title == "Workspace 2" })
    try trigger(singleWs2)
    #expect(commands == ["workspace --no-auto-back-and-forth \"2\""])
    commands.removeAll()

    state.outputs = [
        .init(index: 1, name: "Built-in Retina Display", isFocused: false),
        .init(index: 2, name: "DELL S3422DWG", isFocused: true),
    ]
    state.focusedOutput = "DELL S3422DWG"
    state.workspaces = [
        .init(name: "1", output: "Built-in Retina Display", isVisible: true, isFocused: false, isUrgent: false),
        .init(name: "2", output: "Built-in Retina Display", isVisible: false, isFocused: false, isUrgent: false),
        .init(name: "2:1", output: "DELL S3422DWG", isVisible: true, isFocused: true, isUrgent: false),
        .init(name: "2:3", output: "DELL S3422DWG", isVisible: false, isFocused: false, isUrgent: false),
    ]
    statusItem.menuNeedsUpdate(menu)

    let header1 = try #require(menu.items.first { $0.title == "Monitor 1 — Built-in Retina Display" })
    let header2 = try #require(menu.items.first { $0.title == "Monitor 2 — DELL S3422DWG" })
    #expect(!header1.isEnabled && !header2.isEnabled)
    let ws1 = try #require(menu.items.first { $0.title == "Workspace 1" })
    let ws2 = try #require(menu.items.first { $0.title == "Workspace 2" })
    let ws21 = try #require(menu.items.first { $0.title == "Workspace 2:1" })
    let ws23 = try #require(menu.items.first { $0.title == "Workspace 2:3" })
    #expect(ws1.state == .mixed)
    #expect(ws2.state == .off)
    #expect(ws21.state == .on)
    #expect(ws23.state == .off)
    try trigger(ws2)
    try trigger(ws21)

    let multiWindowMenu = try #require(menu.items.first { $0.title == "Window" }?.submenu)
    let moveToM2 = try #require(multiWindowMenu.items.first { $0.title == "Move to Monitor 2 (DELL S3422DWG)" })
    try trigger(moveToM2)

    let monitorMenu = try #require(menu.items.first { $0.title == "Monitor" }?.submenu)
    let focusM2 = try #require(monitorMenu.items.first { $0.title == "Focus Monitor 2 (DELL S3422DWG)" })
    let moveWsToM1 = try #require(monitorMenu.items.first { $0.title == "Move Workspace to Monitor 1 (Built-in Retina Display)" })
    try trigger(focusM2)
    try trigger(moveWsToM1)

    #expect(commands == [
        "focus output 1, workspace --no-auto-back-and-forth \"2\"",
        "focus output 2, workspace --no-auto-back-and-forth \"2:1\"",
        "move container to output 2",
        "focus output 2",
        "move workspace to output 1",
    ])
}

@MainActor
@Test func statusPresentationOmitsHiddenAgentWorkspacesFromTitleWhileKeepingMenuItems() throws {
    let suite = "ring.tests.status-agent-workspaces.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    var state = StatusSnapshot(
        runState: .running,
        workspaces: [
            .init(name: "1", output: "Main", isVisible: true, isFocused: true, isUrgent: false),
            .init(name: "2", output: "Main", isVisible: false, isFocused: false, isUrgent: false),
            .init(name: "agent", output: "Main", isVisible: false, isFocused: false, isUrgent: false),
            .init(name: "agent-alpha", output: "Main", isVisible: false, isFocused: false, isUrgent: false),
            .init(name: "agent-beta", output: "Main", isVisible: false, isFocused: false, isUrgent: false),
        ],
        focusedOutput: "Main",
        version: "0.4"
    )

    let hiddenAll = StatusItem.presentation(for: state, viewMode: .allWorkspaces)
    #expect(hiddenAll.attributedTitle.string == "1 2")

    let hiddenDots = try #require(StatusItem.presentation(for: state, viewMode: .dots).image)
    #expect(hiddenDots.size == NSSize(width: 24, height: 16))

    let statusItem = StatusItem(
        snapshot: { state },
        run: { _ in },
        openBorders: { _ in },
        toggleRunning: {},
        quit: {},
        defaults: defaults,
        attachToStatusBar: false
    )
    let menu = NSMenu()
    statusItem.menuNeedsUpdate(menu)
    let workspaceTitles = menu.items.map(\.title).filter { $0.hasPrefix("Workspace ") }
    #expect(workspaceTitles == [
        "Workspace 1",
        "Workspace 2",
        "Workspace agent",
        "Workspace agent-alpha",
        "Workspace agent-beta",
    ])

    state.workspaces[0].isVisible = false
    state.workspaces[0].isFocused = false
    state.workspaces[3].isVisible = true
    state.workspaces[3].isFocused = true

    let focusedAll = StatusItem.presentation(for: state, viewMode: .allWorkspaces)
    #expect(focusedAll.attributedTitle.string == "1 2 agent-alpha")

    let focusedActive = StatusItem.presentation(for: state, viewMode: .activeWorkspace)
    #expect(focusedActive.attributedTitle.string == "agent-alpha")
}


@MainActor
@Test func appearanceMenuExposesExperimentalWindowAnimationsToggle() throws {
    let suite = "ring.tests.status-animations.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    var state = StatusSnapshot(runState: .running, version: "0.5.1", animationsEnabled: false)
    var toggled = 0
    let statusItem = StatusItem(
        snapshot: { state },
        run: { _ in },
        openBorders: { _ in },
        toggleAnimations: {
            toggled += 1
            state.animationsEnabled.toggle()
        },
        toggleRunning: {},
        quit: {},
        defaults: defaults,
        attachToStatusBar: false
    )

    let menu = NSMenu()
    statusItem.menuNeedsUpdate(menu)
    let appearance = try #require(menu.items.first { $0.title == "Appearance" }?.submenu)
    let item = try #require(appearance.items.first { $0.title == "Window Animations (Experimental)" })
    #expect(item.state == .off)

    _ = item.target?.perform(item.action, with: item)
    #expect(toggled == 1)
    #expect(state.animationsEnabled)

    statusItem.menuNeedsUpdate(menu)
    let refreshedAppearance = try #require(menu.items.first { $0.title == "Appearance" }?.submenu)
    let refreshedItem = try #require(refreshedAppearance.items.first { $0.title == "Window Animations (Experimental)" })
    #expect(refreshedItem.state == .on)

    state.runState = .stopped
    statusItem.menuNeedsUpdate(menu)
    let stoppedAppearance = try #require(menu.items.first { $0.title == "Appearance" }?.submenu)
    let stoppedItem = try #require(stoppedAppearance.items.first { $0.title == "Window Animations (Experimental)" })
    #expect(stoppedItem.state == .on)
}
