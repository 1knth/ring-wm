import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingTree

// MARK: split

@Test func splitPutsAWindowIntoANewContainerInItsPlace() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    let b = con(tree, "b")
    tree.activate(b)
    let workspace = b.workspace!
    tree.events.removeAll()
    tree.split(b, .vertical)
    #expect(tree.dump() == "A{>1:H[a V[b*] c]}")
    let container = b.parent!
    #expect(container.kind == .con && container.layout == .splitv)
    #expect(abs(container.percent - 1.0 / 3) < 0.0001)
    #expect(b.percent == 1)
    // It took b's place in the focus order too.
    #expect(workspace.focusOrder.first === container)
    #expect(container.focusOrder == [b])
    #expect(tree.focused === b)
    // Splitting is not an event of its own in i3.
    #expect(tree.events.isEmpty)
    expectSound(tree)
}

@Test func splittingTheOnlyChildOfASplitContainerTurnsTheContainer() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let b = con(tree, "b")
    tree.split(b, .vertical)
    let container = b.parent!
    tree.split(b, .horizontal)
    #expect(tree.dump() == "A{>1:H[a H[b*]]}")
    #expect(b.parent === container)
    tree.split(b, .vertical)
    #expect(tree.dump() == "A{>1:H[a V[b*]]}")
    expectSound(tree)
}

@Test func splittingTheOnlyWindowOfAWorkspaceTurnsTheWorkspace() {
    let tree = oneOutput()
    open(tree, "a")
    tree.split(con(tree, "a"), .vertical)
    #expect(tree.dump() == "A{>1:V[a*]}")
    expectSound(tree)
}

@Test func splittingAnUnfocusedContainerKeepsItsPlaceInTheFocusOrder() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    let workspace = tree.focusedWorkspace!
    // Focus order: c, b, a.
    tree.split(con(tree, "b"), .vertical)
    #expect(tree.dump() == "A{>1:H[a V[b] c*]}")
    #expect(workspace.focusOrder.map { $0.descendFocused().window?.title } == ["c", "b", "a"])
    #expect(workspace.focusOrder[1] === con(tree, "b").parent)
    expectSound(tree)
}

@Test func splittingAnEmptyWorkspaceSetsItsLayoutAndForgetsItsWorkspaceLayout() {
    var settings = TreeSettings()
    settings.workspaceLayout = .tabbed
    let tree = oneOutput(settings)
    let workspace = tree.focusedWorkspace!
    #expect(workspace.workspaceLayout == .tabbed)
    tree.split(workspace, .vertical)
    #expect(workspace.layout == .splitv)
    #expect(workspace.workspaceLayout == .default)
    open(tree, "a")
    #expect(tree.dump() == "A{>1:V[a*]}")
    expectSound(tree)
}

@Test func splittingAWorkspaceWithOneChildOnlyChangesItsLayout() {
    let tree = oneOutput()
    open(tree, "a")
    let workspace = tree.focusedWorkspace!
    tree.setLayout(con(tree, "a"), .tabbed)
    workspace.workspaceLayout = .tabbed
    #expect(tree.dump() == "A{>1:H[T[a*]]}")
    tree.split(workspace, .vertical)
    #expect(tree.dump() == "A{>1:V[T[a*]]}")
    // With a child, the workspace layout stays.
    #expect(workspace.workspaceLayout == .tabbed)
    expectSound(tree)
}

@Test func splittingAWorkspaceWithChildrenWrapsThemAndTurnsTheWorkspace() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let workspace = tree.focusedWorkspace!
    tree.split(workspace, .vertical)
    #expect(tree.dump() == "A{>1:V[H[a b*]]}")
    #expect(workspace.nodes[0].percent == 1)
    // Now the workspace has one child, so splitting it again only turns it.
    tree.split(workspace, .horizontal)
    #expect(tree.dump() == "A{>1:H[H[a b*]]}")
    expectSound(tree)
}

@Test func splittingAWorkspaceTheWayItIsSplitGroupsItsChildren() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "f", floating: true)
    let workspace = tree.focusedWorkspace!
    tree.activate(con(tree, "a"))
    tree.split(workspace, .horizontal)
    // As in i3: the children are wrapped even though the workspace already splits that way.
    #expect(tree.dump() == "A{>1:H[H[a* b] | f]}")
    #expect(workspace.focusOrder.first === workspace.nodes[0])
    expectSound(tree)
}

@Test func splittingATabbedWorkspaceWithChildrenSplitsTheWrapper() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let workspace = tree.focusedWorkspace!
    workspace.layout = .tabbed
    tree.split(workspace, .vertical)
    // The wrapper keeps the workspace's layout and is not alone in a split parent, so it is split itself.
    #expect(tree.dump() == "A{>1:T[V[T[a b*]]]}")
    expectSound(tree)
}

@Test func splittingTheOnlyChildOfATabbedContainerMakesANewContainer() {
    let tree = oneOutput()
    open(tree, "a")
    tree.setLayout(con(tree, "a"), .tabbed)
    tree.split(con(tree, "a"), .vertical)
    #expect(tree.dump() == "A{>1:H[T[V[a*]]]}")
    expectSound(tree)
}

