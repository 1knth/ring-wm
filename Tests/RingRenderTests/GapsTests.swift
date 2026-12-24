import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingRender

// i3 4.22's gaps: calculate_effective_gaps, gaps_should_inset_con, gaps_has_adjacent_container, smart_gaps,
// and ring's reserved space.

@Test func innerGapsAreWholeAtEdgesAndHalvedBetweenNeighbours() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 10) }
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let b = fixture.window("B", in: workspace)
    fixture.render()

    #expect(workspace.rect == rect(0, 0, 1000, 600))
    #expect(a.rect == rect(10, 10, 485, 580))
    #expect(b.rect == rect(505, 10, 485, 580))
    #expect(a.windowRect == rect(12, 12, 481, 576))
}

@Test func oddInnerGapsRoundTheHalfDown() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 5) }
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let b = fixture.window("B", in: workspace)
    fixture.render()

    #expect(a.rect == rect(5, 5, 493, 590))
    #expect(b.rect == rect(502, 5, 493, 590))
}

@Test func outerGapsShrinkTheWorkspace() {
    let fixture = Fixture { $0.gaps = Gaps(top: 20, right: 30, bottom: 40, left: 50) }
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let result = fixture.render()

    #expect(workspace.rect == rect(50, 20, 920, 540))
    #expect(a.rect == workspace.rect)
    #expect(result.outputs[0].workspaceRect == workspace.rect)
    #expect(result.outputs[0].usableFrame == rect(0, 0, 1000, 600))
}

@Test func negativeOuterGapsCancelTheInnerGapAtTheEdge() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 10, top: -10, right: -10, bottom: -10, left: -10) }
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    fixture.render()

    #expect(workspace.rect == rect(-10, -10, 1020, 620))
    #expect(a.rect == rect(0, 0, 1000, 600))
}

@Test func nestedContainersFindTheirNeighboursUpTheTree() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 10) }
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let column = fixture.container(.splitv, in: workspace)
    let b = fixture.window("B", in: column)
    let c = fixture.window("C", in: column)
    fixture.render()

    #expect(a.rect == rect(10, 10, 485, 580))
    // Split containers are not inset themselves, their windows are.
    #expect(column.rect == rect(500, 0, 500, 600))
    #expect(b.rect == rect(505, 10, 485, 285))
    #expect(c.rect == rect(505, 305, 485, 285))
}

@Test func tabbedContainerIsInsetAsAWhole() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 10) }
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let tabs = fixture.container(.tabbed, in: workspace)
    let b = fixture.window("B", in: tabs)
    let row = fixture.container(.splith, in: tabs)
    let c = fixture.window("C", in: row)
    let d = fixture.window("D", in: row)
    fixture.render()

    #expect(a.rect == rect(10, 10, 485, 580))
    #expect(tabs.rect == rect(505, 10, 485, 580))
    #expect(b.decoRect == rect(505, 10, 242, 22))
    #expect(b.rect == rect(505, 32, 485, 558))
    // Nothing inside a tabbed container is inset again.
    #expect(c.rect == rect(505, 32, 242, 558))
    #expect(d.rect == rect(747, 32, 243, 558))
}

@Test func workspaceGapsComeFromItsNameOrElseItsNumber() {
    let fixture = Fixture {
        $0.gaps = Gaps(inner: 6)
        $0.workspaceGaps = ["web": Gaps(inner: 4), "2": Gaps(top: 8), "3: mail": Gaps(left: 12), "3": Gaps(left: 99)]
    }
    let output = fixture.output()
    let web = fixture.workspace("web", on: output)
    let two = fixture.workspace("2: code", on: output)
    let three = fixture.workspace("3: mail", on: output)
    let a = fixture.window("A", in: web)
    let b = fixture.window("B", in: two)
    let c = fixture.window("C", in: three)
    fixture.render()

    #expect(a.rect == rect(10, 10, 980, 580))
    #expect(two.rect == rect(0, 8, 1000, 592))
    #expect(b.rect == rect(6, 14, 988, 580))
    #expect(three.rect == rect(12, 0, 988, 600))
    #expect(c.rect == rect(18, 6, 976, 588))
}

@Test func gapsOffsetAddsToTheConfiguredGaps() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 4, top: 1, right: 1, bottom: 1, left: 1) }
    let workspace = fixture.singleWorkspace()
    workspace.gapsOffset = Gaps(inner: 6, top: 4, right: 4, bottom: 4, left: 4)
    let a = fixture.window("A", in: workspace)
    fixture.render()

    #expect(workspace.rect == rect(5, 5, 990, 590))
    #expect(a.rect == rect(15, 15, 970, 570))
}

