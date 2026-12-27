import CoreGraphics
import Foundation
import Testing
@testable import RingPolicy

// MARK: Presence

@Test func ordinaryWindowIsPresent() {
    #expect(WindowClassifier.presence(ServerFacts(pid: 10), ownPID: 1) == .present)
}

@Test func windowParkedOnAnotherSpaceIsStillPresent() {
    // WindowServer keeps reporting a parked window as visible; only its Space differs.
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, spaceID: 99), ownPID: 1) == .present)
}

@Test func ownWindowsSheetsAndChromeAreAbsent() {
    #expect(WindowClassifier.presence(ServerFacts(pid: 1), ownPID: 1) == .absent)
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, parentID: 7), ownPID: 1) == .absent)
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, isDocument: false), ownPID: 1) == .absent)
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, level: 25), ownPID: 1) == .absent)
    #expect(WindowClassifier.presence(ServerFacts(exists: false, pid: 10), ownPID: 1) == .absent)
}

@Test func minimizedHiddenAndFullscreenAreSuspended() {
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, isVisible: false, isMinimized: true), ownPID: 1) == .suspended(.minimized))
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, isVisible: false, isAppHidden: true), ownPID: 1) == .suspended(.appHidden))
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, isOnFullscreenSpace: true), ownPID: 1) == .suspended(.nativeFullscreen))
}

@Test func aWindowMacOSHidesToChangeItsFullScreenIsStillPresent() {
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, isVisible: false, isChangingFullscreen: true), ownPID: 1) == .present)
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, isVisible: false, isChangingFullscreen: true,
                                                  isOnFullscreenSpace: true), ownPID: 1) == .present)
}

@Test func orderedOutWindowIsAbsentButInactiveTabIsOffSpace() {
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, isVisible: false, spaceID: 5), ownPID: 1) == .absent)
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, isVisible: false, spaceID: 0), ownPID: 1) == .offSpace)
}

@Test func visibleWindowBetweenSpacesStaysPresent() {
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, isVisible: true, spaceID: 0), ownPID: 1) == .present)
    #expect(WindowClassifier.presence(ServerFacts(pid: 10, isVisible: true, spaceID: 0, isOnFullscreenSpace: true), ownPID: 1) == .present)
}

// MARK: Disposition

private func disposition(_ ax: AccessibilityFacts, level: Int = 0, bundle: String = "com.example.app") -> Disposition {
    WindowClassifier.disposition(server: ServerFacts(pid: 10, level: level), ax: ax, bundleID: bundle)
}

@Test func standardWindowTiles() {
    #expect(disposition(AccessibilityFacts()) == .tile)
}

@Test func dialogsPanelsAndFixedSizeWindowsFloat() {
    #expect(disposition(AccessibilityFacts(subrole: "AXDialog")) == .float)
    #expect(disposition(AccessibilityFacts(subrole: "AXSystemDialog")) == .float)
    #expect(disposition(AccessibilityFacts(subrole: "AXFloatingWindow")) == .float)
    #expect(disposition(AccessibilityFacts(isResizable: false)) == .float)
    #expect(disposition(AccessibilityFacts(isModal: true)) == .float)
    #expect(disposition(AccessibilityFacts(), level: 3) == .float)
}

@Test func windowWithoutFullscreenButtonFloatsUnlessItsAppHidesButtons() {
    let facts = AccessibilityFacts(hasFullscreenButton: false)
    #expect(disposition(facts) == .float)
    #expect(disposition(facts, bundle: "com.mitchellh.ghostty") == .tile)
}

@Test func popupsAndNonWindowsAreIgnored() {
    let bare = AccessibilityFacts(subrole: "AXUnknown", hasCloseButton: false, hasMinimizeButton: false, hasZoomButton: false,
                                  hasFullscreenButton: false)
    #expect(disposition(bare) == .ignore)
    #expect(disposition(AccessibilityFacts(role: "AXSheet", subrole: "")) == .ignore)
    #expect(disposition(AccessibilityFacts(role: "AXScrollArea", subrole: "")) == .ignore)
    #expect(disposition(AccessibilityFacts(isMovable: false)) == .ignore)
    // An unknown subrole with a close button is a real, if odd, window.
    #expect(disposition(AccessibilityFacts(subrole: "AXUnknown")) == .float)
}

@Test func kindsMapToI3WindowTypes() {
    #expect(WindowClassifier.kind(AccessibilityFacts()) == .normal)
    #expect(WindowClassifier.kind(AccessibilityFacts(subrole: "AXDialog")) == .dialog)
    #expect(WindowClassifier.kind(AccessibilityFacts(subrole: "AXFloatingWindow")) == .utility)
    #expect(WindowClassifier.kind(AccessibilityFacts(subrole: "AXUnknown")) == .popup)
    #expect(WindowClassifier.kind(AccessibilityFacts(role: "AXGroup", subrole: "")) == .unknown)
}

@Test func aStandardWindowIsOneWhateverRoleItsAppGivesIt() {
    let emacs = AccessibilityFacts(role: "AXTextField", subrole: "AXStandardWindow")
    #expect(WindowClassifier.kind(emacs) == .normal)
    #expect(disposition(emacs, bundle: "org.gnu.Emacs") == .tile)
    #expect(!WindowClassifier.isWindow(role: "AXTextField", subrole: ""))
    #expect(!WindowClassifier.isWindow(role: "AXTextField", subrole: "AXSearchField"))
}

// MARK: Focus

@Test func agreementAndPanelsNeedNothing() {
    #expect(FocusPolicy.decide(FocusSituation(observed: .visible(1), wanted: 1)) == .nothing)
    #expect(FocusPolicy.decide(FocusSituation(observed: .unmanaged, wanted: 1)) == .nothing)
    #expect(FocusPolicy.decide(FocusSituation(observed: .unmanaged, wanted: nil)) == .nothing)
}

