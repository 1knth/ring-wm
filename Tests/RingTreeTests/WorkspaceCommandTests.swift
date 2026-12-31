import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingTree

// The workspace commands: switching, moving containers to workspaces and outputs, renaming.

/// Shows each workspace by name (making it on the focused output) and opens a window on it, titled after it.
private func populate(_ tree: Tree, _ names: [String]) {
    for name in names {
        tree.show(workspace: tree.workspace(named: name)!)
        open(tree, "w" + name)
    }
}

/// Shows an existing workspace.
private func go(_ tree: Tree, _ name: String) {
    tree.show(workspace: tree.existingWorkspace(named: name)!)
}

/// Two outputs: A holds 1, 3 and web, B holds 2 and mail, each with a window.
private func fiveWorkspaces() -> Tree {
    let tree = twoOutputs()
    populate(tree, ["1", "3", "web"])
    go(tree, "2")
    populate(tree, ["2", "mail"])
    return tree
}

private func expectError(_ expected: String, sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) {
    do {
        try body()
        Issue.record("expected the error \"\(expected)\"", sourceLocation: sourceLocation)
    } catch {
        #expect((error as? TreeError)?.message == expected, sourceLocation: sourceLocation)
    }
}

// MARK: Turns

@Test func nextAndPrevGoByNumberAcrossOutputsThenByName() {
    let tree = fiveWorkspaces()
    #expect(tree.dump() == "A{1:H[w1] 3:H[w3] >web:H[wweb]} B{2:H[w2] >mail:H[wmail*]}")
    var order: [String] = []
    go(tree, "1")
    for _ in 0..<6 {
        order.append(tree.focusedWorkspace!.name)
        tree.show(workspace: tree.workspace(.next)!)
    }
    #expect(order == ["1", "2", "3", "web", "mail", "1"])
    go(tree, "1")
    order = []
    for _ in 0..<6 {
        order.append(tree.focusedWorkspace!.name)
        tree.show(workspace: tree.workspace(.prev)!)
    }
    #expect(order == ["1", "mail", "web", "3", "2", "1"])
    expectSound(tree)
}

@Test func turnsOnOutputStayOnTheFocusedOutput() {
    let tree = fiveWorkspaces()
    go(tree, "1")
    var order: [String] = []
    for _ in 0..<4 {
        order.append(tree.focusedWorkspace!.name)
        try! tree.show(.nextOnOutput)
    }
    #expect(order == ["1", "3", "web", "1"])
    go(tree, "1")
    order = []
    for _ in 0..<4 {
        order.append(tree.focusedWorkspace!.name)
        try! tree.show(.prevOnOutput)
    }
    #expect(order == ["1", "web", "3", "1"])
    go(tree, "mail")
    #expect(tree.workspace(.nextOnOutput)?.name == "2")
    #expect(tree.workspace(.prevOnOutput)?.name == "2")
    // B is untouched by turns on A.
    #expect(tree.dump().hasSuffix("B{2:H[w2] >mail:H[wmail*]}"))
    expectSound(tree)
}

@Test func aNamedWorkspaceFindsItsNeighbourAsI3Does() {
    // When the first output holds only named workspaces, i3's loop takes the first of them as where to wrap
    // to from the last named one, so the numbered workspace on the other output is only reached by `prev`.
    let tree = oneOutput()
    populate(tree, ["web"])
    tree.addOutput(display("B", x: 1000))
    go(tree, "1")
    populate(tree, ["1", "mail"])
    #expect(tree.dump() == "A{>web:H[wweb]} B{1:H[w1] >mail:H[wmail*]}")
    #expect(tree.workspace(.next)?.name == "web")
    go(tree, "web")
    #expect(tree.workspace(.next)?.name == "mail")
    #expect(tree.workspace(.prev)?.name == "1")
    go(tree, "1")
    #expect(tree.workspace(.next)?.name == "web")
    #expect(tree.workspace(.prev)?.name == "mail")
}

@Test func aTurnWithNowhereToGoFindsNothing() {
    let tree = oneOutput()
    open(tree, "a")
    for selector in [WorkspaceSelector.next, .prev, .nextOnOutput, .prevOnOutput] {
        #expect(tree.workspace(selector) == nil)
        try! tree.show(selector)
    }
    #expect(tree.workspace(.current)?.name == "1")
    #expect(tree.dump() == "A{>1:H[a*]}")
    #expect(workspaceEvents(tree) == ["init:1"])
}

// MARK: Showing

