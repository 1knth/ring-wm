import CoreGraphics
import Foundation
import RingModel
import Testing
@testable import RingRender

@Test func accordionSingleWindowAndZeroPaddingBehaveLikeTabbed() {
    let single = Fixture()
    let ws1 = single.singleWorkspace()
    let acc1 = single.container(.accordion, in: ws1)
    let only = single.window("A", in: acc1, border: .none)
    let r1 = single.render()
    #expect(only.rect == rect(0, 0, 1000, 600))
    #expect(r1.isVisible(only))

    let zero = Fixture { $0.accordionPadding = 0 }
    let ws2 = zero.singleWorkspace()
    let acc2 = zero.container(.accordion, in: ws2)
    let a = zero.window("A", in: acc2, border: .none)
    let b = zero.window("B", in: acc2, border: .none)
    zero.focus(a)
    let r2 = zero.render()
    #expect(a.rect == rect(0, 0, 1000, 600))
    #expect(b.rect == rect(0, 0, 1000, 600))
    #expect(r2.isVisible(a))
    #expect(!r2.isVisible(b))
    #expect(r2.placement(of: b.windowID)?.isShownInWorkspace == false)
}

@Test func accordionTwoWindowsKeepFramesStableAcrossFocusFlip() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let acc = fixture.container(.accordion, in: workspace)
    let a = fixture.window("A", in: acc, border: .none)
    let b = fixture.window("B", in: acc, border: .none)

    fixture.focus(a)
    let first = fixture.render()
    #expect(a.rect == rect(0, 0, 970, 600))
    #expect(b.rect == rect(30, 0, 970, 600))
    #expect(first.windows.map(\.isVisible) == [true, true])
    #expect(first.windows.map(\.isShownInWorkspace) == [true, true])
    #expect(first.stacking == [a.windowID, b.windowID])
    #expect(first.window(at: CGPoint(x: 500, y: 300))?.con == a.id)
    #expect(first.window(at: CGPoint(x: 985, y: 300))?.con == b.id)

    fixture.focus(b)
    let second = fixture.render()
    #expect(a.rect == rect(0, 0, 970, 600))
    #expect(b.rect == rect(30, 0, 970, 600))
    #expect(a.windowRect == rect(0, 0, 970, 600))
    #expect(b.windowRect == rect(30, 0, 970, 600))
    #expect(second.windows.map(\.isVisible) == [true, true])
    #expect(second.stacking == [b.windowID, a.windowID])
    #expect(second.window(at: CGPoint(x: 500, y: 300))?.con == b.id)
    #expect(second.window(at: CGPoint(x: 15, y: 300))?.con == a.id)
}

@Test func accordionThreeAndFourWindowsShowAdjacentAndHideNonAdjacent() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let acc = fixture.container(.accordion, in: workspace)
    let a = fixture.window("A", in: acc, border: .none)
    let b = fixture.window("B", in: acc, border: .none)
    let c = fixture.window("C", in: acc, border: .none)
    let d = fixture.window("D", in: acc, border: .none)

    fixture.focus(a)
    let atFirst = fixture.render()
    #expect(a.rect == rect(0, 0, 970, 600))
    #expect(b.rect == rect(30, 0, 970, 600))
    #expect(c.rect == rect(30, 0, 970, 600))
    #expect(d.rect == rect(30, 0, 970, 600))
    #expect(atFirst.windows.map(\.isVisible) == [true, true, false, false])
    #expect(atFirst.windows.map(\.isShownInWorkspace) == [true, true, false, false])

    fixture.focus(b)
    let atSecond = fixture.render()
    #expect(a.rect == rect(0, 0, 970, 600))
    #expect(b.rect == rect(30, 0, 940, 600))
    #expect(c.rect == rect(30, 0, 970, 600))
    #expect(d.rect == rect(30, 0, 970, 600))
    #expect(atSecond.windows.map(\.isVisible) == [true, true, true, false])
    #expect(atSecond.windows.map(\.isShownInWorkspace) == [true, true, true, false])
    #expect(atSecond.window(at: CGPoint(x: 15, y: 300))?.con == a.id)
    #expect(atSecond.window(at: CGPoint(x: 500, y: 300))?.con == b.id)
    #expect(atSecond.window(at: CGPoint(x: 985, y: 300))?.con == c.id)

    fixture.focus(d)
    let atLast = fixture.render()
    #expect(a.rect == rect(0, 0, 970, 600))
    #expect(b.rect == rect(0, 0, 970, 600))
    #expect(c.rect == rect(0, 0, 970, 600))
    #expect(d.rect == rect(30, 0, 970, 600))
    #expect(atLast.windows.map(\.isVisible) == [false, false, true, true])
    #expect(atLast.windows.map(\.isShownInWorkspace) == [false, false, true, true])
}