@Test func clickOnAnotherVisibleWindowIsAdopted() {
    #expect(FocusPolicy.decide(FocusSituation(observed: .visible(2), wanted: 1)) == .adopt(2))
}

@Test func staleObservationWaitsWhileARequestIsPending() {
    let waiting = FocusSituation(observed: .visible(2), wanted: 3, pending: 3, pendingAge: 0.05)
    #expect(FocusPolicy.decide(waiting) == .wait)
    let hidden = FocusSituation(observed: .hidden(9), wanted: 3, pending: 3, pendingAge: 0.05)
    #expect(FocusPolicy.decide(hidden) == .wait)
    // Once the grace is over the observation counts.
    let late = FocusSituation(observed: .visible(2), wanted: 3, pending: 3, pendingAge: 1)
    #expect(FocusPolicy.decide(late) == .adopt(2))
}

@Test func confirmedRequestIsNothing() {
    #expect(FocusPolicy.decide(FocusSituation(observed: .visible(3), wanted: 3, pending: 3, pendingAge: 0.01)) == .nothing)
}

@Test func closingTheFocusedWindowKeepsTheTreesChoice() {
    // The app made its other window key; the focus stack says window 1.
    let sameApp = FocusSituation(observed: .visible(2), wanted: 1, previousFocusGone: true)
    #expect(FocusPolicy.decide(sameApp) == .reassert(1))
    // macOS activated an app whose window is on another workspace.
    let elsewhere = FocusSituation(observed: .hidden(7), wanted: 1, previousFocusGone: true, userActed: true, policy: .focus)
    #expect(FocusPolicy.decide(elsewhere) == .reassert(1))
    // The workspace is empty now: focus the desktop rather than a window nobody can see.
    let empty = FocusSituation(observed: .hidden(7), wanted: nil, previousFocusGone: true)
    #expect(FocusPolicy.decide(empty) == .reassert(nil))
}

@Test func activationOfAHiddenWindowFollowsThePolicy() {
    func decide(_ policy: ActivationPolicy, userActed: Bool) -> FocusDecision {
        FocusPolicy.decide(FocusSituation(observed: .hidden(7), wanted: 1, userActed: userActed, policy: policy))
    }
    #expect(decide(.focus, userActed: false) == .follow(7))
    #expect(decide(.smart, userActed: true) == .follow(7))
    #expect(decide(.smart, userActed: false) == .markUrgent(7, thenFocus: 1))
    #expect(decide(.urgent, userActed: true) == .markUrgent(7, thenFocus: 1))
    #expect(decide(.none, userActed: true) == .reassert(1))
}

// MARK: Stages

private func display(_ shown: UInt64, _ users: [UInt64], fullscreen: [UInt64] = [], key: String = "D") -> DisplaySpaces {
    DisplaySpaces(display: key, shown: shown,
                  spaces: users.map { SpaceEntry(id: $0) } + fullscreen.map { SpaceEntry(id: $0, kind: .fullscreen) })
}

private extension Stages {
    /// As when WindowServer has no Space that no display lists.
    mutating func update(_ displays: [DisplaySpaces]) {
        update(displays, exists: { _ in false })
    }
}

/// Stages for workspaces 1 and 2 on display D: Spaces 41 and 42, backstage 40, anchor 43, home 5.
private func twoStages() -> Stages {
    var stages = Stages()
    stages.update([display(5, [3, 5])])
    let requests = stages.assign([StageNeed(workspace: 1, display: "D"), StageNeed(workspace: 2, display: "D")],
                                 displays: ["D"], staged: true)
    precondition(requests.backstages == ["D"] && requests.stages.map(\.workspace) == [1, 2] && requests.anchors == ["D"])
    stages.adopt(createdBackstage: 40, on: "D")
    stages.adopt(created: 41, on: "D", asStageOf: 1)
    stages.adopt(created: 42, on: "D", asStageOf: 2)
    stages.adopt(createdAnchor: 43, on: "D")
    stages.update([display(5, [3, 5, 40, 41, 42, 43])])
    return stages
}

@Test func everyWorkspaceIsAskedAStageAndTheDisplayABackstageAndAnAnchor() {
    var stages = Stages()
    stages.update([display(5, [3, 4, 5])])
    #expect(stages.home["D"] == 5)
    let needs = [StageNeed(workspace: 1, display: "D"), StageNeed(workspace: 2, display: "D")]
    let requests = stages.assign(needs, displays: ["D"], staged: true)
    #expect(requests.backstages == ["D"])
    #expect(requests.stages == needs)
    #expect(requests.anchors == ["D"])
    stages.adopt(createdBackstage: 40, on: "D")
    stages.adopt(created: 41, on: "D", asStageOf: 1)
    stages.adopt(created: 42, on: "D", asStageOf: 2)
    stages.adopt(createdAnchor: 43, on: "D")
    #expect(stages.assign(needs, displays: ["D"], staged: true).isEmpty)
    #expect(stages.removable == [40, 41, 42, 43])
    #expect(stages.owns(41) && stages.owns(43) && !stages.owns(5))
    #expect(stages.workspace(onStage: 42) == 2)
}

@Test func theAnchorIsNeverAStageAndIsLetGoWithoutStages() throws {
    var stages = twoStages()
    #expect(stages.anchor == ["D": 43] && stages.idle.isEmpty)
    // Nothing goes on it, and it is neither on nor away: it is never slid.
    #expect(stages.space(workspace: nil, display: "D", shownInWorkspace: false, workspaceVisible: false) != 43)
    let directions = stages.directions(visible: [1], displays: [display(5, [3, 5, 40, 41, 42, 43])])
    #expect(!directions.on.contains(43) && !directions.away.contains(43))
    // What a ring from before anchors saved has none, and asks for one.
    var saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stages)) as! [String: Any]
    saved["anchor"] = nil
    var older = try JSONDecoder().decode(Stages.self, from: JSONSerialization.data(withJSONObject: saved))
    #expect(older.anchor.isEmpty && older.stage == stages.stage && older.idle == [43])
    #expect(older.assign([StageNeed(workspace: 1, display: "D"), StageNeed(workspace: 2, display: "D")],
                         displays: ["D"], staged: true).anchors == ["D"])
    // Without stages it has no use.
    #expect(stages.assign([StageNeed(workspace: 1, display: "D")], displays: ["D"], staged: false).anchors.isEmpty)
    #expect(stages.anchor.isEmpty && stages.idle.contains(43))
}

