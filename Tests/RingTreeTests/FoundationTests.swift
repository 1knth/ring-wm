import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingTree

@Test func firstOutputGetsAWorkspaceAndFocus() {
    let tree = oneOutput()
    #expect(tree.dump() == "A{>1:H[]*}")
    #expect(workspaceEvents(tree) == ["init:1"])
    expectSound(tree)
}

@Test func windowsOpenBesideTheFocusedOne() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    #expect(tree.dump() == "A{>1:H[a b*]}")
    tree.activate(con(tree, "a"))
    open(tree, "c")
    #expect(tree.dump() == "A{>1:H[a c* b]}")
    #expect(con(tree, "a").percent == con(tree, "b").percent)
    expectSound(tree)
}

@Test func aWindowOpenedWithoutFocusLeavesFocusAlone() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b", focus: false)
    #expect(tree.dump() == "A{>1:H[a* b]}")
    expectSound(tree)
}

@Test func closingTheFocusedWindowFocusesThePreviousOneOnItsWorkspace() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    tree.activate(con(tree, "a"))
    tree.activate(con(tree, "c"))
    tree.unmanage(con(tree, "c"))
    // a had focus before c, not b.
    #expect(tree.dump() == "A{>1:H[a* b]}")
    #expect(windowEvents(tree).contains("close:c"))
    tree.unmanage(con(tree, "a"))
    tree.unmanage(con(tree, "b"))
    #expect(tree.dump() == "A{>1:H[]*}")
    expectSound(tree)
}

@Test func closingAnUnfocusedWindowKeepsFocusAndSharesTheSpace() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    tree.unmanage(con(tree, "a"))
    #expect(tree.dump() == "A{>1:H[b c*]}")
    #expect(abs(con(tree, "b").percent - 0.5) < 0.0001)
    expectSound(tree)
}

@Test func workspacesAppearWhenShownAndVanishWhenLeftEmpty() {
    let tree = oneOutput()
    open(tree, "a")
    _ = workspaceEvents(tree)
    tree.show(workspace: tree.workspace(named: "3")!)
    #expect(tree.dump() == "A{1:H[a] >3:H[]*}")
    #expect(workspaceEvents(tree) == ["init:3", "focus:3"])
    #expect(tree.previousWorkspaceName == "1")
    tree.show(workspace: tree.workspace(named: "2")!)
    // 3 was empty and is no longer shown: gone. Workspaces stay in number order.
    #expect(tree.dump() == "A{1:H[a] >2:H[]*}")
    #expect(workspaceEvents(tree) == ["init:2", "focus:2", "empty:3"])
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    #expect(tree.dump() == "A{>1:H[a*]}")
    expectSound(tree)
}

@Test func workspacesSortByNumberThenByCreation() {
    let tree = oneOutput()
    for name in ["5", "web", "2: mail", "chat", "10"] {
        let workspace = tree.workspace(named: name)!
        tree.show(workspace: workspace)
        open(tree, "w\(name.prefix(2))")
    }
    #expect(tree.outputs[0].nodes.map(\.name) == ["2: mail", "5", "10", "web", "chat"])
    #expect(Tree.workspaceNumber(ofName: "2: mail") == 2)
    #expect(Tree.workspaceNumber(ofName: "web") == -1)
    #expect(Tree.workspaceNumber(ofName: "10") == 10)
    expectSound(tree)
}

@Test func aSecondOutputGetsItsOwnWorkspaceWithoutTakingFocus() {
    let tree = twoOutputs()
    #expect(tree.dump() == "A{>1:H[]*} B{>2:H[]}")
    open(tree, "a")
    tree.show(workspace: tree.existingWorkspace(named: "2")!)
    open(tree, "b")
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[b*]}")
    // Showing a workspace of another output does not touch what this output shows.
    tree.show(workspace: tree.workspace(named: "3")!)
    #expect(tree.dump() == "A{>1:H[a]} B{2:H[b] >3:H[]*}")
    expectSound(tree)
}

