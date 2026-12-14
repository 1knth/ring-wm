import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingRender

// Fullscreen containers (i3's render_output shortcut) and floating containers (render_root).

@Test func fullscreenWindowFillsTheVisibleFrameAndCoversTheWorkspace() {
    let fixture = Fixture {
        $0.gaps = Gaps(inner: 10, top: 5, right: 5, bottom: 5, left: 5)
        $0.reserved = ["*": Gaps(top: 30)]
    }
    let output = fixture.output(frame: rect(0, 0, 1000, 600), visibleFrame: rect(0, 25, 1000, 575))
    let workspace = fixture.workspace(on: output)
    let a = fixture.window("A", in: workspace, border: .normal)
    let b = fixture.window("B", in: workspace)
    let floating = fixture.floatingWindow("F", frame: rect(100, 100, 300, 200), on: workspace)
    a.fullscreenMode = .output
    fixture.focus(a)
    let result = fixture.render()

    // No reserve, no gaps, no border, no title bar.
    #expect(a.rect == rect(0, 25, 1000, 575))
    #expect(a.windowRect == rect(0, 25, 1000, 575))
    #expect(a.decoRect == .zero)
    #expect(result.placement(of: a) == WindowPlacement(window: a.windowID, con: a.id, frame: rect(0, 25, 1000, 575),
                                                       isVisible: true, outputUUID: "uuid-Main", isFloating: false,
                                                       isFullscreen: true, workspace: workspace.id))
    // What the fullscreen window covers is not to be seen in the workspace, shown or not.
    #expect(result.placement(of: b)?.isShownInWorkspace == false)
    #expect(result.placement(of: floating)?.isShownInWorkspace == false)
    #expect(result.border(of: a) == nil)
    #expect(result.titleBars.isEmpty)

    // Everything else is hidden, but laid out as if nothing were fullscreen.
    #expect(!result.isVisible(b))
    #expect(b.rect == rect(505, 70, 480, 515))
    #expect(result.placement(of: b)?.frame == rect(507, 72, 476, 511))
    #expect(result.placement(of: b)?.isFullscreen == false)
    #expect(!result.isVisible(floating))
    #expect(result.borders.isEmpty)

    #expect(result.stacking == [a.windowID])
    #expect(result.workspaceStacking == [WorkspaceStacking(workspace: workspace.id, outputUUID: "uuid-Main",
                                                           windows: [a.windowID])])
    #expect(result.focusedWindow == a.windowID)
}

@Test func globalFullscreenStaysOnItsOwnOutput() {
    let fixture = Fixture()
    let left = fixture.output("Left", frame: rect(0, 0, 1000, 600))
    let right = fixture.output("Right", frame: rect(1000, 0, 800, 600), visibleFrame: rect(1000, 25, 800, 575),
                               primary: false)
    let l = fixture.window("L", in: fixture.workspace("1", on: left))
    let two = fixture.workspace("2", on: right)
    let r = fixture.window("R", in: two)
    let other = fixture.window("O", in: two)
    r.fullscreenMode = .global
    let result = fixture.render()

    #expect(r.rect == rect(1000, 25, 800, 575))
    #expect(result.isVisible(r))
    #expect(result.placement(of: r)?.isFullscreen == true)
    #expect(!result.isVisible(other))
    #expect(result.isVisible(l))
    #expect(l.rect == rect(0, 0, 1000, 600))
}

@Test func fullscreenSplitContainerLaysOutItsChildrenWithGaps() {
    let fixture = Fixture { $0.gaps = Gaps(inner: 10) }
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let column = fixture.container(.splitv, in: workspace)
    let b = fixture.window("B", in: column)
    let c = fixture.window("C", in: column)
    column.fullscreenMode = .output
    let result = fixture.render()

    #expect(column.rect == rect(0, 0, 1000, 600))
    // Only a neighbour inside the fullscreen container halves a gap.
    #expect(b.rect == rect(10, 10, 980, 285))
    #expect(c.rect == rect(10, 305, 980, 285))
    #expect(result.isVisible(b))
    #expect(result.isVisible(c))
    #expect(result.placement(of: b)?.isFullscreen == true)
    #expect(result.border(of: b)?.widths == EdgeWidths(top: 2, right: 2, bottom: 2, left: 2))
    #expect(!result.isVisible(a))
    #expect(a.rect == rect(10, 10, 485, 580))
    #expect(result.stacking == [b.windowID, c.windowID])
}

@Test func fullscreenOnAHiddenWorkspaceStaysHidden() {
    let fixture = Fixture()
    let output = fixture.output()
    let one = fixture.workspace("1", on: output)
    let two = fixture.workspace("2", on: output)
    let a = fixture.window("A", in: one)
    let x = fixture.window("X", in: two)
    x.fullscreenMode = .output
    let result = fixture.render()

    // Not on screen, but the one window to be seen in its workspace.
    #expect(result.placement(of: x) == WindowPlacement(window: x.windowID, con: x.id, frame: rect(0, 0, 1000, 600),
                                                       isVisible: false, outputUUID: "uuid-Main", isFloating: false,
                                                       isFullscreen: true, workspace: two.id, isShownInWorkspace: true))
    #expect(result.isVisible(a))
    #expect(result.stacking == [a.windowID])
}

