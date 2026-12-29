import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingTree

// Moving containers: by direction, to a mark, to a position, and swapping two.

/// Wraps `con` in a new container with `layout`, in its place, as i3's `split` does. New windows opened while
/// something in it has focus go into it.
@discardableResult
private func wrap(_ tree: Tree, _ con: Con, _ layout: Layout) -> Con {
    let parent = con.parent!
    let container = tree.makeCon(.con, layout: layout)
    container.parent = parent
    parent.nodes[parent.nodes.firstIndex(of: con)!] = container
    parent.focusOrder[parent.focusOrder.firstIndex(of: con)!] = container
    container.percent = con.percent
    container.nodes = [con]
    container.focusOrder = [con]
    con.parent = container
    con.percent = 1
    return container
}

private func vertical() -> TreeSettings {
    var settings = TreeSettings()
    settings.defaultOrientation = .vertical
    return settings
}

// MARK: Moving by direction, tiling

@Test func movingSwapsPlacesWithANeighbouringWindow() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    tree.activate(con(tree, "b"))
    con(tree, "b").percent = 0.5
    con(tree, "a").percent = 0.25
    con(tree, "c").percent = 0.25
    tree.events.removeAll()
    try tree.move(con(tree, "b"), .left)
    #expect(tree.dump() == "A{>1:H[b* a c]}")
    // Each keeps its share: the space moves along with the window.
    #expect(con(tree, "b").percent == 0.5)
    #expect(windowEvents(tree) == ["move:b"])
    try tree.move(con(tree, "b"), .right)
    try tree.move(con(tree, "b"), .right)
    #expect(tree.dump() == "A{>1:H[a c b*]}")
    expectSound(tree)
}

@Test func movingIntoANeighbouringBranchAcrossItsOrientationGoesAfterItsFocusedChild() throws {
    let tree = oneOutput()
    open(tree, "a")
    let b = open(tree, "b")
    wrap(tree, b, .splitv)
    open(tree, "c")
    open(tree, "d")
    tree.activate(con(tree, "c"))
    tree.activate(con(tree, "a"))
    #expect(tree.dump() == "A{>1:H[a* V[b c d]]}")
    try tree.move(con(tree, "a"), .right)
    #expect(tree.dump() == "A{>1:H[V[b c a* d]]}")
    expectSound(tree)
}

@Test func movingIntoANeighbouringBranchAlongItsOrientationGoesToItsNearEnd() throws {
    let tree = oneOutput(vertical())
    open(tree, "a")
    let b = open(tree, "b")
    wrap(tree, b, .splith)
    let c = open(tree, "c")
    wrap(tree, c, .splitv)
    open(tree, "d")
    tree.activate(con(tree, "a"))
    #expect(tree.dump() == "A{>1:V[a* H[b V[c d]]]}")
    // Down into H: across it, so into its focused child V; along V, so at its top.
    try tree.move(con(tree, "a"), .down)
    #expect(tree.dump() == "A{>1:V[H[b V[a* c d]]]}")
    expectSound(tree)
}

@Test func movingOutOfAContainerPlacesItBesideThatContainer() throws {
    let tree = oneOutput()
    open(tree, "a")
    let b = open(tree, "b")
    wrap(tree, b, .splitv)
    open(tree, "c")
    #expect(tree.dump() == "A{>1:H[a V[b c*]]}")
    try tree.move(con(tree, "c"), .right)
    #expect(tree.dump() == "A{>1:H[a V[b] c*]}")
    try tree.move(con(tree, "b"), .left)
    // V was left empty and went away.
    #expect(tree.dump() == "A{>1:H[a b c*]}")
    expectSound(tree)
}

@Test func movingAcrossTheWorkspaceOrientationTurnsTheWorkspace() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    try tree.move(con(tree, "b"), .up)
    // i3's `ws_force_orientation`: the old children are wrapped, the workspace turns vertical.
    #expect(tree.dump() == "A{>1:V[b* H[a]]}")
    #expect(abs(con(tree, "b").percent - 0.5) < 0.0001)
    open(tree, "c")
    try tree.move(con(tree, "c"), .left)
    #expect(tree.dump() == "A{>1:H[c* V[b H[a]]]}")
    expectSound(tree)
}

