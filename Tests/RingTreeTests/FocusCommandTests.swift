import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingTree

private func settings(wrapping: TreeSettings.FocusWrapping) -> TreeSettings {
    var settings = TreeSettings()
    settings.focusWrapping = wrapping
    return settings
}

/// Wraps a container in a new split container with the given layout, the way `split v` does it.
@discardableResult
private func wrap(_ tree: Tree, _ con: Con, _ layout: Layout) -> Con {
    let parent = con.parent!
    let split = tree.makeCon(.con, layout: layout)
    let index = parent.nodes.firstIndex { $0 === con }!
    let focusIndex = parent.focusOrder.firstIndex { $0 === con }!
    split.parent = parent
    split.percent = con.percent
    parent.nodes[index] = split
    parent.focusOrder[focusIndex] = split
    con.parent = split
    con.percent = 1
    split.nodes = [con]
    split.focusOrder = [con]
    return split
}

// MARK: Direction

@Test func focusMovesToTheSiblingThatWay() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    tree.activate(con(tree, "b"))
    tree.focusDirection(.left)
    #expect(tree.dump() == "A{>1:H[a* b c]}")
    tree.focusDirection(.right)
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[a b c*]}")
    // Up and down find no vertical container and no output there: nothing happens.
    tree.focusDirection(.up)
    tree.focusDirection(.down)
    #expect(tree.dump() == "A{>1:H[a b c*]}")
    expectSound(tree)
}

@Test func focusWalksUpToAContainerOfTheRightOrientation() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    wrap(tree, con(tree, "b"), .splitv)
    open(tree, "c")
    #expect(tree.dump() == "A{>1:H[a V[b c*]]}")
    tree.focusDirection(.left)
    #expect(tree.dump() == "A{>1:H[a* V[b c]]}")
    // Into a container, focus lands on the child that had it last.
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[a V[b c*]]}")
    tree.focusDirection(.up)
    #expect(tree.dump() == "A{>1:H[a V[b* c]]}")
    expectSound(tree)
}

@Test func tabbedCountsAsHorizontalAndStackedAsVertical() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    tree.workspace(named: "1")!.layout = .stacked
    tree.focusDirection(.up)
    #expect(tree.dump() == "A{>1:S[a* b]}")
    tree.workspace(named: "1")!.layout = .tabbed
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:T[a b*]}")
    expectSound(tree)
}

@Test func focusWrapsAtTheEdgeByDefault() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    wrap(tree, con(tree, "b"), .splitv)
    open(tree, "c")
    tree.focusDirection(.right)
    // Nothing to the right of the vertical container: round to the first child of the workspace.
    #expect(tree.dump() == "A{>1:H[a* V[b c]]}")
    tree.focusDirection(.left)
    #expect(tree.dump() == "A{>1:H[a V[b c*]]}")
    // At the bottom of the vertical container, wrapping goes round inside it.
    tree.focusDirection(.down)
    #expect(tree.dump() == "A{>1:H[a V[b* c]]}")
    expectSound(tree)
}

@Test func focusWrappingNoStopsAtTheEdge() {
    let tree = oneOutput(settings(wrapping: .no))
    open(tree, "a")
    open(tree, "b")
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[a b*]}")
    tree.focusDirection(.left)
    tree.focusDirection(.left)
    #expect(tree.dump() == "A{>1:H[a* b]}")
    expectSound(tree)
}

@Test func focusWrappingForceWrapsInTheInnermostContainer() {
    let tree = oneOutput(settings(wrapping: .force))
    open(tree, "a")
    open(tree, "b")
    wrap(tree, con(tree, "b"), .splith)
    open(tree, "c")
    #expect(tree.dump() == "A{>1:H[a H[b c*]]}")
    // Plain wrapping would go on to a; force wraps round inside the inner container.
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[a H[b* c]]}")
    expectSound(tree)
}