@Test func assignedWorkspacesAreCreatedOnTheirOutputAndComeHome() {
    var settings = TreeSettings()
    settings.workspaceAssignments = [TreeSettings.WorkspaceAssignment(workspace: "9", outputs: ["B", "A"])]
    let tree = oneOutput(settings)
    // B is not connected: 9 falls back to A.
    tree.show(workspace: tree.workspace(named: "9")!)
    open(tree, "a")
    #expect(tree.dump() == "A{>9:H[a*]}")
    tree.addOutput(display("B", x: 1000))
    // 9 moves to B as soon as B is there; A needs a workspace of its own again.
    #expect(tree.dump() == "A{>1:H[]} B{>9:H[a*]}")
    expectSound(tree)
}

@Test func newOutputsTakeNamesFromTheBindings() {
    var settings = TreeSettings()
    settings.bindingWorkspaceNames = ["1: term", "2: web", "3"]
    let tree = oneOutput(settings)
    tree.addOutput(display("B", x: 1000))
    #expect(tree.dump() == "A{>1: term:H[]*} B{>2: web:H[]}")
    expectSound(tree)
}

@Test func removingAnOutputMovesItsWorkspacesAndFocus() {
    let tree = twoOutputs()
    open(tree, "a")
    tree.show(workspace: tree.existingWorkspace(named: "2")!)
    open(tree, "b")
    tree.show(workspace: tree.workspace(named: "4")!)
    #expect(tree.dump() == "A{>1:H[a]} B{2:H[b] >4:H[]*}")
    tree.removeOutput(tree.output(named: "B")!)
    // The focused workspace comes along and is shown; 1 is no longer shown but holds a window.
    #expect(tree.dump() == "A{1:H[a] 2:H[b] >4:H[]*}")
    expectSound(tree)
    // The last output stays.
    tree.removeOutput(tree.output(named: "A")!)
    #expect(tree.outputs.count == 1)
    expectSound(tree)
}

@Test func removingAnUnfocusedOutputKeepsWhatTheOtherShows() {
    let tree = twoOutputs()
    open(tree, "a")
    tree.show(workspace: tree.existingWorkspace(named: "2")!)
    open(tree, "b")
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    tree.removeOutput(tree.output(named: "B")!)
    #expect(tree.dump() == "A{>1:H[a*] 2:H[b]}")
    expectSound(tree)
}

@Test func movingAWorkspaceToAnotherOutput() {
    let tree = twoOutputs()
    open(tree, "a")
    tree.moveWorkspace(tree.existingWorkspace(named: "1")!, toOutput: tree.output(named: "B")!)
    // A gets a replacement, B shows the moved workspace with the focus, and B's empty workspace 2 goes.
    #expect(tree.outputs.map(\.name) == ["A", "B"])
    #expect(tree.output(named: "B")!.nodes.map(\.name) == ["1"])
    #expect(tree.focused === con(tree, "a"))
    #expect(tree.output(named: "A")!.nodes.count == 1)
    expectSound(tree)
}

@Test func outputsAreFoundByNameRoleAndPart() {
    let tree = Tree()
    tree.addOutput(display("Built-in Retina Display", primary: true))
    tree.addOutput(display("DELL S3422DWG", x: 1000))
    #expect(tree.output(named: "dell s3422dwg")?.name == "DELL S3422DWG")
    #expect(tree.output(named: "primary")?.name == "Built-in Retina Display")
    #expect(tree.output(named: "built")?.name == "Built-in Retina Display")
    #expect(tree.output(named: "l") == nil)
    #expect(tree.output(named: "nothing") == nil)
    #expect(tree.output(containing: CGPoint(x: 1500, y: 10))?.name == "DELL S3422DWG")
    #expect(tree.output(containing: CGPoint(x: 5000, y: 10))?.name == "DELL S3422DWG")
}

@Test func floatingAWindowWrapsItAndTilingItPutsItBack() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let b = con(tree, "b")
    #expect(tree.floatingEnable(b, automatic: false))
    #expect(tree.dump() == "A{>1:H[a | b*]}")
    #expect(b.floating == .userOn)
    #expect(!tree.floatingEnable(b, automatic: false))
    // The window stays where it was; the container around it is larger by the border.
    let wrapper = b.floatingWrapper!
    #expect(wrapper.rect == CGRect(x: 98, y: 98, width: 404, height: 304))
    #expect(abs(con(tree, "a").percent - 1) < 0.0001)
    expectSound(tree)
    tree.floatingDisable(b)
    #expect(tree.dump() == "A{>1:H[a b*]}")
    #expect(b.floating == .userOff)
    expectSound(tree)
}

