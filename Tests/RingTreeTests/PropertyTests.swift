import RingModel
import Foundation
import Testing
@testable import RingTree

@Test func aMarkNamesOneContainer() {
    let tree = oneOutput()
    let a = open(tree, "a")
    let b = open(tree, "b")
    tree.mark(a, "m")
    #expect(tree.con(mark: "m") === a)
    tree.mark(b, "m")
    #expect(tree.con(mark: "m") === b)
    #expect(a.marks.isEmpty)
    tree.mark(b, "second", mode: .add)
    #expect(b.marks == ["m", "second"])
    tree.mark(b, "only")
    #expect(b.marks == ["only"])
    tree.mark(b, "only", toggle: true)
    #expect(b.marks.isEmpty)
    tree.mark(b, "x", toggle: true)
    #expect(b.marks == ["x"])
    expectSound(tree)
}

@Test func unmarkRemovesOneMarkOrAll() {
    let tree = oneOutput()
    let a = open(tree, "a")
    let b = open(tree, "b")
    tree.mark(a, "one")
    tree.mark(a, "two", mode: .add)
    tree.mark(b, "three")
    tree.unmark(nil, "one")
    #expect(a.marks == ["two"])
    tree.unmark(a)
    #expect(a.marks.isEmpty)
    #expect(b.marks == ["three"])
    tree.mark(a, "four")
    tree.unmark()
    #expect(a.marks.isEmpty && b.marks.isEmpty)
    #expect(windowEvents(tree).filter { $0.hasPrefix("mark") }.count >= 6)
}

@Test func borderStylesAndToggle() {
    let tree = oneOutput()
    let a = open(tree, "a")
    #expect(a.borderStyle == .pixel)
    tree.setBorder(a, .normal)
    #expect(a.borderStyle == .normal && a.borderWidth == -1)
    tree.setBorder(a, .pixel, width: 5)
    #expect(a.borderStyle == .pixel && a.borderWidth == 5)
    tree.setBorder(a, .toggle)
    #expect(a.borderStyle == .none && a.borderWidth == 0)
    tree.setBorder(a, .toggle)
    #expect(a.borderStyle == .normal && a.borderWidth == 2)
    tree.setBorder(a, .toggle)
    #expect(a.borderStyle == .pixel && a.borderWidth == 1)
}

@Test func titleFormatIsStoredAndCleared() {
    let tree = oneOutput()
    let a = open(tree, "a")
    tree.setTitleFormat(a, "[%class] %title")
    #expect(a.titleFormat == "[%class] %title")
    tree.setTitleFormat(a, "%title")
    #expect(a.titleFormat == nil)
}

@Test func aWindowMadeStickyOnAHiddenWorkspaceComesToTheShownOne() {
    let tree = oneOutput()
    let note = open(tree, "n", floating: true)
    tree.show(workspace: tree.workspace(named: "2")!)
    #expect(tree.dump() == "A{1:H[| n] >2:H[]*}")
    tree.setSticky(note, .toggle)
    #expect(tree.dump() == "A{>2:H[| n]*}")
    expectSound(tree)
}

@Test func gapsForOneWorkspaceAndForAll() {
    var settings = TreeSettings()
    settings.gaps = Gaps(inner: 8, top: 2, right: 2, bottom: 2, left: 2)
    let tree = oneOutput(settings)
    let workspace = tree.focusedWorkspace!
    func effective() -> Gaps { tree.settings.gaps + workspace.gapsOffset }
    tree.changeGaps(.inner, all: false, .set, 20)
    #expect(effective().inner == 20)
    tree.changeGaps(.inner, all: false, .plus, 5)
    #expect(effective().inner == 25)
    tree.changeGaps(.outer, all: false, .minus, 2)
    #expect(effective().top == 0 && effective().left == 0)
    tree.changeGaps(.top, all: false, .toggle, 30)
    #expect(effective().top == 30)
    tree.changeGaps(.top, all: false, .toggle, 30)
    #expect(effective().top == 0)
    tree.changeGaps(.inner, all: true, .set, 4)
    #expect(tree.settings.gaps.inner == 4)
    #expect(effective().inner == 4)
    tree.changeGaps(.horizontal, all: true, .plus, 3)
    #expect(tree.settings.gaps.left == 5 && tree.settings.gaps.right == 5)
}
