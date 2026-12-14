import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingRender

// i3's con_border_style_rect: widths, title bars, hide_edge_borders and the smart rules.

/// Two windows side by side on a 1000 by 600 workspace.
private func pair(_ configure: (inout TreeSettings) -> Void = { _ in },
                  border: BorderStyle = .pixel) -> (Fixture, Con, Con, RenderResult) {
    let fixture = Fixture(configure)
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace, border: border)
    let b = fixture.window("B", in: workspace, border: border)
    return (fixture, a, b, fixture.render())
}

/// One window alone on a 1000 by 600 workspace.
private func lone(_ configure: (inout TreeSettings) -> Void = { _ in }) -> (Con, RenderResult) {
    let fixture = Fixture(configure)
    let a = fixture.window("A", in: fixture.singleWorkspace())
    return (a, fixture.render())
}

@Test func pixelBorderUsesTheContainersOrTheDefaultWidth() {
    let fixture = Fixture { $0.defaultBorderWidth = 4 }
    let workspace = fixture.singleWorkspace(layout: .splitv)
    let a = fixture.window("A", in: workspace)
    let b = fixture.window("B", in: workspace)
    b.borderWidth = 7
    let c = fixture.window("C", in: workspace)
    c.borderWidth = 0
    let result = fixture.render()

    #expect(a.rect == rect(0, 0, 1000, 200))
    #expect(a.windowRect == rect(4, 4, 992, 192))
    #expect(result.border(of: a)?.widths == EdgeWidths(top: 4, right: 4, bottom: 4, left: 4))
    #expect(result.border(of: a)?.rect == a.rect)
    #expect(b.windowRect == rect(7, 207, 986, 186))
    // A border of width 0 is no border.
    #expect(c.windowRect == c.rect)
    #expect(result.border(of: c) == nil)
}

@Test func noneBorderLeavesTheWholeRectToTheWindow() {
    let fixture = Fixture()
    let a = fixture.window("A", in: fixture.singleWorkspace(), border: .none)
    let result = fixture.render()
    #expect(a.windowRect == rect(0, 0, 1000, 600))
    #expect(result.border(of: a) == nil)
    #expect(result.titleBar(of: a.id) == nil)
}

@Test func normalBorderPutsATitleBarAboveTheWindow() {
    let (_, a, b, result) = pair(border: .normal)

    #expect(a.rect == rect(0, 0, 500, 600))
    #expect(a.decoRect == rect(0, 0, 500, 22))
    #expect(a.windowRect == rect(2, 22, 496, 576))
    #expect(b.decoRect == rect(500, 0, 500, 22))
    let border = try! #require(result.border(of: a))
    #expect(border.rect == rect(0, 22, 500, 578))
    #expect(border.widths == EdgeWidths(top: 0, right: 2, bottom: 2, left: 2))

    let bar = try! #require(result.titleBar(of: a.id))
    #expect(bar.kind == .window)
    #expect(bar.rect == a.decoRect)
    #expect(bar.tabs.count == 1)
    #expect(bar.tabs[0].con == a.id)
    #expect(bar.tabs[0].window == a.windowID)
    #expect(bar.tabs[0].rect == a.decoRect)
    #expect(bar.tabs[0].title == "A window")
}

@Test func hideEdgeBordersNoneKeepsEveryEdge() {
    let (_, a, b, result) = pair { $0.hideEdgeBorders = .none }
    #expect(result.border(of: a)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 2))
    #expect(result.border(of: b)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 2))
}

@Test func hideEdgeBordersVerticalHidesLeftAndRightScreenEdges() {
    let (_, a, b, result) = pair { $0.hideEdgeBorders = .vertical }
    #expect(result.border(of: a)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 0))
    #expect(result.border(of: b)?.widths == EdgeWidths(top: 2, right: 0, bottom: 2, left: 2))
    #expect(a.windowRect == rect(0, 2, 498, 596))
    #expect(b.windowRect == rect(502, 2, 498, 596))
}

@Test func hideEdgeBordersHorizontalHidesTopAndBottomScreenEdges() {
    let (_, a, b, result) = pair { $0.hideEdgeBorders = .horizontal }
    #expect(result.border(of: a)?.widths == EdgeWidths(top: 0, right: 2, bottom: 0, left: 2))
    #expect(result.border(of: b)?.widths == EdgeWidths(top: 0, right: 2, bottom: 0, left: 2))
    #expect(a.windowRect == rect(2, 0, 496, 600))
}