@Test func showingByNameMakesTheWorkspaceAndGoesThere() throws {
    let tree = oneOutput()
    open(tree, "a")
    _ = workspaceEvents(tree)
    try tree.show(.name("mail"))
    #expect(tree.dump() == "A{1:H[a] >mail:H[]*}")
    #expect(workspaceEvents(tree) == ["init:mail", "focus:mail"])
    try tree.show(.name("1"))
    #expect(tree.dump() == "A{>1:H[a*]}")
    #expect(workspaceEvents(tree) == ["focus:1", "empty:mail"])
    // Already there, without auto back-and-forth: nothing happens.
    try tree.show(.name("1"))
    #expect(tree.dump() == "A{>1:H[a*]}")
    #expect(workspaceEvents(tree).isEmpty)
    #expect(tree.workspace(.name("mail")) == nil)
    expectSound(tree)
}

@Test func autoBackAndForthGoesBackFromTheFocusedWorkspace() throws {
    var settings = TreeSettings()
    settings.workspaceAutoBackAndForth = true
    let tree = oneOutput(settings)
    open(tree, "a")
    try tree.show(.name("2"))
    open(tree, "b")
    try tree.show(.name("2"))
    #expect(tree.dump() == "A{>1:H[a*] 2:H[b]}")
    try tree.show(.number("1"))
    #expect(tree.dump() == "A{1:H[a] >2:H[b*]}")
    // Unless the command says not to.
    try tree.show(.name("2"), noAutoBackAndForth: true)
    try tree.show(.number("2"), noAutoBackAndForth: true)
    #expect(tree.dump() == "A{1:H[a] >2:H[b*]}")
    expectSound(tree)
}

@Test func showingByNumberFindsTheWorkspaceWhateverItsName() throws {
    let tree = oneOutput()
    populate(tree, ["1", "2: mail"])
    try tree.show(.number("2"))
    #expect(tree.focusedWorkspace?.name == "2: mail")
    try tree.show(.number("1"))
    #expect(tree.workspace(.number("2: other"))?.name == "2: mail")
    // No workspace has the number: one named with the text given is made.
    try tree.show(.number("7: code"))
    #expect(tree.dump() == "A{1:H[w1] 2: mail:H[w2: mail] >7: code:H[]*}")
    #expect(tree.focusedWorkspace?.num == 7)
    expectError("Could not parse initial part of \"code\" as a number.") { try tree.show(.number("code")) }
    expectError("Could not parse initial part of \"-1\" as a number.") { try tree.show(.number("-1")) }
    #expect(tree.workspace(.number("code")) == nil)
    expectSound(tree)
}

@Test func internalWorkspacesAndGlobalFullscreenRefuseASwitch() throws {
    let tree = oneOutput()
    open(tree, "a")
    expectError("You cannot switch to the i3-internal workspaces (\"__i3_scratch\").") { try tree.show(.name("__i3_scratch")) }
    tree.enableFullscreen(con(tree, "a"), mode: .global)
    for selector in [WorkspaceSelector.name("2"), .number("2"), .next, .backAndForth] {
        expectError("Cannot switch workspace while in global fullscreen") { try tree.show(selector) }
    }
    #expect(tree.dump() == "A{>1:H[a!*]}")
    expectSound(tree)
}

@Test func backAndForthReturnsAndRemakesAWorkspaceThatWentAway() throws {
    let tree = oneOutput()
    // Nowhere to go back to yet: nothing happens, as in i3.
    try tree.show(.backAndForth)
    #expect(tree.dump() == "A{>1:H[]*}")
    open(tree, "a")
    try tree.show(.name("2"))
    #expect(tree.workspace(.backAndForth)?.name == "1")
    try tree.show(.backAndForth)
    #expect(tree.dump() == "A{>1:H[a*]}")
    // 2 was empty and went away; back-and-forth makes it again.
    #expect(tree.previousWorkspaceName == "2")
    #expect(tree.workspace(.backAndForth) == nil)
    _ = workspaceEvents(tree)
    try tree.show(.backAndForth)
    #expect(tree.dump() == "A{1:H[a] >2:H[]*}")
    #expect(workspaceEvents(tree) == ["init:2", "focus:2"])
    expectSound(tree)
}

// MARK: Moving containers to workspaces

@Test func movingToANamedWorkspaceMakesItAndKeepsFocusHere() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    tree.events.removeAll()
    try tree.move(con(tree, "b"), to: .name("2"))
    #expect(tree.dump() == "A{>1:H[a*] 2:H[b]}")
    #expect(tree.events.contains { if case .workspace(.`init`, let ws, _) = $0 { return ws?.name == "2" } else { return false } })
    #expect(windowEvents(tree) == ["move:b"])
    try tree.move(con(tree, "a"), to: .number("2: other"))
    // Workspace 2 has the number: a joins b there, next to what 2 focuses. 1 is shown and stays, empty.
    #expect(tree.dump() == "A{>1:H[]* 2:H[b a]}")
    expectSound(tree)
}

