import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingTree

// Rects are written by the layout pass in another package; these helpers lay a tree out the plain way (no
// gaps, no borders) so that pixel resizes have something to measure against.

/// Lays out every workspace on every output: the workspace fills its output, split children share their
/// parent's rect by percent, tabbed and stacked children take the whole rect.
private func layOut(_ tree: Tree) {
    func place(_ con: Con, in rect: CGRect) {
        con.rect = rect
        if con.isWindow { con.windowRect = rect }
        var offset: CGFloat = 0
        for child in con.nodes {
            switch con.layout {
            case .splith:
                let width = rect.width * child.percent
                place(child, in: CGRect(x: rect.minX + offset, y: rect.minY, width: width, height: rect.height))
                offset += width
            case .splitv:
                let height = rect.height * child.percent
                place(child, in: CGRect(x: rect.minX, y: rect.minY + offset, width: rect.width, height: height))
                offset += height
            default:
                place(child, in: rect)
            }
        }
    }
    for output in tree.outputs {
        for workspace in output.nodes { place(workspace, in: output.output?.frame ?? output.rect) }
    }
}

private func share(_ con: Con) -> Double { (con.percent * 1000).rounded() / 1000 }

private func shares(_ parent: Con) -> [Double] { parent.nodes.map(share) }

/// Wraps `con` in a new split container with `layout`, the way `split` does: the new container takes its
/// place and share.
@discardableResult
private func wrap(_ tree: Tree, _ con: Con, _ layout: Layout) -> Con {
    let parent = con.parent!
    let split = tree.makeCon(.con, layout: layout)
    split.parent = parent
    split.percent = con.percent
    let index = parent.nodes.firstIndex { $0 === con }!
    parent.nodes[index] = split
    let focusIndex = parent.focusOrder.firstIndex { $0 === con }!
    parent.focusOrder[focusIndex] = split
    con.parent = split
    con.percent = 1
    split.nodes = [con]
    split.focusOrder = [con]
    return split
}

@Test func growingRightTakesFromTheNeighbour() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    layOut(tree)
    try tree.resize(con(tree, "a"), grow: true, .right, px: 10, ppt: 10)
    #expect(share(con(tree, "a")) == 0.6)
    #expect(share(con(tree, "b")) == 0.4)
    // Without a percentage the points apply: 100 of 1000.
    try tree.resize(con(tree, "a"), grow: false, .right, px: 100, ppt: 0)
    #expect(share(con(tree, "a")) == 0.5)
    expectSound(tree)
}

@Test func growingLeftTakesFromTheNeighbourOnTheLeft() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    layOut(tree)
    try tree.resize(con(tree, "b"), grow: true, .left, px: 10, ppt: 10)
    #expect(shares(tree.focusedWorkspace!) == [0.233, 0.433, 0.333])
    expectSound(tree)
}

@Test func withoutANeighbourOnThatSideItCannotResize() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    layOut(tree)
    #expect(throws: TreeError("Cannot resize.")) { try tree.resize(con(tree, "b"), grow: true, .right, px: 10, ppt: 10) }
    #expect(throws: TreeError("Cannot resize.")) { try tree.resize(con(tree, "a"), grow: true, .up, px: 10, ppt: 10) }
    #expect(share(con(tree, "a")) == 0.5)
    expectSound(tree)
}

@Test func aNestedContainerResizesTheAncestorWhoseEdgeItIs() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "c")
    wrap(tree, con(tree, "a"), .splitv)
    tree.activate(con(tree, "a"))
    open(tree, "b")
    #expect(tree.dump() == "A{>1:H[V[a b*] c]}")
    layOut(tree)
    // b has nothing to its right in the vertical split: the split and c trade.
    try tree.resize(con(tree, "b"), grow: true, .right, px: 10, ppt: 10)
    #expect(shares(tree.focusedWorkspace!) == [0.6, 0.4])
    #expect(shares(con(tree, "a").parent!) == [0.5, 0.5])
    // Up from b is a, in the vertical split.
    try tree.resize(con(tree, "b"), grow: true, .up, px: 60, ppt: 0)
    #expect(shares(con(tree, "a").parent!) == [0.4, 0.6])
    expectSound(tree)
}

@Test func tabbedAndStackedParentsArePassedOver() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    wrap(tree, con(tree, "b"), .tabbed)
    open(tree, "c")
    #expect(tree.dump() == "A{>1:H[a T[b c*]]}")
    layOut(tree)
    // The tabbed container is horizontal, but its tabs do not share its width: it trades with a.
    try tree.resize(con(tree, "c"), grow: true, .left, px: 10, ppt: 10)
    #expect(shares(tree.focusedWorkspace!) == [0.4, 0.6])
    #expect(shares(con(tree, "b").parent!) == [0.5, 0.5])
    try tree.resize(con(tree, "b"), grow: false, .width, px: 10, ppt: 20)
    #expect(shares(tree.focusedWorkspace!) == [0.6, 0.4])
    expectSound(tree)
}

