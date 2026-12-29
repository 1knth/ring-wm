import CoreGraphics
import Foundation
import RingPolicy
import Testing
@testable import RingApp

private let refusesSpaceCalls = ServerCapabilities(moveToSpace: false, createSpace: false, destroySpace: false, stages: false)

@Test(arguments: ["auto", "stage", "space"])
func workspacesHideAppsOrParkFallbackWindowsWhereMacOSRefusesSpaceCalls(hideMethod: String) {
    let h = Harness(config: "default_border none\nhide_method \(hideMethod)\n")
    h.desktop.capabilities = refusesSpaceCalls
    let soloApp = h.desktop.launch("Spotify")
    let solo = h.desktop.open(soloApp, "solo")
    let splitApp = h.desktop.launch("Ghostty")
    let parked = h.desktop.open(splitApp, "parked")
    h.start()
    let shownSolo = h.desktop.frame(of: solo)
    let shownParked = h.desktop.frame(of: parked)

    h.show("2")
    _ = h.desktop.open(splitApp, "visible")
    h.wait(1)
    #expect(h.desktop.apps[soloApp]?.hidden == true)
    #expect(h.desktop.frame(of: solo) == shownSolo)
    #expect(h.desktop.apps[splitApp]?.hidden == false)
    #expect(h.desktop.frame(of: parked).origin == CGPoint(x: 1439, y: 899))

    h.show("1")
    h.wait(1)
    #expect(h.desktop.apps[soloApp]?.hidden == false)
    #expect(h.desktop.frame(of: solo) == shownSolo)
    #expect(h.desktop.frame(of: parked) == shownParked)

    var left = false
    h.wm.release { left = true }
    h.wait(2)
    #expect(left)
    #expect(h.desktop.made.isEmpty)
    #expect(h.desktop.violations.isEmpty)
}

@Test func reopeningAfterACrashWithSavedStateRestoresParkedWindowsOnSwitch() throws {
    let crashed = Harness(config: "default_border none\n")
    crashed.desktop.capabilities = refusesSpaceCalls
    let app = crashed.desktop.launch("Ghostty")
    let tiled = crashed.desktop.open(app, "tiled")
    let floating = crashed.desktop.open(app, "floating", frame: CGRect(x: 200, y: 150, width: 500, height: 400)) {
        $0.resizable = false
    }
    crashed.start()
    let shownTiled = crashed.desktop.frame(of: tiled)
    let shownFloating = crashed.desktop.frame(of: floating)
    crashed.show("2")
    _ = crashed.desktop.open(app, "visible")
    crashed.wait(1)
    #expect(crashed.desktop.frame(of: tiled).origin == CGPoint(x: 1439, y: 899))
    #expect(crashed.desktop.frame(of: floating).origin == CGPoint(x: 1439, y: 899))
    let saved = try crashed.saved()
    crashed.wm.stop()

    let reopened = Harness(continuing: crashed, config: "default_border none\n")
    reopened.wm.start(restored: try reopened.restored(saved))
    reopened.wait(1)
    #expect(reopened.desktop.frame(of: tiled).origin == CGPoint(x: 1439, y: 899))

    reopened.show("1")
    reopened.wait(1)
    #expect(reopened.desktop.frame(of: tiled) == shownTiled)
    #expect(reopened.desktop.frame(of: floating) == shownFloating)
}

@Test func reopeningAfterACrashWithoutSavedStateRescuesTiledAndFloatingWindows() {
    let crashed = Harness(config: "default_border none\n")
    crashed.desktop.capabilities = refusesSpaceCalls
    let app = crashed.desktop.launch("Ghostty")
    let tiled = crashed.desktop.open(app, "tiled")
    let floating = crashed.desktop.open(app, "floating", frame: CGRect(x: 200, y: 150, width: 500, height: 400)) {
        $0.resizable = false
    }
    crashed.start()
    crashed.show("2")
    _ = crashed.desktop.open(app, "visible")
    crashed.wait(1)
    #expect(crashed.desktop.frame(of: tiled).origin == CGPoint(x: 1439, y: 899))
    #expect(crashed.desktop.frame(of: floating).origin == CGPoint(x: 1439, y: 899))
    crashed.wm.stop()

    let reopened = Harness(continuing: crashed, config: "default_border none\n")
    reopened.start()
    reopened.wait(1)
    let screen = reopened.desktop.displays[0].frame
    #expect(screen.contains(reopened.desktop.frame(of: tiled)))
    #expect(screen.contains(reopened.desktop.frame(of: floating)))
}

@Test func leftoverSpacesDoNotRestartDockOrDeleteStateWithoutSpaceSupport() throws {
    let h = Harness(config: "default_border none\n")
    let leftover = h.desktop.addSpace()
    h.desktop.capabilities = refusesSpaceCalls
    let stateURL = FileManager.default.temporaryDirectory.appendingPathComponent("ring-no-spaces-\(UUID().uuidString).json")
    try Data("{}".utf8).write(to: stateURL)
    defer { try? FileManager.default.removeItem(at: stateURL) }

    h.wm.stages = Stages(createdUUIDs: ["leftover"])
    h.start()
    h.desktop.restartDock()
    h.wait(0.5)
    h.desktop.clearLog()

    var stagesWithLeftover = Stages()
    stagesWithLeftover.adopt(created: leftover, on: "A", asStageOf: 1)
    stagesWithLeftover.dockStartedAt = -1
    var recovered = false
    Watchdog.recover(
        stages: stagesWithLeftover,
        server: h.desktop.server,
        scheduler: h.scheduler,
        processStart: { h.desktop.apps[$0]?.startedAt },
        statePath: stateURL.path
    ) {
        recovered = true
    }
    #expect(recovered)
    #expect(FileManager.default.fileExists(atPath: stateURL.path))
    #expect(!h.desktop.log.contains("restart dock"))

    var left = false
    h.wm.release { left = true }
    h.wait(1)
    #expect(left)
    #expect(!h.desktop.log.contains("restart dock"))
}