@Test func aWindowBelongsOnItsWorkspacesStageOrBackstage() {
    let stages = twoStages()
    // To be seen whenever its workspace is: on the workspace's own Space, on screen or not.
    #expect(stages.space(workspace: 1, display: "D", shownInWorkspace: true, workspaceVisible: true) == 41)
    #expect(stages.space(workspace: 2, display: "D", shownInWorkspace: true, workspaceVisible: false) == 42)
    // An unselected tab, a window under a fullscreen one, the scratchpad: backstage.
    #expect(stages.space(workspace: 1, display: "D", shownInWorkspace: false, workspaceVisible: true) == 40)
    #expect(stages.space(workspace: nil, display: "D", shownInWorkspace: false, workspaceVisible: false) == 40)
    // A workspace without a stage does as before stages: home while it is on screen, backstage while not.
    #expect(stages.space(workspace: 9, display: "D", shownInWorkspace: true, workspaceVisible: true) == 5)
    #expect(stages.space(workspace: 9, display: "D", shownInWorkspace: true, workspaceVisible: false) == 40)
    // A display ring has nothing on.
    #expect(stages.space(workspace: 9, display: "X", shownInWorkspace: true, workspaceVisible: false) == nil)
}

@Test func theVisibleWorkspacesStageIsOnAndCurrentStaysOnHome() {
    let stages = twoStages()
    var directions = stages.directions(visible: [1], displays: [display(5, [3, 5, 40, 41, 42])])
    #expect(directions.on == [41])
    #expect(directions.away == [42])
    #expect(directions.current.isEmpty)
    directions = stages.directions(visible: [2], displays: [display(41, [3, 5, 40, 41, 42])])
    #expect(directions.on == [42] && directions.away == [41] && directions.current == ["D": 5])
    directions = stages.directions(visible: [1], displays: [display(90, [3, 5, 40, 41, 42], fullscreen: [90])])
    #expect(directions.on.isEmpty && directions.away == [41, 42] && directions.current.isEmpty)
    directions = stages.directions(visible: [9], displays: [display(41, [3, 5, 40, 41, 42])])
    #expect(directions.on.isEmpty && directions.current == ["D": 5])
    directions = stages.directions(visible: [9], displays: [display(3, [3, 5, 40, 41, 42])])
    #expect(directions.current.isEmpty)
}

@Test func aWorkspaceThatIsGoneLeavesItsStageAsTheSpare() {
    var stages = twoStages()
    // Workspace 2 is gone: its Space is kept ready.
    var requests = stages.assign([StageNeed(workspace: 1, display: "D")], displays: ["D"], staged: true)
    #expect(requests.isEmpty)
    #expect(stages.stage == [1: 41] && stages.spare == ["D": 42])
    #expect(stages.idle.isEmpty && stages.displaysWithoutSpare.isEmpty)
    // The next workspace takes it without a Space being made.
    requests = stages.assign([StageNeed(workspace: 1, display: "D"), StageNeed(workspace: 7, display: "D")],
                             displays: ["D"], staged: true)
    #expect(requests.isEmpty)
    #expect(stages.stage == [1: 41, 7: 42] && stages.spare.isEmpty)
    #expect(stages.displaysWithoutSpare == ["D"])
    // Two that go at once: one is the spare, the other has no use.
    requests = stages.assign([], displays: ["D"], staged: true)
    #expect(stages.stage.isEmpty && stages.spare.count == 1 && stages.idle.count == 1)
    let idle = stages.idle[0]
    stages.forget(space: idle)
    #expect(stages.idle.isEmpty && !stages.created.contains(idle))
    // A slid Space that is away counts as away in the directions while it waits.
    #expect(stages.directions(visible: [], displays: [display(5, [3, 5, 40, 41, 42])]).away == Set(stages.spare.values))
}

@Test func homeFollowsTheDockAndNeverIsOneOfRingsSpaces() {
    var stages = twoStages()
    // ring made its workspace's Space current: home is still the Dock's.
    stages.update([display(41, [3, 5, 40, 41, 42])])
    #expect(stages.home["D"] == 5)
    // The Dock goes to another of its Spaces.
    stages.update([display(3, [3, 5, 40, 41, 42])])
    #expect(stages.home["D"] == 3)
    // A full-screen app's Space is not home.
    stages.update([display(90, [3, 5, 40, 41, 42], fullscreen: [90])])
    #expect(stages.home["D"] == 3)
    // Home is removed in Mission Control: another of the Dock's Spaces takes over.
    stages.update([display(41, [5, 40, 41, 42])])
    #expect(stages.home["D"] == 5)
}

@Test func aSpaceThatIsGoneIsForgottenAndAskedForAgain() {
    var stages = twoStages()
    stages.update([display(5, [3, 5, 41])])
    #expect(stages.backstage.isEmpty && stages.stage == [1: 41] && stages.created == [41])
    let requests = stages.assign([StageNeed(workspace: 1, display: "D"), StageNeed(workspace: 2, display: "D")],
                                 displays: ["D"], staged: true)
    #expect(requests.backstages == ["D"] && requests.stages == [StageNeed(workspace: 2, display: "D")])
}