@Test func floatingNormalBorderUsesPixelDecorationWithoutTitleBarHeight() {
    var settings = TreeSettings()
    settings.defaultBorderStyle = .normal
    settings.defaultBorderWidth = 3
    settings.defaultFloatingBorderStyle = .normal
    settings.defaultFloatingBorderWidth = 3
    let tree = oneOutput(settings)
    open(tree, "a")
    let b = open(tree, "b", frame: CGRect(x: 100, y: 100, width: 400, height: 300))
    #expect(tree.floatingEnable(b, automatic: false))
    #expect(b.floatingWrapper?.rect == CGRect(x: 97, y: 97, width: 406, height: 306))
    expectSound(tree)
}

@Test func aWindowThatFloatsByNatureOpensFloatingAndCentredWhenUnplaced() {
    let tree = oneOutput()
    open(tree, "a")
    let dialog = open(tree, "d", floating: true, frame: CGRect(x: 0, y: 0, width: 300, height: 200))
    #expect(tree.dump() == "A{>1:H[a | d*]}")
    #expect(dialog.floating == .autoOn)
    let rect = dialog.floatingWrapper!.rect
    #expect(rect.size == CGSize(width: 304, height: 204))
    #expect(rect.midX == 500 && rect.midY == 300)
    // The next tiled window opens in the tiling, not inside the floating container.
    open(tree, "b")
    #expect(tree.dump() == "A{>1:H[a b* | d]}")
    expectSound(tree)
}

@Test func floatingSizesAreClamped() {
    var settings = TreeSettings()
    settings.floatingMaximumSize = CGSize(width: 500, height: 400)
    let tree = oneOutput(settings)
    let tiny = open(tree, "t", floating: true, frame: CGRect(x: 10, y: 10, width: 20, height: 10))
    #expect(tiny.floatingWrapper!.rect.size == CGSize(width: 79, height: 54))
    let huge = open(tree, "h", floating: true, frame: CGRect(x: 10, y: 10, width: 900, height: 900))
    #expect(huge.floatingWrapper!.rect.size == CGSize(width: 504, height: 404))
    expectSound(tree)
}

@Test func movingAContainerToAnotherWorkspaceKeepsFocusHere() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let target = tree.workspace(named: "2")!
    #expect(tree.move(con(tree, "b"), toWorkspace: target, fixCoordinates: false, dontWarp: false, ignoreFocus: false))
    #expect(tree.dump() == "A{>1:H[a*] 2:H[b]}")
    #expect(windowEvents(tree).contains("move:b"))
    // Moving the last window leaves the shown workspace empty but there.
    tree.move(con(tree, "a"), toWorkspace: target, fixCoordinates: false, dontWarp: false, ignoreFocus: false)
    #expect(tree.dump() == "A{>1:H[]* 2:H[b a]}")
    // The moved container is the one focused on its workspace when it is shown.
    tree.show(workspace: target)
    #expect(tree.dump() == "A{>2:H[b a*]}")
    expectSound(tree)
}

@Test func movingAFloatingContainerAcrossOutputsKeepsItsRelativePlace() {
    let tree = twoOutputs()
    let dialog = open(tree, "d", floating: true, frame: CGRect(x: 200, y: 100, width: 200, height: 100))
    let before = dialog.floatingWrapper!.rect
    tree.move(dialog, toWorkspace: tree.existingWorkspace(named: "2")!, fixCoordinates: true, dontWarp: false, ignoreFocus: false)
    let after = dialog.floatingWrapper!.rect
    #expect(after.minX == before.minX + 1000)
    #expect(after.minY == before.minY)
    #expect(dialog.workspace?.name == "2")
    expectSound(tree)
}

@Test func aDraggedFloatingWindowJoinsTheWorkspaceOfItsDisplay() {
    let tree = twoOutputs()
    let dialog = open(tree, "d", floating: true, frame: CGRect(x: 200, y: 100, width: 200, height: 100))
    tree.setFloatingRect(dialog.floatingWrapper!, CGRect(x: 1300, y: 100, width: 204, height: 104))
    #expect(dialog.workspace?.name == "2")
    #expect(tree.focused === dialog)
    #expect(tree.focusedWorkspace?.name == "2")
    expectSound(tree)
}