@Test func theMoveCommandLeavesFocusWhereItWas() throws {
    let tree = oneOutput()
    open(tree, "a")
    let b = open(tree, "b")
    wrap(tree, b, .splitv)
    open(tree, "c")
    tree.activate(con(tree, "a"))
    try tree.move(con(tree, "c"), .left)
    #expect(tree.dump() == "A{>1:H[a* c V[b]]}")
    try tree.move(con(tree, "c"), .up)
    #expect(tree.dump() == "A{>1:V[c H[a* V[b]]]}")
    expectSound(tree)
}

@Test func aWorkspaceCannotBeMovedInADirection() {
    let tree = oneOutput()
    #expect(throws: TreeError("Cannot move workspaces in a direction")) {
        try tree.move(tree.focusedWorkspace!, .left)
    }
    expectSound(tree)
}

// MARK: Moving by direction, across displays

@Test func aLoneWindowMovesToTheNextDisplayAndFocusFollows() throws {
    let tree = twoOutputs()
    open(tree, "a")
    tree.events.removeAll()
    try tree.move(con(tree, "a"), .right)
    #expect(tree.dump() == "A{>1:H[]} B{>2:H[a*]}")
    let events = tree.events
    #expect(workspaceEvents(tree) == ["focus:2"])
    tree.events = events
    #expect(windowEvents(tree) == ["move:a"])
    #expect(tree.previousWorkspaceName == "1")
    // There is no display further right: nothing happens.
    try tree.move(con(tree, "a"), .right)
    #expect(tree.dump() == "A{>1:H[]} B{>2:H[a*]}")
    #expect(tree.events.isEmpty)
    expectSound(tree)
}

@Test func aWindowAtTheEdgeOfItsWorkspaceEntersTheNextDisplayAtTheNearEdge() throws {
    let tree = twoOutputs()
    tree.show(workspace: tree.existingWorkspace(named: "2")!)
    open(tree, "x")
    open(tree, "y")
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    open(tree, "a")
    open(tree, "b")
    try tree.move(con(tree, "b"), .right)
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b* x y]}")
    try tree.move(con(tree, "b"), .left)
    #expect(tree.dump() == "A{>1:H[a b*]} B{>2:H[x y]}")
    try tree.move(con(tree, "x"), .left)
    // x was not focused: it arrives at the far end of 1, and focus stays on b.
    #expect(tree.dump() == "A{>1:H[a b* x]} B{>2:H[y]}")
    expectSound(tree)
}

@Test func theOnlyChildOfAContainerAtTheEdgeMovesToTheNextDisplay() throws {
    let tree = twoOutputs()
    open(tree, "a")
    let b = open(tree, "b")
    wrap(tree, b, .tabbed)
    try tree.move(con(tree, "b"), .right)
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b*]}")
    expectSound(tree)
}

@Test func anUnfocusedWindowOnAHiddenWorkspaceMovesWithoutTakingFocus() throws {
    let tree = twoOutputs()
    open(tree, "a")
    tree.show(workspace: tree.workspace(named: "3")!)
    open(tree, "h")
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    try tree.move(con(tree, "h"), .right)
    // 3 is left empty and hidden: it goes.
    #expect(tree.dump() == "A{>1:H[a*]} B{>2:H[h]}")
    expectSound(tree)
}

// MARK: Moving by direction, fullscreen and floating

@Test func aFullscreenWindowMovesOnlyToAnotherDisplay() throws {
    let tree = twoOutputs()
    open(tree, "a")
    open(tree, "b")
    tree.enableFullscreen(con(tree, "b"), mode: .output)
    try tree.move(con(tree, "b"), .left)
    #expect(tree.dump() == "A{>1:H[a b!*]} B{>2:H[]}")
    try tree.move(con(tree, "b"), .right)
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b!*]}")
    tree.disableFullscreen(con(tree, "b"))
    tree.enableFullscreen(con(tree, "b"), mode: .global)
    try tree.move(con(tree, "b"), .left)
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b!*]}")
    expectSound(tree)
}