@Test func anOutputsSpacesAreItsDisplaysOrTheOneSharedSet() {
    let a = DisplaySpaces(display: "AAAA", shown: 1, spaces: [.init(id: 1)])
    let b = DisplaySpaces(display: "BBBB", shown: 2, spaces: [.init(id: 2)])
    #expect([a, b].spaceKey(forOutput: "bbbb") == "BBBB")
    // One display listed alone, under its own name: the other is only missing, not sharing.
    #expect([a].spaceKey(forOutput: "AAAA") == "AAAA")
    #expect([a].spaceKey(forOutput: "BBBB") == nil)
    // "Displays have separate Spaces" is off: one set, named for itself, for every display.
    let shared = DisplaySpaces(display: "Main", uuid: "AAAA", shown: 1, spaces: [.init(id: 1)])
    #expect([shared].spaceKey(forOutput: "AAAA") == "Main" && [shared].spaceKey(forOutput: "BBBB") == "Main")
}

@Test func aSpaceThatIsOnlyMissingFromTheListsIsKept() {
    var stages = twoStages()
    let before = stages
    // The displays are being rearranged: for a moment none of ring's Spaces is listed, but WindowServer
    // still has them all.
    stages.update([display(5, [3, 5])], exists: { _ in true })
    #expect(stages == before)
    // The same with one of them really gone.
    stages.update([display(5, [3, 5])], exists: { $0 != 42 })
    #expect(stages.stage == [1: 41] && stages.backstage == ["D": 40] && stages.created == [40, 41, 43])
    #expect(stages.display[41] == "D")
    // Listed again, on another display now: it is found there.
    stages.update([display(5, [3, 5]), display(7, [7, 40, 41], key: "E")], exists: { _ in true })
    #expect(stages.display[41] == "E" && stages.backstage["D"] == nil)
    #expect(stages.home == ["D": 5, "E": 7])
}

@Test func aWorkspaceThatChangesDisplayGetsAStageThere() {
    var stages = twoStages()
    let d = display(5, [3, 5, 40, 41, 42, 43]), e = display(7, [7], key: "E")
    stages.update([d, e])
    #expect(stages.home == ["D": 5, "E": 7])
    // Workspace 2 was moved to display E.
    let requests = stages.assign([StageNeed(workspace: 1, display: "D"), StageNeed(workspace: 2, display: "E")],
                                 displays: ["D", "E"], staged: true)
    #expect(requests.backstages == ["E"])
    #expect(requests.stages == [StageNeed(workspace: 2, display: "E")])
    #expect(requests.anchors == ["E"])
    // Its old Space stays on D, ready for the next workspace there.
    #expect(stages.spare == ["D": 42])
    stages.adopt(created: 60, on: "E", asStageOf: 2)
    let dirs = stages.directions(visible: [1, 2], displays: [d, DisplaySpaces(display: "E", shown: 7, spaces: [.init(id: 7), .init(id: 60)])])
    #expect(dirs.on == [41, 60] && dirs.current.isEmpty)
    // Display E is unplugged: macOS hands its Spaces to D, and the workspace is on D too. Nothing has to move.
    stages.update([display(41, [3, 5, 40, 41, 42, 43, 7, 60])])
    #expect(stages.display[60] == "D")
    #expect(stages.assign([StageNeed(workspace: 1, display: "D"), StageNeed(workspace: 2, display: "D")],
                          displays: ["D"], staged: true).isEmpty)
    #expect(stages.stage == [1: 41, 2: 60])
}

@Test func withoutStagesThereIsOnlyHomeAndBackstage() {
    var stages = Stages()
    let d = display(5, [3, 4, 5])
    stages.update([d])
    var requests = stages.assign([StageNeed(workspace: 1, display: "D")], displays: ["D"], staged: false)
    #expect(requests.stages.isEmpty && requests.backstages == ["D"])
    // A Space cannot be made: an existing one that is not home is used, the last.
    do { let borrowed = stages.borrowBackstage(for: d); #expect(borrowed) }
    #expect(stages.backstage == ["D": 4])
    #expect(stages.removable.isEmpty)
    #expect(stages.space(workspace: 1, display: "D", shownInWorkspace: true, workspaceVisible: true) == 5)
    #expect(stages.space(workspace: 1, display: "D", shownInWorkspace: true, workspaceVisible: false) == 4)
    // The borrowed Space is not home even when the Dock goes there.
    stages.update([display(4, [3, 4, 5])])
    #expect(stages.home["D"] == 5)
    // Turning stages off lets every stage go.
    var staged = twoStages()
    requests = staged.assign([StageNeed(workspace: 1, display: "D")], displays: ["D"], staged: false)
    #expect(staged.stage.isEmpty && staged.spare.isEmpty && staged.anchor.isEmpty && staged.idle == [41, 42, 43])

    var single = Stages()
    let lone = display(5, [5])
    single.update([lone])
    do { let borrowed = single.borrowBackstage(for: lone); #expect(!borrowed) }
}

@Test func stagesSurviveEncodingAndComeFromWhatAnOlderRingSaved() throws {
    let stages = twoStages()
    let data = try JSONEncoder().encode(stages)
    #expect(try JSONDecoder().decode(Stages.self, from: data) == stages)
    // Before stages there was a home and one hidden Space per display.
    var old = Stages(home: ["D": 5], backstage: ["D": 40], created: [40])
    old.update([display(5, [3, 5, 40])])
    #expect(old.backstage == ["D": 40] && old.home == ["D": 5] && old.removable == [40])
    #expect(old.assign([StageNeed(workspace: 1, display: "D")], displays: ["D"], staged: true).stages.count == 1)
}

@Test func spacesOfAnEarlierLoginAreAdoptedExceptTheOneTheDisplayIsOn() throws {
    var earlier = Stages()
    earlier.adopt(created: 41, on: "D", asStageOf: 1)
    earlier.adopt(created: 42, on: "D", asStageOf: 2)
    earlier.update([DisplaySpaces(display: "D", shown: 5, spaces: [
        SpaceEntry(id: 5), SpaceEntry(id: 6, uuid: "user's"), SpaceEntry(id: 41, uuid: "one"), SpaceEntry(id: 42, uuid: "two"),
    ])])
    let saved = try JSONDecoder().decode(Stages.self, from: JSONEncoder().encode(earlier))
    #expect(saved.createdUUIDs == ["one", "two"])

    var stages = Stages(createdUUIDs: saved.createdUUIDs)
    let afterLogin = [DisplaySpaces(display: "D", shown: 3, spaces: [
        SpaceEntry(id: 1), SpaceEntry(id: 2, uuid: "user's"), SpaceEntry(id: 3, uuid: "one"), SpaceEntry(id: 4, uuid: "two"),
    ])]
    stages.update(afterLogin)
    stages.adoptLeftovers(afterLogin)
    #expect(stages.home["D"] == 3)
    #expect(stages.idle == [4])
    #expect(stages.createdUUIDs == ["one", "two"])

    stages.forget(space: 4)
    stages.update([DisplaySpaces(display: "D", shown: 3, spaces: Array(afterLogin[0].spaces.dropLast()))])
    #expect(stages.createdUUIDs == ["one"])
}

@Test func stagesSavedWithoutUUIDsStillDecode() throws {
    var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(twoStages())) as? [String: Any])
    saved["createdUUIDs"] = nil
    #expect(try JSONDecoder().decode(Stages.self, from: JSONSerialization.data(withJSONObject: saved)) == twoStages())
}