@Test func movingByNumberMakesAWorkspaceNamedWithTheText() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    try tree.move(con(tree, "a"), to: .number("4: chat"))
    #expect(tree.dump() == "A{>1:H[b*] 4: chat:H[a]}")
    expectError("Could not parse initial part of \"chat\" as a number.") { try tree.move(con(tree, "b"), to: .number("chat")) }
    expectError("You cannot move containers to i3-internal workspaces (\"__i3_scratch\").") {
        try tree.move(con(tree, "b"), to: .name("__i3_scratch"))
    }
    #expect(tree.dump() == "A{>1:H[b*] 4: chat:H[a]}")
    expectSound(tree)
}

@Test func movingToTheFocusedWorkspaceGoesBackAndForthWhenConfigured() throws {
    var settings = TreeSettings()
    settings.workspaceAutoBackAndForth = true
    let tree = oneOutput(settings)
    open(tree, "a")
    try tree.show(.name("2"))
    open(tree, "b")
    open(tree, "c")
    try tree.move(con(tree, "c"), to: .name("2"))
    #expect(tree.dump() == "A{1:H[a c] >2:H[b*]}")
    // Not for `noAutoBackAndForth`: the container is already there and stays.
    try tree.move(con(tree, "b"), to: .number("2"), noAutoBackAndForth: true)
    #expect(tree.dump() == "A{1:H[a c] >2:H[b*]}")
    try tree.move(con(tree, "b"), to: .number("2"))
    #expect(tree.dump() == "A{1:H[a c b] >2:H[]*}")
    expectSound(tree)
}

@Test func movingBackAndForthNeedsAPreviousWorkspaceAndRemakesIt() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    expectError("No workspace was previously active.") { try tree.move(con(tree, "b"), to: .backAndForth) }
    try tree.show(.name("2"))
    try tree.show(.name("1"))
    // 2 went away when it was left empty; it is made again for the move.
    #expect(tree.dump() == "A{>1:H[a b*]}")
    try tree.move(con(tree, "b"), to: .backAndForth)
    #expect(tree.dump() == "A{>1:H[a*] 2:H[b]}")
    expectSound(tree)
}

@Test func aWorkspaceMadeForARefusedMoveIsDropped() throws {
    let tree = oneOutput()
    // An empty workspace has nothing to move.
    try tree.move(tree.focused, to: .name("5"))
    #expect(tree.dump() == "A{>1:H[]*}")
    open(tree, "a")
    open(tree, "b")
    // Global fullscreen forbids moving a container where focus could not follow.
    tree.enableFullscreen(con(tree, "b"), mode: .global)
    try tree.move(con(tree, "a"), to: .name("9"))
    #expect(tree.dump() == "A{>1:H[a b!*]}")
    #expect(tree.existingWorkspace(named: "9") == nil)
    expectSound(tree)
}

@Test func movingToTheCurrentWorkspaceBringsAContainerHere() throws {
    let tree = oneOutput()
    open(tree, "a")
    try tree.show(.name("2"))
    open(tree, "b")
    try tree.show(.name("1"))
    try tree.move(con(tree, "b"), to: .current)
    // 2 was left empty and hidden: gone.
    #expect(tree.dump() == "A{>1:H[a* b]}")
    try tree.show(.name("3"))
    open(tree, "c")
    // A turn with nowhere else to go means here too; from 3 the next workspace is 1. The container arrives
    // next to what is focused there, as in i3.
    try tree.move(con(tree, "c"), to: .next)
    #expect(tree.dump() == "A{1:H[a c b] >3:H[]*}")
    expectSound(tree)
}

// MARK: Renaming and outputs

@Test func renamingAWorkspaceResortsItAndKeepsFocus() throws {
    let tree = oneOutput()
    open(tree, "a")
    try tree.show(.name("3"))
    open(tree, "b")
    try tree.show(.name("9"))
    let c = open(tree, "c")
    _ = workspaceEvents(tree)
    try tree.renameWorkspace(from: nil, to: "2: mail")
    #expect(tree.outputs[0].nodes.map(\.name) == ["1", "2: mail", "3"])
    #expect(tree.focused === c)
    #expect(tree.focusedWorkspace?.num == 2)
    #expect(workspaceEvents(tree) == ["rename:2: mail"])
    // The workspace that was left is still the one to go back to, under its new name.
    try tree.renameWorkspace(from: "3", to: "web")
    #expect(tree.previousWorkspaceName == "web")
    #expect(tree.outputs[0].nodes.map(\.name) == ["1", "2: mail", "web"])
    expectSound(tree)
}

@Test func renamingRefusesTakenInternalAndUnknownNames() throws {
    let tree = oneOutput()
    open(tree, "a")
    try tree.show(.name("2"))
    #expect(throws: TreeError.self) { try tree.renameWorkspace(from: nil, to: "1") }
    #expect(throws: TreeError.self) { try tree.renameWorkspace(from: nil, to: "__hidden") }
    #expect(throws: TreeError.self) { try tree.renameWorkspace(from: "nope", to: "x") }
    // Its own name is no clash.
    try tree.renameWorkspace(from: "2", to: "2")
    expectSound(tree)
}