@Test func stickyFloatingWindowsFollowTheWorkspace() {
    let tree = oneOutput()
    open(tree, "a")
    let note = open(tree, "n", floating: true)
    note.sticky = true
    tree.activate(con(tree, "a"))
    tree.show(workspace: tree.workspace(named: "2")!)
    #expect(tree.dump() == "A{1:H[a] >2:H[| n]*}")
    expectSound(tree)
}

@Test func fullscreenReplacesAndRestrictsFocus() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    tree.enableFullscreen(con(tree, "a"), mode: .output)
    #expect(tree.dump() == "A{>1:H[a!* b]}")
    #expect(!tree.fullscreenPermitsFocusing(con(tree, "b")))
    #expect(tree.fullscreenPermitsFocusing(con(tree, "a")))
    tree.enableFullscreen(con(tree, "b"), mode: .output)
    #expect(tree.dump() == "A{>1:H[a b!*]}")
    // A window opened under a fullscreen one waits behind it in the focus order.
    open(tree, "c")
    #expect(tree.dump() == "A{>1:H[a b!* c]}")
    tree.toggleFullscreen(con(tree, "b"), mode: .output)
    #expect(tree.dump() == "A{>1:H[a b* c]}")
    #expect(tree.fullscreenPermitsFocusing(con(tree, "c")))
    expectSound(tree)
}

@Test func urgencyClimbsToTheWorkspaceAndClearsOnFocus() {
    let tree = oneOutput()
    open(tree, "a")
    tree.show(workspace: tree.workspace(named: "2")!)
    open(tree, "b")
    _ = workspaceEvents(tree)
    let a = con(tree, "a")
    tree.setUrgency(a, true)
    #expect(a.urgent)
    #expect(tree.existingWorkspace(named: "1")!.urgent)
    #expect(workspaceEvents(tree) == ["urgent:1"])
    // The focused window cannot be urgent.
    tree.setUrgency(con(tree, "b"), true)
    #expect(!con(tree, "b").urgent)
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    #expect(!a.urgent)
    #expect(!tree.existingWorkspace(named: "1")!.urgent)
    expectSound(tree)
}

@Test func aWindowGoesBackWhereItWas() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    let b = con(tree, "b")
    b.percent = 0.5
    con(tree, "a").percent = 0.25
    con(tree, "c").percent = 0.25
    let hint = tree.placementHint(for: b)
    let info = b.window!
    tree.unmanage(b)
    #expect(tree.dump() == "A{>1:H[a c*]}")
    let back = tree.manage(info, geometry: .zero, floating: false, hint: hint, focus: false)!
    #expect(tree.dump() == "A{>1:H[a b c*]}")
    #expect(abs(back.percent - 0.5) < 0.0001)
    #expect(abs(con(tree, "a").percent - 0.25) < 0.0001)
    expectSound(tree)
}

@Test func aFloatingWindowGoesBackToItsRectAndAnEmptiedWorkspaceIsRemade() {
    let tree = oneOutput()
    tree.show(workspace: tree.workspace(named: "2")!)
    let dialog = open(tree, "d", floating: true, frame: CGRect(x: 300, y: 200, width: 200, height: 100))
    let rect = dialog.floatingWrapper!.rect
    let hint = tree.placementHint(for: dialog)
    let info = dialog.window!
    tree.show(workspace: tree.workspace(named: "1")!)
    tree.unmanage(dialog)
    #expect(tree.dump() == "A{>1:H[]*}")
    let back = tree.manage(info, geometry: CGRect(x: 0, y: 0, width: 200, height: 100), floating: true, hint: hint, focus: false)!
    #expect(back.workspace?.name == "2")
    #expect(back.floatingWrapper?.rect == rect)
    #expect(tree.focusedWorkspace?.name == "1")
    expectSound(tree)
}

