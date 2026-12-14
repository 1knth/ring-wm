import RingModel
import Foundation
import Testing
@testable import RingTree

@Test func droppingADraggedWindow() {
    let tree = oneOutput()
    let a = open(tree, "a")
    open(tree, "b")
    let c = open(tree, "c")
    tree.drop(c, onto: a, side: .left)
    #expect(tree.dump() == "A{>1:H[c* a b]}")
    // Above a window in a row: the two share a new column.
    tree.drop(c, onto: a, side: .up)
    #expect(tree.dump() == "A{>1:H[V[c* a] b]}")
    // In the middle: after it, in its container.
    tree.drop(c, onto: con(tree, "b"), side: nil)
    #expect(tree.dump() == "A{>1:H[V[a] b c*]}")
    expectSound(tree)
}

@Test func droppingOnTheOtherOfTwoTurnsTheirContainer() {
    let tree = oneOutput()
    let a = open(tree, "a")
    let b = open(tree, "b")
    tree.drop(b, onto: a, side: .down)
    #expect(tree.dump() == "A{>1:V[a b*]}")
    tree.drop(b, onto: a, side: .left)
    #expect(tree.dump() == "A{>1:H[b* a]}")
    expectSound(tree)
}

@Test func droppingOnAnEmptyWorkspaceOfAnotherOutput() {
    let tree = twoOutputs()
    open(tree, "a")
    let b = open(tree, "b")
    tree.drop(b, onto: tree.existingWorkspace(named: "2")!, side: nil)
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b*]}")
    expectSound(tree)
}

@Test func nothingIsDroppedIntoOrOutOfAFloatingContainer() {
    let tree = oneOutput()
    let a = open(tree, "a")
    let f = open(tree, "f", floating: true)
    let before = tree.dump()
    tree.drop(a, onto: f, side: .left)
    tree.drop(f, onto: a, side: .left)
    tree.drop(a, onto: a, side: nil)
    #expect(tree.dump() == before)
    expectSound(tree)
}