@Test func pausingForPermissionStandsDownAndResumes() {
    let h = Harness(config: "default_border none\n")
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Zen")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(other, "b")
    h.start()
    h.desktop.click(a)
    h.wait(0.5)
    #expect(h.wm.tree.focused.window?.id == a)
    let frameA = h.desktop.frame(of: a)

    h.wm.isPausedForPermission = true
    #expect(h.overlays.isHidden)
    let c = h.desktop.open(app, "c", frame: CGRect(x: 50, y: 50, width: 400, height: 300))
    h.desktop.click(b)
    h.wait(1)
    #expect(h.desktop.frame(of: a) == frameA)
    #expect(h.desktop.frame(of: c) == CGRect(x: 50, y: 50, width: 400, height: 300))
    #expect(h.wm.tree.focused.window?.id == a)

    h.wm.isPausedForPermission = false
    #expect(!h.overlays.isHidden)
    h.wait(1)
    #expect(h.desktop.frame(of: a).width < frameA.width)
    #expect(h.wm.tree.focused.window?.id == b)
}

@Test func releaseWhilePausedForPermissionSkipsFrameWrites() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let app = h.desktop.launch("Ghostty")
    let window = h.desktop.open(app, "a")
    h.start()
    h.show("2")
    _ = h.desktop.open(app, "b")
    h.wait(1)
    #expect(h.desktop.frame(of: window).origin == CGPoint(x: 1439, y: 899))

    h.wm.isPausedForPermission = true
    h.desktop.clearLog()
    var left = false
    h.wm.release { left = true }
    h.wait(1)
    #expect(left)
    #expect(!h.desktop.log.contains { $0.hasPrefix("frame ") })
}

@Test func releaseRestoreFramesOverridesStalePauseState() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let app = h.desktop.launch("Ghostty")
    let window = h.desktop.open(app, "a")
    h.start()
    let shown = h.desktop.frame(of: window)
    h.show("2")
    _ = h.desktop.open(app, "b")
    h.wait(1)
    #expect(h.desktop.frame(of: window).origin == CGPoint(x: 1439, y: 899))

    h.wm.isPausedForPermission = true
    var left = false
    h.wm.release(restoreFrames: true) { left = true }
    h.wait(1)
    #expect(left)
    #expect(h.desktop.frame(of: window) == shown)
}

@Test func cornerParkedFloatingWindowKeepsTreeFrameAcrossForeignFrameChanges() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let app = h.desktop.launch("Ghostty")
    let floating = h.desktop.open(app, "floating", frame: CGRect(x: 200, y: 150, width: 500, height: 400)) {
        $0.resizable = false
    }
    h.start()
    let shown = h.desktop.frame(of: floating)

    h.show("2")
    _ = h.desktop.open(app, "visible")
    h.wait(1)
    #expect(h.desktop.frame(of: floating).origin == CGPoint(x: 1439, y: 899))

    h.desktop.setFrame(floating, CGRect(x: 1439, y: 860, width: 500, height: 400))
    h.wm.frameChanged(floating)
    h.wait(0.5)

    h.show("1")
    h.wait(1)
    #expect(h.desktop.frame(of: floating) == shown)
}

@Test func statelessRecoveryRescuesRuleFloatedAndLaterFloatedWindows() {
    let config = "default_border none\nfor_window [title=\"^settings$\"] floating enable\n"
    let crashed = Harness(config: config)
    crashed.desktop.capabilities = refusesSpaceCalls
    let app = crashed.desktop.launch("Ghostty")
    let tiled = crashed.desktop.open(app, "tiled")
    let ruleFloated = crashed.desktop.open(app, "settings", frame: CGRect(x: 200, y: 150, width: 500, height: 400))
    crashed.start()
    crashed.show("2")
    _ = crashed.desktop.open(app, "visible")
    crashed.wait(1)
    #expect(crashed.desktop.frame(of: tiled).origin == CGPoint(x: 1439, y: 899))
    #expect(crashed.desktop.frame(of: ruleFloated).origin == CGPoint(x: 1439, y: 899))
    crashed.wm.stop()

    let reopened = Harness(continuing: crashed, config: config)
    reopened.start()
    reopened.wait(1)
    let screen = reopened.desktop.displays[0].frame
    #expect(screen.contains(reopened.desktop.frame(of: ruleFloated)))
    #expect(screen.contains(reopened.desktop.frame(of: tiled)))

    reopened.desktop.click(tiled)
    reopened.wait(0.5)
    #expect(reopened.run("floating toggle"))
    reopened.wait(0.5)
    #expect(screen.contains(reopened.desktop.frame(of: tiled)))
}

@Test func startingPausedPreservesStartupUntilPermissionReturns() {
    let h = Harness(config: "default_border none\n")
    let app = h.desktop.launch("Ghostty")
    let window = h.desktop.open(app, "a")
    h.wm.isPausedForPermission = true
    h.wm.start()
    h.wait(5)
    #expect(h.wm.isStartingUp)
    #expect(h.overlays.isHidden)
    #expect(h.wm.tree.con(window: window) == nil)

    h.wm.isPausedForPermission = false
    h.wait(1)
    #expect(!h.wm.isStartingUp)
    #expect(!h.overlays.isHidden)
    #expect(h.wm.tree.con(window: window) != nil)
}

@Test func onlyOrdinaryDesktopsCountAsSeveral() {
    let desktop = SpaceEntry(id: 1, kind: .user, uuid: "")
    let fullscreen = SpaceEntry(id: 2, kind: .fullscreen, uuid: "")
    let second = SpaceEntry(id: 3, kind: .user, uuid: "")
    #expect(!DisplaySpaces(display: "a", shown: 1, spaces: [desktop, fullscreen]).hasSeveralDesktops)
    #expect(DisplaySpaces(display: "a", shown: 1, spaces: [desktop, fullscreen, second]).hasSeveralDesktops)
}

@Test func emptySecondDesktopDoesNotWarn() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    _ = h.desktop.addSpace()
    let app = h.desktop.launch("Ghostty")
    _ = h.desktop.open(app, "a")
    h.start()

    #expect(!h.wm.hasWindowsOnOtherDesktops)
}

@Test func allSpacesWindowOnSecondDesktopDoesNotWarn() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let secondDesktop = h.desktop.addSpace()
    let terminal = h.desktop.launch("Ghostty")
    let discord = h.desktop.launch("Discord")
    _ = h.desktop.open(terminal, "a")
    _ = h.desktop.open(discord, "Discord") {
        $0.space = secondDesktop
        $0.allSpaces = true
    }
    h.start()

    #expect(!h.wm.hasWindowsOnOtherDesktops)
}

