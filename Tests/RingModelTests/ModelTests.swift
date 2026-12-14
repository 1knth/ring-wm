import Testing
import Foundation
@testable import RingModel

@Test func emptyTreeHasScratchpad() {
    let tree = Tree()
    #expect(tree.outputs.isEmpty)
    #expect(tree.scratchpadWorkspace.name == Tree.scratchpadWorkspaceName)
    #expect(tree.scratchpadWorkspace.isInternal)
    #expect(tree.focused === tree.root)
}

@Test func conIDsAreUniqueAndReservable() {
    let tree = Tree()
    let a = tree.makeCon(.con)
    tree.reserveIDs(through: 100)
    let b = tree.makeCon(.con)
    #expect(a.id != b.id)
    #expect(b.id == 101)
}

@Test func enclosingWalksUp() {
    let tree = Tree()
    let output = tree.makeCon(.output, layout: .output)
    output.name = "Display"
    output.parent = tree.root
    tree.root.nodes.append(output)
    let workspace = tree.makeCon(.workspace)
    workspace.name = "1"
    workspace.parent = output
    output.nodes.append(workspace)
    output.focusOrder.append(workspace)
    let leaf = tree.makeCon(.con)
    leaf.window = WindowInfo(id: 7, pid: 1, appName: "App")
    leaf.parent = workspace
    workspace.nodes.append(leaf)

    #expect(leaf.workspace === workspace)
    #expect(leaf.outputCon === output)
    #expect(tree.con(window: 7) === leaf)
    #expect(tree.isVisible(workspace: workspace))
    #expect(workspace.windowLeaves == [leaf])
    #expect(leaf.isDescendant(of: output))
}