@Test func aFullscreenWindowArrivingWhereOneIsFullscreenTakesItsPlace() throws {
    let tree = twoOutputs()
    tree.show(workspace: tree.existingWorkspace(named: "2")!)
    open(tree, "x")
    tree.enableFullscreen(con(tree, "x"), mode: .output)
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    open(tree, "a")
    tree.enableFullscreen(con(tree, "a"), mode: .output)
    try tree.move(con(tree, "a"), .right)
    #expect(tree.dump() == "A{>1:H[]} B{>2:H[a!* x]}")
    expectSound(tree)
}

@Test func aFloatingWindowMovesByPixels() throws {
    let tree = twoOutputs()
    let f = open(tree, "f", floating: true, frame: CGRect(x: 100, y: 100, width: 200, height: 100))
    let wrapper = f.parent!
    let start = wrapper.rect
    try tree.move(f, .right, pixels: 30)
    try tree.move(f, .down)
    #expect(wrapper.rect == start.offsetBy(dx: 30, dy: 10))
    // Entirely off every display: i3 leaves it where it is.
    try tree.move(f, .up, pixels: 5000)
    #expect(wrapper.rect == start.offsetBy(dx: 30, dy: 10))
    // Its centre lands on B: it belongs to B's workspace now, and focus goes with it.
    try tree.move(f, .right, pixels: 900)
    #expect(tree.dump() == "A{>1:H[]} B{>2:H[| f*]}")
    expectSound(tree)
}

@Test func aWindowInsideAFloatingContainerMovesOutOfIt() throws {
    let tree = oneOutput()
    open(tree, "a")
    let b = open(tree, "b")
    let split = wrap(tree, b, .splitv)
    open(tree, "c")
    tree.floatingEnable(split, automatic: false)
    #expect(tree.dump() == "A{>1:H[a | V[b c*]]}")
    try tree.move(con(tree, "c"), .left)
    #expect(tree.dump() == "A{>1:H[a c* | V[b]]}")
    // Right puts it at the start of the workspace, as i3's `attach_to_workspace` does.
    try tree.move(con(tree, "b"), .right)
    #expect(tree.dump() == "A{>1:H[b a c*]}")
    expectSound(tree)
}

@Test func aFocusedSplitContainerMovesAsAWhole() throws {
    let tree = oneOutput()
    open(tree, "a")
    let b = open(tree, "b")
    let split = wrap(tree, b, .splitv)
    open(tree, "c")
    tree.focusCon(split)
    try tree.move(split, .left)
    #expect(tree.dump() == "A{>1:H[V[b c]* a]}")
    try tree.move(split, .right)
    #expect(tree.dump() == "A{>1:H[a V[b c]*]}")
    expectSound(tree)
}

@Test func leavingAFloatingSplitKeepsOneChildInTheFloatingContainer() throws {
    let tree = oneOutput()
    open(tree, "a")
    let c = open(tree, "c")
    let split = wrap(tree, c, .splitv)
    let d = open(tree, "d")
    wrap(tree, d, .splith)
    open(tree, "e")
    tree.floatingEnable(split, automatic: false)
    #expect(tree.dump() == "A{>1:H[a | V[c H[d e*]]]}")
    try tree.move(c, .left)
    // `flatten(root)` would fold V's only child H into the floating container itself.
    #expect(tree.dump() == "A{>1:H[a c | V[H[d e*]]]}")
    expectSound(tree)
}

// MARK: Swapping

@Test func swappingOnTheFocusedWorkspaceKeepsFocusOnTheSameWindow() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    tree.activate(con(tree, "a"))
    con(tree, "a").percent = 0.5
    con(tree, "b").percent = 0.3
    con(tree, "c").percent = 0.2
    try tree.swap(con(tree, "a"), with: con(tree, "c"))
    #expect(tree.dump() == "A{>1:H[c b a*]}")
    // Each takes the other's share, so nothing changes size.
    #expect(con(tree, "c").percent == 0.5)
    #expect(con(tree, "a").percent == 0.2)
    // c took a's slot in the focus order (the head), then a was focused again.
    #expect(tree.focusedWorkspace!.focusOrder.map { $0.window!.title } == ["a", "c", "b"])
    expectSound(tree)
}