@Test func renamingToAnAssignedNameMovesTheWorkspaceToItsOutput() throws {
    var settings = TreeSettings()
    settings.workspaceAssignments = [TreeSettings.WorkspaceAssignment(workspace: "mail", outputs: ["B"])]
    // B starts out showing the workspace assigned to it; once it shows another, the empty "mail" is gone.
    let tree = twoOutputs(settings)
    #expect(tree.dump() == "A{>1:H[]*} B{>mail:H[]}")
    tree.show(workspace: tree.workspace(named: "7", on: tree.output(named: "B"))!)
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    let a = open(tree, "a")
    try tree.renameWorkspace(from: nil, to: "mail")
    #expect(tree.existingWorkspace(named: "mail")?.parent === tree.output(named: "B"))
    #expect(tree.focused === a)
    expectSound(tree)
}

@Test func movingAContainerAndAWorkspaceToAnotherOutput() throws {
    let tree = twoOutputs()
    open(tree, "a")
    let b = open(tree, "b")
    try tree.move(b, toOutputs: [.direction(.right)])
    #expect(tree.dump() == "A{>1:H[a*]} B{>2:H[b]}")
    #expect(throws: TreeError.self) { try tree.move(b, toOutputs: [.name("nope")]) }
    try tree.moveWorkspace(of: b, toOutputs: [.name("A")])
    #expect(tree.output(named: "A")!.nodes.map(\.name).contains("2"))
    #expect(tree.focusedWorkspace?.name == "2")
    expectSound(tree)
}

private func outputScopedSettings() -> TreeSettings {
    var settings = TreeSettings()
    settings.workspaceScope = .output
    settings.bindingWorkspaceNames = (1...10).map(String.init)
    return settings
}

@Test func canonicalMonitorOrderAndOneBasedOutputSelection() {
    let tree = Tree(settings: outputScopedSettings())
    let right = tree.addOutput(display("DELL S3422DWG", x: 1440, y: 0))
    let primary = tree.addOutput(display("Built-in Retina Display", x: 0, y: 0, primary: true))
    let left = tree.addOutput(display("LG UltraFine", x: -1920, y: 0))
    let belowRight = tree.addOutput(display("Studio Display", x: 1440, y: 900))

    #expect(tree.orderedOutputs.map(\.name) == [
        "Built-in Retina Display",
        "LG UltraFine",
        "DELL S3422DWG",
        "Studio Display",
    ])
    #expect(tree.monitorIndex(of: primary) == 1)
    #expect(tree.monitorIndex(of: left) == 2)
    #expect(tree.monitorIndex(of: right) == 3)
    #expect(tree.monitorIndex(of: belowRight) == 4)

    #expect(tree.output(.name("1"), from: primary) === primary)
    #expect(tree.output(.name("2"), from: primary) === left)
    #expect(tree.output(.name("3"), from: primary) === right)
    #expect(tree.output(.name("4"), from: primary) === belowRight)
    #expect(tree.output(.name("5"), from: primary) == nil)
    #expect(tree.output(.name("dell"), from: primary) === right)
    #expect(tree.output(.name("built"), from: right) === primary)
    expectSound(tree)
}