@Test func focusWrappingForceGoesNowhereWhenFullscreenBlocksTheNextSibling() {
    let tree = twoOutputs(settings(wrapping: .force))
    open(tree, "a")
    open(tree, "c")
    open(tree, "b")
    tree.enableFullscreen(con(tree, "b"), mode: .output)
    // From a, c is next but the fullscreen window covers it: force does not look further.
    tree.focusDirection(.right, from: con(tree, "a"))
    #expect(tree.dump() == "A{>1:H[a c b!*]} B{>2:H[]}")
    // Plain wrapping finds nothing it may focus on the workspace and goes on to the next output.
    tree.settings.focusWrapping = .yes
    tree.focusDirection(.right, from: con(tree, "a"))
    #expect(tree.dump() == "A{>1:H[a c b!]} B{>2:H[]*}")
    expectSound(tree)
}

@Test func focusCrossesToTheOutputThatWay() {
    let tree = twoOutputs()
    open(tree, "a")
    open(tree, "b")
    _ = workspaceEvents(tree)
    tree.focusDirection(.right)
    // B shows an empty workspace: it gets focus itself.
    #expect(tree.dump() == "A{>1:H[a b]} B{>2:H[]*}")
    #expect(workspaceEvents(tree) == ["focus:2"])
    open(tree, "c")
    open(tree, "d")
    tree.activate(con(tree, "c"))
    tree.focusDirection(.left)
    // Not wrapping round on B: there is an output to the left, and focus lands on what A focused last.
    #expect(tree.dump() == "A{>1:H[a b*]} B{>2:H[c d]}")
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[a b]} B{>2:H[c* d]}")
    // Nothing to the right of B: wrapping goes round on B.
    tree.focusDirection(.right)
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[a b]} B{>2:H[c* d]}")
    expectSound(tree)
}

@Test func focusOnAnotherOutputPrefersTilingUnlessSomethingIsFullscreen() {
    let tree = twoOutputs()
    open(tree, "a")
    tree.focus(tree.workspace(named: "2")!)
    open(tree, "b")
    open(tree, "f", floating: true)
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b | f*]}")
    // Left from the only floating window goes round to itself, not to another output.
    tree.focusDirection(.left)
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b | f*]}")
    tree.focus(con(tree, "a"))
    tree.focusDirection(.right)
    // The floating window was focused last on 2, but crossing outputs lands on the tiling window.
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b* | f]}")
    tree.enableFullscreen(con(tree, "f"), mode: .output)
    tree.focusDirection(.left)
    #expect(tree.dump() == "A{>1:H[a*]} B{>2:H[b | f!]}")
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b | f!*]}")
    expectSound(tree)
}

@Test func focusWrappingWorkspaceNeverLeavesTheWorkspace() {
    let tree = twoOutputs(settings(wrapping: .workspace))
    open(tree, "a")
    open(tree, "b")
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[a* b]} B{>2:H[]}")
    // From the workspace itself (an empty one has focus) focus may go to the next output.
    tree.focus(tree.workspace(named: "2")!)
    tree.focusDirection(.left)
    #expect(tree.dump() == "A{>1:H[a* b]} B{>2:H[]}")
    expectSound(tree)
}

@Test func focusWrappingNoGoesToTheNextOutputOrNowhere() {
    let tree = twoOutputs(settings(wrapping: .no))
    open(tree, "a")
    open(tree, "b")
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[a b]} B{>2:H[]*}")
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[a b]} B{>2:H[]*}")
    expectSound(tree)
}

@Test func outOfAFullscreenContainerFocusGoesToTheNextOutput() {
    let tree = twoOutputs()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    tree.enableFullscreen(con(tree, "b"), mode: .output)
    // Not to c, which the fullscreen window covers, but on to B.
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[a b! c]} B{>2:H[]*}")
    // Back on A focus lands on the fullscreen window, and from there nothing is to the left.
    tree.focusDirection(.left)
    #expect(tree.focused === con(tree, "b"))
    tree.focusDirection(.left)
    #expect(tree.dump() == "A{>1:H[a b!* c]} B{>2:H[]}")
    expectSound(tree)
}

@Test func insideAFullscreenContainerFocusMovesBetweenItsChildren() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let split = wrap(tree, con(tree, "b"), .splitv)
    open(tree, "c")
    tree.enableFullscreen(split, mode: .output)
    tree.activate(con(tree, "b"))
    tree.focusDirection(.down)
    #expect(tree.dump() == "A{>1:H[a V[b c*]!]}")
    // Wrapping stays inside, and left leads nowhere: a is covered and there is no other output.
    tree.focusDirection(.down)
    #expect(tree.focused === con(tree, "b"))
    tree.focusDirection(.left)
    #expect(tree.focused === con(tree, "b"))
    expectSound(tree)
}

