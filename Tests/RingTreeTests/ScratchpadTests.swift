import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingTree

@Test func movingATiledWindowToTheScratchpadFloatsAndHidesIt() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    tree.events.removeAll()
    try tree.moveToScratchpad(con(tree, "b"))
    #expect(tree.dump() == "A{>1:H[a*]} scratch{b}")
    #expect(con(tree, "b").isFloating)
    #expect(con(tree, "b").floating == .userOn)
    #expect(con(tree, "b").scratchpadState == .fresh)
    // As in i3, the move is announced for the floating container.
    let wrapper = try #require(con(tree, "b").floatingWrapper)
    #expect(windowEvents(tree) == ["floating:b", "move:\(wrapper)"])
    expectSound(tree)

    // Already there: left alone.
    try tree.moveToScratchpad(con(tree, "b"))
    #expect(tree.dump() == "A{>1:H[a*]} scratch{b}")
    #expect(tree.events.isEmpty)
}

@Test func theLastWindowLeavingAWorkspaceLeavesTheWorkspaceFocused() throws {
    let tree = oneOutput()
    open(tree, "a")
    try tree.moveToScratchpad(con(tree, "a"))
    #expect(tree.dump() == "A{>1:H[]*} scratch{a}")
    expectSound(tree)
}

@Test func aWindowOnAHiddenWorkspaceGoesAndTheEmptiedWorkspaceWithIt() throws {
    let tree = oneOutput()
    open(tree, "a")
    tree.show(workspace: tree.workspace(named: "2")!)
    open(tree, "b")
    _ = workspaceEvents(tree)
    try tree.moveToScratchpad(con(tree, "a"))
    #expect(tree.dump() == "A{>2:H[b*]} scratch{a}")
    #expect(workspaceEvents(tree) == ["empty:1"])
    expectSound(tree)
}

@Test func aFloatingWindowKeepsItsFrameInTheScratchpad() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b", floating: true, frame: CGRect(x: 600, y: 300, width: 200, height: 100))
    let rect = try #require(con(tree, "b").floatingWrapper?.rect)
    try tree.moveToScratchpad(con(tree, "b"))
    #expect(tree.dump() == "A{>1:H[a*]} scratch{b}")
    #expect(con(tree, "b").scratchpadState == .changed)
    // Still the automatic floating it had.
    #expect(con(tree, "b").floating == .autoOn)
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a | b*]}")
    #expect(con(tree, "b").floatingWrapper?.rect == rect)
    expectSound(tree)
}

@Test func aWindowMovedOrResizedWhileShownKeepsItsFrame() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    try tree.moveToScratchpad(con(tree, "b"))
    try tree.scratchpadShow()
    let wrapper = try #require(con(tree, "b").floatingWrapper)
    tree.setFloatingRect(wrapper, CGRect(x: 20, y: 40, width: 300, height: 200))
    #expect(con(tree, "b").scratchpadState == .changed)
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a*]} scratch{b}")
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a | b*]}")
    #expect(con(tree, "b").floatingWrapper?.rect == CGRect(x: 20, y: 40, width: 300, height: 200))
    expectSound(tree)
}

@Test func showingCyclesThroughTheHiddenWindows() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    open(tree, "d")
    try tree.moveToScratchpad(con(tree, "b"))
    try tree.moveToScratchpad(con(tree, "c"))
    try tree.moveToScratchpad(con(tree, "d"))
    #expect(tree.dump() == "A{>1:H[a*]} scratch{b c d}")
    var shown: [String] = []
    for _ in 0..<4 {
        try tree.scratchpadShow()
        shown.append(tree.focused.window?.title ?? "-")
        expectSound(tree)
        try tree.scratchpadShow()
        #expect(tree.focused === con(tree, "a"))
        expectSound(tree)
    }
    #expect(shown == ["b", "c", "d", "b"])
}

@Test func aShownScratchpadWindowWithoutFocusGetsItAndAFocusedOneHides() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    try tree.moveToScratchpad(con(tree, "b"))
    try tree.scratchpadShow()
    tree.activate(con(tree, "a"))
    #expect(tree.dump() == "A{>1:H[a* | b]}")
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a | b*]}")
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a*]} scratch{b}")
    expectSound(tree)
}

