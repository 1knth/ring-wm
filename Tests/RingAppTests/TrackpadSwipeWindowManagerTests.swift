import CoreGraphics
import RingInput
import RingModel
import Testing
@testable import RingApp

private let plainConfig = "default_border none\ndefault_floating_border none\n"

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