@Test func outputScopeGivesEachMonitorIndependentWorkspaces() throws {
    let tree = Tree(settings: outputScopedSettings())
    let m1 = tree.addOutput(display("Built-in", x: 0, primary: true))
    let m2 = tree.addOutput(display("DELL", x: 1000))
    let m3 = tree.addOutput(display("LG", x: 2000))

    #expect(tree.dump() == "Built-in{>1:H[]*} DELL{>2:1:H[]} LG{>3:1:H[]}")
    #expect(tree.scopedWorkspaceName(number: 1, on: m1) == "1")
    #expect(tree.scopedWorkspaceName(number: 3, on: m2) == "2:3")
    #expect(tree.scopedWorkspaceName(number: 3, on: m3) == "3:3")
    #expect(Tree.hasMonitorPrefix("2:1"))
    #expect(Tree.hasMonitorPrefix("3:10"))
    #expect(!Tree.hasMonitorPrefix("1"))
    #expect(!Tree.hasMonitorPrefix("2: mail"))
    #expect(!Tree.hasMonitorPrefix("1:2"))
    #expect(Tree.monitorPrefixIndex("2:1") == 2)
    #expect(Tree.monitorPrefixIndex("3:10") == 3)
    #expect(Tree.monitorPrefixIndex("1:2") == nil)

    open(tree, "a1")
    try tree.show(.number("3"))
    open(tree, "a3")
    #expect(tree.focusedWorkspace?.name == "3")
    #expect(tree.focusedOutput === m1)

    tree.focusOutput(tree.output(.name("2"), from: tree.focusedOutput!)!)
    #expect(tree.focusedOutput === m2)
    #expect(tree.focusedWorkspace?.name == "2:1")
    open(tree, "b1")
    try tree.show(.number("3"))
    open(tree, "b3")
    #expect(tree.focusedWorkspace?.name == "2:3")
    #expect(tree.focusedOutput === m2)

    try tree.show(.name("2"))
    open(tree, "b2")
    #expect(tree.focusedWorkspace?.name == "2:2")
    #expect(m2.nodes.map(\.name) == ["2:1", "2:2", "2:3"])
    try tree.show(.nextOnOutput)
    #expect(tree.focusedWorkspace?.name == "2:3")
    try tree.show(.prevOnOutput)
    #expect(tree.focusedWorkspace?.name == "2:2")

    tree.focusOutput(tree.output(.name("3"), from: tree.focusedOutput!)!)
    #expect(tree.focusedOutput === m3)
    #expect(tree.focusedWorkspace?.name == "3:1")
    try tree.show(.number("3"))
    open(tree, "c3")
    #expect(tree.focusedWorkspace?.name == "3:3")
    #expect(tree.focusedOutput === m3)

    tree.focusOutput(m1)
    try tree.show(.number("1"))
    let a1 = con(tree, "a1")
    try tree.move(a1, to: .number("3"))
    #expect(a1.workspace?.name == "3")
    #expect(a1.outputCon === m1)
    #expect(tree.focusedOutput === m1)

    try tree.show(.name("2:1"))
    #expect(tree.focusedWorkspace?.name == "2:1")
    #expect(tree.focusedOutput === m2)

    try tree.show(.name("3:2"))
    #expect(tree.focusedWorkspace?.name == "3:2")
    #expect(tree.focusedOutput === m3)
    expectSound(tree)
}

@Test func focusAndMoveToOutputByIndexKeepFocusOnSourceDuringMove() throws {
    let tree = Tree(settings: outputScopedSettings())
    let m1 = tree.addOutput(display("Built-in", x: 0, primary: true))
    let m2 = tree.addOutput(display("DELL S3422DWG", x: 1000))
    let a = open(tree, "a")
    let b = open(tree, "b")

    tree.focusOutput(tree.output(.name("2"), from: tree.focusedOutput!)!)
    #expect(tree.focusedOutput === m2)
    #expect(tree.focusedWorkspace?.name == "2:1")

    tree.focusOutput(tree.output(.name("1"), from: tree.focusedOutput!)!)
    #expect(tree.focusedOutput === m1)
    #expect(tree.focused === b)

    try tree.move(b, toOutputs: [.name("2")])
    #expect(b.outputCon === m2)
    #expect(b.workspace?.name == "2:1")
    #expect(tree.focusedOutput === m1)
    #expect(tree.focused === a)

    try tree.move(a, toOutputs: [.name("2")])
    #expect(a.outputCon === m2)
    #expect(tree.focusedOutput === m1)
    #expect(tree.focusedWorkspace?.name == "1")
    expectSound(tree)
}

private func laptopAndExternal(_ external: String = "DELL") -> (tree: Tree, laptop: Con, external: Con) {
    let tree = Tree(settings: outputScopedSettings())
    let laptop = tree.addOutput(display("Built-in", x: 0, primary: true))
    return (tree, laptop, tree.addOutput(display(external, x: 1000)))
}

private func open(_ tree: Tree, _ titles: String..., onNumber number: String) throws {
    try tree.show(.number(number))
    for title in titles { open(tree, title) }
}

@Test func unpluggedMonitorsWindowsJoinTheSameNumberOnTheMonitorLeft() throws {
    let (tree, laptop, external) = laptopAndExternal()
    try open(tree, "rex", onNumber: "1")
    try open(tree, "messages", onNumber: "2")
    try open(tree, "storm", onNumber: "3")
    tree.focusOutput(external)
    try open(tree, "zen", onNumber: "2")
    try open(tree, "notes", onNumber: "5")
    try open(tree, "t3", "topo", onNumber: "1")
    tree.focusOutput(laptop)
    try tree.show(.number("1"))
    _ = workspaceEvents(tree)

    tree.removeOutput(external)
    #expect(tree.dump() == "Built-in{>1:H[rex* t3 topo] 2:H[messages zen] 3:H[storm] 5:H[notes]}")
    #expect(workspaceEvents(tree).filter { $0.hasPrefix("empty") || $0.hasPrefix("rename") } == ["empty:2:1", "empty:2:2", "rename:5"])
    expectSound(tree)

    for number in ["2", "3", "5", "1"] {
        try tree.show(.number(number))
        #expect(tree.focusedWorkspace?.name == number)
    }

    tree.addOutput(display("DELL", x: 1000))
    #expect(tree.dump() == "Built-in{>1:H[rex* t3 topo] 2:H[messages zen] 3:H[storm] 5:H[notes]} DELL{>2:1:H[]}")
    expectSound(tree)
}