@Test func growingTheWidthTakesFromEverySibling() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    layOut(tree)
    let workspace = tree.focusedWorkspace!
    try tree.resize(con(tree, "a"), grow: true, .width, px: 10, ppt: 10)
    #expect(shares(workspace) == [0.433, 0.283, 0.283])
    // Pixels when the percentage is 0: 300 of 1000 points, so 0.3, 0.15 from each sibling.
    try tree.resize(con(tree, "c"), grow: true, .width, px: 300, ppt: 0)
    #expect(shares(workspace) == [0.283, 0.133, 0.583])
    expectSound(tree)
}

@Test func theHeightOfAWindowInAHorizontalSplitIsItsParents() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "c")
    wrap(tree, con(tree, "a"), .splith)
    let outer = wrap(tree, con(tree, "a").parent!, .splitv)
    tree.activate(con(tree, "a"))
    // a vertical split holding a horizontal one holding a; b goes beside a, d below the horizontal split.
    open(tree, "b")
    let d = open(tree, "d")
    let inner = d.parent!
    tree.detach(d)
    tree.fixPercent(inner)
    d.parent = outer
    outer.nodes.append(d)
    outer.focusOrder.append(d)
    d.percent = 0
    tree.fixPercent(outer)
    tree.activate(con(tree, "b"))
    #expect(tree.dump() == "A{>1:H[V[H[a b*] d] c]}")
    layOut(tree)
    try tree.resize(con(tree, "b"), grow: true, .height, px: 10, ppt: 10)
    #expect(shares(outer) == [0.6, 0.4])
    #expect(shares(con(tree, "a").parent!) == [0.5, 0.5])
    expectSound(tree)
}

@Test func aResizeThatWouldLeaveLessThanAPointIsRefused() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    layOut(tree)
    let workspace = tree.focusedWorkspace!
    let before = shares(workspace)
    #expect(throws: TreeError("Cannot resize.")) { try tree.resize(con(tree, "a"), grow: true, .right, px: 10, ppt: 34) }
    #expect(throws: TreeError("Cannot resize.")) { try tree.resize(con(tree, "a"), grow: false, .right, px: 333, ppt: 0) }
    // Growing the width by 70 points of share would need 35 from each sibling, which have 33.
    #expect(throws: TreeError("Cannot resize.")) { try tree.resize(con(tree, "a"), grow: true, .width, px: 0, ppt: 70) }
    #expect(throws: TreeError("Cannot resize.")) { try tree.resize(con(tree, "a"), grow: false, .width, px: 0, ppt: 34) }
    #expect(shares(workspace) == before)
    // Down to one point is allowed: 332 of 333.
    try tree.resize(con(tree, "a"), grow: false, .right, px: 332, ppt: 0)
    #expect(abs(con(tree, "a").percent - 0.001) < 0.0005)
    expectSound(tree)
}

@Test func aLoneWindowOrAnEmptyWorkspaceCannotResize() {
    let tree = oneOutput()
    #expect(throws: TreeError("Cannot resize.")) { try tree.resize(tree.focused, grow: true, .width, px: 10, ppt: 10) }
    open(tree, "a")
    layOut(tree)
    #expect(throws: TreeError("Cannot resize.")) { try tree.resize(con(tree, "a"), grow: true, .width, px: 10, ppt: 10) }
    #expect(throws: TreeError("Cannot resize.")) { try tree.resize(con(tree, "a"), grow: true, .left, px: 10, ppt: 10) }
    #expect(con(tree, "a").percent == 1)
    expectSound(tree)
}

@Test func pixelsNeedAParentThatWasLaidOut() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    // No layout yet: points cannot be turned into a share, percentages still apply, down to 5%.
    #expect(throws: TreeError("Cannot resize.")) { try tree.resize(con(tree, "a"), grow: true, .right, px: 10, ppt: 0) }
    try tree.resize(con(tree, "a"), grow: true, .right, px: 10, ppt: 40)
    #expect(share(con(tree, "a")) == 0.9)
    #expect(throws: TreeError("Cannot resize.")) { try tree.resize(con(tree, "a"), grow: true, .right, px: 10, ppt: 6) }
    expectSound(tree)
}