@Test func managedWindowOnlyOnSecondDesktopWarns() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let secondDesktop = h.desktop.addSpace()
    let app = h.desktop.launch("Ghostty")
    _ = h.desktop.open(app, "first")
    let stranded = h.desktop.open(app, "second") {
        $0.space = secondDesktop
    }
    h.start()

    #expect(h.wm.hasWindowsOnOtherDesktops)

    h.desktop.close(stranded)
    h.wait(0.5)
    #expect(!h.wm.hasWindowsOnOtherDesktops)
}

@Test func nativeFullscreenSpaceSuppressesOtherDesktopWarning() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let secondDesktop = h.desktop.addSpace()
    let app = h.desktop.launch("Ghostty")
    let first = h.desktop.open(app, "first")
    _ = h.desktop.open(app, "second") {
        $0.space = secondDesktop
    }
    h.start()

    #expect(h.wm.hasWindowsOnOtherDesktops)

    h.desktop.enterNativeFullscreen(first)
    h.wait(1)
    #expect(!h.wm.hasWindowsOnOtherDesktops)
}

@Test func allHiddenPIDIsAppHiddenStaysInTreeAndUnhidesOnSwitchActivationAndStop() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let spotify = h.desktop.launch("Spotify")
    let terminal = h.desktop.launch("Ghostty")
    let s = h.desktop.open(spotify, "Spotify")
    h.start()
    let spotifyFrame = h.desktop.frame(of: s)

    h.show("2")
    let t = h.desktop.open(terminal, "term")
    h.wait(1)
    #expect(h.wm.ringHiddenPIDs.contains(spotify))
    #expect(h.desktop.apps[spotify]?.hidden == true)
    #expect(h.desktop.frame(of: s) == spotifyFrame)
    #expect(h.wm.cornerParked.isEmpty)
    #expect(h.dump == "A{1:H[Spotify] >2:H[term*]}")

    h.wm.sync()
    h.wait(1)
    #expect(h.dump == "A{1:H[Spotify] >2:H[term*]}")
    #expect(h.wm.parked.isEmpty)
    #expect(h.desktop.apps[spotify]?.hidden == true)

    h.desktop.clearLog()
    h.show("1")
    h.wait(0.5)
    #expect(!h.wm.ringHiddenPIDs.contains(spotify))
    #expect(h.desktop.apps[spotify]?.hidden == false)
    #expect(h.desktop.frame(of: s) == spotifyFrame)
    #expect(!h.desktop.log.contains { $0.hasPrefix("frame \(s)") })
    #expect(h.desktop.apps[terminal]?.hidden == true)

    h.input.userActedRecently = true
    h.desktop.switchTo(terminal)
    h.wait(0.5)
    #expect(h.dump == "A{1:H[Spotify] >2:H[term*]}")
    #expect(h.desktop.apps[terminal]?.hidden == false)
    #expect(h.desktop.keyWindow == t)
    #expect(h.desktop.apps[spotify]?.hidden == true)

    h.wm.stop()
    #expect(h.wm.ringHiddenPIDs.isEmpty)
    #expect(h.desktop.apps[spotify]?.hidden == false)
    #expect(h.desktop.violations.isEmpty)
}

@Test func releaseUnhidesAllRingHiddenPIDs() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let spotify = h.desktop.launch("Spotify")
    _ = h.desktop.open(spotify, "Spotify")
    h.start()
    h.show("2")
    h.wait(0.5)
    #expect(h.desktop.apps[spotify]?.hidden == true)

    var left = false
    h.wm.release { left = true }
    h.wait(1)
    #expect(left)
    #expect(h.wm.ringHiddenPIDs.isEmpty)
    #expect(h.desktop.apps[spotify]?.hidden == false)
}

@Test func multiWindowAppAcrossVisibleAndHiddenWorkspacesParksOnlyHiddenWindow() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let chrome = h.desktop.launch("Chrome")
    let hidden = h.desktop.open(chrome, "hidden")
    h.start()

    h.show("2")
    let visible = h.desktop.open(chrome, "visible")
    h.wait(1)
    #expect(!h.wm.ringHiddenPIDs.contains(chrome))
    #expect(h.desktop.apps[chrome]?.hidden == false)
    #expect(h.wm.cornerParked == [hidden])
    #expect(h.desktop.frame(of: hidden).origin == CGPoint(x: 1439, y: 899))
    #expect(h.desktop.frame(of: visible) == CGRect(x: 0, y: 0, width: 1440, height: 900))
    h.expectSound()
}

@Test func appWithVisibleUnmanagedWindowIsNotAppHidden() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let browser = h.desktop.launch("Zen")
    let main = h.desktop.open(browser, "main")
    _ = h.desktop.open(browser, "pip", frame: CGRect(x: 900, y: 500, width: 320, height: 180)) {
        $0.level = 3
        $0.isDocument = false
    }
    h.start()

    h.show("2")
    h.wait(1)
    #expect(!h.wm.ringHiddenPIDs.contains(browser))
    #expect(h.desktop.apps[browser]?.hidden == false)
    #expect(h.wm.cornerParked == [main])
    h.expectSound()
}

@Test func cornerParkingWideMinimumWidthWindowLeavesOnlyOnePointOnScreen() {
    let displays = [
        FakeDesktop.Display(key: "A", frame: CGRect(x: 0, y: 0, width: 1512, height: 982), spaces: [SpaceEntry(id: 1)], shown: 1),
        FakeDesktop.Display(key: "B", frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080), spaces: [SpaceEntry(id: 2)], shown: 2),
    ]
    let h = Harness(config: "default_border none\ngaps outer 12\ngaps inner 16\n", displays: displays)
    h.desktop.capabilities = refusesSpaceCalls
    let spotify = h.desktop.launch("Spotify")
    let left = h.desktop.open(spotify, "spotify", display: 0) { $0.minSize = CGSize(width: 800, height: 300) }
    _ = h.desktop.open(h.desktop.launch("Ghostty"), "other", display: 0)
    h.start()
    #expect(h.desktop.frame(of: left).width == 800)

    h.run("workspace 3")
    _ = h.desktop.open(spotify, "mini", display: 0)
    h.wait(1)
    let parked = h.desktop.frame(of: left)
    #expect(h.wm.cornerParked.contains(left))
    #expect(parked.origin.x == -799)
    #expect(parked.maxX == 1)
    h.expectSound()
}