@Test func withNothingToShowItThrows() throws {
    let tree = oneOutput()
    open(tree, "a")
    #expect(throws: TreeError("You don't have any scratchpad windows yet.")) { try tree.scratchpadShow() }
    #expect(tree.dump() == "A{>1:H[a*]}")
    expectSound(tree)
}

@Test func showingAFreshWindowSizesAndCentresIt() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    try tree.moveToScratchpad(con(tree, "b"))
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a | b*]}")
    // Half the width and three quarters of the height of the display's visible frame, centred.
    #expect(con(tree, "b").floatingWrapper?.rect == CGRect(x: 250, y: 75, width: 500, height: 450))
    #expect(con(tree, "b").scratchpadState == .fresh)
    expectSound(tree)

    // Once the layout pass has written the workspace's rect, that is what counts.
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a*]} scratch{b}")
    tree.workspaces[0].rect = CGRect(x: 10, y: 30, width: 800, height: 400)
    try tree.scratchpadShow()
    #expect(con(tree, "b").floatingWrapper?.rect == CGRect(x: 210, y: 80, width: 400, height: 300))
    expectSound(tree)
}

@Test func aScratchpadWindowShownOnAnotherOutputComesHere() throws {
    let tree = twoOutputs()
    open(tree, "a")
    tree.show(workspace: tree.existingWorkspace(named: "2")!)
    open(tree, "b", floating: true, frame: CGRect(x: 1200, y: 100, width: 400, height: 300))
    try tree.moveToScratchpad(con(tree, "b"))
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[| b*]}")
    #expect(con(tree, "b").floatingWrapper?.rect == CGRect(x: 1198, y: 98, width: 404, height: 304))
    tree.focus(con(tree, "a"))
    try tree.scratchpadShow()
    // Brought over, at the same place relative to the display, and not resized.
    #expect(tree.dump() == "A{>1:H[a | b*]} B{>2:H[]}")
    #expect(con(tree, "b").floatingWrapper?.rect == CGRect(x: 198, y: 98, width: 404, height: 304))
    expectSound(tree)
}

@Test func aWindowHiddenOnOneDisplayIsShownAtTheSameRelativePlaceOnAnother() throws {
    let tree = oneOutput()
    tree.addOutput(display("B", x: 1000, width: 2000, height: 1200))
    open(tree, "a")
    tree.show(workspace: tree.existingWorkspace(named: "2")!)
    open(tree, "b", floating: true, frame: CGRect(x: 1800, y: 500, width: 400, height: 300))
    try tree.moveToScratchpad(con(tree, "b"))
    tree.show(workspace: tree.existingWorkspace(named: "1")!)
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a | b*]} B{>2:H[]}")
    // Its centre was in the middle of B horizontally and at 650 of 1200 vertically.
    #expect(con(tree, "b").floatingWrapper?.rect == CGRect(x: 298, y: 173, width: 404, height: 304))
    // Hidden and shown on the same display, it stays put.
    try tree.scratchpadShow()
    try tree.scratchpadShow()
    #expect(con(tree, "b").floatingWrapper?.rect == CGRect(x: 298, y: 173, width: 404, height: 304))
    expectSound(tree)
}

@Test func showingWithCriteriaShowsHidesOrBringsTheMatchedWindow() throws {
    let tree = twoOutputs()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c")
    try tree.moveToScratchpad(con(tree, "b"))
    try tree.moveToScratchpad(con(tree, "c"))
    #expect(throws: TreeError("Window is not in the scratchpad, doing nothing.")) { try tree.scratchpadShow(con(tree, "a")) }

    // Hidden: shown here, whatever its place in the scratchpad.
    try tree.scratchpadShow(con(tree, "c"))
    #expect(tree.dump() == "A{>1:H[a | c*]} B{>2:H[]} scratch{b}")
    // On the focused workspace, focused or not: hidden.
    tree.activate(con(tree, "a"))
    try tree.scratchpadShow(con(tree, "c"))
    #expect(tree.dump() == "A{>1:H[a*]} B{>2:H[]} scratch{b c}")
    expectSound(tree)

    // On another workspace: brought here.
    try tree.scratchpadShow(con(tree, "b"))
    tree.focus(tree.existingWorkspace(named: "2")!)
    try tree.scratchpadShow(con(tree, "b"))
    #expect(tree.dump() == "A{>1:H[a]} B{>2:H[| b*]} scratch{c}")
    expectSound(tree)
}

