import CoreGraphics
import Foundation
import RingPolicy
import Testing
@testable import RingApp

private let refusesSpaceCalls = ServerCapabilities(moveToSpace: false, createSpace: false, destroySpace: false, stages: false)

@Test(arguments: ["auto", "stage", "space"])
func workspacesParkAtTheCornerWhereMacOSRefusesSpaceCalls(hideMethod: String) {
    let h = Harness(config: "default_border none\nhide_method \(hideMethod)\n")
    h.desktop.capabilities = refusesSpaceCalls
    let window = h.desktop.open(h.desktop.launch("Ghostty"), "a")
    h.start()
    let shown = h.desktop.frame(of: window)

    h.show("2")
    h.wait(1)
    #expect(h.desktop.frame(of: window).origin == CGPoint(x: 1439, y: 899))

    h.show("1")
    h.wait(1)
    #expect(h.desktop.frame(of: window) == shown)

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
    let shownTiled = crashed.desktop.frame(of: tiled)
    crashed.show("2")
    crashed.wait(1)
    #expect(crashed.desktop.frame(of: tiled).origin == CGPoint(x: 1439, y: 899))
    #expect(crashed.desktop.frame(of: floating).origin == CGPoint(x: 1439, y: 899))
    crashed.wm.stop()

    let reopened = Harness(continuing: crashed, config: "default_border none\n")
    reopened.start()
    reopened.wait(1)
    #expect(reopened.desktop.frame(of: tiled) == shownTiled)
    let rescuedFloating = reopened.desktop.frame(of: floating)
    #expect(reopened.desktop.displays[0].frame.contains(rescuedFloating))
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
    let a = h.desktop.open(app, "a")
    h.start()
    let alone = h.desktop.frame(of: a)

    h.wm.isPausedForPermission = true
    let b = h.desktop.open(app, "b", frame: CGRect(x: 50, y: 50, width: 400, height: 300))
    h.wait(1)
    #expect(h.desktop.frame(of: a) == alone)
    #expect(h.desktop.frame(of: b) == CGRect(x: 50, y: 50, width: 400, height: 300))

    h.wm.isPausedForPermission = false
    h.wait(1)
    #expect(h.desktop.frame(of: a).width < alone.width)
}

@Test func onlyOrdinaryDesktopsCountAsSeveral() {
    let desktop = SpaceEntry(id: 1, kind: .user, uuid: "")
    let fullscreen = SpaceEntry(id: 2, kind: .fullscreen, uuid: "")
    let second = SpaceEntry(id: 3, kind: .user, uuid: "")
    #expect(!DisplaySpaces(display: "a", shown: 1, spaces: [desktop, fullscreen]).hasSeveralDesktops)
    #expect(DisplaySpaces(display: "a", shown: 1, spaces: [desktop, fullscreen, second]).hasSeveralDesktops)
}
