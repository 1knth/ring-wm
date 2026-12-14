import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingRender

// The front-to-back stacking hint and hit testing.

@Test func floatingWindowsStackAboveTiledOnesLaterWrappersInFront() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let b = fixture.window("B", in: workspace)
    let f1 = fixture.floatingWindow("F1", frame: rect(0, 0, 100, 100), on: workspace)
    let f2 = fixture.floatingWindow("F2", frame: rect(50, 50, 100, 100), on: workspace)

    var result = fixture.render()
    #expect(result.stacking == [f2, f1, a, b].map(\.windowID))
    #expect(result.workspaceStacking == [WorkspaceStacking(workspace: workspace.id, outputUUID: "uuid-Main",
                                                           windows: [f2, f1, a, b].map(\.windowID))])

    // Tiled windows that share a container go most recently focused first; focus does not reorder
    // floating windows, the order of `floatingNodes` does.
    fixture.focus(b)
    fixture.focus(f1)
    result = fixture.render()
    #expect(result.stacking == [f2, f1, b, a].map(\.windowID))
}

@Test func stackingPutsTheFocusedWorkspaceFirstInEachBand() {
    let fixture = Fixture()
    let left = fixture.output("Left", frame: rect(0, 0, 1000, 600))
    let right = fixture.output("Right", frame: rect(1000, 0, 1000, 600), primary: false)
    let one = fixture.workspace("1", on: left)
    let two = fixture.workspace("2", on: right)
    let x = fixture.window("X", in: one)
    let fx = fixture.floatingWindow("FX", frame: rect(900, 0, 200, 100), on: one)
    let y = fixture.window("Y", in: two)
    let fy = fixture.floatingWindow("FY", frame: rect(1100, 0, 200, 100), on: two)
    fixture.focus(y)
    let result = fixture.render()

    #expect(result.stacking == [fy, fx, y, x].map(\.windowID))
    #expect(result.workspaceStacking == [
        WorkspaceStacking(workspace: one.id, outputUUID: "uuid-Left", windows: [fx, x].map(\.windowID)),
        WorkspaceStacking(workspace: two.id, outputUUID: "uuid-Right", windows: [fy, y].map(\.windowID)),
    ])
}

@Test func stackingLeavesOutHiddenWindows() {
    let fixture = Fixture()
    let output = fixture.output()
    let one = fixture.workspace("1", on: output)
    let tabs = fixture.container(.tabbed, in: one)
    let a = fixture.window("A", in: tabs)
    fixture.window("B", in: tabs)
    fixture.window("C", in: fixture.workspace("2", on: output))
    fixture.floatingWindow("S", frame: rect(0, 0, 10, 10), on: fixture.tree.scratchpadWorkspace)
    let result = fixture.render()
    #expect(result.stacking == [a.windowID])
    #expect(result.workspaceStacking.map(\.workspace) == [one.id])
}

@Test func hitTestingFindsTheFrontmostWindow() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 10) }
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let b = fixture.window("B", in: workspace)
    let floating = fixture.floatingWindow("F", frame: rect(400, 200, 200, 200), on: workspace)
    let result = fixture.render()

    #expect(result.target(at: CGPoint(x: 20, y: 20)) == .window(con: a.id, window: a.windowID))
    // The border belongs to the window.
    #expect(result.target(at: CGPoint(x: 10, y: 10)) == .window(con: a.id, window: a.windowID))
    #expect(result.target(at: CGPoint(x: 900, y: 500)) == .window(con: b.id, window: b.windowID))
    #expect(result.target(at: CGPoint(x: 450, y: 250)) == .window(con: floating.id, window: floating.windowID))
    #expect(result.window(at: CGPoint(x: 550, y: 250))?.con == floating.id)
    // Gaps, the far edges of a rect and points off every display hit nothing.
    #expect(result.target(at: CGPoint(x: 5, y: 5)) == nil)
    #expect(result.target(at: CGPoint(x: 495, y: 20)) == nil)
    #expect(result.target(at: CGPoint(x: -10, y: -10)) == nil)
    #expect(result.window(at: CGPoint(x: 5, y: 5)) == nil)
    #expect(result.tab(at: CGPoint(x: 20, y: 20)) == nil)
}

@Test func hitTestingFindsTabsAndTitleBars() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: tabs)
    let b = fixture.window("B", in: tabs)
    let c = fixture.window("C", in: workspace, border: .normal)
    let result = fixture.render()

    #expect(result.target(at: CGPoint(x: 300, y: 10)) == .tab(container: tabs.id, con: b.id))
    let hit = try! #require(result.tab(at: CGPoint(x: 300, y: 10)))
    #expect(hit.bar.con == tabs.id)
    #expect(hit.tab.con == b.id)
    #expect(result.window(at: CGPoint(x: 300, y: 10)) == nil)
    #expect(result.window(at: CGPoint(x: 300, y: 300))?.con == a.id)

    // A window's own title bar is both a tab and part of the window.
    #expect(result.target(at: CGPoint(x: 600, y: 10)) == .tab(container: c.id, con: c.id))
    #expect(result.tab(at: CGPoint(x: 600, y: 10))?.bar.kind == .window)
    #expect(result.window(at: CGPoint(x: 600, y: 10))?.con == c.id)
}

@Test func hitTestingSeesOnlyWhatIsOnScreen() {
    let fixture = Fixture()
    let output = fixture.output()
    let one = fixture.workspace("1", on: output)
    let a = fixture.window("A", in: one)
    let floating = fixture.floatingWindow("F", frame: rect(100, 100, 200, 200), on: one)
    fixture.window("H", in: fixture.workspace("2", on: output))
    a.fullscreenMode = .output
    let result = fixture.render()

    #expect(result.target(at: CGPoint(x: 150, y: 150)) == .window(con: a.id, window: a.windowID))
    #expect(result.window(at: CGPoint(x: 150, y: 150))?.con != floating.id)
    #expect(result.windows.filter { result.window(at: CGPoint(x: $0.frame.midX, y: $0.frame.midY))?.con == $0.con }
        .map(\.con) == [a.id])
}

@Test func hitTestingFindsOutputsAndWorkspaces() {
    let fixture = Fixture()
    let left = fixture.output("Left", frame: rect(0, 0, 1000, 600))
    let right = fixture.output("Right", frame: rect(1000, 0, 800, 600), primary: false)
    let one = fixture.workspace("1", on: left)
    let two = fixture.workspace("2", on: right)
    fixture.workspace("3", on: right)
    let result = fixture.render()

    #expect(result.output(at: CGPoint(x: 10, y: 10))?.con == left.id)
    #expect(result.output(at: CGPoint(x: 1500, y: 300))?.name == "Right")
    #expect(result.workspace(at: CGPoint(x: 10, y: 10)) == one.id)
    #expect(result.workspace(at: CGPoint(x: 1000, y: 0)) == two.id)
    #expect(result.output(at: CGPoint(x: 1800, y: 0)) == nil)
    #expect(result.workspace(at: CGPoint(x: 5000, y: 5000)) == nil)
    // An empty workspace has nothing to hit but is still found.
    #expect(result.target(at: CGPoint(x: 10, y: 10)) == nil)
}