@Test func visibleTiledWindowOverlappingCornerParkedWindowRaisesOnFocus() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let chrome = h.desktop.launch("Chrome")
    let parked = h.desktop.open(chrome, "parked")
    h.start()

    h.show("2")
    let left = h.desktop.open(chrome, "left")
    h.settle()
    let right = h.desktop.open(h.desktop.launch("Ghostty"), "right")
    h.wait(1)
    #expect(h.wm.cornerParked == [parked])
    #expect(h.desktop.frame(of: parked).origin == CGPoint(x: 1439, y: 899))

    h.run("focus left")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == left)
    h.desktop.clearLog()

    h.run("focus right")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == right)
    #expect(h.desktop.log.contains("focus+raise \(right)"))
    #expect(h.desktop.log.contains("raise \(right)"))
    h.expectSound()
}

@Test func syncDuringUnhideGraceDoesNotSuspendWindowAndReappliesFocusOnUnhide() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let spotify = h.desktop.launch("Spotify")
    let terminal = h.desktop.launch("Ghostty")
    let s = h.desktop.open(spotify, "Spotify")
    h.start()

    h.show("2")
    _ = h.desktop.open(terminal, "term")
    h.wait(1)
    #expect(h.wm.ringHiddenPIDs.contains(spotify))
    #expect(h.desktop.apps[spotify]?.hidden == true)

    h.desktop.unhideDelay = 0.2
    h.show("1")
    #expect(!h.wm.ringHiddenPIDs.contains(spotify))
    #expect(h.wm.unhidingPIDs[spotify] != nil)
    #expect(h.desktop.apps[spotify]?.hidden == true)

    h.wm.sync()
    #expect(h.wm.parked.isEmpty)
    #expect(h.wm.records[s]?.stage == .managed)
    #expect(h.dump == "A{>1:H[Spotify*] 2:H[term]}")

    h.wait(0.3)
    #expect(h.wm.unhidingPIDs[spotify] == nil)
    #expect(h.desktop.apps[spotify]?.hidden == false)
    #expect(h.desktop.keyWindow == s)
    h.expectSound()
}

@Test func failedSetHiddenFallsBackToCornerParking() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let spotify = h.desktop.launch("Spotify")
    let s = h.desktop.open(spotify, "Spotify")
    h.start()
    let shown = h.desktop.frame(of: s)

    h.desktop.refuseHidePIDs.insert(spotify)
    h.show("2")
    h.wait(0.5)
    #expect(!h.wm.ringHiddenPIDs.contains(spotify))
    #expect(h.desktop.apps[spotify]?.hidden == false)
    #expect(h.wm.cornerParked == [s])
    #expect(h.desktop.frame(of: s).origin == CGPoint(x: 1439, y: 899))

    h.show("1")
    h.wait(0.5)
    #expect(h.desktop.frame(of: s) == shown)
    h.expectSound()
}

@Test func reopeningAfterCrashWithSavedHiddenPIDsKeepsRingHiddenAppInTree() throws {
    let crashed = Harness(config: "default_border none\n")
    crashed.desktop.capabilities = refusesSpaceCalls
    let spotify = crashed.desktop.launch("Spotify")
    let terminal = crashed.desktop.launch("Ghostty")
    let s = crashed.desktop.open(spotify, "Spotify")
    crashed.start()
    let shown = crashed.desktop.frame(of: s)

    crashed.show("2")
    _ = crashed.desktop.open(terminal, "term")
    crashed.wait(1)
    #expect(crashed.wm.ringHiddenPIDs.contains(spotify))
    let saved = try crashed.saved()
    crashed.wm.stop()
    crashed.desktop.hide(spotify)
    crashed.wait(0.1)

    let reopened = Harness(continuing: crashed, config: "default_border none\n")
    reopened.wm.start(restored: try reopened.restored(saved))
    reopened.wait(1)
    #expect(reopened.wm.parked.isEmpty)
    #expect(reopened.wm.ringHiddenPIDs.contains(spotify))
    #expect(reopened.wm.tree.con(window: s) != nil)

    reopened.show("1")
    reopened.wait(0.5)
    #expect(!reopened.wm.ringHiddenPIDs.contains(spotify))
    #expect(reopened.desktop.apps[spotify]?.hidden == false)
    #expect(reopened.desktop.frame(of: s) == shown)

    var object = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
    object.removeValue(forKey: "hiddenPIDs")
    let legacyData = try JSONSerialization.data(withJSONObject: object)
    let legacyRestored = try reopened.restored(legacyData)
    #expect(legacyRestored.hiddenPIDs.isEmpty)
}

@Test func appWithVisiblePiPWindowAtFloatingUtilityLevelIsNotAppHidden() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let browser = h.desktop.launch("Zen")
    let main = h.desktop.open(browser, "main")
    _ = h.desktop.open(browser, "pip", frame: CGRect(x: 900, y: 500, width: 320, height: 180)) {
        $0.level = 20
        $0.isDocument = false
    }
    h.start()

    h.show("2")
    h.wait(1)
    #expect(!h.wm.ringHiddenPIDs.contains(browser))
    #expect(h.desktop.apps[browser]?.hidden == false)
    #expect(h.wm.cornerParked == [main])
    h.expectSound()
}

