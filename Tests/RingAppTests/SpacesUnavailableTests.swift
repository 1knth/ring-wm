import CoreGraphics
import Testing
@testable import RingApp

@Test(arguments: ["auto", "stage", "space"])
func workspacesParkAtTheCornerWhereMacOSRefusesSpaceCalls(hideMethod: String) {
    let h = Harness(config: "default_border none\nhide_method \(hideMethod)\n")
    h.desktop.capabilities = ServerCapabilities(moveToSpace: false, createSpace: false, destroySpace: false, stages: false)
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