@Test func negativeInnerGapsCountAsNone() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 4) }
    let workspace = fixture.singleWorkspace()
    workspace.gapsOffset = Gaps(inner: -10)
    let a = fixture.window("A", in: workspace)
    fixture.render()
    #expect(a.rect == rect(0, 0, 1000, 600))
}

@Test func smartGapsDropEveryGapForALoneContainer() {
    let gaps = Gaps(inner: 10, top: 20, right: 20, bottom: 20, left: 20)
    let fixture = Fixture {
        $0.gaps = gaps
        $0.smartGaps = .on
    }
    let output = fixture.output()
    let lone = fixture.workspace("1", on: output)
    let a = fixture.window("A", in: lone)
    let tabbedOnly = fixture.workspace("2", on: output)
    let tabs = fixture.container(.tabbed, in: tabbedOnly)
    let b = fixture.window("B", in: tabs)
    fixture.window("C", in: tabs)
    let pair = fixture.workspace("3", on: output)
    let d = fixture.window("D", in: pair)
    fixture.window("E", in: pair)
    fixture.render()

    #expect(lone.rect == rect(0, 0, 1000, 600))
    #expect(a.rect == rect(0, 0, 1000, 600))
    // A tabbed container alone on its workspace counts as a single container.
    #expect(tabs.rect == rect(0, 0, 1000, 600))
    #expect(b.rect == rect(0, 22, 1000, 578))
    #expect(pair.rect == rect(20, 20, 960, 560))
    #expect(d.rect == rect(30, 30, 465, 540))
}

@Test func inverseOuterSmartGapsKeepOuterGapsOnlyForALoneContainer() {
    let configure: (inout TreeSettings) -> Void = {
        $0.gaps = Gaps(inner: 10, top: 20, right: 20, bottom: 20, left: 20)
        $0.smartGaps = .inverseOuter
    }
    let alone = Fixture(configure)
    let lone = alone.singleWorkspace()
    let a = alone.window("A", in: lone)
    alone.render()
    #expect(lone.rect == rect(20, 20, 960, 560))
    #expect(a.rect == rect(30, 30, 940, 540))

    let together = Fixture(configure)
    let pair = together.singleWorkspace()
    let b = together.window("B", in: pair)
    together.window("C", in: pair)
    together.render()
    #expect(pair.rect == rect(0, 0, 1000, 600))
    #expect(b.rect == rect(10, 10, 485, 580))
}

@Test func reservedSpaceComesOffTheVisibleFrame() {
    let fixture = Fixture {
        $0.reserved = ["Left": Gaps(inner: 50, top: 30), "*": Gaps(right: 15, bottom: 25)]
        $0.gaps = Gaps(top: 5, right: 5, bottom: 5, left: 5)
    }
    let left = fixture.output("Left", frame: rect(0, 0, 1000, 600), visibleFrame: rect(0, 25, 1000, 575))
    let right = fixture.output("Right", frame: rect(1000, 0, 800, 600), primary: false)
    let one = fixture.workspace("1", on: left)
    let two = fixture.workspace("2", on: right)
    let result = fixture.render()

    // The inner value of a reserve means nothing.
    #expect(result.outputs[0].usableFrame == rect(0, 55, 1000, 545))
    #expect(one.rect == rect(5, 60, 990, 535))
    #expect(result.outputs[1].usableFrame == rect(1000, 0, 785, 575))
    #expect(two.rect == rect(1005, 5, 775, 565))
}

@Test func theLargestReserveOnEachSideOfEachOutputCounts() {
    let fixture = Fixture { $0.reserved = ["Left": Gaps(top: 30, bottom: 10)] }
    fixture.output("Left", frame: rect(0, 0, 1000, 600))
    fixture.output("Right", frame: rect(1000, 0, 800, 600), primary: false)
    fixture.tree.clientReserved = [1: Gaps(top: 20, bottom: 25), 2: Gaps(right: 5, bottom: 15, left: 7)]
    let result = fixture.render()

    #expect(result.outputs[0].usableFrame == rect(7, 30, 988, 545))
    #expect(result.outputs[1].usableFrame == rect(1007, 20, 788, 555))
}

@Test func floatingContainersHaveNoGaps() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 10, top: 10, right: 10, bottom: 10, left: 10) }
    let workspace = fixture.singleWorkspace()
    let wrapper = fixture.floatingWrapper(rect(100, 100, 400, 300), on: workspace)
    let column = fixture.container(.splitv, in: wrapper)
    let a = fixture.window("A", in: column)
    let b = fixture.window("B", in: column)
    fixture.render()

    #expect(column.rect == rect(100, 100, 400, 300))
    #expect(a.rect == rect(100, 100, 400, 150))
    #expect(b.rect == rect(100, 250, 400, 150))
}