@Test func splittingAFloatingWindowSplitsInsideItsFloatingContainer() {
    let tree = oneOutput()
    open(tree, "a")
    let f = open(tree, "f", floating: true)
    let wrapper = f.floatingWrapper!
    #expect(f.isFloating)
    tree.split(f, .vertical)
    #expect(tree.dump() == "A{>1:H[a | V[f*]]}")
    #expect(wrapper.nodes.count == 1)
    let container = wrapper.nodes[0]
    #expect(container.layout == .splitv && f.parent === container)
    // The container floats now; the window inside it does not on its own.
    #expect(container.isFloating && !f.isFloating)
    #expect(container.percent == 1 && f.percent == 1)
    // Again: the window is now the only child of a split container, which turns.
    tree.split(f, .horizontal)
    #expect(tree.dump() == "A{>1:H[a | H[f*]]}")
    expectSound(tree)
    // A window opened from inside it opens inside it.
    open(tree, "g")
    #expect(tree.dump() == "A{>1:H[a | H[f g*]]}")
    expectSound(tree)
}

@Test func splittingAFloatingWrapperSplitsItsChild() {
    let tree = oneOutput()
    let f = open(tree, "f", floating: true)
    tree.split(f.floatingWrapper!, .vertical)
    #expect(tree.dump() == "A{>1:H[| V[f*]]}")
    expectSound(tree)
}

@Test func aNewSplitContainerIsUrgentWhenWhatItHoldsIs() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let a = con(tree, "a")
    tree.setUrgency(a, true)
    tree.split(a, .vertical)
    #expect(a.parent!.urgent)
    #expect(tree.dump() == "A{>1:H[V[a^]^ b*]}")
    expectSound(tree)
}

@Test func accordionLayoutOrientationToggleFocusMoveAndWorkspaceLayout() throws {
    #expect(Layout.accordion.orientation == .horizontal)
    #expect(!Layout.accordion.isSplit)

    let tree = oneOutput()
    let a = open(tree, "a")
    let b = open(tree, "b")
    let c = open(tree, "c")
    #expect(tree.dump() == "A{>1:H[a b c*]}")

    tree.toggleLayout(c, .cycle([.accordion, .split]))
    #expect(tree.dump() == "A{>1:H[A[a b c*]]}")
    #expect(c.parent?.layout == .accordion)
    #expect(c.parent?.orientation == .horizontal)

    tree.focusDirection(.left)
    #expect(tree.focused === b)
    tree.focusDirection(.left)
    #expect(tree.focused === a)
    tree.focusDirection(.right)
    #expect(tree.focused === b)

    try tree.move(b, .right)
    #expect(tree.dump() == "A{>1:H[A[a c b*]]}")
    try tree.move(b, .left)
    #expect(tree.dump() == "A{>1:H[A[a b* c]]}")

    #expect(tree.focusParent())
    #expect(tree.focused === b.parent)
    #expect(tree.focusChild())
    #expect(tree.focused === b)

    #expect(throws: TreeError.self) {
        try tree.resize(b, grow: true, .width, px: 0, ppt: 10)
    }

    tree.toggleLayout(b, .cycle([.accordion, .split]))
    #expect(tree.dump() == "A{>1:H[H[a b* c]]}")
    #expect(b.parent?.layout == .splith)

    tree.setLayout(b, .splitv)
    tree.toggleLayout(b, .cycle([.accordion, .split]))
    #expect(b.parent?.layout == .accordion)
    tree.toggleLayout(b, .cycle([.accordion, .split]))
    #expect(b.parent?.layout == .splitv)

    var settings = TreeSettings()
    settings.workspaceLayout = .accordion
    let wsTree = oneOutput(settings)
    let x = open(wsTree, "x")
    try wsTree.move(x, to: .name("2"))
    #expect(wsTree.workspace(named: "2")?.workspaceLayout == .accordion)
    #expect(wsTree.dump() == "A{>1:H[]* 2:H[A[x]]}")
    expectSound(tree)
    expectSound(wsTree)
}

@Test func accordionTabbedAndSplitToggleCycle() {
    let tree = oneOutput()
    open(tree, "a")
    let b = open(tree, "b")
    #expect(tree.dump() == "A{>1:H[a b*]}")

    tree.toggleLayout(b, .cycle([.accordion, .tabbed]))
    #expect(b.parent?.layout == .accordion)
    tree.toggleLayout(b, .cycle([.accordion, .tabbed]))
    #expect(b.parent?.layout == .tabbed)
    tree.toggleLayout(b, .cycle([.accordion, .tabbed]))
    #expect(b.parent?.layout == .accordion)

    tree.toggleLayout(b, .split)
    #expect(b.parent?.layout == .splith)
    tree.toggleLayout(b, .split)
    #expect(b.parent?.layout == .splitv)

    tree.toggleLayout(b, .cycle([.accordion, .tabbed]))
    #expect(b.parent?.layout == .accordion)
    tree.toggleLayout(b, .cycle([.accordion, .tabbed]))
    #expect(b.parent?.layout == .tabbed)
    tree.toggleLayout(b, .split)
    #expect(b.parent?.layout == .splitv)
    tree.toggleLayout(b, .split)
    #expect(b.parent?.layout == .splith)

    tree.toggleLayout(b, .cycle([.accordion, .tabbed]))
    tree.toggleLayout(b, .cycle([.accordion, .tabbed]))
    #expect(b.parent?.layout == .tabbed)
    tree.toggleLayout(b, .split)
    #expect(b.parent?.layout == .splith)
    tree.toggleLayout(b, .split)
    #expect(b.parent?.layout == .splitv)

    expectSound(tree)
}
