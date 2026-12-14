import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingRender

// What is on screen, which window gets keyboard focus, and i3's colour classes and split indicator.

@Test func hiddenWorkspacesAreLaidOutButNotShown() {
    let fixture = Fixture()
    let output = fixture.output()
    let one = fixture.workspace("1", on: output)
    let two = fixture.workspace("2", on: output)
    let a = fixture.window("A", in: one)
    let b = fixture.window("B", in: two)
    let c = fixture.window("C", in: two)
    var result = fixture.render()

    #expect(two.rect == rect(0, 0, 1000, 600))
    #expect(b.rect == rect(0, 0, 500, 600))
    #expect(c.windowRect == rect(502, 2, 496, 596))
    #expect(result.isVisible(a))
    #expect(!result.isVisible(b))
    #expect(!result.isVisible(c))
    #expect(result.placement(of: b)?.outputUUID == "uuid-Main")
    #expect(result.borders.map(\.con) == [a.id])
    #expect(result.outputs[0].workspace == one.id)

    fixture.raise(two)
    result = fixture.render()
    #expect(!result.isVisible(a))
    #expect(result.isVisible(b))
    #expect(result.outputs[0].workspace == two.id)
}

@Test func eachOutputShowsItsOwnWorkspace() {
    let fixture = Fixture()
    let left = fixture.output("Left", frame: rect(0, 0, 1000, 600))
    let right = fixture.output("Right", frame: rect(1000, 0, 1000, 600), primary: false)
    let a = fixture.window("A", in: fixture.workspace("1", on: left))
    let b = fixture.window("B", in: fixture.workspace("2", on: right))
    fixture.window("C", in: fixture.workspace("3", on: right))
    let result = fixture.render()

    #expect(result.isVisible(a))
    #expect(result.isVisible(b))
    #expect(result.windows.filter(\.isVisible).count == 2)
    #expect(result.windows.map(\.outputUUID) == ["uuid-Left", "uuid-Right", "uuid-Right"])
}

@Test func scratchpadWindowsKeepTheirRectsAndAreHidden() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let scratch = fixture.floatingWindow("S", frame: rect(50, 50, 300, 200), on: fixture.tree.scratchpadWorkspace)
    scratch.rect = rect(50, 50, 300, 200)
    scratch.windowRect = rect(51, 51, 298, 198)
    let result = fixture.render()

    #expect(scratch.windowRect == rect(51, 51, 298, 198))
    #expect(scratch.rect == rect(50, 50, 300, 200))
    #expect(result.placement(of: scratch) == WindowPlacement(window: scratch.windowID, con: scratch.id,
                                                             frame: rect(51, 51, 298, 198), isVisible: false,
                                                             outputUUID: nil, isFloating: true, isFullscreen: false))
    // The scratchpad comes last, though its output is the root's first child.
    #expect(result.windows.map(\.con) == [a.id, scratch.id])
    #expect(result.outputs.count == 1)
}

@Test func focusedWindowFollowsTheFocusOrderDown() {
    let fixture = Fixture()
    let output = fixture.output()
    let workspace = fixture.workspace("1", on: output)
    let a = fixture.window("A", in: workspace)
    let column = fixture.container(.splitv, in: workspace)
    fixture.window("B", in: column)
    let c = fixture.window("C", in: column)
    let floating = fixture.floatingWindow("F", frame: rect(0, 0, 100, 100), on: workspace)

    fixture.focus(c)
    #expect(fixture.render().focusedWindow == c.windowID)
    fixture.focus(column)
    #expect(fixture.render().focusedWindow == c.windowID)
    fixture.focus(workspace)
    #expect(fixture.render().focusedWindow == c.windowID)
    fixture.focus(a)
    #expect(fixture.render().focusedWindow == a.windowID)
    fixture.focus(floating)
    #expect(fixture.render().focusedWindow == floating.windowID)

    let empty = fixture.workspace("2", on: output)
    fixture.focus(empty)
    #expect(fixture.render().focusedWindow == nil)
}

@Test func focusedWindowIsNilWhenItIsNotOnScreen() {
    let fixture = Fixture()
    let output = fixture.output()
    fixture.window("A", in: fixture.workspace("1", on: output))
    let hidden = fixture.window("B", in: fixture.workspace("2", on: output))
    fixture.tree.focused = hidden
    #expect(fixture.render().focusedWindow == nil)

    let scratch = fixture.floatingWindow("S", frame: rect(0, 0, 10, 10), on: fixture.tree.scratchpadWorkspace)
    fixture.tree.focused = scratch
    #expect(fixture.render().focusedWindow == nil)
}

@Test func focusedAndUnfocusedWindows() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let b = fixture.window("B", in: workspace)
    fixture.focus(b)
    let result = fixture.render()
    #expect(result.border(of: b)?.colorClass == .focused)
    #expect(result.border(of: a)?.colorClass == .unfocused)
}

@Test func focusHeadOfAnotherOutputIsFocusedInactive() {
    let fixture = Fixture()
    let left = fixture.output("Left", frame: rect(0, 0, 1000, 600))
    let right = fixture.output("Right", frame: rect(1000, 0, 1000, 600), primary: false)
    let one = fixture.workspace("1", on: left)
    let l1 = fixture.window("L1", in: one)
    let l2 = fixture.window("L2", in: one)
    let r = fixture.window("R", in: fixture.workspace("2", on: right))
    fixture.focus(r)
    let result = fixture.render()

    #expect(result.border(of: r)?.colorClass == .focused)
    #expect(result.border(of: l1)?.colorClass == .focusedInactive)
    #expect(result.border(of: l2)?.colorClass == .unfocused)
}