@Test func swappingWithAWindowOnAnotherWorkspaceLeavesFocusOnThisOne() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "x")
    tree.activate(con(tree, "a"))
    tree.show(workspace: tree.workspace(named: "2")!)
    open(tree, "b")
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    try tree.swap(con(tree, "a"), with: con(tree, "b"))
    // b took a's place, and with it the focus.
    #expect(tree.dump() == "A{>1:H[b* x] 2:H[a]}")
    try tree.swap(con(tree, "a"), with: con(tree, "b"))
    #expect(tree.dump() == "A{>1:H[a* x] 2:H[b]}")
    expectSound(tree)
}

@Test func swappingWorkspacesAndAncestorsIsRefused() throws {
    let tree = oneOutput()
    open(tree, "a")
    let b = open(tree, "b")
    let split = wrap(tree, b, .splitv)
    open(tree, "c")
    #expect(throws: TreeError("Only regular containers can be swapped")) {
        try tree.swap(tree.focusedWorkspace!, with: con(tree, "a"))
    }
    #expect(throws: TreeError("Cannot swap containers because they are in a parent-child relationship")) {
        try tree.swap(con(tree, "c"), with: split)
    }
    try tree.swap(con(tree, "a"), with: con(tree, "a"))
    #expect(tree.dump() == "A{>1:H[a V[b c*]]}")
    // A split container swaps as a whole.
    try tree.swap(split, with: con(tree, "a"))
    #expect(tree.dump() == "A{>1:H[V[b c*] a]}")
    expectSound(tree)
}

@Test func swappingAFloatingWindowWithATiledOneExchangesTheirFloatingState() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "x")
    let f = open(tree, "f", floating: true)
    let wrapper = f.parent!
    let frame = wrapper.rect
    tree.activate(con(tree, "a"))
    try tree.swap(con(tree, "a"), with: f)
    #expect(tree.dump() == "A{>1:H[f x | a*]}")
    #expect(con(tree, "a").isFloating && con(tree, "a").parent === wrapper)
    #expect(!f.isFloating)
    // The floating container stays where it was; the window that is in it now is shown there.
    #expect(wrapper.rect == frame)
    expectSound(tree)
}

@Test func swappingKeepsFullscreenWithThePlace() throws {
    let tree = oneOutput()
    open(tree, "a")
    tree.enableFullscreen(con(tree, "a"), mode: .output)
    tree.show(workspace: tree.workspace(named: "2")!)
    open(tree, "b")
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    tree.events.removeAll()
    try tree.swap(con(tree, "b"), with: con(tree, "a"))
    #expect(tree.dump() == "A{>1:H[b!*] 2:H[a]}")
    #expect(windowEvents(tree) == ["fullscreen_mode:a", "fullscreen_mode:b"])
    expectSound(tree)
}

@Test func swappingCarriesUrgencyToTheOtherWorkspace() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "x")
    tree.show(workspace: tree.workspace(named: "2")!)
    open(tree, "u")
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    tree.setUrgency(con(tree, "u"), true)
    let one = tree.existingWorkspace(named: "1")!, two = tree.existingWorkspace(named: "2")!
    #expect(two.urgent && !one.urgent)
    tree.events.removeAll()
    try tree.swap(con(tree, "a"), with: con(tree, "u"))
    #expect(tree.dump() == "A{>1:H[u^ x*] 2:H[a]}")
    #expect(one.urgent && !two.urgent)
    #expect(workspaceEvents(tree) == ["urgent:2", "urgent:1"])
    expectSound(tree)
}

@Test func swappingWithAScratchpadWindowBringsItOut() throws {
    let tree = oneOutput()
    open(tree, "a")
    let s = open(tree, "s", floating: true)
    let wrapper = s.parent!
    s.scratchpadState = .fresh
    tree.move(wrapper, toWorkspace: tree.scratchpadWorkspace, fixCoordinates: true, dontWarp: true, ignoreFocus: false)
    #expect(tree.dump() == "A{>1:H[a*]} scratch{s}")
    try tree.swap(con(tree, "a"), with: s)
    #expect(tree.dump() == "A{>1:H[s*]} scratch{a}")
    #expect(con(tree, "a").isFloating && !s.isFloating)
    expectSound(tree)
}

// MARK: Moving to a mark