@Test func fullscreenFloatingWindowLeavesItsWrapperAlone() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let a = fixture.window("A", in: workspace)
    let floating = fixture.floatingWindow("F", frame: rect(100, 100, 300, 200), on: workspace)
    floating.fullscreenMode = .output
    let result = fixture.render()

    #expect(floating.rect == rect(0, 0, 1000, 600))
    #expect(floating.windowRect == rect(0, 0, 1000, 600))
    #expect(floating.parent?.rect == rect(100, 100, 300, 200))
    #expect(result.placement(of: floating)?.isFloating == true)
    #expect(result.placement(of: floating)?.isFullscreen == true)
    #expect(result.isVisible(floating))
    #expect(!result.isVisible(a))
    #expect(result.stacking == [floating.windowID])
}

@Test func fullscreenChildOfATabbedContainerShowsWhicheverTabIsInFront() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tabs = fixture.container(.tabbed, in: workspace)
    let a = fixture.window("A", in: tabs)
    let b = fixture.window("B", in: tabs)
    b.fullscreenMode = .output
    let result = fixture.render()

    #expect(b.rect == rect(0, 0, 1000, 600))
    #expect(b.decoRect == .zero)
    #expect(result.isVisible(b))
    #expect(!result.isVisible(a))
    #expect(result.titleBars.isEmpty)
}

@Test func floatingWindowTakesItsFrameFromItsWrapper() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let tiled = fixture.window("T", in: workspace)
    let floating = fixture.floatingWindow("F", frame: rect(100, 100, 400, 300), on: workspace)
    let wrapper = floating.parent!
    let result = fixture.render()

    #expect(wrapper.rect == rect(100, 100, 400, 300))
    #expect(wrapper.windowRect == .zero)
    #expect(wrapper.decoRect == .zero)
    #expect(floating.rect == rect(100, 100, 400, 300))
    #expect(floating.windowRect == rect(102, 102, 396, 296))
    #expect(result.placement(of: floating)?.isFloating == true)
    #expect(result.placement(of: tiled)?.isFloating == false)
    #expect(result.isVisible(floating))
    #expect(result.border(of: floating)?.rect == rect(100, 100, 400, 300))
    #expect(result.border(of: floating)?.indicator == nil)
    #expect(result.windows.map(\.con) == [tiled.id, floating.id])
}

@Test func floatingWindowWithANormalBorderHasATitleBar() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let floating = fixture.floatingWindow("F", frame: rect(100, 100, 400, 300), on: workspace, border: .normal)
    let result = fixture.render()

    #expect(floating.decoRect == rect(100, 100, 400, 22))
    #expect(floating.windowRect == rect(102, 122, 396, 276))
    #expect(result.titleBar(of: floating.id)?.kind == .window)
    #expect(result.border(of: floating)?.widths == EdgeWidths(top: 0, right: 2, bottom: 2, left: 2))
}

@Test func floatingWrapperCanHoldATabbedContainer() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let wrapper = fixture.floatingWrapper(rect(200, 200, 600, 400), on: workspace)
    let tabs = fixture.container(.tabbed, in: wrapper)
    let a = fixture.window("A", in: tabs)
    let b = fixture.window("B", in: tabs)
    let result = fixture.render()

    #expect(tabs.rect == rect(200, 200, 600, 400))
    #expect(a.decoRect == rect(200, 200, 300, 22))
    #expect(b.decoRect == rect(500, 200, 300, 22))
    #expect(a.rect == rect(200, 222, 600, 378))
    #expect(result.placement(of: a)?.isFloating == true)
    #expect(result.isVisible(a))
    #expect(!result.isVisible(b))
    #expect(result.titleBar(of: tabs.id) != nil)
}

@Test func fractionalFloatingFramesRoundTheirEdges() {
    let fixture = Fixture()
    let workspace = fixture.singleWorkspace()
    let floating = fixture.floatingWindow("F", frame: rect(100.4, 100.6, 400.2, 299.7), on: workspace)
    fixture.render()

    #expect(floating.parent?.rect == rect(100.4, 100.6, 400.2, 299.7))
    #expect(floating.rect == rect(100, 101, 401, 299))
}

@Test func floatingWindowsOnHiddenWorkspacesAreLaidOutButHidden() {
    let fixture = Fixture()
    let output = fixture.output()
    fixture.workspace("1", on: output)
    let two = fixture.workspace("2", on: output)
    let floating = fixture.floatingWindow("F", frame: rect(10, 10, 100, 100), on: two)
    let result = fixture.render()

    #expect(floating.windowRect == rect(12, 12, 96, 96))
    #expect(!result.isVisible(floating))
    #expect(result.placement(of: floating)?.outputUUID == "uuid-Main")
    #expect(result.borders.isEmpty)
}
