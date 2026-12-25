import CoreGraphics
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

@Test func reopeningAfterACrashBringsParkedWindowsBack() {
    let crashed = Harness(config: "default_border none\n")
    crashed.desktop.capabilities = refusesSpaceCalls
    let window = crashed.desktop.open(crashed.desktop.launch("Ghostty"), "a")
    crashed.start()
    let shown = crashed.desktop.frame(of: window)
    crashed.show("2")
    crashed.wait(1)
    #expect(crashed.desktop.frame(of: window) != shown)
    crashed.wm.stop()

    let reopened = Harness(continuing: crashed, config: "default_border none\n")
    reopened.start()
    reopened.wait(1)
    #expect(reopened.desktop.frame(of: window) == shown)
}

@Test func onlyOrdinaryDesktopsCountAsSeveral() {
    let desktop = SpaceEntry(id: 1, kind: .user, uuid: "")
    let fullscreen = SpaceEntry(id: 2, kind: .fullscreen, uuid: "")
    let second = SpaceEntry(id: 3, kind: .user, uuid: "")
    #expect(!DisplaySpaces(display: "a", shown: 1, spaces: [desktop, fullscreen]).hasSeveralDesktops)
    #expect(DisplaySpaces(display: "a", shown: 1, spaces: [desktop, fullscreen, second]).hasSeveralDesktops)
}
