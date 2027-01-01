import CoreGraphics
import RingInput
import RingLang
import RingModel
import Testing
@testable import RingApp

private let plainConfig = "default_border none\ndefault_floating_border none\n"
private let noSpacesCapabilities = ServerCapabilities(
    moveToSpace: false,
    createSpace: false,
    destroySpace: false,
    focus: true,
    stages: false
)

private enum SwipeSystem: String, CaseIterable {
    case macOS27, macOS15Space, macOS15Stage, macOS15Corner

    func harness(config: String = "", displays: [FakeDesktop.Display]? = nil) -> Harness {
        let hideMethod = switch self {
        case .macOS27: "auto"
        case .macOS15Space: "space"
        case .macOS15Stage: "stage"
        case .macOS15Corner: "corner"
        }
        let text = plainConfig + "hide_method \(hideMethod)\n" + config
        let harness = displays.map { Harness(config: text, displays: $0) } ?? Harness(config: text)
        if self == .macOS27 { harness.desktop.capabilities = noSpacesCapabilities }
        return harness
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var mixed = (state ^ (state >> 30)) &* 0xBF58476D1CE4E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D049BB133111EB
        return mixed ^ (mixed >> 31)
    }
}

@Test func trackpadSwipeSwitchesWorkspacesEmitsEventsAndIgnoresAutoBackAndForth() {
    let h = Harness(config: plainConfig + "workspace_auto_back_and_forth yes\n")
    let app = h.desktop.launch("Ghostty")
    let w1 = h.desktop.open(app, "w1")
    h.start()

    h.show("2")
    let w2 = h.desktop.open(app, "w2")
    h.settle()
    h.show("3")
    let w3 = h.desktop.open(app, "w3")
    h.settle()
    h.show("1")

    var emitted: [String] = []
    h.wm.onTreeEvents = { events in
        for event in events {
            if case .workspace(let change, let current, let old) = event {
                emitted.append("\(change.rawValue):\(old?.name ?? "")->\(current?.name ?? "")")
            }
        }
    }

    h.input.onAction?(.trackpadSwipe(.previous))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")
    #expect(emitted.isEmpty)

    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "2")
    #expect(h.desktop.onScreen() == [w2])
    #expect(emitted == ["focus:1->2"])

    emitted.removeAll()
    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "3")
    #expect(h.desktop.onScreen() == [w3])
    #expect(emitted == ["focus:2->3"])

    emitted.removeAll()
    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "3")
    #expect(emitted.isEmpty)

    h.input.onAction?(.trackpadSwipe(.previous))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "2")
    #expect(h.desktop.onScreen() == [w2])
    #expect(emitted == ["focus:3->2"])

    emitted.removeAll()
    h.input.onAction?(.trackpadSwipe(.previous))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")
    #expect(h.desktop.onScreen() == [w1])
    #expect(emitted == ["focus:2->1"])
    h.expectSound()
}

@Test func trackpadSwipeWrapAndAgentWorkspaceSkipping() {
    let h = Harness(config: plainConfig + "trackpad_swipe_wrap yes\n")
    let app = h.desktop.launch("Ghostty")
    _ = h.desktop.open(app, "w1")
    h.start()

    h.show("2")
    _ = h.desktop.open(app, "w2")
    h.settle()
    h.show("agent")
    _ = h.desktop.open(app, "agentWin")
    h.settle()
    h.show("agent-qa")
    _ = h.desktop.open(app, "agentQaWin")
    h.settle()
    h.show("web")
    _ = h.desktop.open(app, "webWin")
    h.settle()
    h.show("2")

    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "web")

    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")

    h.input.onAction?(.trackpadSwipe(.previous))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "web")

    h.input.onAction?(.trackpadSwipe(.previous))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "2")
    h.expectSound()
}