@Test func aGloballyFullscreenContainerKeepsFocusOnItsOutput() {
    let tree = twoOutputs()
    open(tree, "a")
    open(tree, "b")
    tree.enableFullscreen(con(tree, "b"), mode: .global)
    tree.focusDirection(.right)
    tree.focusDirection(.left)
    #expect(tree.dump() == "A{>1:H[a b!*]} B{>2:H[]}")
    expectSound(tree)
}

@Test func leftAndRightGoRoundTheFloatingWindowsAndRaiseThem() {
    let tree = oneOutput()
    open(tree, "t")
    open(tree, "f1", floating: true)
    open(tree, "f2", floating: true)
    open(tree, "f3", floating: true)
    #expect(tree.dump() == "A{>1:H[t | f1 f2 f3*]}")
    tree.focusDirection(.left)
    // f2 comes to the front; the others keep their order round the ring: f3, f1, then f2.
    #expect(tree.dump() == "A{>1:H[t | f3 f1 f2*]}")
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[t | f1 f2 f3*]}")
    tree.focusDirection(.right)
    #expect(tree.dump() == "A{>1:H[t | f2 f3 f1*]}")
    tree.focusDirection(.up)
    tree.focusDirection(.down)
    #expect(tree.dump() == "A{>1:H[t | f2 f3 f1*]}")
    expectSound(tree)
}

@Test func focusNextAndPrevFollowTheParentsOrientation() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    wrap(tree, con(tree, "b"), .splitv)
    open(tree, "c")
    tree.activate(con(tree, "b"))
    // In the vertical container next means down.
    tree.focusNext(forward: true)
    #expect(tree.dump() == "A{>1:H[a V[b c*]]}")
    tree.focusNext(forward: true)
    #expect(tree.dump() == "A{>1:H[a V[b* c]]}")
    tree.focusNext(forward: false)
    #expect(tree.dump() == "A{>1:H[a V[b c*]]}")
    // a's parent is the workspace, side by side: next means right.
    tree.activate(con(tree, "a"))
    tree.focusNext(forward: true)
    #expect(tree.dump() == "A{>1:H[a V[b c*]]}")
    expectSound(tree)
}

@Test func focusNextFromAWorkspaceGoesToTheOutputBeside() {
    let tree = twoOutputs()
    tree.focusNext(forward: true)
    #expect(tree.dump() == "A{>1:H[]} B{>2:H[]*}")
    tree.focusNext(forward: false)
    #expect(tree.dump() == "A{>1:H[]*} B{>2:H[]}")
    expectSound(tree)
}

// MARK: Sibling

@Test func focusSiblingFocusesTheSiblingItselfWithoutWrapping() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    wrap(tree, con(tree, "b"), .splitv)
    open(tree, "c")
    tree.activate(con(tree, "a"))
    tree.focusSibling(forward: true)
    // The vertical container gets focus, not the window inside it.
    #expect(tree.dump() == "A{>1:H[a V[b c]*]}")
    tree.focusSibling(forward: true)
    #expect(tree.dump() == "A{>1:H[a V[b c]*]}")
    tree.focusSibling(forward: false)
    tree.focusSibling(forward: false)
    #expect(tree.dump() == "A{>1:H[a* V[b c]]}")
    // Siblings are the same whatever the orientation.
    tree.activate(con(tree, "c"))
    tree.focusSibling(forward: false)
    #expect(tree.dump() == "A{>1:H[a V[b* c]]}")
    expectSound(tree)
}