@Test func movingToAMarkPutsTheContainerBesideTheMarkedOne() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    con(tree, "b").marks = ["m"]
    tree.activate(con(tree, "a"))
    tree.events.removeAll()
    try tree.move(con(tree, "a"), toMark: "m")
    #expect(tree.dump() == "A{>1:H[b a* c]}")
    #expect(windowEvents(tree) == ["move:a"])
    expectSound(tree)
}

@Test func movingToAMarkedSplitContainerPutsItBesideTheFocusedChild() throws {
    let tree = oneOutput()
    open(tree, "a")
    let x = open(tree, "x")
    let tabs = wrap(tree, x, .tabbed)
    open(tree, "y")
    open(tree, "z")
    tree.activate(con(tree, "y"))
    tabs.marks = ["t"]
    tree.activate(con(tree, "a"))
    try tree.move(con(tree, "a"), toMark: "t")
    // A new tab right behind the focused tab.
    #expect(tree.dump() == "A{>1:H[T[x y a* z]]}")
    expectSound(tree)
}

@Test func movingToAMarkOnAnotherWorkspaceLeavesFocusHere() throws {
    let tree = twoOutputs()
    open(tree, "a")
    open(tree, "b")
    tree.show(workspace: tree.workspace(named: "3")!)
    open(tree, "m")
    con(tree, "m").marks = ["m"]
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    try tree.move(con(tree, "b"), toMark: "m")
    #expect(tree.dump() == "A{>1:H[a*] 3:H[m b]} B{>2:H[]}")
    // A floating mark: the container goes to its workspace, beside what is focused there.
    let f = open(tree, "f", floating: true)
    f.marks = ["f"]
    try tree.move(con(tree, "m"), toMark: "f")
    #expect(tree.dump() == "A{>1:H[a m | f*] 3:H[b]} B{>2:H[]}")
    // A marked empty workspace (shown on B) takes the container in.
    tree.existingWorkspace(named: "2")!.marks = ["w"]
    try tree.move(con(tree, "a"), toMark: "w")
    #expect(tree.dump() == "A{>1:H[m | f*] 3:H[b]} B{>2:H[a]}")
    expectSound(tree)
}

@Test func impossibleMovesToAMarkAreRefused() throws {
    let tree = oneOutput()
    open(tree, "a")
    let b = open(tree, "b")
    let split = wrap(tree, b, .splitv)
    open(tree, "c")
    con(tree, "c").marks = ["c"]
    con(tree, "a").marks = ["a"]
    #expect(throws: TreeError("Found no container with mark \"nope\"")) { try tree.move(con(tree, "a"), toMark: "nope") }
    #expect(throws: TreeError("Cannot move the container to or inside itself")) { try tree.move(con(tree, "a"), toMark: "a") }
    #expect(throws: TreeError("Cannot move the container to or inside itself")) { try tree.move(split, toMark: "c") }
    let s = open(tree, "s", floating: true)
    tree.events.removeAll()
    // Into the scratchpad by hand, as the scratchpad commands would.
    let wrapper = s.parent!
    tree.detach(wrapper)
    tree.attach(wrapper, to: tree.scratchpadWorkspace, ignoreFocus: true)
    tree.activate(con(tree, "c"))
    s.marks = ["s"]
    #expect(throws: TreeError("Cannot move a container to a mark in the scratchpad")) { try tree.move(con(tree, "a"), toMark: "s") }
    #expect(tree.dump() == "A{>1:H[a V[b c*]]} scratch{s}")
    expectSound(tree)
}

@Test func movingToAMarkBesideAFullscreenWindowKeepsTheFocusPathWhole() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let f = open(tree, "f", floating: true)
    tree.enableFullscreen(f, mode: .output)
    // Focus on b although f is fullscreen, as a command with criteria can leave it.
    tree.activate(con(tree, "b"))
    con(tree, "a").marks = ["m"]
    try tree.move(con(tree, "b"), toMark: "m")
    #expect(tree.dump() == "A{>1:H[a b* | f!]}")
    #expect(tree.focusedWorkspace!.focusOrder.first === con(tree, "b"))
    expectSound(tree)
}

// MARK: Moving floating windows to a position