@Test func trackpadSwipeRespectsGuardsAndGlobalFullscreen() {
    let h = Harness(config: plainConfig + "floating_modifier Mod1\n")
    let app = h.desktop.launch("Ghostty")
    let w1 = h.desktop.open(app, "w1")
    h.start()

    h.show("2")
    _ = h.desktop.open(app, "w2")
    h.settle()
    h.show("1")

    h.wm.isPausedForPermission = true
    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")
    h.wm.isPausedForPermission = false
    h.settle()

    h.wm.isStartingUp = true
    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")
    h.wm.isStartingUp = false

    h.wm.isMissionControlActive = true
    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")
    h.wm.isMissionControlActive = false
    h.settle()

    h.pressMouse(at: CGPoint(x: 200, y: 200))
    #expect(h.wm.held != nil)
    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")
    h.releaseMouse()

    h.input.onAction?(.dragBegan(.move, at: CGPoint(x: 200, y: 200)))
    #expect(h.wm.modifierDrag != nil)
    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")
    h.input.onAction?(.dragEnded(.move, at: CGPoint(x: 200, y: 200)))
    h.settle()

    h.tree.enableFullscreen(h.con(w1), mode: .global)
    h.wm.scheduleCommit()
    h.settle()
    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")
    h.tree.disableFullscreen(h.con(w1))
    h.wm.scheduleCommit()
    h.settle()

    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "2")

    let reloaded = ConfigLoader.parse(plainConfig + "trackpad_swipe_wrap yes\n", path: "/config", fileSystem: .inMemory([:]))
    h.wm.apply(reloaded)
    h.settle()
    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")
    h.expectSound()
}

@Test func trackpadSwipeSupportsAssignedUnprefixedWorkspaceOnSecondaryOutput() {
    let displays = [
        FakeDesktop.Display(key: "Built-in", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), spaces: [.init(id: 1)], shown: 1),
        FakeDesktop.Display(key: "DELL", frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), spaces: [.init(id: 2)], shown: 2),
    ]
    let h = Harness(config: plainConfig + "workspace_scope output\nworkspace 3 output DELL\n", displays: displays)
    let app = h.desktop.launch("Ghostty")
    let a = h.desktop.open(app, "a", display: 0)
    _ = h.desktop.open(app, "b", frame: CGRect(x: 1500, y: 100, width: 400, height: 300), display: 1)
    h.desktop.click(a)
    h.start()

    h.run("workspace 3")
    _ = h.desktop.open(app, "c", frame: CGRect(x: 1500, y: 100, width: 400, height: 300), display: 1)
    h.settle()
    #expect(h.tree.focusedOutput?.name == "DELL")
    #expect(h.tree.focusedWorkspace?.name == "3")
    h.run("workspace 2:1")
    #expect(h.tree.focusedWorkspace?.name == "2:1")

    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "3")
    #expect(h.tree.existingWorkspace(named: "2:3") == nil)
    h.expectSound()
}

@Test func rapidTrackpadSwipesOnMacOS27_3DoNotPingPongAndPreserveSplitAndRefusedApps() {
    let h = SwipeSystem.macOS27.harness()
    let appA = h.desktop.launch("Spotify")
    let appB = h.desktop.launch("Discord")
    let appC = h.desktop.launch("Safari")
    let shared = h.desktop.launch("Ghostty")
    let stubborn = h.desktop.launch("Stubborn")
    h.desktop.refuseHidePIDs.insert(stubborn)

    let wA = h.desktop.open(appA, "a")
    let wS1 = h.desktop.open(shared, "s1")
    h.start()
    let frameA = h.desktop.frame(of: wA)
    let frameS1 = h.desktop.frame(of: wS1)

    h.show("2")
    let wB = h.desktop.open(appB, "b")
    let wStubborn = h.desktop.open(stubborn, "stubborn")
    h.wait(0.5)
    let frameB = h.desktop.frame(of: wB)

    h.show("3")
    let wC = h.desktop.open(appC, "c")
    let wS3 = h.desktop.open(shared, "s3")
    h.wait(0.5)
    let frameC = h.desktop.frame(of: wC)
    let frameS3 = h.desktop.frame(of: wS3)

    h.show("1")
    h.wait(1)
    #expect(h.wm.ringHiddenPIDs.contains(appB))
    #expect(h.wm.ringHiddenPIDs.contains(appC))
    #expect(h.wm.cornerParked.contains(wS3))
    #expect(h.wm.cornerParked.contains(wStubborn))

    h.desktop.hideDelay = 0.05
    h.desktop.unhideDelay = 0.25
    h.desktop.focusDelay = 0.05
    h.desktop.clearLog()

    h.input.onAction?(.trackpadSwipe(.next))
    h.wait(0.14)
    #expect(h.tree.focusedWorkspace?.name == "2")

    h.input.onAction?(.trackpadSwipe(.next))
    h.wait(1.5)

    #expect(h.tree.focusedWorkspace?.name == "3")
    #expect(h.wm.ringHiddenPIDs.contains(appA))
    #expect(h.wm.ringHiddenPIDs.contains(appB))
    #expect(!h.wm.ringHiddenPIDs.contains(appC))
    #expect(!h.wm.hideRefusedPIDs.contains(appB))
    #expect(h.desktop.apps[appA]?.hidden == true)
    #expect(h.desktop.apps[appB]?.hidden == true)
    #expect(h.desktop.apps[appC]?.hidden == false)
    #expect(h.desktop.frame(of: wC) == frameC)
    #expect(h.desktop.frame(of: wS3) == frameS3)
    #expect(h.wm.cornerParked.contains(wS1))
    #expect(h.wm.cornerParked.contains(wStubborn))
    #expect(!h.wm.cornerParked.contains(wS3))
    #expect(h.wm.parked.isEmpty)

    let unhideBCount = h.desktop.log.filter { $0 == "unhide app \(appB)" }.count
    #expect(unhideBCount == 1)

    h.desktop.clearLog()
    h.wait(1.0)
    #expect(h.desktop.log.filter { $0 == "unhide app \(appB)" || $0 == "hide app \(appB)" }.isEmpty)

    h.input.onAction?(.trackpadSwipe(.previous))
    h.wait(0.10)
    h.input.onAction?(.trackpadSwipe(.previous))
    h.wait(1.5)

    #expect(h.tree.focusedWorkspace?.name == "1")
    #expect(h.desktop.apps[appA]?.hidden == false)
    #expect(h.desktop.apps[appB]?.hidden == true)
    #expect(h.desktop.apps[appC]?.hidden == true)
    #expect(h.desktop.frame(of: wA) == frameA)
    #expect(h.desktop.frame(of: wS1) == frameS1)
    #expect(h.desktop.frame(of: wB) == frameB)
    h.expectSound()
}