@Test func theSiblingOfAWorkspaceIsTheNextWorkspaceOnItsOutput() {
    let tree = oneOutput()
    open(tree, "a")
    tree.focus(tree.workspace(named: "2")!)
    open(tree, "b")
    _ = workspaceEvents(tree)
    tree.focusSibling(forward: false, from: tree.existingWorkspace(named: "2")!)
    #expect(tree.dump() == "A{>1:H[a]* 2:H[b]}")
    #expect(workspaceEvents(tree) == ["focus:1"])
    tree.focusSibling(forward: false)
    #expect(tree.dump() == "A{>1:H[a]* 2:H[b]}")
    tree.focusSibling(forward: true)
    #expect(tree.dump() == "A{1:H[a] >2:H[b]*}")
    expectSound(tree)
}

@Test func focusSiblingRespectsFullscreenAndFloating() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "f", floating: true)
    // A floating window has no siblings.
    tree.focusSibling(forward: true)
    tree.focusSibling(forward: false)
    #expect(tree.dump() == "A{>1:H[a b | f*]}")
    tree.focus(con(tree, "b"))
    tree.enableFullscreen(con(tree, "b"), mode: .output)
    tree.focusSibling(forward: false)
    #expect(tree.dump() == "A{>1:H[a b!* | f]}")
    expectSound(tree)
}

// MARK: Floating and tiling

@Test func focusModeSwitchesBetweenFloatingAndTiling() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "f1", floating: true)
    open(tree, "f2", floating: true)
    tree.focus(con(tree, "f1"))
    tree.focus(con(tree, "a"))
    try tree.focusMode(.floating)
    // The floating window focused last, raised.
    #expect(tree.dump() == "A{>1:H[a b | f2 f1*]}")
    try tree.focusMode(.tiling)
    #expect(tree.dump() == "A{>1:H[a* b | f2 f1]}")
    try tree.focusMode(.toggle)
    #expect(tree.focused === con(tree, "f1"))
    try tree.focusMode(.toggle)
    #expect(tree.focused === con(tree, "a"))
    // Focus parent puts focus on the workspace, which is not floating: toggle goes to floating.
    tree.focusParent()
    try tree.focusMode(.toggle)
    #expect(tree.focused === con(tree, "f1"))
    expectSound(tree)
}

@Test func focusModeThrowsWhenThereIsNothingOfThatKind() throws {
    let tree = oneOutput()
    #expect(throws: TreeError("No window to focus found")) { try tree.focusMode(.tiling) }
    open(tree, "a")
    #expect(throws: TreeError("No window to focus found")) { try tree.focusMode(.floating) }
    #expect(throws: TreeError("No window to focus found")) { try tree.focusMode(.toggle) }
    open(tree, "f", floating: true)
    tree.focusParent()
    // Focus is on the workspace; tiling means a tiling container, not the workspace itself.
    try tree.focusMode(.tiling)
    #expect(tree.focused === con(tree, "a"))
    #expect(throws: TreeError("No window to focus found")) { try Tree().focusMode(.toggle) }
    expectSound(tree)
}

@Test func focusModeEndsAFullscreenThatWouldCoverTheTarget() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "f", floating: true)
    tree.focus(con(tree, "a"))
    tree.enableFullscreen(con(tree, "a"), mode: .output)
    try tree.focusMode(.floating)
    #expect(tree.dump() == "A{>1:H[a | f*]}")
    #expect(windowEvents(tree).last == "fullscreen_mode:a")
    expectSound(tree)
}

// MARK: Parent and child

@Test func focusParentGoesUpToTheWorkspaceAndNoFurther() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    wrap(tree, con(tree, "b"), .splitv)
    open(tree, "c")
    #expect(tree.focusParent())
    #expect(tree.dump() == "A{>1:H[a V[b c]*]}")
    #expect(tree.focusParent())
    #expect(tree.dump() == "A{>1:H[a V[b c]]*}")
    #expect(!tree.focusParent())
    #expect(tree.dump() == "A{>1:H[a V[b c]]*}")
    // Back down the way focus came.
    #expect(tree.focusChild())
    #expect(tree.focusChild())
    #expect(tree.dump() == "A{>1:H[a V[b c*]]}")
    #expect(!tree.focusChild())
    expectSound(tree)
}

@Test func focusParentAndChildSkipTheFloatingContainer() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "f", floating: true)
    #expect(tree.focusParent())
    #expect(tree.dump() == "A{>1:H[a | f]*}")
    #expect(tree.focusChild())
    #expect(tree.dump() == "A{>1:H[a | f*]}")
    expectSound(tree)
}

