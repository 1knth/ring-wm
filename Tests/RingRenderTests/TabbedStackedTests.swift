import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingRender

// i3's render_con_tabbed and render_con_stacked: title rows, bodies, which child shows.

@Test func tabbedContainerHasOneRowOfTabs() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: tabs)
    let b = fixture.window("B", in: tabs)
    let c = fixture.window("C", in: tabs)
    fixture.focus(b)
    let result = fixture.render()

    #expect(tabs.rect == rect(0, 0, 1000, 600))
    // 1000 / 3 rounded down, the last tab takes the rest.
    #expect(a.decoRect == rect(0, 0, 333, 22))
    #expect(b.decoRect == rect(333, 0, 333, 22))
    #expect(c.decoRect == rect(666, 0, 334, 22))
    for leaf in [a, b, c] {
        #expect(leaf.rect == rect(0, 22, 1000, 578))
        // Every child of a tabbed container has a normal border: no top edge under the tab.
        #expect(leaf.windowRect == rect(2, 22, 996, 576))
    }

    let bar = try! #require(result.titleBar(of: tabs.id))
    #expect(bar.kind == .tabbed)
    #expect(bar.rect == rect(0, 0, 1000, 22))
    #expect(bar.tabs.map(\.con) == [a.id, b.id, c.id])
    #expect(bar.tabs.map(\.window) == [a.windowID, b.windowID, c.windowID])
    #expect(bar.tabs.map(\.rect) == [a.decoRect, b.decoRect, c.decoRect])
    #expect(bar.tabs.map(\.title) == ["A window", "B window", "C window"])

    #expect(result.windows.map(\.isVisible) == [false, true, false])
    #expect(result.border(of: b)?.widths == EdgeWidths(top: 0, right: 2, bottom: 2, left: 2))
    #expect(result.border(of: b)?.rect == rect(0, 22, 1000, 578))
    #expect(result.border(of: a) == nil)
    #expect(result.border(of: c) == nil)
    #expect(result.titleBar(of: b.id) == nil)
}

@Test func stackedContainerHasOneTitleRowPerChild() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let stack = fixture.container(.stacked, in: workspace)
    let a = fixture.window("A", in: stack)
    let b = fixture.window("B", in: stack)
    let c = fixture.window("C", in: stack)
    let result = fixture.render()

    #expect(a.decoRect == rect(0, 0, 1000, 22))
    #expect(b.decoRect == rect(0, 22, 1000, 22))
    #expect(c.decoRect == rect(0, 44, 1000, 22))
    for leaf in [a, b, c] {
        #expect(leaf.rect == rect(0, 66, 1000, 534))
        #expect(leaf.windowRect == rect(2, 66, 996, 532))
    }
    let bar = try! #require(result.titleBar(of: stack.id))
    #expect(bar.kind == .stacked)
    #expect(bar.rect == rect(0, 0, 1000, 66))
    #expect(bar.tabs.map(\.rect) == [a.decoRect, b.decoRect, c.decoRect])
    // The first child attached heads the focus order.
    #expect(result.windows.map(\.isVisible) == [true, false, false])
}

@Test func tabbedContainerInASplitTakesItsCell() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let tabs = fixture.container(.tabbed, in: workspace)
    let b = fixture.window("B", in: tabs)
    let c = fixture.window("C", in: tabs)
    let result = fixture.render()

    #expect(a.rect == rect(0, 0, 500, 600))
    #expect(tabs.rect == rect(500, 0, 500, 600))
    #expect(tabs.decoRect == .zero)
    #expect(b.decoRect == rect(500, 0, 250, 22))
    #expect(c.decoRect == rect(750, 0, 250, 22))
    #expect(b.rect == rect(500, 22, 500, 578))
    #expect(result.isVisible(a))
    #expect(result.isVisible(b))
    #expect(!result.isVisible(c))
}

@Test func splitContainerInATabbedContainerIsOneTab() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("Notes", in: tabs)
    let row = fixture.container(.splith, in: tabs)
    let b = fixture.window("Safari", in: row)
    let c = fixture.window("Terminal", in: row)
    fixture.focus(b)
    let result = fixture.render()

    #expect(row.decoRect == rect(500, 0, 500, 22))
    #expect(row.rect == rect(0, 22, 1000, 578))
    #expect(b.rect == rect(0, 22, 500, 578))
    #expect(c.rect == rect(500, 22, 500, 578))
    // Their parent is a split container, so they keep their own pixel border.
    #expect(b.windowRect == rect(2, 24, 496, 574))

    let bar = try! #require(result.titleBar(of: tabs.id))
    #expect(bar.tabs.map(\.con) == [a.id, row.id])
    #expect(bar.tabs[1].window == nil)
    #expect(bar.tabs[1].title == "H[Safari Terminal]")
    #expect(!result.isVisible(a))
    #expect(result.isVisible(b))
    #expect(result.isVisible(c))
    #expect(result.titleBars.count == 1)
}