@Test func aSlidSpacesFramesAreReadAsTheWindowsOwn() {
    let frame = CGRect(x: 8, y: 40, width: 700, height: 900)
    #expect(StageGeometry.actual(frame) == frame)
    #expect(StageGeometry.actual(frame.offsetBy(dx: -StageGeometry.away.x, dy: -StageGeometry.away.y)) == frame)
    // A display above the main one has negative coordinates of its own, nowhere near a slide.
    let above = CGRect(x: -300, y: -2100, width: 700, height: 900)
    #expect(StageGeometry.actual(above) == above)
}

// MARK: FocusPolicy and the desktop

@Test func desktopFocusIsRightForAnEmptyWorkspace() {
    #expect(FocusPolicy.decide(FocusSituation(observed: .desktop, wanted: nil)) == .nothing)
    // Also while a request for something else is still in flight.
    #expect(FocusPolicy.decide(FocusSituation(observed: .desktop, wanted: nil, pending: 4, pendingAge: 0.01)) == .nothing)
}

@Test func desktopFocusAfterTheFocusedWindowWentAwayIsPutBack() {
    let gone = FocusSituation(observed: .desktop, wanted: 7, previousFocusGone: true)
    #expect(FocusPolicy.decide(gone) == .reassert(7))
}

@Test func clickingTheDesktopIsLeftAlone() {
    #expect(FocusPolicy.decide(FocusSituation(observed: .desktop, wanted: 7, userActed: true)) == .nothing)
    #expect(FocusPolicy.decide(FocusSituation(observed: .desktop, wanted: 7)) == .nothing)
}

@Test func desktopFocusWaitsForAPendingRequest() {
    let pending = FocusSituation(observed: .desktop, wanted: 7, pending: 7, pendingAge: 0.05, previousFocusGone: true)
    #expect(FocusPolicy.decide(pending) == .wait)
}

// MARK: TabTracker

private func tile(_ id: UInt32, pid: Int32 = 7, _ x: CGFloat = 0, _ y: CGFloat = 0, _ w: CGFloat = 800, _ h: CGFloat = 600) -> TabTracker.Tile {
    TabTracker.Tile(id: id, pid: pid, frame: CGRect(x: x, y: y, width: w, height: h))
}

@Test func tabSwitchReplacesTheTile() {
    var tabs = TabTracker()
    let old = tile(1)
    #expect(tabs.arrived(2, pid: 7, frame: old.frame, tiles: [old], now: 10) == .hold(tile: 1))
    #expect(tabs.isHeld(2))
    #expect(tabs.nextDeadline == 10 + TabTracker.patience)
    #expect(tabs.departed(old, now: 10.01) == 2)
    #expect(!tabs.isHeld(2))
    #expect(tabs.settle(now: 11).isEmpty)
    #expect(tabs.expiredDepartures(now: 11).isEmpty)
}

@Test func newcomerAtTheSameFrameIsItsOwnWindowWhenTheTileStays() {
    var tabs = TabTracker()
    let old = tile(1)
    #expect(tabs.arrived(2, pid: 7, frame: old.frame, tiles: [old], now: 10) == .hold(tile: 1))
    #expect(tabs.settle(now: 10.1).isEmpty)
    #expect(tabs.settle(now: 10.25) == [2])
    #expect(tabs.nextDeadline == nil)
    // Shown again later at a tile's frame: it was settled once and is not held twice.
    #expect(tabs.arrived(2, pid: 7, frame: old.frame, tiles: [old], now: 20) == .manage)
}

@Test func newcomerIsNotHeldWithoutAMatchingTile() {
    var tabs = TabTracker()
    let old = tile(1)
    // Another app at the same frame.
    #expect(tabs.arrived(2, pid: 8, frame: old.frame, tiles: [old], now: 1) == .manage)
    // The same app somewhere else.
    #expect(tabs.arrived(3, pid: 7, frame: CGRect(x: 40, y: 40, width: 800, height: 600), tiles: [old], now: 1) == .manage)
    // Within the tolerance counts as the same place, beyond it does not.
    #expect(tabs.arrived(4, pid: 7, frame: CGRect(x: 1, y: 0, width: 800, height: 599), tiles: [old], now: 1) == .hold(tile: 1))
    var other = TabTracker()
    #expect(other.arrived(5, pid: 7, frame: CGRect(x: 2, y: 0, width: 800, height: 600), tiles: [old], now: 1) == .manage)
}