@Test func aFloatingWindowGrowsByPointsAndLeftAndUpMoveItsOrigin() throws {
    let tree = oneOutput()
    open(tree, "a")
    let f = open(tree, "f", floating: true)
    let wrapper = f.floatingWrapper!
    // The window's frame plus its 2-point border all round.
    #expect(wrapper.rect == CGRect(x: 98, y: 98, width: 404, height: 304))
    tree.events.removeAll()
    try tree.resize(f, grow: true, .right, px: 50, ppt: 10)
    #expect(wrapper.rect == CGRect(x: 98, y: 98, width: 454, height: 304))
    try tree.resize(f, grow: true, .left, px: 50, ppt: 10)
    #expect(wrapper.rect == CGRect(x: 48, y: 98, width: 504, height: 304))
    try tree.resize(f, grow: true, .up, px: 20, ppt: 10)
    #expect(wrapper.rect == CGRect(x: 48, y: 78, width: 504, height: 324))
    try tree.resize(f, grow: false, .height, px: 24, ppt: 10)
    try tree.resize(f, grow: true, .width, px: 6, ppt: 10)
    #expect(wrapper.rect == CGRect(x: 48, y: 78, width: 510, height: 300))
    // The percentage means nothing to a floating window.
    try tree.resize(f, grow: true, .right, px: 0, ppt: 10)
    #expect(wrapper.rect.width == 510)
    #expect(tree.events.isEmpty)
    expectSound(tree)
}

@Test func aFloatingWindowStopsAtTheMinimumSizeAndThenStaysPut() throws {
    let tree = oneOutput()
    let f = open(tree, "f", floating: true)
    let wrapper = f.floatingWrapper!
    try tree.resize(f, grow: false, .left, px: 1000, ppt: 10)
    // 75 points of window and the border; the right edge stays where it was.
    #expect(wrapper.rect == CGRect(x: 423, y: 98, width: 79, height: 304))
    try tree.resize(f, grow: false, .left, px: 10, ppt: 10)
    #expect(wrapper.rect == CGRect(x: 423, y: 98, width: 79, height: 304))
    // And no larger than all the displays together.
    try tree.resize(f, grow: true, .down, px: 5000, ppt: 10)
    #expect(wrapper.rect.height == 604)
    expectSound(tree)
}

@Test func resizingAScratchpadWindowKeepsItsSize() throws {
    let tree = oneOutput()
    let f = open(tree, "f", floating: true)
    f.scratchpadState = .fresh
    try tree.resize(f, grow: true, .width, px: 10, ppt: 10)
    #expect(f.scratchpadState == .changed)
    f.scratchpadState = .fresh
    try tree.resizeSet(f, width: (500, false), height: nil)
    #expect(f.scratchpadState == .changed)
}

@Test func settingAFloatingWindowsSize() throws {
    let tree = oneOutput()
    let f = open(tree, "f", floating: true)
    let wrapper = f.floatingWrapper!
    try tree.resizeSet(f, width: (500, false), height: nil)
    #expect(wrapper.rect == CGRect(x: 98, y: 98, width: 500, height: 304))
    // A percentage is of the output; 0 leaves a dimension alone.
    try tree.resizeSet(f, width: (0, false), height: (50, true))
    #expect(wrapper.rect == CGRect(x: 98, y: 98, width: 500, height: 300))
    try tree.resizeSet(f, width: (33, true), height: (10, false))
    #expect(wrapper.rect == CGRect(x: 98, y: 98, width: 330, height: 54))
    #expect(throws: TreeError("Dimensions cannot be negative.")) { try tree.resizeSet(f, width: (-1, false), height: nil) }
    #expect(wrapper.rect.size == CGSize(width: 330, height: 54))
    expectSound(tree)
}

@Test func settingATiledWindowsWidth() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    layOut(tree)
    let workspace = tree.focusedWorkspace!
    try tree.resizeSet(con(tree, "a"), width: (50, true), height: nil)
    #expect(shares(workspace) == [0.5, 0.25, 0.25])
    layOut(tree)
    // 200 points of 1000: b gives 50 to a... no, b takes 50 from each of the others.
    try tree.resizeSet(con(tree, "b"), width: (400, false), height: nil)
    #expect(shares(workspace) == [0.425, 0.4, 0.175])
    // Nothing left for the others.
    #expect(throws: TreeError("Not resizing, already at minimum size")) {
        try tree.resizeSet(con(tree, "c"), width: (100, true), height: nil)
    }
    #expect(shares(workspace) == [0.425, 0.4, 0.175])
    expectSound(tree)
}

@Test func settingADimensionWithNoSplitThatWayFailsButTheOtherIsSet() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    layOut(tree)
    #expect(throws: TreeError("Failed to find appropriate tiling containers for resize operation")) {
        try tree.resizeSet(con(tree, "a"), width: (30, true), height: (50, true))
    }
    #expect(shares(tree.focusedWorkspace!) == [0.3, 0.7])
    // A nil or 0 dimension is not tried.
    try tree.resizeSet(con(tree, "a"), width: (40, true), height: (0, true))
    try tree.resizeSet(con(tree, "a"), width: nil, height: nil)
    #expect(shares(tree.focusedWorkspace!) == [0.4, 0.6])
    #expect(throws: TreeError("Dimensions cannot be negative.")) { try tree.resizeSet(con(tree, "a"), width: (50, true), height: (-5, false)) }
    #expect(shares(tree.focusedWorkspace!) == [0.4, 0.6])
    expectSound(tree)
}