@Test func accordionClampsPaddingInNarrowContainers() {
    let narrow = Fixture()
    let out1 = narrow.output(frame: rect(0, 0, 120, 400))
    let ws1 = narrow.workspace("1", on: out1)
    let acc1 = narrow.container(.accordion, in: ws1)
    let a = narrow.window("A", in: acc1, border: .none)
    let b = narrow.window("B", in: acc1, border: .none)
    let c = narrow.window("C", in: acc1, border: .none)
    narrow.focus(b)
    let r1 = narrow.render()
    #expect(a.rect == rect(0, 0, 110, 400))
    #expect(b.rect == rect(10, 0, 100, 400))
    #expect(c.rect == rect(10, 0, 110, 400))
    #expect(r1.windows.map(\.isVisible) == [true, true, true])

    let tiny = Fixture()
    let out2 = tiny.output(frame: rect(0, 0, 100, 400))
    let ws2 = tiny.workspace("1", on: out2)
    let acc2 = tiny.container(.accordion, in: ws2)
    let x = tiny.window("X", in: acc2, border: .none)
    let y = tiny.window("Y", in: acc2, border: .none)
    tiny.focus(x)
    let r2 = tiny.render()
    #expect(x.rect == rect(0, 0, 100, 400))
    #expect(y.rect == rect(0, 0, 100, 400))
    #expect(r2.windows.map(\.isVisible) == [true, false])
}

@Test func accordionHiddenWorkspaceBordersGapsAndI3JSON() throws {
    let fixture = Fixture {
        $0.gaps = Gaps(inner: 10)
        $0.smartBorders = .on
    }
    let output = fixture.output()
    let one = fixture.workspace("1", on: output)
    one.workspaceLayout = .accordion
    let acc = fixture.container(.accordion, in: one)
    let a = fixture.window("A", in: acc)
    let b = fixture.window("B", in: acc)
    let c = fixture.window("C", in: acc)
    let two = fixture.workspace("2", on: output)
    let d = fixture.window("D", in: two)

    fixture.focus(a)
    let onOne = fixture.render()
    #expect(acc.rect == rect(10, 10, 980, 580))
    #expect(a.rect == rect(10, 10, 950, 580))
    #expect(b.rect == rect(40, 10, 950, 580))
    #expect(onOne.border(of: a)?.colorClass == .focused)
    #expect(onOne.border(of: b)?.colorClass == .unfocused)
    #expect(onOne.border(of: c) == nil)

    fixture.focus(d)
    let onTwo = fixture.render()
    #expect(onTwo.placement(of: a.windowID)?.isVisible == false)
    #expect(onTwo.placement(of: a.windowID)?.isShownInWorkspace == true)
    #expect(onTwo.placement(of: b.windowID)?.isVisible == false)
    #expect(onTwo.placement(of: b.windowID)?.isShownInWorkspace == true)
    #expect(onTwo.placement(of: c.windowID)?.isVisible == false)
    #expect(onTwo.placement(of: c.windowID)?.isShownInWorkspace == false)

    let dump = I3JSON.tree(fixture.tree)
    let accNode = try #require(dumpedNode(acc.id, in: dump))
    #expect(accNode["layout"] as? String == "accordion")
    #expect(accNode["orientation"] as? String == "horizontal")
    let wsNode = try #require(dumpedNode(one.id, in: dump))
    #expect(wsNode["workspace_layout"] as? String == "accordion")

    let data = I3JSON.treeData(fixture.tree)
    let decoded = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let fastAcc = try #require(dumpedNode(acc.id, in: decoded))
    #expect(fastAcc["layout"] as? String == "accordion")
    #expect(fastAcc["orientation"] as? String == "horizontal")
    let fastWS = try #require(dumpedNode(one.id, in: decoded))
    #expect(fastWS["workspace_layout"] as? String == "accordion")
}