@Test func showingWithCriteriaBringsAWindowFromAHiddenWorkspace() throws {
    let tree = oneOutput()
    open(tree, "a")
    try tree.moveToScratchpad(con(tree, "a"))
    try tree.scratchpadShow()
    tree.show(workspace: tree.workspace(named: "2")!)
    open(tree, "b")
    #expect(tree.dump() == "A{1:H[| a] >2:H[b*]}")
    // Without criteria only visible workspaces count: there is nothing to show.
    #expect(throws: TreeError("You don't have any scratchpad windows yet.")) { try tree.scratchpadShow() }
    _ = workspaceEvents(tree)
    try tree.scratchpadShow(con(tree, "a"))
    #expect(tree.dump() == "A{>2:H[b | a*]}")
    #expect(workspaceEvents(tree) == ["empty:1"])
    expectSound(tree)
}

@Test func aScratchpadWindowTiledByHandIsNoLongerOne() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    try tree.moveToScratchpad(con(tree, "b"))
    try tree.scratchpadShow()
    tree.floatingDisable(con(tree, "b"))
    #expect(tree.dump() == "A{>1:H[a b*]}")
    // Tiled, it is not a scratchpad window, even with the state it had left on it.
    #expect(throws: TreeError("You don't have any scratchpad windows yet.")) { try tree.scratchpadShow() }
    #expect(throws: TreeError("Window is not in the scratchpad, doing nothing.")) { try tree.scratchpadShow(con(tree, "b")) }
    // i3 keeps the state on the floating container, which tiling discards.
    con(tree, "b").scratchpadState = .none
    #expect(throws: TreeError("You don't have any scratchpad windows yet.")) { try tree.scratchpadShow() }

    // Floated by hand and sent back, it is a floating window that keeps its frame.
    tree.floatingEnable(con(tree, "b"), automatic: false)
    try tree.moveToScratchpad(con(tree, "b"))
    #expect(con(tree, "b").scratchpadState == .changed)
    // Tiled and sent back, it starts afresh, stale state or not.
    try tree.scratchpadShow()
    tree.floatingDisable(con(tree, "b"))
    try tree.moveToScratchpad(con(tree, "b"))
    #expect(con(tree, "b").scratchpadState == .fresh)
    expectSound(tree)
}

@Test func movingAWorkspaceMovesEverythingOnIt() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    open(tree, "c", floating: true)
    tree.activate(con(tree, "a"))
    try tree.moveToScratchpad(tree.existingWorkspace(named: "1")!)
    // In the order of the workspace's focus.
    #expect(tree.dump() == "A{>1:H[]*} scratch{a c b}")
    #expect(con(tree, "a").scratchpadState == .fresh)
    #expect(con(tree, "b").scratchpadState == .fresh)
    #expect(con(tree, "c").scratchpadState == .changed)
    // The scratchpad itself stays where it is.
    try tree.moveToScratchpad(tree.scratchpadWorkspace)
    #expect(tree.dump() == "A{>1:H[]*} scratch{a c b}")
    expectSound(tree)
}

@Test func aSplitContainerGoesAsAWhole() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let split = try #require(tree.encapsulate(workspace: tree.existingWorkspace(named: "1")!))
    tree.activate(con(tree, "a"))
    open(tree, "c", on: nil)
    tree.activate(con(tree, "c"))
    try tree.moveToScratchpad(split)
    #expect(tree.focused.workspace?.isInternal == false)
    #expect(split.parent?.kind == .floatingCon)
    #expect(split.scratchpadState == .fresh)
    expectSound(tree)
    // A window inside it is not one the criteria can show, as in i3.
    #expect(throws: TreeError("Window is not in the scratchpad, doing nothing.")) { try tree.scratchpadShow(con(tree, "a")) }
    try tree.scratchpadShow()
    #expect(split.workspace === tree.focusedWorkspace)
    #expect(tree.focused.isDescendant(of: split))
    // Hiding the focused window inside it hides all of it.
    try tree.scratchpadShow()
    #expect(split.workspace === tree.scratchpadWorkspace)
    expectSound(tree)
}