@Test func settingTheHeightOfANestedWindowSetsItsSplitsHeight() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "c")
    wrap(tree, con(tree, "a"), .splitv)
    tree.activate(con(tree, "a"))
    open(tree, "b")
    layOut(tree)
    try tree.resizeSet(con(tree, "b"), width: (300, false), height: (150, false))
    #expect(shares(tree.focusedWorkspace!) == [0.3, 0.7])
    #expect(shares(con(tree, "a").parent!) == [0.75, 0.25])
    expectSound(tree)
}

@Test func draggingAnEdgeTradesShareWithTheNeighbourThere() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    layOut(tree)
    let workspace = tree.focusedWorkspace!
    #expect(con(tree, "a").windowRect == CGRect(x: 0, y: 0, width: 500, height: 600))
    tree.resizeTiled(con(tree, "a"), toFrame: CGRect(x: 0, y: 0, width: 600, height: 600))
    #expect(shares(workspace) == [0.6, 0.4])
    layOut(tree)
    tree.resizeTiled(con(tree, "b"), toFrame: CGRect(x: 450, y: 0, width: 550, height: 600))
    #expect(shares(workspace) == [0.45, 0.55])
    layOut(tree)
    // The screen edges have no neighbour: moving them, or the top and bottom, changes nothing.
    tree.resizeTiled(con(tree, "a"), toFrame: CGRect(x: -50, y: 20, width: 500, height: 500))
    #expect(shares(workspace) == [0.45, 0.55])
    #expect(tree.events.isEmpty || windowEvents(tree).allSatisfy { !$0.hasPrefix("move") })
    expectSound(tree)
}

@Test func draggingAnEdgeTooFarStopsAtTheMinimumShare() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    layOut(tree)
    let workspace = tree.focusedWorkspace!
    tree.resizeTiled(con(tree, "a"), toFrame: CGRect(x: 0, y: 0, width: 1200, height: 600))
    #expect(shares(workspace) == [0.95, 0.05])
    layOut(tree)
    // Already at the minimum: b does not shrink further, and does not jump back either.
    tree.resizeTiled(con(tree, "a"), toFrame: CGRect(x: 0, y: 0, width: 990, height: 600))
    #expect(shares(workspace) == [0.95, 0.05])
    tree.resizeTiled(con(tree, "b"), toFrame: CGRect(x: -500, y: 0, width: 1500, height: 600))
    #expect(shares(workspace) == [0.05, 0.95])
    expectSound(tree)
}

@Test func draggingACornerOfANestedWindowMovesBothEdges() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "c")
    wrap(tree, con(tree, "a"), .splitv)
    tree.activate(con(tree, "a"))
    open(tree, "b")
    #expect(tree.dump() == "A{>1:H[V[a b*] c]}")
    layOut(tree)
    let a = con(tree, "a")
    #expect(a.windowRect == CGRect(x: 0, y: 0, width: 500, height: 300))
    tree.resizeTiled(a, toFrame: CGRect(x: 0, y: 0, width: 600, height: 360))
    // The right edge is the vertical split's, against c; the bottom one is a's, against b.
    #expect(shares(tree.focusedWorkspace!) == [0.6, 0.4])
    #expect(shares(a.parent!) == [0.6, 0.4])
    expectSound(tree)
}

@Test func draggingIgnoresFloatingFullscreenAndUnplacedWindows() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let f = open(tree, "f", floating: true)
    let workspace = tree.focusedWorkspace!
    // Not laid out yet: there is no frame to compare with.
    tree.resizeTiled(con(tree, "a"), toFrame: CGRect(x: 0, y: 0, width: 700, height: 600))
    #expect(shares(workspace) == [0.5, 0.5])
    layOut(tree)
    let floatingRect = f.floatingWrapper!.rect
    f.windowRect = CGRect(x: 100, y: 100, width: 400, height: 300)
    tree.resizeTiled(f, toFrame: CGRect(x: 100, y: 100, width: 500, height: 300))
    #expect(f.floatingWrapper!.rect == floatingRect)
    tree.enableFullscreen(con(tree, "a"), mode: .output)
    tree.resizeTiled(con(tree, "a"), toFrame: CGRect(x: 0, y: 0, width: 700, height: 600))
    #expect(shares(workspace) == [0.5, 0.5])
    expectSound(tree)
}