@Test func appUnhiddenBeforeSkyLightClearsHiddenKeepsSplitAndFocus() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let chrome = h.desktop.launch("Chrome")
    let roblox = h.desktop.launch("Roblox")
    let spotify = h.desktop.launch("Spotify")
    let chromeWin = h.desktop.open(chrome, "Chrome")
    let robloxWin = h.desktop.open(roblox, "Roblox")
    h.start()
    h.desktop.click(robloxWin)
    h.wait(0.5)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.desktop.frame(of: robloxWin).width == 720)
    #expect(h.wm.tree.focused.window?.id == robloxWin)

    h.show("3")
    _ = h.desktop.open(spotify, "Spotify")
    h.wait(1)
    #expect(h.wm.ringHiddenPIDs.contains(chrome))
    #expect(h.wm.ringHiddenPIDs.contains(roblox))

    h.desktop.unhideDelay = 0.2
    h.show("1")
    #expect(h.wm.unhidingPIDs[roblox] != nil)
    #expect(h.desktop.apps[roblox]?.hidden == true)

    let restacksBeforeChromeUnhide = h.overlays.restacks
    h.wm.appUnhidden(chrome)
    h.settle()
    #expect(h.overlays.restacks > restacksBeforeChromeUnhide)

    h.wm.appUnhidden(roblox)
    h.wm.sync()
    #expect(h.wm.unhidingPIDs[roblox] != nil)
    #expect(h.wm.records[robloxWin]?.stage == .managed)
    #expect(h.wm.parked.isEmpty)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.desktop.frame(of: robloxWin).width == 720)
    #expect(h.wm.tree.focused.window?.id == robloxWin)

    h.wait(0.3)
    #expect(h.wm.unhidingPIDs[roblox] == nil)
    #expect(h.wm.unhidingPIDs[chrome] == nil)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.desktop.frame(of: robloxWin).width == 720)
    #expect(h.desktop.keyWindow == robloxWin)
    h.expectSound()
}

@Test func auxiliaryOrderedOutWindowDoesNotClearUnhideGraceEarly() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let chrome = h.desktop.launch("Chrome")
    let roblox = h.desktop.launch("Roblox")
    let spotify = h.desktop.launch("Spotify")
    let chromeWin = h.desktop.open(chrome, "Chrome")
    let robloxWin = h.desktop.open(roblox, "Roblox")
    _ = h.desktop.open(roblox, "Aux", inBackground: true) {
        $0.orderedIn = false
        $0.isAppHiddenOverride = false
    }
    h.start()
    h.desktop.click(robloxWin)
    h.wait(0.5)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.desktop.frame(of: robloxWin).width == 720)

    h.show("3")
    _ = h.desktop.open(spotify, "Spotify")
    h.wait(1)
    #expect(h.wm.ringHiddenPIDs.contains(roblox))

    h.desktop.unhideDelay = 0.3
    h.show("1")
    h.wait(0.2)
    h.wm.sync()
    #expect(h.wm.unhidingPIDs[roblox] != nil)
    #expect(h.wm.records[robloxWin]?.stage == .managed)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.desktop.frame(of: robloxWin).width == 720)
    #expect(h.wm.tree.focused.window?.id == robloxWin)

    h.wait(0.2)
    #expect(h.wm.unhidingPIDs[roblox] == nil)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.desktop.frame(of: robloxWin).width == 720)
    #expect(h.desktop.keyWindow == robloxWin)
    h.expectSound()
}

@Test func transitionalUnhideWithoutVisibilityDoesNotDepartSplitWindow() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let chrome = h.desktop.launch("Chrome")
    let roblox = h.desktop.launch("Roblox")
    let spotify = h.desktop.launch("Spotify")
    let chromeWin = h.desktop.open(chrome, "Chrome")
    let robloxWin = h.desktop.open(roblox, "Roblox")
    h.start()
    h.desktop.click(robloxWin)
    h.wait(0.5)

    h.show("3")
    _ = h.desktop.open(spotify, "Spotify")
    h.wait(1)

    h.desktop.unhideDelay = 0.4
    h.show("1")
    h.desktop.setWindowOrderedIn(robloxWin, false)
    h.desktop.setWindowAppHidden(robloxWin, false)
    h.wait(0.2)
    h.wm.sync()
    #expect(h.wm.unhidingPIDs[roblox] != nil)
    #expect(h.wm.records[robloxWin]?.stage == .managed)
    #expect(h.wm.tree.con(window: robloxWin) != nil)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.desktop.frame(of: robloxWin).width == 720)
    #expect(h.wm.tree.focused.window?.id == robloxWin)

    h.desktop.setWindowSpace(robloxWin, 0)
    h.wm.sync()
    #expect(h.wm.records[robloxWin]?.stage == .managed)
    #expect(h.wm.tree.con(window: robloxWin) != nil)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.wm.tree.focused.window?.id == robloxWin)

    h.desktop.setWindowSpace(robloxWin, 1)
    h.desktop.setWindowOrderedIn(robloxWin, true)
    h.desktop.setWindowAppHidden(robloxWin, nil)
    h.wait(0.3)
    #expect(h.wm.unhidingPIDs[roblox] == nil)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.desktop.frame(of: robloxWin).width == 720)
    #expect(h.desktop.keyWindow == robloxWin)
    h.expectSound()
}

@Test func quickSwitchBackHoldsUnhideGraceUntilEarliestClear() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let chrome = h.desktop.launch("Chrome")
    let roblox = h.desktop.launch("Roblox")
    let spotify = h.desktop.launch("Spotify")
    let chromeWin = h.desktop.open(chrome, "Chrome")
    let robloxWin = h.desktop.open(roblox, "Roblox")
    h.start()
    h.show("3")
    _ = h.desktop.open(spotify, "Spotify")
    h.wait(0.5)
    h.show("1")
    h.desktop.click(robloxWin)
    h.wait(0.5)

    h.desktop.hideDelay = 0.05
    h.desktop.unhideDelay = 0.2
    h.show("3")
    #expect(h.desktop.apps[roblox]?.hidden == false)

    h.show("1")
    h.wm.sync()
    #expect(h.wm.unhidingPIDs[roblox] != nil)

    h.wait(0.06)
    #expect(h.desktop.apps[roblox]?.hidden == true)
    #expect(h.wm.records[robloxWin]?.stage == .managed)
    #expect(h.wm.parked.isEmpty)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.desktop.frame(of: robloxWin).width == 720)
    #expect(h.wm.tree.focused.window?.id == robloxWin)

    h.wait(0.2)
    #expect(h.wm.unhidingPIDs[roblox] == nil)
    #expect(h.desktop.apps[roblox]?.hidden == false)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.desktop.frame(of: robloxWin).width == 720)
    #expect(h.desktop.keyWindow == robloxWin)
    h.expectSound()
}