private func menuBarDisplay(_ name: String, x: CGFloat = 0) -> OutputInfo {
    OutputInfo(name: name, uuid: name, frame: CGRect(x: x, y: 0, width: 1000, height: 600),
               visibleFrame: CGRect(x: x, y: 25, width: 1000, height: 575), isPrimary: x == 0, scale: 2)
}

@Test func floatingWindowsMoveToAPositionOnTheScreen() throws {
    let tree = Tree()
    tree.addOutput(menuBarDisplay("A"))
    tree.addOutput(menuBarDisplay("B", x: 1000))
    let f = open(tree, "f", floating: true, frame: CGRect(x: 100, y: 100, width: 200, height: 100))
    let wrapper = f.parent!
    let size = wrapper.rect.size
    // As in i3, the numbers are coordinates of the screen, with or without `absolute`.
    try tree.moveFloating(f, .position(x: 10, xIsPPT: false, y: 20, yIsPPT: false, absolute: false))
    #expect(wrapper.rect == CGRect(origin: CGPoint(x: 10, y: 20), size: size))
    try tree.moveFloating(f, .position(x: 30, xIsPPT: false, y: 40, yIsPPT: false, absolute: true))
    #expect(wrapper.rect == CGRect(origin: CGPoint(x: 30, y: 40), size: size))
    // A percentage is of the output's size.
    try tree.moveFloating(f, .position(x: 50, xIsPPT: true, y: 20, yIsPPT: true, absolute: false))
    #expect(wrapper.rect == CGRect(origin: CGPoint(x: 500, y: 120), size: size))
    try tree.moveFloating(f, .position(x: 10, xIsPPT: false, y: 35, yIsPPT: false, absolute: false))
    #expect(wrapper.rect.origin == CGPoint(x: 10, y: 35))
    #expect(throws: TreeError("Cannot move window/container out of bounds.")) {
        try tree.moveFloating(f, .position(x: 5000, xIsPPT: false, y: 0, yIsPPT: false, absolute: true))
    }
    #expect(wrapper.rect.origin == CGPoint(x: 10, y: 35))
    // Onto the other display: it changes workspace, focus going along.
    try tree.moveFloating(f, .position(x: 1300, xIsPPT: false, y: 100, yIsPPT: false, absolute: true))
    #expect(tree.dump() == "A{>1:H[]} B{>2:H[| f*]}")
    expectSound(tree)
}

@Test func floatingWindowsMoveToTheCentre() throws {
    let tree = Tree()
    tree.addOutput(menuBarDisplay("A"))
    let f = open(tree, "f", floating: true, frame: CGRect(x: 100, y: 100, width: 200, height: 100))
    let wrapper = f.parent!
    let size = wrapper.rect.size
    try tree.moveFloating(f, .center(absolute: false))
    #expect(wrapper.rect.origin == CGPoint(x: (500 - size.width / 2).rounded(), y: (25 + 287.5 - size.height / 2).rounded()))
    try tree.moveFloating(f, .center(absolute: true))
    #expect(wrapper.rect.origin == CGPoint(x: (500 - size.width / 2).rounded(), y: (300 - size.height / 2).rounded()))
    expectSound(tree)
}

@Test func floatingWindowsMoveToThePointerKeepingOnItsDisplay() throws {
    let tree = twoOutputs()
    let f = open(tree, "f", floating: true, frame: CGRect(x: 100, y: 100, width: 200, height: 100))
    let wrapper = f.parent!
    let size = wrapper.rect.size
    try tree.moveFloating(f, .point(CGPoint(x: 400, y: 300)))
    #expect(wrapper.rect.midX == 400 && wrapper.rect.midY == 300)
    // Near the corner of A: it stays on A, in the corner.
    try tree.moveFloating(f, .point(CGPoint(x: 990, y: 590)))
    #expect(wrapper.rect == CGRect(x: 1000 - size.width, y: 600 - size.height, width: size.width, height: size.height))
    // A pointer off every display moves nothing.
    try tree.moveFloating(f, .point(CGPoint(x: -50, y: -50)))
    #expect(wrapper.rect.maxX == 1000)
    try tree.moveFloating(f, .point(CGPoint(x: 1500, y: 300)))
    #expect(tree.dump() == "A{>1:H[]} B{>2:H[| f*]}")
    expectSound(tree)
}