@Test func fullscreenEndsOnTheWayInAndOut() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    tree.enableFullscreen(con(tree, "b"), mode: .output)
    try tree.moveToScratchpad(con(tree, "b"))
    #expect(tree.dump() == "A{>1:H[a*]} scratch{b}")
    #expect(con(tree, "b").fullscreenMode == .none)

    tree.enableFullscreen(con(tree, "a"), mode: .output)
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a | b*]}")
    #expect(con(tree, "a").fullscreenMode == .none)
    expectSound(tree)
}

@Test func anUnfocusedFullscreenWindowSentByCriteriaStopsBeingFullscreen() throws {
    let tree = oneOutput()
    open(tree, "a")
    tree.enableFullscreen(con(tree, "a"), mode: .output)
    tree.show(workspace: tree.workspace(named: "2")!)
    open(tree, "b")
    try tree.moveToScratchpad(con(tree, "a"))
    #expect(tree.dump() == "A{>2:H[b*]} scratch{a}")
    #expect(con(tree, "a").fullscreenMode == .none)
    expectSound(tree)
}

@Test func focusInsideAGlobalFullscreenContainerCannotSendAWindowAway() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    let split = try #require(tree.encapsulate(workspace: tree.existingWorkspace(named: "1")!))
    tree.enableFullscreen(split, mode: .global)
    tree.activate(con(tree, "a"))
    let before = tree.dump()
    #expect(throws: TreeError("Cannot move out of a fullscreen container.")) { try tree.moveToScratchpad(con(tree, "a")) }
    #expect(tree.dump() == before)
    #expect(!con(tree, "a").isFloating)
    expectSound(tree)
}

@Test func randomScratchpadUseKeepsTheTreeSound() {
    for seed in UInt64(1)...10 {
        var generator = SeededGenerator(seed: seed)
        let tree = oneOutput()
        var titles = 0
        var trace: [String] = []
        for step in 0..<400 {
            let all = tree.allCons.filter { $0.window != nil }
            let windows = all.filter { $0.workspace?.isInternal == false }
            switch Int.random(in: 0..<16, using: &generator) {
            case 0, 1:
                titles += 1
                open(tree, "w\(titles)", floating: Int.random(in: 0..<4, using: &generator) == 0, focus: Bool.random(using: &generator))
            case 2:
                if let window = all.randomElement(using: &generator) { tree.unmanage(window) }
            case 3:
                if let workspace = tree.workspace(named: String(Int.random(in: 1...4, using: &generator))) { tree.show(workspace: workspace) }
            case 4:
                if let window = windows.randomElement(using: &generator) { tree.focus(window) }
            case 5:
                if let window = windows.randomElement(using: &generator) {
                    if window.isFloating { tree.floatingDisable(window) } else { tree.floatingEnable(window, automatic: false) }
                }
            case 6:
                if let window = windows.randomElement(using: &generator),
                   let workspace = tree.workspace(named: String(Int.random(in: 1...4, using: &generator))) {
                    tree.move(window, toWorkspace: workspace, fixCoordinates: true, dontWarp: false, ignoreFocus: Bool.random(using: &generator))
                    tree.dropIfUnused(workspace)
                }
            case 7:
                if tree.outputs.count < 3 {
                    tree.addOutput(display("O\(step)", x: CGFloat(1000 * tree.outputs.count)))
                } else if let output = tree.outputs.randomElement(using: &generator) {
                    tree.removeOutput(output)
                }
            case 8:
                if let window = windows.randomElement(using: &generator) { tree.toggleFullscreen(window, mode: .output) }
            case 9:
                if let wrapper = windows.randomElement(using: &generator)?.floatingWrapper {
                    let rect = CGRect(x: Int.random(in: -200...2800, using: &generator), y: Int.random(in: 0...500, using: &generator),
                                      width: Int.random(in: 50...900, using: &generator), height: Int.random(in: 50...500, using: &generator))
                    tree.setFloatingRect(wrapper, rect)
                }
            case 10, 11:
                // `move scratchpad` on the focused container, a random window or, now and then, a workspace.
                let target: Con?
                switch Int.random(in: 0..<6, using: &generator) {
                case 0: target = tree.focused
                case 1: target = tree.workspaces.randomElement(using: &generator)
                default: target = all.randomElement(using: &generator)
                }
                if let target { try? tree.moveToScratchpad(target) }
            case 12, 13:
                try? tree.scratchpadShow()
            default:
                if let window = all.randomElement(using: &generator) { try? tree.scratchpadShow(window) }
            }
            trace.append(tree.dump())
            let problems = tree.validate()
            if !problems.isEmpty {
                Issue.record("seed \(seed) step \(step): \(problems.joined(separator: "; ")) in \(tree.dump())\nbefore: \(trace.suffix(3).joined(separator: "\n        "))")
                return
            }
            for window in tree.scratchpadWorkspace.floatingNodes.flatMap(\.nodes) where window.scratchpadState == .none || window.fullscreenMode != .none {
                Issue.record("seed \(seed) step \(step): \(window) is in the scratchpad with state \(window.scratchpadState), fullscreen \(window.fullscreenMode)")
                return
            }
        }
    }
}

