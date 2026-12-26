import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingRender

@Test func tabbedContainerGivesChildrenFullHeightAndZeroChrome() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: tabs)
    let b = fixture.window("B", in: tabs)
    let c = fixture.window("C", in: tabs)
    fixture.focus(b)
    let result = fixture.render()

    #expect(tabs.rect == rect(0, 0, 1000, 600))
    for leaf in [a, b, c] {
        #expect(leaf.decoRect == .zero)
        #expect(leaf.rect == rect(0, 0, 1000, 600))
        #expect(leaf.windowRect == rect(2, 2, 996, 596))
    }

    #expect(result.windows.map(\.isVisible) == [false, true, false])
    #expect(result.border(of: b)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 2))
    #expect(result.border(of: b)?.rect == rect(0, 0, 1000, 600))
    #expect(result.border(of: a) == nil)
    #expect(result.border(of: c) == nil)
}

@Test func stackedContainerGivesChildrenFullHeightAndZeroChrome() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let stack = fixture.container(.stacked, in: workspace)
    let a = fixture.window("A", in: stack)
    let b = fixture.window("B", in: stack)
    let c = fixture.window("C", in: stack)
    let result = fixture.render()

    for leaf in [a, b, c] {
        #expect(leaf.decoRect == .zero)
        #expect(leaf.rect == rect(0, 0, 1000, 600))
        #expect(leaf.windowRect == rect(2, 2, 996, 596))
    }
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
    #expect(b.decoRect == .zero)
    #expect(c.decoRect == .zero)
    #expect(b.rect == rect(500, 0, 500, 600))
    #expect(result.isVisible(a))
    #expect(result.isVisible(b))
    #expect(!result.isVisible(c))
}

@Test func splitContainerInATabbedContainerFillsFullHeight() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("Notes", in: tabs)
    let row = fixture.container(.splith, in: tabs)
    let b = fixture.window("Safari", in: row)
    let c = fixture.window("Terminal", in: row)
    fixture.focus(b)
    let result = fixture.render()

    #expect(row.decoRect == .zero)
    #expect(row.rect == rect(0, 0, 1000, 600))
    #expect(b.rect == rect(0, 0, 500, 600))
    #expect(c.rect == rect(500, 0, 500, 600))
    #expect(b.windowRect == rect(2, 2, 496, 596))
    #expect(!result.isVisible(a))
    #expect(result.isVisible(b))
    #expect(result.isVisible(c))
}

@Test func nestedTabbedAndStackedContainersFillFullHeight() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let outer = fixture.container(.tabbed, in: workspace)
    let inner = fixture.container(.stacked, in: outer)
    let a = fixture.window("A", in: inner)
    let b = fixture.window("B", in: inner)
    let c = fixture.window("C", in: outer)
    let result = fixture.render()

    #expect(inner.decoRect == .zero)
    #expect(c.decoRect == .zero)
    #expect(inner.rect == rect(0, 0, 1000, 600))
    #expect(a.decoRect == .zero)
    #expect(b.decoRect == .zero)
    #expect(a.rect == rect(0, 0, 1000, 600))
    #expect(result.isVisible(a))
    #expect(!result.isVisible(b))
    #expect(!result.isVisible(c))
}

@Test func hiddenNestedTabContainerIsLaidOutFullHeight() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let outer = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: outer)
    let inner = fixture.container(.tabbed, in: outer)
    let b = fixture.window("B", in: inner)
    let result = fixture.render()

    #expect(result.isVisible(a))
    #expect(!result.isVisible(b))
    #expect(b.rect == rect(0, 0, 1000, 600))
}

@Test func borderNoneInsideTabbedAndStackedContainersStaysBorderless() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: tabs, border: .none)
    let b = fixture.window("B", in: tabs, border: .normal)
    let stack = fixture.container(.stacked, in: workspace)
    let c = fixture.window("C", in: stack, border: .none)
    fixture.focus(a)
    let result = fixture.render()

    #expect(a.decoRect == .zero)
    #expect(a.rect == rect(0, 0, 500, 600))
    #expect(a.windowRect == rect(0, 0, 500, 600))
    #expect(result.border(of: a) == nil)
    #expect(b.windowRect == rect(2, 2, 496, 596))
    #expect(c.windowRect == rect(500, 0, 500, 600))
    #expect(result.border(of: c) == nil)
}

@Test func tabbedWorkspaceInsetsChildrenByGapsWithZeroChrome() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 10, top: 5, right: 5, bottom: 5, left: 5) }
    let workspace = fixture.singleWorkspace(layout: .tabbed)
    let a = fixture.window("A", in: workspace)
    let b = fixture.window("B", in: workspace)
    fixture.render()

    #expect(workspace.rect == rect(5, 5, 990, 590))
    #expect(a.decoRect == .zero)
    #expect(b.decoRect == .zero)
    #expect(a.rect == rect(15, 15, 970, 570))
    #expect(b.rect == rect(15, 15, 970, 570))
}