@Test func nestedTabbedContainersEachDrawTheirRow() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let outer = fixture.container(.tabbed, in: workspace)
    let inner = fixture.container(.stacked, in: outer)
    let a = fixture.window("A", in: inner)
    let b = fixture.window("B", in: inner)
    let c = fixture.window("C", in: outer)
    let result = fixture.render()

    #expect(inner.decoRect == rect(0, 0, 500, 22))
    #expect(c.decoRect == rect(500, 0, 500, 22))
    #expect(inner.rect == rect(0, 22, 1000, 578))
    #expect(a.decoRect == rect(0, 22, 1000, 22))
    #expect(b.decoRect == rect(0, 44, 1000, 22))
    #expect(a.rect == rect(0, 66, 1000, 534))
    #expect(result.titleBars.map(\.con) == [outer.id, inner.id])
    #expect(result.isVisible(a))
    #expect(!result.isVisible(b))
    #expect(!result.isVisible(c))
}

@Test func hiddenTabsDrawNoTitleBars() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let outer = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: outer)
    let inner = fixture.container(.tabbed, in: outer)
    let b = fixture.window("B", in: inner)
    let result = fixture.render()

    #expect(result.isVisible(a))
    #expect(!result.isVisible(b))
    #expect(result.titleBar(of: outer.id) != nil)
    #expect(result.titleBar(of: inner.id) == nil)
    // Laid out all the same, ready to be shown.
    #expect(b.rect == rect(0, 44, 1000, 556))
}

@Test func singleChildStillGetsItsTab() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: tabs, border: .none)
    let result = fixture.render()

    #expect(a.decoRect == rect(0, 0, 1000, 22))
    #expect(a.rect == rect(0, 22, 1000, 578))
    #expect(a.windowRect == rect(2, 22, 996, 576))
    #expect(result.titleBar(of: tabs.id)?.tabs.count == 1)
}

@Test func tabbedWorkspaceDrawsTabsAtItsTop() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 10, top: 5, right: 5, bottom: 5, left: 5) }
    let workspace = fixture.singleWorkspace(layout: .tabbed)
    let a = fixture.window("A", in: workspace)
    let b = fixture.window("B", in: workspace)
    let result = fixture.render()

    // The workspace loses the outer gaps; the windows also lose the whole inner gap, as in i3, and the
    // tabs sit right above them, filling their row.
    #expect(workspace.rect == rect(5, 5, 990, 590))
    #expect(a.decoRect == rect(15, 15, 485, 22))
    #expect(b.decoRect == rect(500, 15, 485, 22))
    #expect(a.rect == rect(15, 37, 970, 548))
    #expect(b.rect == rect(15, 37, 970, 548))
    #expect(result.titleBar(of: workspace.id)?.kind == .tabbed)
    #expect(result.titleBar(of: workspace.id)?.rect == rect(15, 15, 970, 22))
}

@Test func titleBarsWithoutHeightAreLeftOut() {
    let fixture = Fixture { $0.titleBarHeight = 0 }
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: tabs)
    fixture.window("B", in: tabs)
    let c = fixture.window("C", in: workspace, border: .normal)
    let result = fixture.render()

    #expect(result.titleBars.isEmpty)
    #expect(a.rect == rect(0, 0, 500, 600))
    #expect(a.decoRect == .zero)
    #expect(c.decoRect == .zero)
    #expect(c.windowRect == rect(502, 0, 496, 598))
}

@Test func withoutTabBarsChildrenFillTheContainerWithAWholeBorder() {
    let fixture = Fixture { $0.tabBars = false }
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: tabs, border: .normal)
    let b = fixture.window("B", in: tabs, border: .none)
    let stack = fixture.container(.stacked, in: workspace)
    let c = fixture.window("C", in: stack)
    let d = fixture.window("D", in: stack)
    fixture.focus(a)
    let result = fixture.render()

    #expect(result.titleBars.isEmpty)
    #expect(result.regions.allSatisfy { if case .tab = $0.target { false } else { true } })
    for leaf in [a, b] {
        #expect(leaf.decoRect == .zero)
        #expect(leaf.rect == rect(0, 0, 500, 600))
        // The border takes the title's place along the top, whatever the child's own style.
        #expect(leaf.windowRect == rect(2, 2, 496, 596))
    }
    for leaf in [c, d] {
        #expect(leaf.decoRect == .zero)
        #expect(leaf.rect == rect(500, 0, 500, 600))
    }
    #expect(result.border(of: a)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 2))
    #expect(result.border(of: c)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 2))
    #expect(result.isVisible(a))
    #expect(!result.isVisible(b))
    #expect(result.isVisible(c))
    #expect(!result.isVisible(d))
}

@Test func withoutTabBarsASplitInsideATabKeepsItsWindowsStyles() {
    let fixture = Fixture { $0.tabBars = false }
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    fixture.window("Notes", in: tabs)
    let row = fixture.container(.splith, in: tabs)
    let b = fixture.window("Safari", in: row, border: .normal)
    let c = fixture.window("Terminal", in: row)
    fixture.focus(b)
    let result = fixture.render()

    #expect(row.rect == rect(0, 0, 1000, 600))
    #expect(b.decoRect == rect(0, 0, 500, 22))
    #expect(b.windowRect == rect(2, 22, 496, 576))
    #expect(c.windowRect == rect(502, 2, 496, 596))
    #expect(result.titleBars.map(\.con) == [b.id])
}