@Test func unpluggingTheFocusedMonitorKeepsItsWindowFocusedAndOnScreen() throws {
    let (tree, _, external) = laptopAndExternal()
    try open(tree, "rex", onNumber: "1")
    tree.focusOutput(external)
    try open(tree, "t3", "topo", onNumber: "1")
    tree.focus(con(tree, "t3"))

    tree.removeOutput(external)
    #expect(tree.dump() == "Built-in{>1:H[t3* rex topo]}")
    expectSound(tree)
}

@Test func unpluggingWhileOnAnEmptyWorkspaceFocusesAWindowOfTheSameNumber() throws {
    let (tree, laptop, external) = laptopAndExternal()
    try open(tree, "rex", "shell", onNumber: "1")
    tree.focus(con(tree, "rex"))
    tree.focusOutput(external)
    #expect(tree.focused.kind == .workspace)

    tree.removeOutput(external)
    #expect(tree.dump() == "Built-in{>1:H[rex* shell]}")
    #expect(laptop.nodes.count == 1)
    expectSound(tree)
}

@Test func joiningKeepsFloatingWindowsAndTheFullscreenWindowOnScreen() throws {
    let (tree, laptop, external) = laptopAndExternal()
    try open(tree, "rex", onNumber: "1")
    tree.toggleFullscreen(con(tree, "rex"), mode: .output)
    tree.focusOutput(external)
    try open(tree, "video", onNumber: "1")
    open(tree, "calculator", floating: true)
    tree.toggleFullscreen(con(tree, "video"), mode: .output)
    tree.focusOutput(laptop)

    tree.removeOutput(external)
    #expect(tree.dump() == "Built-in{>1:H[rex!* video | calculator]}")
    expectSound(tree)
}

@Test(arguments: ["DELL", "ASUS"])
func closingAndOpeningTheLidKeepsNumbersOnEachMonitor(external name: String) throws {
    let (tree, laptop, external) = laptopAndExternal(name)
    try open(tree, "rex", onNumber: "1")
    try open(tree, "storm", onNumber: "3")
    tree.focusOutput(external)
    try open(tree, "zen", onNumber: "2")
    try open(tree, "t3", onNumber: "1")

    tree.updateOutput(external, display(name, primary: true))
    tree.removeOutput(laptop)
    #expect(tree.dump() == "\(name){>1:H[t3* rex] 2:H[zen] 3:H[storm]}")
    expectSound(tree)
    try tree.show(.number("3"))
    #expect(tree.focused === con(tree, "storm"))

    let opened = tree.addOutput(display("Built-in", primary: true))
    tree.updateOutput(external, display(name, x: 1000))
    #expect(external.nodes.map(\.name) == ["2:1", "2:2", "2:3"])
    #expect(opened.nodes.map(\.name) == ["1"])
    #expect(tree.focused === con(tree, "storm"))
    try tree.show(.backAndForth)
    #expect(tree.focused === con(tree, "t3"))
    expectSound(tree)
}

@Test func unpluggingTheMiddleMonitorRenumbersTheOneAfterIt() throws {
    let (tree, laptop, middle) = laptopAndExternal()
    let last = tree.addOutput(display("LG", x: 2000))
    for (output, title) in [(laptop, "a"), (middle, "b"), (last, "c")] {
        tree.focusOutput(output)
        open(tree, title)
    }

    tree.removeOutput(middle)
    #expect(tree.dump() == "Built-in{>1:H[a b]} LG{>2:1:H[c*]}")
    try tree.show(.number("1"))
    #expect(tree.focused === con(tree, "c"))
    expectSound(tree)

    tree.addOutput(display("DELL", x: 1000))
    #expect(tree.dump() == "Built-in{>1:H[a b]} LG{>3:1:H[c*]} DELL{>2:1:H[]}")
    expectSound(tree)
}

@Test func namesOfAMissingMonitorMeanTheSameNumberOnMonitorOne() throws {
    let (tree, _, external) = laptopAndExternal()
    try open(tree, "rex", onNumber: "1")
    tree.focusOutput(external)
    try open(tree, "t3", onNumber: "1")
    try open(tree, "zen", onNumber: "4")
    let t3 = try #require(tree.park(con(tree, "t3")))
    let zen = try #require(tree.park(con(tree, "zen")))

    tree.removeOutput(external)
    for parked in [t3, zen] {
        #expect(tree.unpark(parked, window: WindowInfo(id: parked.con.id == t3.con.id ? 1 : 2, pid: 1, appName: "", bundleID: "", title: "back"),
                            geometry: .zero, focus: false) != nil)
    }
    #expect(tree.workspaces.map(\.name) == ["1", "4"])
    try tree.show(.name("2:4"))
    #expect(tree.focusedWorkspace?.name == "4")
    expectSound(tree)
}

