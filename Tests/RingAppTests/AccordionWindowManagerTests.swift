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
    #expect(h.desktop.log.contains("focus+raise \(a)"))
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
    #expect(h.desktop.log.contains("focus+raise \(a)"))
    #expect(h.desktop.log.contains("raise \(a)"))

    h.desktop.clearLog()
    h.wm.appUnhidden(appB)
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a)
    #expect(h.desktop.log.contains("focus+raise \(a)"))
    #expect(h.desktop.log.contains("raise \(a)"))
    h.expectSound()
}

@Test func accordionNestedSplitRaisesSiblingBeforeFocusedWindow() throws {
    let h = Harness(config: accordionPlain)
    let appA1 = h.desktop.launch("Safari")
    let appA2 = h.desktop.launch("Ghostty")
    let appB = h.desktop.launch("Terminal")
    let appC = h.desktop.launch("Notes")
    let a1 = h.desktop.open(appA1, "a1")
    let b = h.desktop.open(appB, "b")
    h.start()

    h.run("layout accordion")
    h.run("focus left")
    h.run("split v")
    let a2 = h.desktop.open(appA2, "a2")
    h.wait(0.5)
    h.run("focus up")
    h.wait(0.5)
    #expect(h.dump == "A{>1:H[A[V[a1* a2] b]]}")

    h.run("focus right")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == b)
    #expect(h.desktop.onScreen().first == b)

    h.desktop.clearLog()
    h.run("focus left")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a1)
    #expect(h.desktop.onScreen() == [a1, a2, b])
    let a2Focus = try #require(h.desktop.log.firstIndex(of: "focus+raise \(a2)"))
    let a2Raise = try #require(h.desktop.log.firstIndex(of: "raise \(a2)"))
    let a1Focus = try #require(h.desktop.log.lastIndex(of: "focus+raise \(a1)"))
    let a1Raise = try #require(h.desktop.log.lastIndex(of: "raise \(a1)"))
    #expect(a2Focus < a1Focus)
    #expect(a2Raise < a1Focus)
    #expect(a1Focus < a1Raise)
    #expect(h.desktop.log.last { $0.hasPrefix("focus+raise ") } == "focus+raise \(a1)")

    h.desktop.clearLog()
    h.desktop.setTitle(a1, "a1-renamed")
    h.wait(0.5)
    #expect(!h.desktop.log.contains { $0.hasPrefix("focus+raise ") || $0.hasPrefix("raise ") })

    h.show("2")
    let c = h.desktop.open(appC, "c")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == c)

    h.desktop.clearLog()
    h.show("1")
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a1)
    #expect(h.desktop.onScreen() == [a1, a2, b])
    let wsA2Focus = try #require(h.desktop.log.firstIndex(of: "focus+raise \(a2)"))
    let wsA1Focus = try #require(h.desktop.log.lastIndex(of: "focus+raise \(a1)"))
    #expect(wsA2Focus < wsA1Focus)
    h.expectSound()
}

@Test func accordionNestedSplitInAppHideModeRaisesSiblingAboveLateUnhidingNeighbor() throws {
    let h = Harness(config: accordionPlain)
    h.desktop.capabilities = noSpaceCapabilities
    let appA1 = h.desktop.launch("Safari")
    let appA2 = h.desktop.launch("Ghostty")
    let appB = h.desktop.launch("Terminal")
    let a1 = h.desktop.open(appA1, "a1")
    _ = h.desktop.open(appB, "b")
    h.start()

    h.run("layout accordion")
    h.run("focus left")
    h.run("split v")
    let a2 = h.desktop.open(appA2, "a2")
    h.wait(0.5)
    h.run("focus up")
    h.wait(0.5)
    #expect(h.dump == "A{>1:H[A[V[a1* a2] b]]}")

    h.desktop.clearLog()
    h.wm.appUnhidden(appB)
    h.wait(0.5)
    #expect(h.desktop.keyWindow == a1)
    let a2Focus = try #require(h.desktop.log.firstIndex(of: "focus+raise \(a2)"))
    let a1Focus = try #require(h.desktop.log.lastIndex(of: "focus+raise \(a1)"))
    #expect(a2Focus < a1Focus)
    #expect(h.desktop.log.contains("raise \(a2)"))
    #expect(h.desktop.log.contains("raise \(a1)"))
    h.expectSound()
}

@Test func accordionClickPeekingWindowWhileFocusCheckScheduledRaisesClickedWindowAndSiblings() throws {
    let h = Harness(config: accordionPlain)
    let appA = h.desktop.launch("Safari")
    let appB1 = h.desktop.launch("Terminal")
    let appB2 = h.desktop.launch("Ghostty")
    let a = h.desktop.open(appA, "a")
    let b1 = h.desktop.open(appB1, "b1")
    h.start()

    h.run("layout accordion")
    h.run("split v")
    let b2 = h.desktop.open(appB2, "b2")
    h.wait(0.5)
    h.run("focus left")
    h.wait(0.5)
    #expect(h.dump == "A{>1:H[A[a* V[b1 b2]]]}")
    #expect(h.wm.raisedAbove?.window == a)
    #expect(h.desktop.onScreen().first == a)

    h.desktop.clearLog()
    h.desktop.click(b1)
    h.wm.observedFocusFromEvent(front: appB1, window: b1)
    h.wm.scheduleFocusCheck()
    #expect(h.wm.focusCheckScheduled)
    h.wm.commitIfNeeded()
    #expect(h.wm.raisedAbove?.window == a)
    #expect(!h.desktop.log.contains("raise \(b2)"))
    #expect(!h.desktop.log.contains("raise \(b1)"))

    h.wait(0.5)
    #expect(h.tree.focused.window?.id == b1)
    #expect(h.wm.raisedAbove?.window == b1)
    #expect(h.wm.raisedAbove?.siblings == [b2])
    #expect(h.desktop.onScreen() == [b1, b2, a])
    let b2Raise = try #require(h.desktop.log.firstIndex(of: "raise \(b2)"))
    let b1Raise = try #require(h.desktop.log.lastIndex(of: "raise \(b1)"))
    #expect(b2Raise < b1Raise)
    h.expectSound()
}