@Test func deferredFrontAppHidesWhenFocusSettlesWithoutHeartbeat() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let chrome = h.desktop.launch("Chrome")
    let roblox = h.desktop.launch("Roblox")
    let spotify = h.desktop.launch("Spotify")
    _ = h.desktop.open(chrome, "Chrome")
    let robloxWin = h.desktop.open(roblox, "Roblox")
    h.start()
    h.desktop.click(robloxWin)
    h.wait(0.5)

    h.show("3")
    _ = h.desktop.open(spotify, "Spotify")
    h.wait(1)
    #expect(h.desktop.frontPID == spotify)

    h.desktop.clearLog()
    h.desktop.focusDelay = 0.05
    h.show("1")
    #expect(h.wm.deferredHidePIDs.contains(spotify))
    #expect(!h.wm.ringHiddenPIDs.contains(spotify))
    #expect(h.desktop.apps[spotify]?.hidden == false)
    let focusIndex = h.desktop.log.firstIndex { $0.hasPrefix("focus") && $0.contains("\(robloxWin)") }
    let unhideIndex = h.desktop.log.firstIndex(of: "unhide app \(roblox)")
    #expect(focusIndex != nil)
    #expect(unhideIndex != nil)
    if let focusIndex, let unhideIndex {
        #expect(unhideIndex < focusIndex)
    }
    #expect(!h.desktop.log.contains("hide app \(spotify)"))

    h.wait(0.1)
    #expect(h.wm.deferredHidePIDs.isEmpty)
    #expect(h.wm.ringHiddenPIDs.contains(spotify))
    #expect(h.desktop.apps[spotify]?.hidden == true)
    #expect(h.desktop.keyWindow == robloxWin)
    h.expectSound()
}

@Test func minimumWidthWindowKeepsStrictSplitClampsOriginAndRaisesOnFocus() {
    let displays = [
        FakeDesktop.Display(key: "A", frame: CGRect(x: 0, y: 0, width: 1512, height: 982), spaces: [SpaceEntry(id: 1)], shown: 1),
    ]
    let h = Harness(config: "default_border pixel 4\ngaps inner 8\n", displays: displays)
    h.desktop.capabilities = refusesSpaceCalls
    let chrome = h.desktop.launch("Chrome")
    let roblox = h.desktop.launch("Roblox")
    let spotify = h.desktop.launch("Spotify")
    let chromeWin = h.desktop.open(chrome, "Chrome")
    let robloxWin = h.desktop.open(roblox, "Roblox") { $0.minSize = CGSize(width: 800, height: 400) }
    h.start()

    let chromeFrame = h.desktop.frame(of: chromeWin)
    let robloxFrame = h.desktop.frame(of: robloxWin)
    #expect(chromeFrame.width == 736)
    #expect(robloxFrame.width == 800)
    #expect(robloxFrame.minX == 712)
    #expect(robloxFrame.maxX == 1512)
    #expect(h.wm.ledger.requested(robloxWin)?.minX == 712)

    h.show("2")
    _ = h.desktop.open(spotify, "Spotify")
    h.wait(0.5)
    #expect(h.wm.ringHiddenPIDs.contains(chrome))
    #expect(h.wm.ringHiddenPIDs.contains(roblox))

    h.desktop.clearLog()
    h.show("1")
    h.wait(0.5)
    #expect(h.desktop.frame(of: chromeWin) == chromeFrame)
    #expect(h.desktop.frame(of: robloxWin) == robloxFrame)
    #expect(!h.desktop.log.contains { $0.hasPrefix("frame \(robloxWin)") })
    #expect(!h.desktop.log.contains { $0.hasPrefix("frame \(chromeWin)") })

    h.desktop.clearLog()
    h.run("focus left")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == chromeWin)
    #expect(h.desktop.log.contains("raise \(chromeWin)"))
    h.desktop.clearLog()
    h.run("focus right")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == robloxWin)
    #expect(h.desktop.log.contains("raise \(robloxWin)"))
    h.expectSound()
}

@Test func twoMinimumWidthWindowsClampRightOriginToPreventUnhidePingPong() {
    let displays = [
        FakeDesktop.Display(key: "A", frame: CGRect(x: 0, y: 0, width: 1512, height: 982), spaces: [SpaceEntry(id: 1)], shown: 1),
    ]
    let h = Harness(config: "default_border pixel 4\ngaps inner 8\n", displays: displays)
    h.desktop.capabilities = refusesSpaceCalls
    let spotify = h.desktop.launch("Spotify")
    let roblox = h.desktop.launch("Roblox")
    let ghostty = h.desktop.launch("Ghostty")
    let spotifyWin = h.desktop.open(spotify, "Spotify") { $0.minSize = CGSize(width: 800, height: 400) }
    let robloxWin = h.desktop.open(roblox, "Roblox") { $0.minSize = CGSize(width: 800, height: 400) }
    h.start()

    let spotifyFrame = h.desktop.frame(of: spotifyWin)
    let robloxFrame = h.desktop.frame(of: robloxWin)
    #expect(spotifyFrame.width == 800)
    #expect(robloxFrame.width == 800)
    #expect(robloxFrame.minX == 712)
    #expect(robloxFrame.maxX == 1512)
    #expect(h.wm.ledger.requested(robloxWin)?.minX == 712)

    h.show("2")
    _ = h.desktop.open(ghostty, "Ghostty")
    h.wait(0.5)
    #expect(h.wm.ringHiddenPIDs.contains(spotify))
    #expect(h.wm.ringHiddenPIDs.contains(roblox))

    h.desktop.clearLog()
    h.show("1")
    h.wait(0.5)
    #expect(h.desktop.frame(of: spotifyWin) == spotifyFrame)
    #expect(h.desktop.frame(of: robloxWin) == robloxFrame)
    #expect(!h.desktop.log.contains { $0.hasPrefix("frame \(robloxWin)") })

    h.desktop.clearLog()
    h.run("focus left")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == spotifyWin)
    #expect(h.desktop.log.contains("raise \(spotifyWin)"))
    h.desktop.clearLog()
    h.run("focus right")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == robloxWin)
    #expect(h.desktop.log.contains("raise \(robloxWin)"))
    h.expectSound()
}