@Test func onlyFloatingContainersMoveToAPosition() throws {
    let tree = oneOutput()
    open(tree, "a")
    let b = open(tree, "b")
    let split = wrap(tree, b, .splitv)
    open(tree, "c")
    tree.floatingEnable(split, automatic: false)
    let notFloating = TreeError("Cannot change position of a window/container because it is not floating.")
    #expect(throws: notFloating) { try tree.moveFloating(con(tree, "a"), .center(absolute: false)) }
    #expect(throws: notFloating) { try tree.moveFloating(con(tree, "a"), .point(.zero)) }
    // Something inside a floating container centres it, but only the floating container takes a position.
    #expect(throws: notFloating) {
        try tree.moveFloating(con(tree, "c"), .position(x: 0, xIsPPT: false, y: 0, yIsPPT: false, absolute: true))
    }
    try tree.moveFloating(con(tree, "c"), .center(absolute: true))
    #expect(split.parent!.rect.midX == 500)
    try tree.moveFloating(split, .position(x: 0, xIsPPT: false, y: 0, yIsPPT: false, absolute: true))
    #expect(split.parent!.rect.origin == .zero)
    expectSound(tree)
}

// MARK: Random

@Test func randomMovesKeepTheTreeSound() {
    for seed in UInt64(1)...10 {
        var generator = SeededGenerator(seed: seed)
        let tree = oneOutput()
        tree.addOutput(display("B", x: 1000))
        var titles = 0
        var trace: [String] = []
        for step in 0..<400 {
            let windows = tree.allCons.filter { $0.window != nil && $0.workspace?.isInternal == false }
            // Everything that can be named in a command: windows (the scratchpad's too), split containers,
            // floating containers and workspaces.
            let named = tree.allCons.filter { $0.kind != .root && $0.kind != .output && !($0.kind == .workspace && $0.isInternal) }
            var operation = ""
            switch Int.random(in: 0..<21, using: &generator) {
            case 0, 1, 2:
                titles += 1
                open(tree, "w\(titles)", floating: Int.random(in: 0..<4, using: &generator) == 0, focus: Bool.random(using: &generator))
            case 3:
                if let window = windows.randomElement(using: &generator) { tree.unmanage(window) }
            case 4:
                if let workspace = tree.workspace(named: String(Int.random(in: 1...4, using: &generator))) { tree.show(workspace: workspace) }
            case 5:
                if let window = windows.randomElement(using: &generator) { tree.focus(window) }
            case 6:
                if let window = windows.randomElement(using: &generator) {
                    if window.isFloating {
                        tree.floatingDisable(window)
                    } else if !window.hasParent(tree.focused) {
                        // Not while focus is on a split container that holds the window: `floatingEnable` then puts
                        // the floating container in front of the focused one in the workspace's focus order.
                        tree.floatingEnable(window, automatic: false)
                    }
                }
            case 7:
                if let window = windows.randomElement(using: &generator) { tree.toggleFullscreen(window, mode: Bool.random(using: &generator) ? .output : .global) }
            case 8:
                // Into the scratchpad, as `move scratchpad` does.
                if let window = windows.filter(\.isFloating).randomElement(using: &generator), let wrapper = window.parent {
                    window.scratchpadState = .fresh
                    tree.move(wrapper, toWorkspace: tree.scratchpadWorkspace, fixCoordinates: true, dontWarp: true, ignoreFocus: false)
                }
            case 9:
                if let window = windows.randomElement(using: &generator) { tree.setUrgency(window, Bool.random(using: &generator)) }
            case 10:
                if let window = windows.randomElement(using: &generator) {
                    let mark = "m\(Int.random(in: 0..<3, using: &generator))"
                    for other in tree.allCons { other.marks.removeAll { $0 == mark } }
                    (Bool.random(using: &generator) ? window : (window.parent ?? window)).marks.append(mark)
                }
            case 11, 12, 13, 14:
                if let con = (Bool.random(using: &generator) ? tree.focused : named.randomElement(using: &generator)) {
                    let direction = Direction.allCases.randomElement(using: &generator)!
                    operation = "move \(con) \(direction)"
                    try? tree.move(con, direction, pixels: Int.random(in: 1...600, using: &generator))
                }
            case 15, 16:
                if let first = named.randomElement(using: &generator), let second = named.randomElement(using: &generator) {
                    operation = "swap \(first) \(second)"
                    try? tree.swap(first, with: second)
                }
            case 17:
                if let con = named.randomElement(using: &generator) {
                    let mark = "m\(Int.random(in: 0..<3, using: &generator))"
                    operation = "move \(con) to mark \(mark)"
                    try? tree.move(con, toMark: mark)
                }
            case 18:
                if let con = named.randomElement(using: &generator) {
                    let move: FloatingMove
                    switch Int.random(in: 0..<3, using: &generator) {
                    case 0:
                        move = .position(x: Int.random(in: -200...2200, using: &generator), xIsPPT: Bool.random(using: &generator),
                                         y: Int.random(in: -200...800, using: &generator), yIsPPT: false, absolute: Bool.random(using: &generator))
                    case 1: move = .center(absolute: Bool.random(using: &generator))
                    default: move = .point(CGPoint(x: Int.random(in: -100...2100, using: &generator), y: Int.random(in: -100...700, using: &generator)))
                    }
                    operation = "move \(con) \(move)"
                    try? tree.moveFloating(con, move)
                }
            case 19:
                // Split a tiled window, so that the trees have depth.
                if let window = windows.filter({ !$0.isInsideFloating }).randomElement(using: &generator) {
                    wrap(tree, window, [.splith, .splitv, .tabbed, .stacked].randomElement(using: &generator)!)
                }
            default:
                if tree.outputs.count < 3 {
                    tree.addOutput(display("O\(step)", x: CGFloat(1000 * tree.outputs.count)))
                } else if let output = tree.outputs.randomElement(using: &generator) {
                    tree.removeOutput(output)
                }
            }
            trace.append(operation + " -> " + tree.dump())
            let problems = tree.validate()
            if !problems.isEmpty {
                Issue.record("seed \(seed) step \(step): \(problems.joined(separator: "; "))\n\(trace.suffix(4).joined(separator: "\n"))")
                return
            }
        }
    }
}