@Test func focusHeadOfANestedContainerIsFocusedInactiveAsInI3() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let column = fixture.container(.splitv, in: workspace)
    let b = fixture.window("B", in: column)
    let c = fixture.window("C", in: column)
    fixture.focus(c)
    fixture.focus(a)
    let result = fixture.render()

    // i3's x_draw_decoration only asks whether a container heads its parent's focus order.
    #expect(result.border(of: a)?.colorClass == .focused)
    #expect(result.border(of: c)?.colorClass == .focusedInactive)
    #expect(result.border(of: b)?.colorClass == .unfocused)
}

@Test func focusedParentMakesEverythingInsideItFocused() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let column = fixture.container(.splitv, in: workspace)
    let b = fixture.window("B", in: column)
    let c = fixture.window("C", in: column)
    fixture.focus(column)
    let result = fixture.render()

    #expect(result.border(of: b)?.colorClass == .focused)
    #expect(result.border(of: c)?.colorClass == .focused)
    #expect(result.border(of: a)?.colorClass == .unfocused)
}

@Test func urgentWinsOverEveryOtherClass() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let b = fixture.window("B", in: workspace)
    fixture.focus(a)
    a.urgent = true
    b.urgent = true
    let result = fixture.render()
    #expect(result.border(of: a)?.colorClass == .urgent)
    #expect(result.border(of: b)?.colorClass == .urgent)
}

@Test func tabOfTheSplitContainerHoldingFocusIsFocusedTabTitle() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: tabs)
    let column = fixture.container(.splitv, in: tabs)
    let b = fixture.window("B", in: column)
    let c = fixture.window("C", in: column)
    fixture.focus(b)
    let result = fixture.render()

    let bar = try! #require(result.titleBar(of: tabs.id))
    #expect(bar.tabs.map(\.con) == [a.id, column.id])
    #expect(bar.tabs.map(\.colorClass) == [.unfocused, .focusedTabTitle])
    #expect(bar.tabs[1].title == "V[B C]")
    #expect(result.border(of: b)?.colorClass == .focused)
    #expect(result.border(of: c)?.colorClass == .unfocused)

    fixture.focus(a)
    let after = fixture.render()
    #expect(after.titleBar(of: tabs.id)?.tabs.map(\.colorClass) == [.focused, .unfocused])
}

@Test func urgencyInsideATabMakesTheTabUrgent() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: tabs)
    let column = fixture.container(.splitv, in: tabs)
    fixture.window("B", in: column)
    let c = fixture.window("C", in: column)
    fixture.focus(a)
    c.urgent = true
    let result = fixture.render()

    let bar = try! #require(result.titleBar(of: tabs.id))
    #expect(bar.tabs.map(\.isUrgent) == [false, true])
    #expect(bar.tabs.map(\.colorClass) == [.focused, .urgent])
}

@Test func unfocusedFloatingWindowIsFocusedInactive() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let floating = fixture.floatingWindow("F", frame: rect(0, 0, 100, 100), on: workspace)
    fixture.focus(a)
    let result = fixture.render()
    #expect(result.border(of: floating)?.colorClass == .focusedInactive)
}

@Test func indicatorMarksTheOnlyChildOfASplit() {
    func indicator(layout: Layout, count: Int, _ configure: (inout TreeSettings) -> Void = { _ in }) -> [Edge?] {
        let fixture = Fixture(configure)
        let workspace = fixture.singleWorkspace(layout: layout)
        let leaves = (0..<count).map { fixture.window("W\($0)", in: workspace) }
        let result = fixture.render()
        return leaves.map { result.border(of: $0)?.indicator }
    }
    #expect(indicator(layout: .splith, count: 1) == [.right])
    #expect(indicator(layout: .splitv, count: 1) == [.bottom])
    #expect(indicator(layout: .splith, count: 2) == [nil, nil])
    #expect(indicator(layout: .tabbed, count: 1) == [nil])
    // An edge of width 0 cannot show it.
    #expect(indicator(layout: .splith, count: 1) { $0.hideEdgeBorders = .both } == [nil])
}

@Test func indicatorShowsOnNestedOnlyChildrenWhateverTheirClass() {
    let fixture = Fixture()
    let left = fixture.output("Left", frame: rect(0, 0, 1000, 600))
    let right = fixture.output("Right", frame: rect(1000, 0, 1000, 600), primary: false)
    let one = fixture.workspace("1", on: left)
    let a = fixture.window("A", in: one)
    let column = fixture.container(.splitv, in: one)
    let b = fixture.window("B", in: column)
    let r = fixture.window("R", in: fixture.workspace("2", on: right))
    fixture.focus(r)
    let result = fixture.render()

    #expect(result.border(of: a)?.indicator == nil)
    #expect(result.border(of: b)?.indicator == .bottom)
    #expect(result.border(of: b)?.colorClass == .focusedInactive)
    #expect(result.border(of: r)?.indicator == .right)
}