@Test func knownNotToBeATabIsNeverHeld() {
    var tabs = TabTracker()
    let old = tile(1)
    #expect(tabs.arrived(2, pid: 7, frame: old.frame, tiles: [old], mayBeTab: false, now: 1) == .manage)
}

@Test func heldWindowWithoutATabBarIsReleasedAtOnce() {
    var tabs = TabTracker()
    let old = tile(1)
    #expect(tabs.arrived(2, pid: 7, frame: old.frame, tiles: [old], now: 1) == .hold(tile: 1))
    #expect(tabs.release(2) == true)
    #expect(tabs.release(2) == false)
    #expect(!tabs.isHeld(2))
    #expect(tabs.nextDeadline == nil)
    // The tile leaving later is an ordinary departure, and the released window is not held again.
    #expect(tabs.departed(old, now: 1.1) == nil)
    #expect(tabs.arrived(2, pid: 7, frame: old.frame, tiles: [], now: 5) == .manage)
}

@Test func onlyOneNewcomerIsHeldPerTile() {
    var tabs = TabTracker()
    let old = tile(1)
    #expect(tabs.arrived(2, pid: 7, frame: old.frame, tiles: [old], now: 1) == .hold(tile: 1))
    #expect(tabs.arrived(3, pid: 7, frame: old.frame, tiles: [old], now: 1.01) == .manage)
    // Asking again about a held window gives the same answer.
    #expect(tabs.arrived(2, pid: 7, frame: old.frame, tiles: [old], now: 1.02) == .hold(tile: 1))
    #expect(tabs.heldWindows == [2])
}

@Test func successorOfAClosedTabTakesItsPlace() {
    var tabs = TabTracker()
    let closed = tile(1)
    // The selected tab closes first, its neighbour is shown after.
    #expect(tabs.departed(closed, now: 5) == nil)
    #expect(tabs.arrived(2, pid: 7, frame: closed.frame, tiles: [], now: 5.1) == .replace(departed: 1))
    // The place is given once.
    #expect(tabs.arrived(3, pid: 7, frame: closed.frame, tiles: [], now: 5.11) == .manage)
    #expect(tabs.expiredDepartures(now: 6).isEmpty)
}

@Test func departedPlaceExpires() {
    var tabs = TabTracker()
    let closed = tile(1)
    #expect(tabs.departed(closed, now: 5) == nil)
    #expect(tabs.nextDeadline == 5 + TabTracker.patience)
    #expect(tabs.expiredDepartures(now: 5.1).isEmpty)
    // Too late, and another app never matches.
    #expect(tabs.arrived(2, pid: 7, frame: closed.frame, tiles: [], now: 5.3) == .manage)
    #expect(tabs.expiredDepartures(now: 5.3) == [1])
    #expect(tabs.expiredDepartures(now: 5.4).isEmpty)
    #expect(tabs.nextDeadline == nil)
}

@Test func heldWindowThatGoesAwayIsForgotten() {
    var tabs = TabTracker()
    let old = tile(1)
    #expect(tabs.arrived(2, pid: 7, frame: old.frame, tiles: [old], now: 1) == .hold(tile: 1))
    tabs.forget(2)
    #expect(!tabs.isHeld(2))
    #expect(tabs.settle(now: 2).isEmpty)
    // The tile leaving afterwards has no successor: its place is kept as for any departure.
    #expect(tabs.departed(old, now: 2) == nil)
}

@Test func switchingBackAndForthBetweenTabs() {
    var tabs = TabTracker()
    let a = tile(1), b = tile(2)
    #expect(tabs.arrived(2, pid: 7, frame: a.frame, tiles: [a], now: 1) == .hold(tile: 1))
    #expect(tabs.departed(a, now: 1.01) == 2)
    // Back to the first tab: it arrives at the second one's frame and may be held again.
    #expect(tabs.arrived(1, pid: 7, frame: b.frame, tiles: [b], now: 3) == .hold(tile: 2))
    #expect(tabs.departed(b, now: 3.01) == 1)
}

// MARK: FrameLedger

private func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

@Test func ledgerWritesANewTargetOnce() {
    var ledger = FrameLedger()
    #expect(ledger.requested(1) == nil)
    #expect(ledger.want(1, r(0, 0, 500, 400)) == true)
    // Asked already, the answer is on its way.
    #expect(ledger.want(1, r(0, 0, 500, 400)) == false)
    ledger.wrote(1, requested: r(0, 0, 500, 400), actual: r(0, 0, 500, 400))
    #expect(ledger.want(1, r(0, 0, 500, 400)) == false)
    #expect(ledger.want(1, r(0, 0, 600, 400)) == true)
    #expect(ledger.requested(1) == r(0, 0, 600, 400))
}

@Test func ledgerAcceptsAnAppsClampedAnswer() {
    var ledger = FrameLedger()
    #expect(ledger.want(1, r(0, 0, 300, 400)) == true)
    #expect(ledger.sighted(1, at: r(0, 0, 420, 400)) == .inFlight)
    // The app has a minimum width of 420.
    ledger.wrote(1, requested: r(0, 0, 300, 400), actual: r(0, 0, 420, 400))
    #expect(ledger.settled(1) == r(0, 0, 420, 400))
    #expect(ledger.sighted(1, at: r(0, 0, 420, 400)) == .expected)
    #expect(ledger.sighted(1, at: r(0, 0, 300, 400)) == .expected)
    // The same target does not write again, so there is no fight over a size the app will not take.
    #expect(ledger.want(1, r(0, 0, 300, 400)) == false)
}