// MARK: Leaving the tree and coming back

@Test func aHiddenScratchpadWindowThatLeftTheTreeComesBackHidden() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    try tree.moveToScratchpad(con(tree, "b"))
    let b = con(tree, "b")
    let rect = try #require(b.floatingWrapper?.rect)
    // Its app is hidden and shown again: the window is out of the tree for the while.
    let info = try #require(b.window)
    let kept = try #require(tree.park(b))
    #expect(tree.dump() == "A{>1:H[a*]}")
    expectSound(tree)
    let back = try #require(tree.unpark(kept, window: info, geometry: b.geometry, focus: true))
    #expect(back === b)
    #expect(tree.dump() == "A{>1:H[a*]} scratch{b}")
    #expect(tree.workspaces.map(\.name) == ["1"])
    #expect(back.workspace === tree.scratchpadWorkspace)
    #expect(back.scratchpadState == .fresh)
    #expect(back.floatingWrapper?.rect == rect)
    // And `scratchpad show` brings it out as before.
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a | b*]}")
    expectSound(tree)
}

@Test func aShownScratchpadWindowThatLeftTheTreeIsStillAScratchpadWindow() throws {
    let tree = oneOutput()
    open(tree, "a")
    open(tree, "b")
    try tree.moveToScratchpad(con(tree, "b"))
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a | b*]}")
    let b = con(tree, "b")
    // It is minimized and restored.
    let info = try #require(b.window)
    let kept = try #require(tree.park(b))
    #expect(tree.dump() == "A{>1:H[a*]}")
    #expect(tree.unpark(kept, window: info, geometry: b.geometry, focus: true) === b)
    #expect(tree.dump() == "A{>1:H[a | b*]}")
    // `scratchpad show` hides it again instead of finding no scratchpad window.
    try tree.scratchpadShow()
    #expect(tree.dump() == "A{>1:H[a*]} scratch{b}")
    expectSound(tree)
}

@Test func noWorkspaceIsEverMadeWithAnInternalName() {
    let tree = oneOutput()
    #expect(tree.workspace(named: "__i3_scratch") == nil)
    #expect(tree.workspace(named: "__anything") == nil)
    #expect(tree.workspaces.map(\.name) == ["1"])
    // The place of a scratchpad window is the scratchpad itself, also for a window that takes it over.
    open(tree, "a")
    let hint = PlacementHint(workspace: "__i3_scratch", parent: nil, index: 0, percent: 0,
                             floatingRect: CGRect(x: 10, y: 10, width: 300, height: 200), hadFocus: false, scratchpadState: .changed)
    let info = WindowInfo(id: 9001, pid: 1, appName: "B", title: "b")
    let b = tree.manage(info, geometry: .zero, floating: false, hint: hint, focus: false)
    #expect(b?.workspace === tree.scratchpadWorkspace && b?.scratchpadState == .changed)
    #expect(tree.workspaces.map(\.name) == ["1"])
    expectSound(tree)
}

@Test func aPlacementHintSavedWithoutAScratchpadStateStillLoads() throws {
    let saved = #"{"workspace":"1","index":0,"percent":0,"floatingRect":[[10,20],[300,200]],"hadFocus":false}"#
    let hint = try JSONDecoder().decode(PlacementHint.self, from: Data(saved.utf8))
    #expect(hint.scratchpadState == .none)
    #expect(hint.floatingRect == CGRect(x: 10, y: 20, width: 300, height: 200))
}