@Test(arguments: [false, true])
func windowsTakeAFreeNumberWhenTheirsIsAssignedToAnotherMonitor(focusUnplugged: Bool) throws {
    var settings = outputScopedSettings()
    settings.workspaceAssignments = [TreeSettings.WorkspaceAssignment(workspace: "1", outputs: ["LG"])]
    let tree = Tree(settings: settings)
    let laptop = tree.addOutput(display("Built-in", x: 0, primary: true))
    let middle = tree.addOutput(display("DELL", x: 1000))
    tree.addOutput(display("LG", x: 2000))
    tree.focusOutput(laptop)
    try open(tree, "a", onNumber: "2")
    try open(tree, "l", onNumber: "1")
    tree.focusOutput(middle)
    try open(tree, "d", onNumber: "1")
    if !focusUnplugged { tree.focusOutput(laptop) }

    tree.removeOutput(middle)
    #expect(tree.dump() == (focusUnplugged ? "Built-in{2:H[a] >3:H[d*]} LG{>1:H[l]}" : "Built-in{>2:H[a*] 3:H[d]} LG{>1:H[l]}"))
    expectSound(tree)
}

@Test func windowsKeepTheirNumberWhenItIsAssignedToTheMonitorLeft() throws {
    var settings = outputScopedSettings()
    settings.workspaceAssignments = [TreeSettings.WorkspaceAssignment(workspace: "3", outputs: ["Built-in"])]
    let tree = Tree(settings: settings)
    let laptop = tree.addOutput(display("Built-in", x: 0, primary: true))
    let external = tree.addOutput(display("DELL", x: 1000))
    tree.focusOutput(laptop)
    try open(tree, "a", onNumber: "2")
    tree.focusOutput(external)
    try open(tree, "d", onNumber: "3")
    tree.focusOutput(laptop)

    tree.removeOutput(external)
    #expect(tree.dump() == "Built-in{>2:H[a*] 3:H[d]}")
    expectSound(tree)
}

@Test func windowsJoinTheirNumberHereWhenItWasMovedAwayFromItsAssignedMonitor() throws {
    var settings = outputScopedSettings()
    settings.workspaceAssignments = [TreeSettings.WorkspaceAssignment(workspace: "1", outputs: ["LG"])]
    let tree = Tree(settings: settings)
    let laptop = tree.addOutput(display("Built-in", x: 0, primary: true))
    let middle = tree.addOutput(display("DELL", x: 1000))
    let last = tree.addOutput(display("LG", x: 2000))
    tree.focusOutput(laptop)
    try open(tree, "a", onNumber: "1")
    #expect(con(tree, "a").outputCon === last)
    try tree.moveWorkspace(of: con(tree, "a"), toOutputs: [.name("1")])
    #expect(con(tree, "a").outputCon === laptop)
    tree.focusOutput(middle)
    try open(tree, "d", onNumber: "1")
    tree.focusOutput(laptop)

    tree.removeOutput(middle)
    #expect(tree.dump().hasPrefix("Built-in{>1:H[a* d]"))
    #expect(Set(tree.workspaces.map(\.name)).count == tree.workspaces.count)
    expectSound(tree)
}

@Test func focusStaysOnTheWindowInUseWhenAnotherMonitorsNumberIsAssigned() throws {
    var settings = outputScopedSettings()
    settings.workspaceAssignments = [TreeSettings.WorkspaceAssignment(workspace: "1", outputs: ["LG"])]
    let tree = Tree(settings: settings)
    let laptop = tree.addOutput(display("Built-in", x: 0, primary: true))
    let middle = tree.addOutput(display("DELL", x: 1000))
    tree.addOutput(display("LG", x: 2000))
    let last = tree.addOutput(display("HP", x: 3000))
    tree.focusOutput(middle)
    try open(tree, "d", onNumber: "1")
    tree.focusOutput(last)
    try open(tree, "h", onNumber: "2")
    tree.focusOutput(laptop)
    try open(tree, "a", onNumber: "2")
    try open(tree, "b", onNumber: "3")

    tree.updateOutput(middle, display("DELL", x: 1000, primary: true))
    tree.updateOutput(laptop, display("Built-in", x: 0))
    #expect(tree.focused === con(tree, "b"))
    try tree.show(.backAndForth)
    #expect(tree.focused === con(tree, "a"))

    tree.focus(con(tree, "h"))
    tree.removeOutput(middle)
    #expect(tree.focused === con(tree, "h"))
    #expect(Set(tree.workspaces.map(\.name)).count == tree.workspaces.count)
    expectSound(tree)
}