@Test func focusParentDoesNotLeaveAFullscreenContainer() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let split = wrap(tree, con(tree, "b"), .splitv)
    open(tree, "c")
    tree.enableFullscreen(con(tree, "c"), mode: .output)
    #expect(!tree.focusParent())
    #expect(tree.focused === con(tree, "c"))
    tree.disableFullscreen(con(tree, "c"))
    tree.enableFullscreen(split, mode: .output)
    tree.activate(con(tree, "c"))
    // Up to the fullscreen container itself, but not out of it.
    #expect(tree.focusParent())
    #expect(tree.focused === split)
    #expect(!tree.focusParent())
    expectSound(tree)
}

@Test func focusParentAndChildDoNothingWithoutOutputs() {
    let tree = Tree()
    #expect(!tree.focusParent())
    #expect(!tree.focusChild())
    tree.focusDirection(.left)
    tree.focusNext(forward: true)
    tree.focusSibling(forward: true)
    #expect(tree.focused === tree.root)
    expectSound(tree)
}

// MARK: Outputs

@Test func focusOutputShowsWhatThatOutputShows() {
    let tree = twoOutputs()
    open(tree, "a")
    tree.focus(tree.workspace(named: "2")!)
    open(tree, "b")
    open(tree, "c")
    tree.activate(con(tree, "b"))
    tree.focus(con(tree, "a"))
    _ = workspaceEvents(tree)
    tree.focusOutput(tree.output(named: "B")!)
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b* c]}")
    #expect(workspaceEvents(tree) == ["focus:2"])
    // The focused output: nothing changes.
    tree.focusOutput(tree.output(named: "B")!)
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b* c]}")
    #expect(workspaceEvents(tree).isEmpty)
    tree.focusOutput(tree.output([.direction(.right)], from: tree.focusedOutput!)!)
    #expect(tree.dump() == "A{>1:H[a*]} B{>2:H[b c]}")
    expectSound(tree)
}

@Test func focusOutputLeavesAnEmptyWorkspaceShown() {
    let tree = twoOutputs()
    open(tree, "a")
    tree.focus(tree.workspace(named: "3")!)
    #expect(tree.dump() == "A{1:H[a] >3:H[]*} B{>2:H[]}")
    tree.focusOutput(tree.output(named: "B")!)
    // 3 is still shown on A, so it stays although it is empty.
    #expect(tree.dump() == "A{1:H[a] >3:H[]} B{>2:H[]*}")
    expectSound(tree)
}

// MARK: From another container

@Test func focusFromAContainerOnAHiddenWorkspaceShowsIt() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    tree.focus(tree.workspace(named: "2")!)
    _ = workspaceEvents(tree)
    tree.focusDirection(.left, from: con(tree, "b"))
    #expect(tree.dump() == "A{>1:H[a* b]}")
    #expect(workspaceEvents(tree) == ["focus:1", "empty:2"])
    expectSound(tree)

    tree.focus(tree.workspace(named: "2")!)
    tree.focusSibling(forward: true, from: con(tree, "a"))
    #expect(tree.dump() == "A{>1:H[a b*]}")
    expectSound(tree)

    // A container in the scratchpad is left alone.
    let scratched = open(tree, "s", floating: true)
    tree.move(scratched, toWorkspace: tree.scratchpadWorkspace, fixCoordinates: false, dontWarp: true, ignoreFocus: false)
    let before = tree.dump()
    tree.focusDirection(.left, from: scratched)
    tree.focusNext(forward: true, from: scratched)
    tree.focusSibling(forward: true, from: scratched)
    #expect(tree.dump() == before)
    expectSound(tree)
}

// MARK: Random