@Test(arguments: [0.3, 0.05] as [Double])
func swipingBackBeforeAnAppHasHiddenKeepsItsWindowInTheWorkspace(unhideDelay: Double) {
    let h = SwipeSystem.macOS27.harness()
    let first = h.desktop.launch("Ghostty")
    let window = h.desktop.open(first)
    h.start()
    h.show("2")
    _ = h.desktop.open(h.desktop.launch("Zen"))
    h.settle()
    h.show("1")
    h.wait(3)

    h.desktop.hideDelay = 0.4
    h.desktop.unhideDelay = unhideDelay
    h.input.onAction?(.trackpadSwipe(.next))
    h.wait(0.15)
    h.input.onAction?(.trackpadSwipe(.previous))
    for _ in 0..<40 {
        h.wait(0.05)
        h.wm.sync()
        #expect(h.tree.con(window: window) != nil)
    }
    #expect(h.desktop.apps[first]?.hidden == false)
    #expect(h.desktop.keyWindow == window)
    h.expectSound()
}

@Test(arguments: SwipeSystem.allCases, UInt64(0)..<60)
private func quickSwipesEndOnTheWorkspaceTheyLedTo(system: SwipeSystem, seed: UInt64) {
    var random = SeededGenerator(state: seed)
    let h = system.harness(config: seed % 3 == 0 ? "animation_duration 160\n" : "")
    h.start()
    let split = h.desktop.launch("Split")
    var windows: [Int: Set<UInt32>] = [:]
    for number in 1...4 {
        h.show(String(number))
        windows[number] = [h.desktop.open(h.desktop.launch("App \(number)"))]
        h.settle()
        if number % 2 == 1 { windows[number]?.insert(h.desktop.open(split)) }
        h.settle()
    }
    h.show("1")
    h.wait(3)

    h.desktop.hideDelay = .random(in: 0...0.3, using: &random)
    h.desktop.unhideDelay = .random(in: 0...0.8, using: &random)
    h.desktop.focusDelay = .random(in: 0...0.1, using: &random)
    h.input.userActedRecently = seed % 4 == 0
    var workspace = 1
    for _ in 0..<Int.random(in: 2...12, using: &random) {
        let next = Bool.random(using: &random)
        workspace = min(4, max(1, workspace + (next ? 1 : -1)))
        h.input.onAction?(.trackpadSwipe(next ? .next : .previous))
        #expect(h.tree.focusedWorkspace?.name == String(workspace))
        h.wait(.random(in: 0.12...0.6, using: &random))
        #expect(h.tree.focusedWorkspace?.name == String(workspace))
    }
    h.wait(5)

    let screen = h.desktop.displays[0].frame.insetBy(dx: 2, dy: 2)
    #expect(Set(h.desktop.onScreen().filter { screen.intersects(h.desktop.frame(of: $0)) }) == windows[workspace])
    for (number, members) in windows {
        #expect(Set(h.tree.existingWorkspace(named: String(number))?.windowLeaves.compactMap { $0.window?.id } ?? []) == members)
        #expect(h.tree.existingWorkspace(named: String(number))?.urgent == false)
    }
    #expect(h.desktop.violations.isEmpty)
    h.desktop.clearLog()
    h.wait(5)
    #expect(!h.desktop.log.contains { $0.contains("hide app") })
}