@Test func aParkedContainerGoesBackWholeIntoItsPlace() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    let b = con(tree, "b")
    b.percent = 0.5
    con(tree, "a").percent = 0.25
    con(tree, "c").percent = 0.25
    b.marks = ["m"]
    b.borderStyle = .pixel
    b.borderWidth = 7
    b.sticky = true
    tree.events.removeAll()
    let info = try #require(b.window)
    let kept = try #require(tree.park(b))
    // To the rest it is the window closing.
    #expect(windowEvents(tree) == ["close:b"])
    #expect(tree.dump() == "A{>1:H[a c*]}")
    #expect(tree.con(mark: "m") == nil && b.parent == nil)
    expectSound(tree)
    var renamed = info
    renamed.title = "b2"
    let back = try #require(tree.unpark(kept, window: renamed, geometry: .zero, focus: false))
    #expect(back === b && back.name == "b2")
    #expect(tree.dump() == "A{>1:H[a b2 c*]}")
    #expect(abs(back.percent - 0.5) < 0.0001 && abs(con(tree, "a").percent - 0.25) < 0.0001)
    #expect(back.marks == ["m"] && back.borderStyle == .pixel && back.borderWidth == 7 && back.sticky)
    #expect(windowEvents(tree) == ["new:b2"])
    // It is in the tree once: a second return is refused.
    #expect(tree.unpark(kept, window: renamed, geometry: .zero, focus: false) == nil)
    expectSound(tree)
}

@Test func parkingTheLastWindowOfAHiddenWorkspaceClosesItAndTheReturnRemakesIt() throws {
    let tree = oneOutput()
    open(tree, "a")
    tree.show(workspace: tree.workspace(named: "2")!)
    let b = open(tree, "b")
    tree.show(workspace: tree.workspace(named: "1")!)
    let kept = try #require(tree.park(b))
    #expect(tree.dump() == "A{>1:H[a*]}")
    let back = try #require(tree.unpark(kept, window: b.window!, geometry: .zero, focus: true))
    #expect(back.workspace?.name == "2")
    // On a workspace that is not shown it does not take focus.
    #expect(tree.dump() == "A{>1:H[a*] 2:H[b]}")
    expectSound(tree)
}

@Test func parkingTheFocusedWindowMovesFocusAsClosingItWould() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let d = open(tree, "d", floating: true, frame: CGRect(x: 300, y: 200, width: 200, height: 100))
    let rect = try #require(d.floatingWrapper?.rect)
    #expect(tree.dump() == "A{>1:H[a b | d*]}")
    let kept = try #require(tree.park(d))
    #expect(tree.dump() == "A{>1:H[a b*]}")
    #expect(kept.place.hadFocus && kept.place.floatingRect == rect)
    let back = try #require(tree.unpark(kept, window: d.window!, geometry: .zero, focus: true))
    #expect(tree.dump() == "A{>1:H[a b | d*]}")
    #expect(back.floatingWrapper?.rect == rect && back.floating == .autoOn)
    expectSound(tree)
}

@Test func focusingAWindowOnAnotherWorkspaceShowsItAndTidiesUp() {
    let tree = oneOutput()
    open(tree, "a")
    tree.show(workspace: tree.workspace(named: "2")!)
    _ = workspaceEvents(tree)
    tree.focus(con(tree, "a"))
    // Workspace 2 was empty: it is gone, and the switch was announced.
    #expect(tree.dump() == "A{>1:H[a*]}")
    #expect(workspaceEvents(tree) == ["focus:1", "empty:2"])
    #expect(tree.previousWorkspaceName == "2")
    expectSound(tree)
}

@Test func focusingAWindowBehindAFullscreenOneEndsFullscreen() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    tree.enableFullscreen(con(tree, "b"), mode: .output)
    tree.focus(con(tree, "a"))
    #expect(tree.dump() == "A{>1:H[a* b]}")
    expectSound(tree)
}

@Test func redundantSplitsAreFlattened() {
    let tree = oneOutput()
    let a = open(tree, "a")
    let b = open(tree, "b")
    // Build H[ V[ H[a b] ] ] by hand: the inner pair adds nothing.
    let workspace = tree.focusedWorkspace!
    let outer = tree.makeCon(.con, layout: .splitv)
    let inner = tree.makeCon(.con, layout: .splith)
    workspace.nodes = [outer]
    workspace.focusOrder = [outer]
    outer.parent = workspace
    outer.percent = 1
    outer.nodes = [inner]
    outer.focusOrder = [inner]
    inner.parent = outer
    inner.percent = 1
    inner.nodes = [a, b]
    inner.focusOrder = [b, a]
    a.parent = inner
    b.parent = inner
    expectSound(tree)
    #expect(tree.dump() == "A{>1:H[V[H[a b*]]]}")
    tree.flatten(tree.root)
    #expect(tree.dump() == "A{>1:H[a b*]}")
    expectSound(tree)
}