@Test func unhidingWindowDoesNotDrawBorderUntilVisible() {
    let h = Harness(config: "default_border pixel 4\n")
    h.desktop.capabilities = refusesSpaceCalls
    let roblox = h.desktop.launch("Roblox")
    let discord = h.desktop.launch("Discord")
    let robloxWin = h.desktop.open(roblox, "Roblox")
    h.start()
    #expect(h.overlays.borders.contains { $0.window == robloxWin })

    h.show("2")
    _ = h.desktop.open(discord, "Discord")
    h.wait(0.5)
    #expect(h.wm.ringHiddenPIDs.contains(roblox))
    #expect(!h.overlays.borders.contains { $0.window == robloxWin })

    h.desktop.unhideDelay = 0.8
    h.show("1")
    #expect(h.wm.unhidingPIDs[roblox] != nil)
    #expect(h.desktop.facts(robloxWin)?.isAppHidden == true)
    #expect(h.desktop.facts(robloxWin)?.isVisible == false)
    #expect(!h.overlays.borders.contains { $0.window == robloxWin })

    h.wait(0.3)
    h.wm.sync()
    #expect(!h.overlays.borders.contains { $0.window == robloxWin })

    h.wait(0.6)
    #expect(h.wm.unhidingPIDs[roblox] == nil)
    #expect(h.desktop.facts(robloxWin)?.isAppHidden == false)
    #expect(h.desktop.facts(robloxWin)?.isVisible == true)
    #expect(h.overlays.borders.contains { $0.window == robloxWin })
    h.expectSound()
}

@Test func hideServiceFallbackDuringUnhideDoesNotBounceWorkspaceBack() {
    let h = Harness(config: "default_border pixel 4\n")
    h.desktop.capabilities = refusesSpaceCalls
    let roblox = h.desktop.launch("Roblox")
    let spotify = h.desktop.launch("Spotify")
    let discord = h.desktop.launch("Discord")
    let chrome = h.desktop.launch("Chrome")
    h.desktop.refuseHidePIDs.insert(chrome)

    _ = h.desktop.open(spotify, "Spotify")
    let robloxWin = h.desktop.open(roblox, "Roblox")
    h.start()
    h.desktop.click(robloxWin)
    h.wait(0.5)
    #expect(h.wm.tree.focused.window?.id == robloxWin)

    h.show("3")
    let chromeWin = h.desktop.open(chrome, "Chrome")
    h.wait(0.5)

    h.show("2")
    _ = h.desktop.open(discord, "Discord")
    h.wait(0.5)
    #expect(h.wm.ringHiddenPIDs.contains(roblox))
    #expect(h.wm.ringHiddenPIDs.contains(spotify))
    #expect(h.wm.cornerParked.contains(chromeWin))

    h.desktop.unhideDelay = 0.8
    h.input.userActedRecently = true
    h.show("1")
    #expect(h.wm.unhidingPIDs[roblox] != nil)

    h.wait(0.3)
    #expect(h.desktop.facts(robloxWin)?.isAppHidden == true)
    h.input.userActedRecently = true
    h.desktop.activatesItself(chrome)
    h.wait(0.1)
    #expect(h.wm.tree.focusedWorkspace?.name == "1")
    #expect(h.wm.tree.focused.window?.id == robloxWin)

    h.wait(0.6)
    #expect(h.wm.unhidingPIDs[roblox] == nil)
    #expect(h.wm.tree.focusedWorkspace?.name == "1")
    #expect(h.desktop.apps[roblox]?.hidden == false)
    #expect(h.desktop.keyWindow == robloxWin)
    h.expectSound()
}

@Test func frameWriteCompletingWhileAppIsHiddenOrUnhidingDoesNotPoisonWindowMinSizes() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let chrome = h.desktop.launch("Chrome")
    let discord = h.desktop.launch("Discord")
    let ghostty = h.desktop.launch("Ghostty")
    let chromeWin = h.desktop.open(chrome, "Chrome")
    h.start()
    let fullFrame = h.desktop.frame(of: chromeWin)
    #expect(fullFrame.width == 1440)

    h.show("2")
    _ = h.desktop.open(discord, "Discord")
    h.wait(0.5)
    #expect(h.wm.ringHiddenPIDs.contains(chrome))

    h.desktop.unhideDelay = 0.4
    h.desktop.accessibility.setFrameOverride = { id, _ in
        id == chromeWin ? h.desktop.frame(of: chromeWin) : nil
    }
    h.show("1")
    #expect(h.wm.unhidingPIDs[chrome] != nil)
    #expect(h.desktop.facts(chromeWin)?.isAppHidden == true)

    let termWin = h.desktop.open(ghostty, "Ghostty")
    h.wait(0.1)
    #expect(h.wm.unhidingPIDs[chrome] != nil)
    #expect(h.wm.windowMinSizes[chromeWin] == nil)

    h.desktop.setWindowAppHidden(chromeWin, false)
    h.wm.ledger.invalidate(chromeWin)
    h.wm.scheduleCommit()
    h.wait(0.05)
    #expect(h.wm.unhidingPIDs[chrome] != nil)
    #expect(h.desktop.facts(chromeWin)?.isVisible == true)
    #expect(h.wm.windowMinSizes[chromeWin] == nil)

    h.desktop.setWindowAppHidden(chromeWin, nil)
    h.desktop.accessibility.setFrameOverride = nil
    h.wait(0.4)
    #expect(h.wm.unhidingPIDs[chrome] == nil)
    h.wm.ledger.invalidate(chromeWin)
    h.wm.scheduleCommit()
    h.wait(0.1)
    #expect(h.wm.windowMinSizes[chromeWin] == nil)
    #expect(h.desktop.frame(of: chromeWin).width == 720)
    #expect(h.desktop.frame(of: termWin).width == 720)
    h.expectSound()
}