@Test func ledgerIgnoresAnswersToSupersededRequests() {
    var ledger = FrameLedger()
    #expect(ledger.want(1, r(0, 0, 500, 400)) == true)
    #expect(ledger.want(1, r(0, 0, 700, 400)) == true)
    ledger.wrote(1, requested: r(0, 0, 500, 400), actual: r(0, 0, 500, 400))
    #expect(ledger.settled(1) == nil)
    #expect(ledger.sighted(1, at: r(0, 0, 500, 400)) == .inFlight)
    ledger.wrote(1, requested: r(0, 0, 700, 400), actual: r(0, 0, 700, 400))
    #expect(ledger.sighted(1, at: r(0, 0, 700, 400)) == .expected)
    #expect(ledger.sighted(1, at: r(0, 0, 500, 400)) == .foreign)
}

@Test func ledgerWritesAgainAfterAFailedWrite() {
    var ledger = FrameLedger()
    #expect(ledger.want(1, r(0, 0, 500, 400)) == true)
    ledger.failed(1, requested: r(0, 0, 500, 400))
    #expect(ledger.want(1, r(0, 0, 500, 400)) == true)
}

@Test func ledgerTellsForeignFramesFromItsOwn() {
    var ledger = FrameLedger()
    // Never placed by ring: any frame is somebody else's.
    #expect(ledger.sighted(9, at: r(10, 10, 100, 100)) == .foreign)
    #expect(ledger.want(1, r(0, 0, 500, 400)) == true)
    ledger.wrote(1, requested: r(0, 0, 500, 400), actual: r(0, 0, 500, 400))
    #expect(ledger.sighted(1, at: r(0.5, 0, 500, 399)) == .expected)
    #expect(ledger.sighted(1, at: r(40, 60, 500, 400)) == .foreign)
}

@Test func ledgerStopsReassertingAgainstAStubbornApp() {
    var ledger = FrameLedger()
    #expect(ledger.want(1, r(0, 0, 500, 400)) == true)
    ledger.wrote(1, requested: r(0, 0, 500, 400), actual: r(0, 0, 500, 400))
    let moved = r(30, 30, 500, 400)
    for attempt in 0..<FrameLedger.reassertLimit {
        #expect(ledger.reassert(1, foreign: moved, now: 10 + Double(attempt) * 0.1) == true)
        #expect(ledger.sighted(1, at: moved) == .inFlight)
        ledger.wrote(1, requested: r(0, 0, 500, 400), actual: r(0, 0, 500, 400))
    }
    // The fourth time within two seconds the app gets its way, and its frame is no longer foreign.
    #expect(ledger.reassert(1, foreign: moved, now: 10.5) == false)
    #expect(ledger.sighted(1, at: moved) == .expected)
    #expect(ledger.want(1, r(0, 0, 500, 400)) == false)
    // A different target is a new request.
    #expect(ledger.want(1, r(0, 0, 640, 400)) == true)
    // Long after, putting a frame back is allowed again.
    ledger.wrote(1, requested: r(0, 0, 640, 400), actual: r(0, 0, 640, 400))
    #expect(ledger.reassert(1, foreign: moved, now: 60) == true)
}

@Test func ledgerAdoptsAndInvalidates() {
    var ledger = FrameLedger()
    ledger.adopt(1, r(100, 100, 300, 200))
    #expect(ledger.sighted(1, at: r(100, 100, 300, 200)) == .expected)
    #expect(ledger.want(1, r(100, 100, 300, 200)) == false)
    ledger.invalidate(1)
    #expect(ledger.want(1, r(100, 100, 300, 200)) == true)
    ledger.forget(1)
    #expect(ledger.requested(1) == nil)
    #expect(ledger.reassert(1, foreign: r(0, 0, 1, 1), now: 0) == false)
}

@Test func ledgerReconcilesStaleSettledFrameWhenRequestedArrives() {
    var ledger = FrameLedger()
    let wanted = r(12, 44, 1488, 850)
    let stale = r(0, 32, 1488, 850)
    #expect(ledger.want(1, wanted) == true)
    #expect(ledger.reconcile(1, at: wanted) == false)
    ledger.wrote(1, requested: wanted, actual: stale)
    #expect(ledger.settled(1) == stale)
    #expect(ledger.sighted(1, at: wanted) == .expected)
    #expect(ledger.reconcile(1, at: stale) == false)
    #expect(ledger.reconcile(1, at: r(50, 50, 100, 100)) == false)
    #expect(ledger.reconcile(1, at: wanted) == true)
    #expect(ledger.settled(1) == wanted)
    #expect(ledger.reconcile(1, at: wanted) == false)
}

// MARK: Placement

private let screenA = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))

private func target(_ id: UInt32, visible: Bool, space: UInt64?, screen: ScreenArea? = screenA) -> WindowTarget {
    WindowTarget(id: id, frame: CGRect(x: 10, y: 40, width: 700, height: 800), visible: visible, space: space, screen: screen)
}

@Test func placementMovesOnlyWindowsOnTheWrongSpace() {
    let plan = Placement.plan(targets: [target(1, visible: true, space: 1), target(2, visible: false, space: 2),
                                        target(3, visible: true, space: 1), target(4, visible: false, space: 2),
                                        target(5, visible: false, space: 2)],
                              spaces: [1: 1, 2: 2, 3: 2, 4: 1], screens: [screenA])
    // 1 and 2 are where they belong; 3 and 4 trade Spaces, 5 is on no known Space.
    #expect(plan.moves == [1: [3], 2: [4, 5]])
    #expect(plan.parked.isEmpty)
    #expect(plan.frames.count == 5)
    #expect(plan.frames[4] == CGRect(x: 10, y: 40, width: 700, height: 800))
}

@Test func placementParksAtACornerWithoutASpace() {
    let plan = Placement.plan(targets: [target(1, visible: true, space: nil), target(2, visible: false, space: nil),
                                        target(3, visible: false, space: nil, screen: nil)],
                              spaces: [1: 1, 2: 1, 3: 1], screens: [screenA])
    #expect(plan.moves.isEmpty)
    #expect(plan.parked == [2])
    #expect(plan.frames[1] == CGRect(x: 10, y: 40, width: 700, height: 800))
    #expect(plan.frames[2] == CGRect(x: 1439, y: 899, width: 700, height: 800))
    // With no screen to park it on it keeps its frame.
    #expect(plan.frames[3] == CGRect(x: 10, y: 40, width: 700, height: 800))
}