@Test func randomFocusCommandsKeepTheTreeSound() {
    let wrappings: [TreeSettings.FocusWrapping] = [.yes, .no, .force, .workspace]
    for seed in UInt64(1)...12 {
        var generator = SeededGenerator(seed: seed)
        let tree = oneOutput(settings(wrapping: wrappings[Int(seed) % wrappings.count]))
        var titles = 0
        var trace: [String] = []
        var focusMoves = 0
        var workspaceSwitches = 0
        for step in 0..<400 {
            let focusedBefore = tree.focused
            let workspaceBefore = tree.focusedWorkspace
            let windows = tree.allCons.filter { $0.window != nil && $0.workspace?.isInternal == false }
            let anything = tree.allCons.filter { $0.kind != .root && $0.kind != .output }
            let direction = Direction.allCases.randomElement(using: &generator)!
            let from: Con? = Bool.random(using: &generator) ? nil : anything.randomElement(using: &generator)
            let action = Int.random(in: 0..<22, using: &generator)
            switch action {
            case 0, 1, 2:
                titles += 1
                open(tree, "w\(titles)", floating: Int.random(in: 0..<4, using: &generator) == 0, focus: Bool.random(using: &generator))
            case 3:
                if let window = windows.randomElement(using: &generator) { tree.unmanage(window) }
            case 4:
                if let workspace = tree.workspace(named: String(Int.random(in: 1...4, using: &generator))) { tree.show(workspace: workspace) }
            case 5:
                if let window = windows.randomElement(using: &generator), !window.isInsideFloating {
                    wrap(tree, window, [Layout.splith, .splitv, .tabbed, .stacked].randomElement(using: &generator)!)
                }
            case 6:
                if let window = windows.randomElement(using: &generator) {
                    if window.isFloating { tree.floatingDisable(window) } else { tree.floatingEnable(window, automatic: false) }
                }
            case 7:
                if let window = windows.randomElement(using: &generator) {
                    tree.toggleFullscreen(window, mode: Int.random(in: 0..<4, using: &generator) == 0 ? .global : .output)
                }
            case 8:
                let places = [CGPoint(x: 0, y: 0), CGPoint(x: 1000, y: 0), CGPoint(x: -1000, y: 0), CGPoint(x: 0, y: -600)]
                let free = places.first { point in !tree.outputs.contains { $0.output?.frame.origin == point } }
                if tree.outputs.count < 3, let place = free {
                    tree.addOutput(display("O\(step)", x: place.x, y: place.y))
                } else if let output = tree.outputs.randomElement(using: &generator) {
                    tree.removeOutput(output)
                }
            case 9:
                if let workspace = tree.workspaces.randomElement(using: &generator) {
                    workspace.layout = [Layout.splith, .splitv, .tabbed, .stacked].randomElement(using: &generator)!
                }
            case 10, 11, 12:
                tree.focusDirection(direction, from: from)
            case 13:
                tree.focusNext(forward: Bool.random(using: &generator), from: from)
            case 14, 15:
                tree.focusSibling(forward: Bool.random(using: &generator), from: from)
            case 16:
                tree.focusParent()
            case 17:
                tree.focusChild()
            case 18:
                try? tree.focusMode([FocusMode.floating, .tiling, .toggle].randomElement(using: &generator)!)
            case 19:
                if let output = tree.outputs.randomElement(using: &generator) { tree.focusOutput(output) }
            case 20:
                if let window = windows.randomElement(using: &generator) { tree.focus(window) }
            default:
                if let window = windows.randomElement(using: &generator),
                   let workspace = tree.workspace(named: String(Int.random(in: 1...4, using: &generator))) {
                    tree.move(window, toWorkspace: workspace, fixCoordinates: true, dontWarp: false, ignoreFocus: false)
                    tree.dropIfUnused(workspace)
                }
            }
            if (10...19).contains(action) {
                if tree.focused !== focusedBefore { focusMoves += 1 }
                if tree.focusedWorkspace !== workspaceBefore { workspaceSwitches += 1 }
            }
            trace.append("\(action): \(tree.dump())")
            let problems = tree.validate()
            if !problems.isEmpty {
                Issue.record("seed \(seed) step \(step): \(problems.joined(separator: "; ")) in \(tree.dump())\nbefore: \(trace.suffix(4).joined(separator: "\n        "))")
                return
            }
        }
        // The focus commands did something in this run, so its soundness says something.
        #expect(focusMoves > 40, "seed \(seed): \(focusMoves) focus moves")
        #expect(workspaceSwitches > 5, "seed \(seed): \(workspaceSwitches) workspace switches")
    }
}