@Test func hideEdgeBordersBothHidesEveryScreenEdge() {
    let fixture = Fixture { $0.hideEdgeBorders = .both }
    let workspace = fixture.singleWorkspace()
    let left = fixture.container(.splitv, in: workspace)
    let right = fixture.container(.splitv, in: workspace)
    let a = fixture.window("A", in: left)
    let b = fixture.window("B", in: left)
    let c = fixture.window("C", in: right)
    let d = fixture.window("D", in: right)
    let result = fixture.render()

    #expect(result.border(of: a)?.widths == EdgeWidths(top: 0, right: 2, bottom: 2, left: 0))
    #expect(result.border(of: b)?.widths == EdgeWidths(top: 2, right: 2, bottom: 0, left: 0))
    #expect(result.border(of: c)?.widths == EdgeWidths(top: 0, right: 0, bottom: 2, left: 2))
    #expect(result.border(of: d)?.widths == EdgeWidths(top: 2, right: 0, bottom: 0, left: 2))
}

@Test func hideEdgeBordersNeverRemovesTheTopOfANormalBorder() {
    let (_, a, _, result) = pair({ $0.hideEdgeBorders = .both }, border: .normal)
    #expect(result.border(of: a)?.widths == EdgeWidths(top: 0, right: 2, bottom: 0, left: 0))
    #expect(a.windowRect == rect(0, 22, 498, 578))
}

@Test func hideEdgeBordersFindsNoEdgeWhenGapsSeparateWindowsFromIt() {
    let (_, a, _, result) = pair {
        $0.hideEdgeBorders = .both
        $0.gaps = Gaps(inner: 10)
    }
    #expect(result.border(of: a)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 2))
}

@Test func smartRulesHideTheBorderOfALoneWindow() {
    let configurations: [(inout TreeSettings) -> Void] = [
        { $0.hideEdgeBorders = .smart },
        { $0.smartBorders = .on },
        { $0.hideEdgeBorders = .smartNoGaps },
        { $0.smartBorders = .noGaps },
        { $0.hideEdgeBorders = .smartNoGaps; $0.gaps = Gaps(inner: 10) },
    ]
    for configure in configurations {
        let (a, result) = lone(configure)
        #expect(result.border(of: a) == nil)
        #expect(a.windowRect == a.rect)
    }
}

@Test func smartRulesKeepEveryEdgeOfSeveralWindows() {
    let configurations: [(inout TreeSettings) -> Void] = [
        { $0.hideEdgeBorders = .smart },
        { $0.smartBorders = .on },
        { $0.hideEdgeBorders = .smartNoGaps },
        { $0.smartBorders = .noGaps },
    ]
    for configure in configurations {
        let (_, a, b, result) = pair(configure)
        #expect(result.border(of: a)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 2))
        #expect(result.border(of: b)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 2))
    }
}

@Test func noGapsVariantsKeepTheBorderWhileThereAreOuterGaps() {
    let outer = Gaps(top: 10, right: 10, bottom: 10, left: 10)
    for configure: (inout TreeSettings) -> Void in [
        { $0.hideEdgeBorders = .smartNoGaps; $0.gaps = outer },
        { $0.smartBorders = .noGaps; $0.gaps = outer },
    ] {
        let (a, result) = lone(configure)
        #expect(a.rect == rect(10, 10, 980, 580))
        #expect(result.border(of: a)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 2))
    }
}

@Test func smartRulesCountOnlyTheShownTabAndIgnoreFloatingWindows() {
    let fixture = Fixture { $0.hideEdgeBorders = .smart }
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: tabs)
    fixture.window("B", in: tabs)
    fixture.window("C", in: tabs)
    let floating = fixture.floatingWindow("F", frame: rect(100, 100, 300, 200), on: workspace)
    let result = fixture.render()

    #expect(result.border(of: a) == nil)
    #expect(a.windowRect == rect(0, 22, 1000, 578))
    // A floating window always keeps its border.
    #expect(result.border(of: floating)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 2))
}

@Test func floatingWindowsUseTheFloatingDefaultWidthAndKeepEdges() {
    let fixture = Fixture {
        $0.defaultFloatingBorderWidth = 6
        $0.hideEdgeBorders = .both
    }
    let workspace = fixture.singleWorkspace()
    let floating = fixture.floatingWindow("F", frame: rect(0, 0, 400, 300), on: workspace)
    let result = fixture.render()

    #expect(floating.windowRect == rect(6, 6, 388, 288))
    #expect(result.border(of: floating)?.widths == EdgeWidths(top: 6, right: 6, bottom: 6, left: 6))
}