@Test func placementParksUsingActualSizeWhenWiderThanTiledTarget() {
    let left = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                          visibleFrame: CGRect(x: 0, y: 25, width: 1512, height: 957))
    let right = ScreenArea(frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080))
    let spotify = WindowTarget(
        id: 173,
        frame: CGRect(x: 12, y: 44, width: 736, height: 850),
        visible: false,
        space: nil,
        screen: left,
        actualSize: CGSize(width: 800, height: 850)
    )
    let plan = Placement.plan(targets: [spotify], spaces: [173: 1], screens: [left, right])
    #expect(plan.parked == [173])
    let frame = plan.frames[173]!
    #expect(frame.origin == CGPoint(x: -799, y: 981))
    #expect(frame.width == 800)
    #expect(frame.maxX == left.area.minX + 1)
}

@Test func placementClampsVisibleTiledOriginWhenMinimumSizeOverhangsScreen() {
    let screen = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 982))
    let right = WindowTarget(
        id: 201,
        frame: CGRect(x: 764, y: 12, width: 736, height: 958),
        visible: true,
        space: nil,
        screen: screen,
        minSize: CGSize(width: 800, height: 400)
    )
    let bottom = WindowTarget(
        id: 202,
        frame: CGRect(x: 12, y: 500, width: 736, height: 470),
        visible: true,
        space: 1,
        screen: screen,
        minSize: CGSize(width: 400, height: 600)
    )
    let plan = Placement.plan(targets: [right, bottom], spaces: [201: 1, 202: 1], screens: [screen])
    #expect(plan.frames[201]?.origin == CGPoint(x: 712, y: 12))
    #expect(plan.frames[201]?.size == CGSize(width: 736, height: 958))
    #expect(plan.frames[202]?.origin == CGPoint(x: 12, y: 382))
    #expect(plan.frames[202]?.size == CGSize(width: 736, height: 470))
}

@Test func parkedCornerAvoidsNeighbouringScreensAndDock() {
    let size = CGSize(width: 700, height: 800)
    let right = ScreenArea(frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080))
    let left = ScreenArea(frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080))
    let below = ScreenArea(frame: CGRect(x: 0, y: 900, width: 1440, height: 900))
    let docked = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                            visibleFrame: CGRect(x: 60, y: 25, width: 1380, height: 815))
    #expect(Placement.parkedOrigin(size: size, on: screenA, screens: [screenA]) == CGPoint(x: 1439, y: 899))
    #expect(Placement.parkedOrigin(size: size, on: docked, screens: [docked]) == CGPoint(x: 1439, y: 839))
    #expect(Placement.parkedOrigin(size: size, on: docked, screens: [docked, right]) == CGPoint(x: -639, y: 839))
    #expect(Placement.parkedOrigin(size: size, on: screenA, screens: [screenA, right]) == CGPoint(x: -699, y: 899))
    #expect(Placement.parkedOrigin(size: size, on: screenA, screens: [screenA, right, left]) == CGPoint(x: 3359, y: 1079))
    #expect(Placement.parkedOrigin(size: size, on: screenA, screens: [screenA, below]) == CGPoint(x: 1439, y: 1799))

    let tallLeft = ScreenArea(frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080))
    let shorterRight = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1440, height: 1060))
    #expect(Placement.parkedOrigin(size: size, on: tallLeft, screens: [tallLeft, shorterRight]) == CGPoint(x: -2619, y: 1079))
}

@Test func parkedCornerAvoidsVirtualDisplayAtBottomRightCorner() {
    let size = CGSize(width: 700, height: 800)
    let virtualDisplay = CGRect(x: 1440, y: 900, width: 1920, height: 1080)
    let origin = Placement.parkedOrigin(size: size, on: screenA, screens: [screenA], avoiding: [virtualDisplay])
    #expect(origin == CGPoint(x: -699, y: 899))
    #expect(!CGRect(origin: origin, size: size).intersects(virtualDisplay))

    let plan = Placement.plan(
        targets: [target(2, visible: false, space: nil, screen: screenA)],
        spaces: [2: 1],
        screens: [screenA],
        avoiding: [virtualDisplay]
    )
    let parkedFrame = plan.frames[2]!
    #expect(plan.parked == [2])
    #expect(parkedFrame.origin == CGPoint(x: -699, y: 899))
    #expect(!parkedFrame.intersects(virtualDisplay))
}

@Test func rescueFloatingFramePullsCornerParkedWindowsBackOnScreen() {
    let screen = ScreenArea(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                            visibleFrame: CGRect(x: 0, y: 25, width: 1440, height: 875))
    let visible = CGRect(x: 100, y: 120, width: 500, height: 400)
    #expect(Placement.rescueFloatingFrame(visible, on: [screen]) == visible)

    let cornerParked = CGRect(x: 1439, y: 899, width: 500, height: 400)
    #expect(Placement.rescueFloatingFrame(cornerParked, on: [screen]) == CGRect(x: 940, y: 500, width: 500, height: 400))

    let yClamped = CGRect(x: 1439, y: 860, width: 500, height: 400)
    #expect(Placement.rescueFloatingFrame(yClamped, on: [screen]) == CGRect(x: 940, y: 500, width: 500, height: 400))

    let right = ScreenArea(frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                           visibleFrame: CGRect(x: 1440, y: 25, width: 1920, height: 1055))
    let touchingFirstEdge = CGRect(x: 1440, y: 1079, width: 500, height: 400)
    #expect(Placement.rescueFloatingFrame(touchingFirstEdge, on: [screen, right]) == CGRect(x: 1440, y: 680, width: 500, height: 400))
}