@Test func trackpadSwipeClearsPendingUserActivationFromSlowCmdTabOnMacOS27_3() {
    let h = SwipeSystem.macOS27.harness()
    let spotify = h.desktop.launch("Spotify")
    let ghostty = h.desktop.launch("Ghostty")
    let safari = h.desktop.launch("Safari")

    _ = h.desktop.open(spotify, "Spotify")
    h.start()
    h.show("2")
    _ = h.desktop.open(ghostty, "Ghostty")
    h.wait(0.5)
    h.show("3")
    let wSafari = h.desktop.open(safari, "Safari")
    h.wait(0.5)
    h.show("2")
    h.wait(1)
    #expect(h.wm.ringHiddenPIDs.contains(spotify))

    h.input.userActedRecently = true
    h.desktop.unhideDelay = 0.6
    h.desktop.activateWhileUnhiding(spotify, unhideAfter: 0.6)
    h.wait(0.1)
    #expect(h.wm.pendingUserActivation?.pid == spotify)

    h.input.userActedRecently = false
    h.input.onAction?(.trackpadSwipe(.next))
    #expect(h.wm.pendingUserActivation == nil)
    h.wait(1.5)

    #expect(h.tree.focusedWorkspace?.name == "3")
    #expect(h.desktop.keyWindow == wSafari)
    #expect(h.desktop.apps[spotify]?.hidden == true)
    h.expectSound()
}

@Test(arguments: SwipeSystem.allCases)
private func swipesRespectNativeFullscreenTransitionsAndPointerDisplay(system: SwipeSystem) {
    let displays = [
        FakeDesktop.Display(key: "Built-in", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), spaces: [.init(id: 1)], shown: 1),
        FakeDesktop.Display(key: "DELL", frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), spaces: [.init(id: 2)], shown: 2),
    ]
    let h = system.harness(config: "workspace_scope output\n", displays: displays)
    let appA = h.desktop.launch("Safari")
    let appB = h.desktop.launch("Ghostty")
    let a1 = h.desktop.open(appA, "a1", display: 0)
    let b1 = h.desktop.open(appB, "b1", frame: CGRect(x: 1500, y: 100, width: 400, height: 300), display: 1)
    h.desktop.click(a1)
    h.start()

    h.show("2")
    _ = h.desktop.open(appB, "a2", display: 0)
    h.wait(0.5)
    h.run("focus output DELL")
    h.run("workspace 2:2")
    _ = h.desktop.open(appA, "b2", frame: CGRect(x: 1500, y: 100, width: 400, height: 300), display: 1)
    h.wait(0.5)
    h.run("workspace 2:1")
    h.run("focus output Built-in")
    h.show("1")
    h.wait(0.5)

    let shownFrame = h.desktop.frame(of: a1)
    h.desktop.enterNativeFullscreen(a1)
    h.wait(0.05)
    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")

    h.wait(2.5)
    #expect(h.wm.focusedOutputShowsFullscreen)
    h.input.onAction?(.trackpadSwipe(.next))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "1")

    h.input.lastMouseDown = h.scheduler.now
    h.desktop.click(b1)
    h.wait(0.5)
    #expect(h.tree.focusedOutput?.name == "DELL")
    #expect(!h.wm.focusedOutputShowsFullscreen)

    h.desktop.cursor = CGPoint(x: 200, y: 200)
    h.input.onAction?(.trackpadSwipe(.next))
    h.wait(0.5)
    #expect(h.tree.focusedWorkspace?.name == "2:1")

    h.desktop.cursor = CGPoint(x: 2000, y: 500)
    h.input.onAction?(.trackpadSwipe(.next))
    h.wait(0.5)
    #expect(h.tree.focusedWorkspace?.name == "2:2")

    h.desktop.exitNativeFullscreen(a1, restoredFrame: shownFrame)
    h.wait(2.5)
    h.desktop.click(a1)
    h.wait(0.5)
    h.desktop.cursor = CGPoint(x: 200, y: 200)
    h.input.onAction?(.trackpadSwipe(.next))
    h.wait(0.5)
    #expect(h.tree.focusedWorkspace?.name == "2")
    h.expectSound()
}