@Test func joinMergesWindowIntoNeighbourSplitOrBranchAndKeepsFocus() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    #expect(tree.dump() == "A{>1:H[a b c*]}")

    tree.activate(con(tree, "b"))
    try tree.join(con(tree, "b"), .left)
    #expect(tree.dump() == "A{>1:H[V[a b*] c]}")
    #expect(tree.focused === con(tree, "b"))
    expectSound(tree)

    tree.activate(con(tree, "c"))
    try tree.join(con(tree, "c"), .left)
    #expect(tree.dump() == "A{>1:H[V[a b c*]]}")
    #expect(tree.focused === con(tree, "c"))
    expectSound(tree)

    try tree.join(con(tree, "c"), .up)
    #expect(tree.dump() == "A{>1:H[V[a H[b c*]]]}")
    #expect(tree.focused === con(tree, "c"))
    expectSound(tree)

    try tree.join(con(tree, "c"), .right)
    #expect(tree.dump() == "A{>1:H[V[a H[b c*]]]}")
    expectSound(tree)

    tree.activate(con(tree, "a"))
    try tree.join(con(tree, "a"), .down)
    #expect(tree.dump() == "A{>1:H[b c a*]}")
    #expect(tree.focused === con(tree, "a"))
    expectSound(tree)
}

@Test func joinOfTwoWindowsPromotesVerticalSplitAndRejectsWorkspace() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    #expect(tree.dump() == "A{>1:H[a b*]}")

    try tree.join(con(tree, "b"), .left)
    #expect(tree.dump() == "A{>1:H[V[a b*]]}")
    #expect(tree.focused === con(tree, "b"))
    expectSound(tree)

    tree.activate(con(tree, "a"))
    try tree.join(con(tree, "a"), .down)
    #expect(tree.dump() == "A{>1:H[a* b]}")
    #expect(tree.focused === con(tree, "a"))
    expectSound(tree)

    let workspace = try #require(con(tree, "a").workspace)
    #expect(throws: TreeError.self) { try tree.join(workspace, .left) }
}