@Test func assignedWorkspacesKeepTheirNamesWhenMonitorsChange() throws {
    var settings = outputScopedSettings()
    settings.workspaceAssignments = [TreeSettings.WorkspaceAssignment(workspace: "3", outputs: ["DELL"])]
    let tree = Tree(settings: settings)
    tree.addOutput(display("Built-in", x: 0, primary: true))
    let external = tree.addOutput(display("DELL", x: 1000))
    try open(tree, "a", onNumber: "1")
    try open(tree, "b", onNumber: "3")
    #expect(external.nodes.map(\.name) == ["3"])

    let last = tree.addOutput(display("LG", x: 2000))
    #expect(external.nodes.map(\.name) == ["3"])
    tree.removeOutput(last)
    tree.removeOutput(external)
    #expect(tree.workspaces.map(\.name) == ["1", "3"])
    let replugged = tree.addOutput(display("DELL", x: 1000))
    #expect(replugged.nodes.map(\.name) == ["3"])
    expectSound(tree)
}

@Test func backAndForthAndAssignedWorkspacesTargetMonitorOneUnderOutputScope() throws {
    let tree = Tree(settings: outputScopedSettings())
    let m1 = tree.addOutput(display("Built-in", x: 0, primary: true))
    let m2 = tree.addOutput(display("DELL", x: 1000))
    let m2Workspace = try #require(tree.existingWorkspace(named: "2:1"))
    let b1 = open(tree, "b1", focus: false, on: m2Workspace)

    try tree.show(.number("2"))
    open(tree, "a2")
    #expect(tree.existingWorkspace(named: "1") == nil)
    #expect(tree.previousWorkspaceName == "1")

    tree.activate(b1)
    #expect(tree.focusedOutput === m2)
    #expect(tree.focusedWorkspace?.name == "2:1")

    try tree.show(.backAndForth)
    #expect(tree.focusedWorkspace?.name == "1")
    #expect(tree.focusedOutput === m1)
    #expect(m2.nodes.map(\.name) == ["2:1"])

    tree.focusOutput(m2)
    let assigned = try #require(tree.workspace(named: "3"))
    open(tree, "a3", focus: false, on: assigned)
    #expect(assigned.name == "3")
    #expect(assigned.parent === m1)
    #expect(m2.nodes.map(\.name) == ["2:1"])

    tree.focusOutput(m1)
    let monitorTwoAssigned = try #require(tree.workspace(named: "2:4"))
    open(tree, "b4", focus: false, on: monitorTwoAssigned)
    #expect(monitorTwoAssigned.name == "2:4")
    #expect(monitorTwoAssigned.parent === m2)
    expectSound(tree)
}

@Test func swipeWorkspaceFollowsCanonicalOrderSkipsAgentsAndRespectsWrap() {
    let tree = twoOutputs()
    populate(tree, ["1", "3", "web", "agent", "agent-qa", "mail"])
    go(tree, "2")
    populate(tree, ["2", "notes"])

    go(tree, "1")
    #expect(tree.swipeWorkspace(next: false, wrap: false) == nil)
    #expect(tree.swipeWorkspace(next: false, wrap: true)?.name == "mail")

    var forward: [String] = []
    while let target = tree.swipeWorkspace(next: true, wrap: false) {
        forward.append(target.name)
        tree.show(workspace: target)
    }
    #expect(forward == ["3", "web", "mail"])
    #expect(tree.swipeWorkspace(next: true, wrap: false) == nil)
    #expect(tree.swipeWorkspace(next: true, wrap: true)?.name == "1")

    var backward: [String] = []
    while let target = tree.swipeWorkspace(next: false, wrap: false) {
        backward.append(target.name)
        tree.show(workspace: target)
    }
    #expect(backward == ["web", "3", "1"])

    go(tree, "agent")
    #expect(tree.swipeWorkspace(next: true, wrap: false)?.name == "mail")
    #expect(tree.swipeWorkspace(next: false, wrap: false)?.name == "web")

    go(tree, "2")
    #expect(tree.swipeWorkspace(next: true, wrap: false)?.name == "notes")
    #expect(tree.swipeWorkspace(next: false, wrap: false) == nil)
    expectSound(tree)
}

@Test func swipeWorkspaceIsNoOpWithSingleUserWorkspaceEvenWithAgentsAndWrap() {
    let tree = oneOutput()
    populate(tree, ["1", "agent", "agent-web"])
    go(tree, "1")
    #expect(tree.swipeWorkspace(next: true, wrap: false) == nil)
    #expect(tree.swipeWorkspace(next: false, wrap: false) == nil)
    #expect(tree.swipeWorkspace(next: true, wrap: true) == nil)
    #expect(tree.swipeWorkspace(next: false, wrap: true) == nil)
    expectSound(tree)
}