@Test(arguments: [SwipeSystem.macOS15Space, .macOS27])
private func trackpadSwipeMidGlideCancelsGlideAndRestoresCleanly(system: SwipeSystem) {
    let h = system.harness(config: "animation_duration 160\n")
    let appA = h.desktop.launch("Ghostty")
    let appB = h.desktop.launch("Safari")
    let left = h.desktop.open(appA, "left")
    let right = h.desktop.open(appB, "right")
    h.start()
    h.wait(0.5)

    h.show("2")
    _ = h.desktop.open(appA, "ws2")
    h.wait(0.5)
    h.show("1")
    h.wait(0.5)
    h.desktop.click(right)
    h.wait(0.2)

    h.run("move left")
    h.wait(0.03)
    #expect(!h.wm.glides.isEmpty)

    h.input.onAction?(.trackpadSwipe(.next))
    h.wait(0.3)
    #expect(h.tree.focusedWorkspace?.name == "2")
    #expect(h.wm.glides.isEmpty)
    #expect(h.wm.glideLink == nil)

    h.input.onAction?(.trackpadSwipe(.previous))
    h.wait(0.5)
    #expect(h.tree.focusedWorkspace?.name == "1")
    #expect(h.wm.glides.isEmpty)
    #expect(h.desktop.frame(of: right) == CGRect(x: 0, y: 0, width: 720, height: 900))
    #expect(h.desktop.frame(of: left) == CGRect(x: 720, y: 0, width: 720, height: 900))
    h.expectSound()
}

@Test func trackpadSwipeBlockedDuringUnannouncedMissionControlAndScopedToOutputInGlobalScope() {
    let displays = [
        FakeDesktop.Display(key: "Left", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), spaces: [.init(id: 1)], shown: 1),
        FakeDesktop.Display(key: "Right", frame: CGRect(x: 1440, y: 0, width: 1440, height: 900), spaces: [.init(id: 2)], shown: 2),
    ]
    let h = Harness(config: plainConfig + "workspace_scope global\n", displays: displays)
    let app = h.desktop.launch("Ghostty")
    let a1 = h.desktop.open(app, "a1", display: 0)
    _ = h.desktop.open(app, "b1", frame: CGRect(x: 1500, y: 100, width: 400, height: 300), display: 1)
    h.desktop.click(a1)
    h.start()

    h.run("workspace 3")
    _ = h.desktop.open(app, "a3", display: 0)
    h.wait(0.5)
    h.run("workspace 4")
    h.wait(0.2)
    #expect(h.tree.focusedWorkspace?.name == "4")

    h.desktop.isMissionControlShowing = true
    #expect(!h.wm.isMissionControlActive)
    h.input.onAction?(.trackpadSwipe(.previous))
    h.settle()
    #expect(h.tree.focusedWorkspace?.name == "4")

    h.desktop.isMissionControlShowing = false
    h.input.onAction?(.trackpadSwipe(.previous))
    h.wait(0.5)
    #expect(h.tree.focusedWorkspace?.name == "3")
    #expect(h.tree.existingWorkspace(named: "4") == nil)

    h.input.onAction?(.trackpadSwipe(.previous))
    h.wait(0.5)
    #expect(h.tree.focusedWorkspace?.name == "1")
    h.expectSound()
}

@Test func threeFingerSwipesAreLeftToThreeFingerDrag() {
    let bridge = InputBridge()
    var actions: [InputAction] = []
    bridge.onAction = { actions.append($0) }
    bridge.isThreeFingerDragEnabled = { true }
    var config = Config()

    config.trackpadSwipe = .threeFinger
    _ = bridge.load(config)
    bridge.handle(.trackpadSwipe(.next))
    #expect(actions.isEmpty)

    config.trackpadSwipe = .fourFinger
    _ = bridge.load(config)
    bridge.handle(.trackpadSwipe(.next))
    #expect(actions == [.trackpadSwipe(.next)])

    config.trackpadSwipe = .threeFinger
    _ = bridge.load(config)
    bridge.isThreeFingerDragEnabled = { false }
    bridge.handle(.trackpadSwipe(.previous))
    #expect(actions == [.trackpadSwipe(.next), .trackpadSwipe(.previous)])
}