@Test func silentlyIgnoredHideFallsBackToCornerParkingAfterVerificationWindow() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let stubborn = h.desktop.launch("Stubborn")
    let s = h.desktop.open(stubborn, "Stubborn")
    h.start()
    let shown = h.desktop.frame(of: s)

    h.desktop.ignoreHidePIDs.insert(stubborn)
    h.show("2")
    h.wait(0.2)
    #expect(h.wm.ringHiddenPIDs.contains(stubborn))
    #expect(h.desktop.apps[stubborn]?.hidden == false)

    h.wait(0.6)
    #expect(!h.wm.ringHiddenPIDs.contains(stubborn))
    #expect(h.wm.hideRefusedPIDs.contains(stubborn))
    #expect(h.wm.cornerParked == [s])
    #expect(h.desktop.frame(of: s).origin == CGPoint(x: 1439, y: 899))

    h.desktop.clearLog()
    h.wm.scheduleCommit()
    h.wait(0.2)
    #expect(!h.desktop.log.contains("hide app \(stubborn)"))

    h.desktop.ignoreHidePIDs.remove(stubborn)
    h.show("1")
    h.wait(0.5)
    #expect(!h.wm.hideRefusedPIDs.contains(stubborn))
    #expect(h.desktop.frame(of: s) == shown)

    h.show("2")
    h.wait(0.5)
    #expect(h.wm.ringHiddenPIDs.contains(stubborn))
    #expect(h.desktop.apps[stubborn]?.hidden == true)
    #expect(h.wm.cornerParked.isEmpty)
    h.expectSound()
}

@Test func cmdTabToRingHiddenAppWithSlowUnhideAndNilKeyWindowFollowsSwitch() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let spotify = h.desktop.launch("Spotify")
    let terminal = h.desktop.launch("Ghostty")
    let s = h.desktop.open(spotify, "Spotify")
    h.start()

    h.show("2")
    _ = h.desktop.open(terminal, "term")
    h.wait(1)
    #expect(h.wm.ringHiddenPIDs.contains(spotify))
    #expect(h.desktop.apps[spotify]?.hidden == true)

    h.input.userActedRecently = true
    h.desktop.unhideDelay = 0.8
    h.desktop.activateWhileUnhiding(spotify, unhideAfter: 0.8)
    h.wait(0.1)
    h.input.userActedRecently = false
    h.wait(0.4)
    #expect(!h.wm.ringHiddenPIDs.contains(spotify))
    #expect(h.desktop.frontPID == spotify)

    h.wait(0.6)
    #expect(h.wm.tree.focusedWorkspace?.name == "1")
    #expect(h.wm.tree.focused.window?.id == s)
    #expect(h.desktop.apps[spotify]?.hidden == false)
    #expect(h.desktop.keyWindow == s)
    #expect(h.desktop.apps[terminal]?.hidden == true)
    h.expectSound()
}

@Test func backgroundSelfActivationOfRingHiddenAppWithSlowUnhideMarksUrgentInsteadOfSwitching() {
    let h = Harness(config: "default_border none\n")
    h.desktop.capabilities = refusesSpaceCalls
    let spotify = h.desktop.launch("Spotify")
    let terminal = h.desktop.launch("Ghostty")
    let s = h.desktop.open(spotify, "Spotify")
    h.start()

    h.show("2")
    let t = h.desktop.open(terminal, "term")
    h.wait(1)
    #expect(h.wm.ringHiddenPIDs.contains(spotify))

    h.input.userActedRecently = false
    h.desktop.unhideDelay = 0.4
    h.desktop.activateWhileUnhiding(spotify, unhideAfter: 0.4)
    h.wait(1.0)

    #expect(h.wm.tree.focusedWorkspace?.name == "2")
    #expect(h.wm.tree.focused.window?.id == t)
    #expect(h.con(s).urgent)
    #expect(h.desktop.keyWindow == t)
    #expect(h.desktop.apps[spotify]?.hidden == true)
    h.expectSound()
}

@Test func unpluggedExternalDisplayInCornerModeKeepsWorkspacesReachableAndReparksSplitWindows() {
    let laptop = FakeDesktop.Display(key: "Built-in", frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
                                     spaces: [SpaceEntry(id: 1)], shown: 1)
    let external = FakeDesktop.Display(key: "DELL", frame: CGRect(x: 1470, y: 0, width: 2560, height: 1440),
                                       spaces: [SpaceEntry(id: 2)], shown: 2)
    let h = Harness(config: """
        default_border none
        workspace_scope output
        bindsym Mod1+1 workspace number 1
        bindsym Mod1+2 workspace number 2
        bindsym Mod1+Shift+2 move container to workspace number 2
        """, displays: [laptop, external])
    h.desktop.capabilities = refusesSpaceCalls

    let ghostty = h.desktop.launch("Ghostty")
    let g1 = h.desktop.open(ghostty, "g1", display: 0)
    let g2 = h.desktop.open(ghostty, "g2", display: 1)
    let zen = h.desktop.open(h.desktop.launch("Zen"), "zen", display: 1)
    let notesApp = h.desktop.launch("Notes")
    let notes = h.desktop.open(notesApp, "notes", display: 1)
    h.start()

    h.run("[title=\"g2\"] move container to workspace number 2")
    h.run("[title=\"zen\"] move container to workspace number 2")
    h.run("[title=\"notes\"] move container to workspace number 2")
    h.desktop.hide(notesApp)
    h.wait(1)
    #expect(h.wm.cornerParked.contains(g2))
    #expect(h.desktop.frame(of: g2).minX >= 1470)

    var laptopAlone = laptop
    laptopAlone.spaces = laptop.spaces + external.spaces
    h.desktop.setDisplays([laptopAlone])
    h.wm.displaysChanged()
    h.wait(2)
    h.desktop.unhide(notesApp)
    h.wait(2)

    #expect(h.tree.workspaces.map(\.name) == ["1", "2"])
    #expect(h.wm.hasWindowsOnOtherDesktops)
    #expect(h.wm.cornerParked.contains(g2))
    #expect(h.desktop.frame(of: g2).origin == CGPoint(x: 1469, y: 955))

    h.desktop.removeSpace(2)
    h.wait(1)
    #expect(!h.wm.hasWindowsOnOtherDesktops)

    h.press("Mod1+1")
    h.wait(1)
    #expect(h.wm.cornerParked.contains(g2))
    #expect(h.desktop.frame(of: g2).origin == CGPoint(x: 1469, y: 955))
    #expect(laptop.frame.contains(h.desktop.frame(of: g1)))

    h.press("Mod1+2")
    h.wait(1)
    #expect(!h.wm.cornerParked.contains(g2))
    #expect(laptop.frame.contains(h.desktop.frame(of: g2)))
    #expect(laptop.frame.contains(h.desktop.frame(of: zen)))
    #expect(laptop.frame.contains(h.desktop.frame(of: notes)))
    h.expectSound()
}