@Test func insertingNextToAContainerInAnotherSplit() {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    tree.insert(con(tree, "c"), into: con(tree, "a"), .before)
    #expect(tree.dump() == "A{>1:H[c* a b]}")
    tree.insert(con(tree, "c"), into: con(tree, "b"), .after)
    #expect(tree.dump() == "A{>1:H[a b c*]}")
    expectSound(tree)
}

@Test func randomOperationsKeepTheTreeSound() {
    for seed in UInt64(1)...12 {
        var generator = SeededGenerator(seed: seed)
        let tree = oneOutput()
        var titles = 0
        var trace: [String] = []
        for step in 0..<600 {
            let windows = tree.allCons.filter { $0.window != nil && $0.workspace?.isInternal == false }
            switch Int.random(in: 0..<14, using: &generator) {
            case 0, 1, 2:
                titles += 1
                open(tree, "w\(titles)", floating: Int.random(in: 0..<5, using: &generator) == 0, focus: Bool.random(using: &generator))
            case 3, 4:
                if let window = windows.randomElement(using: &generator) { tree.unmanage(window) }
            case 5, 6:
                if let workspace = tree.workspace(named: String(Int.random(in: 1...5, using: &generator))) { tree.show(workspace: workspace) }
            case 7:
                if let window = windows.randomElement(using: &generator) { tree.focus(window) }
            case 8:
                if let window = windows.randomElement(using: &generator) {
                    if window.isFloating { tree.floatingDisable(window) } else { tree.floatingEnable(window, automatic: false) }
                }
            case 9:
                if let window = windows.randomElement(using: &generator),
                   let workspace = tree.workspace(named: String(Int.random(in: 1...5, using: &generator))) {
                    tree.move(window, toWorkspace: workspace, fixCoordinates: true, dontWarp: false, ignoreFocus: Bool.random(using: &generator))
                    tree.dropIfUnused(workspace)
                }
            case 10:
                if tree.outputs.count < 3 {
                    tree.addOutput(display("O\(step)", x: CGFloat(1000 * tree.outputs.count)))
                } else if let output = tree.outputs.randomElement(using: &generator) {
                    tree.removeOutput(output)
                }
            case 11:
                if let window = windows.randomElement(using: &generator) { tree.toggleFullscreen(window, mode: .output) }
            case 12:
                if let workspace = tree.workspaces.randomElement(using: &generator), let output = tree.outputs.randomElement(using: &generator) {
                    tree.moveWorkspace(workspace, toOutput: output)
                }
            default:
                if let window = windows.randomElement(using: &generator) { tree.setUrgency(window, Bool.random(using: &generator)) }
            }
            trace.append(tree.dump())
            let problems = tree.validate()
            if !problems.isEmpty {
                Issue.record("seed \(seed) step \(step): \(problems.joined(separator: "; ")) in \(tree.dump())\nbefore: \(trace.suffix(3).joined(separator: "\n        "))")
                return
            }
        }
    }
}

@Test func outputsAreFoundByDirectionAndTurn() {
    let tree = Tree()
    let left = tree.addOutput(display("L", primary: true))
    let right = tree.addOutput(display("R", x: 1000))
    let above = tree.addOutput(display("U", x: 0, y: -600))
    #expect(tree.output(.right, of: left) === right)
    #expect(tree.output(.left, of: left) == nil)
    #expect(tree.outputWrapping(.left, of: left) === right)
    #expect(tree.output(.up, of: left) === above)
    // R does not overlap U sideways, so there is nothing above R.
    #expect(tree.output(.up, of: right) == nil)
    #expect(tree.outputWrapping(.up, of: right) === right)
    #expect(tree.output(.next, from: left) === right)
    #expect(tree.output(.prev, from: left) === above)
    #expect(tree.output(.primary, from: right) === left)
    #expect(tree.output(.nonprimary, from: left) === right)
    #expect(tree.output(.name("u"), from: left) === above)
    #expect(tree.output(.name("nope"), from: left) == nil)
    #expect(tree.output(.current, from: above) === above)
    // A list cycles: from L, "L R" means R; from U, which is not in it, the first.
    #expect(tree.output([.name("L"), .name("R")], from: left) === right)
    #expect(tree.output([.name("L"), .name("R")], from: above) === left)
}
