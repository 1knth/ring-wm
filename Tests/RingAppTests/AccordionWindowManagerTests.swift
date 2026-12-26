import CoreGraphics
import Foundation
import RingLang
import RingPolicy
import RingTree
import Testing
@testable import RingApp

private let accordionPlain = "default_border none\naccordion_padding 30\n"

private let noSpaceCapabilities = ServerCapabilities(
    moveToSpace: false,
    createSpace: false,
    destroySpace: false,
    focus: true,
    stages: false
)

@Test func accordionRaisesFocusedWindowOnToggleKeyboardFlipAndWorkspaceSwitch() {
    let h = Harness(config: accordionPlain)
    let appA = h.desktop.launch("Safari")
    let appB = h.desktop.launch("Terminal")
    let appC = h.desktop.launch("Notes")
    let a = h.desktop.open(appA, "a")
    let b = h.desktop.open(appB, "b")
    h.start()

    h.run("focus left")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)

    h.desktop.clearLog()
    h.run("layout toggle accordion split")
    h.wait(0.5)
    #expect(h.dump == "A{>1:H[A[a* b]]}")
    #expect(h.desktop.log.contains("raise \(a)"))
    #expect(h.desktop.frame(of: a) == CGRect(x: 0, y: 0, width: 1410, height: 900))
    #expect(h.desktop.frame(of: b) == CGRect(x: 30, y: 0, width: 1410, height: 900))

    h.desktop.clearLog()
    h.run("focus right")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == b)
    #expect(h.desktop.log.contains("focus+raise \(b)"))
    #expect(h.desktop.log.contains("raise \(b)"))
    #expect(!h.desktop.log.contains { $0.hasPrefix("frame \(a) ") || $0.hasPrefix("frame \(b) ") })

    h.desktop.clearLog()
    h.run("focus left")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    #expect(h.desktop.log.contains("focus+raise \(a)"))
    #expect(h.desktop.log.contains("raise \(a)"))
    #expect(!h.desktop.log.contains { $0.hasPrefix("frame \(a) ") || $0.hasPrefix("frame \(b) ") })

    h.show("2")
    let c = h.desktop.open(appC, "c")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == c)

    h.desktop.clearLog()
    h.show("1")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    #expect(h.desktop.log.contains("focus+raise \(a)"))
    #expect(h.desktop.log.contains("raise \(a)"))
    h.expectSound()
}

@Test func accordionClickPeekingStripRaisesClickedWindowAndUpdatesNeighbors() {
    let h = Harness(config: accordionPlain)
    let appA = h.desktop.launch("Safari")
    let appB = h.desktop.launch("Terminal")
    let appC = h.desktop.launch("Notes")
    let a = h.desktop.open(appA, "a")
    let b = h.desktop.open(appB, "b")
    let c = h.desktop.open(appC, "c")
    h.start()

    h.run("layout accordion")
    h.run("focus left")
    h.run("focus left")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    #expect(Set(h.desktop.onScreen()) == Set([a, b]))

    h.desktop.clearLog()
    h.desktop.click(b)
    h.wait(0.5)
    #expect(h.tree.focused.window?.id == b)
    #expect(Set(h.desktop.onScreen()) == Set([a, b, c]))
    #expect(h.desktop.frame(of: a) == CGRect(x: 0, y: 0, width: 1410, height: 900))
    #expect(h.desktop.frame(of: b) == CGRect(x: 30, y: 0, width: 1380, height: 900))
    #expect(h.desktop.frame(of: c) == CGRect(x: 30, y: 0, width: 1410, height: 900))
    #expect(h.desktop.log.contains("raise \(b)"))
    h.expectSound()
}

@Test func accordionWorkspaceSwitchInAppHideModeRaisesFocusedAboveLateUnhidingSibling() {
    let h = Harness(config: accordionPlain)
    h.desktop.capabilities = noSpaceCapabilities
    let appA = h.desktop.launch("Safari")
    let appB = h.desktop.launch("Terminal")
    let appC = h.desktop.launch("Notes")
    let a = h.desktop.open(appA, "a")
    _ = h.desktop.open(appB, "b")
    h.start()

    h.run("layout accordion")
    h.run("focus left")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)

    h.show("2")
    _ = h.desktop.open(appC, "c")
    h.wait(0.5)
    #expect(h.wm.ringHiddenPIDs.contains(appA))
    #expect(h.wm.ringHiddenPIDs.contains(appB))

    h.desktop.clearLog()
    h.show("1")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    #expect(h.desktop.log.contains("raise \(a)"))

    h.desktop.clearLog()
    h.wm.appUnhidden(appB)
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    #expect(h.desktop.log.contains("raise \(a)"))
    h.expectSound()
}
