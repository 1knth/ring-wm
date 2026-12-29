import CoreGraphics
import RingModel
import Foundation
import Testing
@testable import RingApp

private let plain = "default_border none\ndefault_floating_border none\n"

/// A desktop with a terminal window t that has focus, and an app an agent started.
private func agentDesktop() -> (Harness, t: UInt32, pid: Int32) {
    let h = Harness(config: plain)
    let terminal = h.desktop.launch("Ghostty")
    let t = h.desktop.open(terminal, "t")
    h.start()
    let reply = h.reply(to: "agent launch Calculator")
    #expect(reply.count == 1 && reply[0]["success"] as? Bool == true)
    return (h, t, Int32(reply[0]["pid"] as? Int ?? 0))
}

/// The user is where they were: same workspace, same window, same keyboard.
private func expectUndisturbed(_ h: Harness, _ t: UInt32, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(h.tree.focusedWorkspace?.name == "1", sourceLocation: sourceLocation)
    #expect(h.tree.focused === h.con(t), sourceLocation: sourceLocation)
    #expect(h.desktop.keyWindow == t, sourceLocation: sourceLocation)
    #expect(h.desktop.onScreen() == [t], sourceLocation: sourceLocation)
}

@Test func anAgentsWindowsOpenOnTheAgentWorkspaceAndTakeNoFocus() {
    let (h, t, pid) = agentDesktop()
    #expect(h.wm.agents.keys.sorted() == [pid])
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    #expect(h.con(w).workspace?.name == "agent")
    #expect(h.desktop.space(of: w) == h.backstage())
    expectUndisturbed(h, t)

    // The app brings itself to the front while the user is typing elsewhere: that is not the user going there.
    h.input.userActedRecently = true
    h.desktop.activatesItself(pid, window: w)
    h.wait(0.5)
    expectUndisturbed(h, t)
    #expect(!h.con(w).urgent)

    // So does a window it opens the way a new app opens its first, in front.
    let second = h.desktop.open(pid, "second")
    h.wait(1)
    #expect(h.con(second).workspace?.name == "agent")
    expectUndisturbed(h, t)
    h.input.userActedRecently = false

    // `agent` is a workspace like any other: the user can go and watch, and take a window out of it.
    #expect(h.run("workspace agent"))
    #expect(h.desktop.onScreen().sorted() == [w, second])
    #expect(h.run("[id=\(w)] move container to workspace 1"))
    #expect(h.con(w).workspace?.name == "1")

    h.desktop.quit(pid)
    h.wait(0.5)
    #expect(h.wm.agents.isEmpty)
    h.expectSound()
}

@Test func anAgentsWindowOpeningOnAWorkspaceThatIsShownLeavesTheKeyboardAlone() {
    let displays = [
        FakeDesktop.Display(key: "L", frame: CGRect(x: 0, y: 0, width: 1000, height: 800), spaces: [.init(id: 1)], shown: 1),
        FakeDesktop.Display(key: "R", frame: CGRect(x: 1000, y: 0, width: 1200, height: 800), spaces: [.init(id: 2)], shown: 2),
    ]
    let h = Harness(config: plain, displays: displays)
    let t = h.desktop.open(h.desktop.launch("Ghostty"), "t", display: 0)
    h.start()
    // The user has the agent workspace on the other display, to watch, and works on this one.
    #expect(h.run("focus output R; workspace agent; focus output L"))
    h.wait(0.5)
    #expect(h.desktop.keyWindow == t)
    let pid = Int32(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int ?? 0)
    // The app comes up in front, as a new app does, and macOS hands its window the keyboard.
    let w = h.desktop.open(pid, "calc", display: 1)
    h.wait(1)
    #expect(h.con(w).workspace?.name == "agent")
    #expect(h.desktop.onScreen(1) == [w])
    #expect(h.tree.focused === h.con(t))
    #expect(h.desktop.keyWindow == t)
    // Later, a click on it is the user's own choice.
    h.wait(2)
    h.desktop.click(w)
    h.wait(0.5)
    #expect(h.tree.focused === h.con(w))
    h.expectSound()
}

@Test func aWindowThatOpenedBeforeItsAppWasKnownIsAnAgentsIsMovedThere() {
    let h = Harness(config: plain)
    let t = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()
    var reply: [[String: Any]]?
    h.engine.run("agent launch Calculator") { reply = $0 }
    let pid = h.desktop.apps.keys.max()!
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.settle()
    #expect(reply == nil)
    #expect(h.con(w).workspace?.name == "1")
    h.wait(0.5)
    #expect(reply?.first?["pid"] as? Int == Int(pid))
    #expect(h.con(w).workspace?.name == "agent")
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func agentInputGoesToAgentWindowsAndToNoOther() {
    let (h, t, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    func sent(_ command: String) -> AgentInput? {
        let before = h.desktop.posted.count
        guard h.run("[id=\(w)] agent " + command), h.desktop.posted.count == before + 1,
              h.desktop.posted.last?.window == w else { return nil }
        return h.desktop.posted.last?.input
    }
    #expect(sent("click 90 102") == .click(CGPoint(x: 90, y: 102), right: false, count: 1))
    #expect(sent("click 5 6 right double") == .click(CGPoint(x: 5, y: 6), right: true, count: 2))
    #expect(sent("move 40 50") == .move(CGPoint(x: 40, y: 50)))
    #expect(sent("drag 40 50 240 60") == .drag(CGPoint(x: 40, y: 50), to: CGPoint(x: 240, y: 60)))
    #expect(sent("type \"hello, world\"") == .text("hello, world"))
    #expect(sent("key Return") == .key(36, []))
    #expect(sent("key cmd+a") == .key(0, .maskCommand))
    #expect(sent("key ctrl+shift+Tab") == .key(48, [.maskControl, .maskShift]))
    #expect(sent("scroll 10 20 down 3") == .scroll(CGPoint(x: 10, y: 20), lines: -3))
    #expect(sent("scroll 10 20 up 1") == .scroll(CGPoint(x: 10, y: 20), lines: 1))
    #expect(sent("key hyper+a") == nil)
    #expect(sent("key cmd+nosuchkey") == nil)

    // Not into the user's own windows: named, or focused and so what a command without criteria acts on.
    let before = h.desktop.posted.count
    for command in ["[id=\(t)] agent type oops", "agent click 1 2", "agent key Return", "[id=\(t)] agent scroll 1 2 up 3",
                    "[id=\(t)] agent move 1 2", "agent move 1 2", "[id=\(t)] agent drag 1 2 3 4"] {
        let reply = h.reply(to: command)
        #expect(reply[0]["success"] as? Bool == false, "\(command)")
        #expect((reply[0]["error"] as? String)?.contains("agent launch did not start") == true, "\(command)")
    }
    // And one window at a time.
    let other = h.desktop.open(pid, "other", inBackground: true)
    h.wait(0.5)
    #expect(!h.run("[pid=\(pid)] agent click 1 2"))
    #expect(h.desktop.posted.count == before)
    expectUndisturbed(h, t)

    // Each app that was worked is told it is no longer the active one.
    #expect(h.run("agent release"))
    #expect(h.desktop.posted.dropFirst(before).map(\.window).sorted() == [w, other])
    #expect(h.desktop.posted.dropFirst(before).allSatisfy { $0.input == .active(false) })
    h.expectSound()
}

@Test func agentShotWritesAPictureAndRepliesWhenItIsThere() {
    let (h, t, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    var reply: [[String: Any]]?
    h.engine.run("nop; [id=\(w)] agent shot /tmp/calc.png; mode nowhere") { reply = $0 }
    h.settle()
    // The picture is not there yet, so neither is the reply.
    #expect(reply == nil)
    h.wait(0.2)
    #expect(reply?.map { $0["success"] as? Bool } == [true, true, false])
    #expect(h.desktop.captured.map(\.window) == [w])
    #expect(h.desktop.captured.map(\.path) == ["/tmp/calc.png"])
    // One pixel per point unless the display's own pixels are asked for.
    #expect(h.run("[id=\(w)] agent shot native /tmp/calc@2x.png"))
    #expect(h.desktop.captured.map(\.native) == [false, true])
    #expect(h.desktop.captured.last?.path == "/tmp/calc@2x.png")

    // Looking is allowed at any window; only input is kept to the agent's own.
    #expect(h.run("[id=\(t)] agent shot /tmp/t.png"))
    #expect(!h.run("[id=\(w)] agent shot calc.png"))
    #expect(!h.run("[id=424242] agent shot /tmp/none.png"))
    h.desktop.mayCapture = false
    let refused = h.reply(to: "[id=\(w)] agent shot /tmp/calc.png")
    #expect(refused[0]["success"] as? Bool == false)
    #expect((refused[0]["error"] as? String)?.contains("record the screen") == true)
    #expect(h.desktop.captured.count == 3)
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func agentRecordStartsOneRecordingAWindowAndStopRepliesWhenTheFileIsClosed() {
    let (h, t, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    func error(_ command: String) -> String? { h.reply(to: command)[0]["error"] as? String }

    #expect(error("[id=\(w)] agent record stop") == "window \(w) is not being recorded")
    #expect(error("[id=\(w)] agent record calc.mov") == "agent record calc.mov needs a full path")
    #expect(h.run("[id=\(w)] agent record /tmp/calc.mov"))
    #expect(h.desktop.recording == [w: "/tmp/calc.mov"])
    #expect(error("[id=\(w)] agent record /tmp/again.mov") == "window \(w) is already being recorded")
    #expect(h.desktop.recording == [w: "/tmp/calc.mov"])
    // Any window may be looked at, as for `shot`, and each has a recording of its own.
    #expect(h.run("[id=\(t)] agent record ~/t.mov"))
    #expect(h.desktop.recording[t] == NSHomeDirectory() + "/t.mov")

    var reply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent record stop; nop") { reply = $0 }
    h.settle()
    // The file is not closed yet, so there is no reply yet.
    #expect(reply == nil)
    h.wait(0.2)
    #expect(reply?.map { $0["success"] as? Bool } == [true, true])
    #expect(h.desktop.recording.keys.sorted() == [t])
    #expect(error("[id=\(w)] agent record stop") == "window \(w) is not being recorded")
    #expect(h.run("[id=\(w)] agent record /tmp/calc.mov"))

    #expect(!h.run("[id=424242] agent record /tmp/none.mov"))
    h.desktop.mayCapture = false
    #expect(error("[id=\(t)] agent record /tmp/t.mov")?.contains("record the screen") == true)
    expectUndisturbed(h, t)
    h.expectSound()
}

/// A menu or a popup as a Java app opens it: a window of its own far above the others, attached to none.
private func popup(_ h: Harness, _ pid: Int32, attachedTo parent: UInt32 = 0) -> UInt32 {
    h.desktop.open(pid, frame: CGRect(x: 300, y: 200, width: 134, height: 98), inBackground: true) {
        $0.level = 101
        $0.isDocument = false
        $0.parentID = parent
    }
}

@Test func anAgentsPopupIsOnTheSpaceOfItsWindowAndNeverInTheTree() {
    let (h, t, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    #expect(h.desktop.assigned == [pid: h.backstage()!])
    h.desktop.clearLog()

    // The app was told where its windows open, so its popup is at no time on the Space the user sees.
    let p = popup(h, pid)
    #expect(h.desktop.space(of: p) == h.desktop.space(of: w))
    h.wait(0.5)
    #expect(h.desktop.space(of: p) == h.backstage())
    #expect(h.tree.con(window: p) == nil)
    expectUndisturbed(h, t)

    // Where macOS cannot be told, the popup comes up in front of the user and is moved as soon as it is seen.
    h.desktop.ignoresAssignments = true
    let q = popup(h, pid)
    #expect(h.desktop.onScreen() == [q, t])
    h.settle()
    #expect(h.desktop.space(of: q) == h.backstage())
    #expect(h.tree.con(window: q) == nil)
    expectUndisturbed(h, t)
    // One that is attached to a window is where that window is, and is left to it.
    let attached = popup(h, pid, attachedTo: w)
    h.wait(0.5)
    #expect(h.desktop.onScreen() == [attached, t])
    #expect(h.desktop.log.filter { $0.hasPrefix("move") } == ["move \(q) > \(h.backstage()!)"])
    #expect(!h.desktop.log.contains { $0.hasPrefix("focus") })

    // A popup of the user's own app is none of ring's business.
    let own = popup(h, h.desktop.windows[t]!.pid)
    let opened = h.desktop.space(of: own)
    h.wait(0.5)
    #expect(h.desktop.space(of: own) == opened)
    #expect(h.desktop.onScreen().contains(own))
    #expect(h.tree.focused === h.con(t))
    h.expectSound()

    // The ring that comes next does not know the app is an agent's, so the app is let go.
    h.wm.stop()
    #expect(h.desktop.assigned.isEmpty)
}

@Test func agentWindowsListsPopupsAndTheirNumbersNameThem() {
    let (h, t, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    let p = popup(h, pid)
    let own = popup(h, h.desktop.windows[t]!.pid)
    h.wait(0.5)

    let listed = h.reply(to: "agent windows")[0]["windows"] as? [[String: Any]] ?? []
    #expect(listed.map { $0["id"] as? Int } == [Int(w), Int(p)])
    #expect(listed.map { $0["pid"] as? Int } == [Int(pid), Int(pid)])
    #expect(listed.map { $0["level"] as? Int } == [0, 101])
    #expect(listed.map { $0["title"] as? String } == ["calc", ""])
    #expect(listed.last?["rect"] as? [String: Int] == ["x": 300, "y": 200, "width": 134, "height": 98])

    // The popup is not in the tree, and is worked and looked at by its number all the same.
    #expect(h.run("[id=\(p)] agent click 60 30"))
    #expect(h.desktop.posted.last?.window == p)
    #expect(h.desktop.posted.last?.input == .click(CGPoint(x: 60, y: 30), right: false, count: 1))
    #expect(h.run("[id=\(p)] agent scroll 60 30 down 2"))
    #expect(h.desktop.posted.last?.input == .scroll(CGPoint(x: 60, y: 30), lines: -2))
    #expect(h.run("[id=\(p)] agent shot /tmp/popup.png"))
    #expect(h.desktop.captured.map(\.window) == [p])
    #expect(h.run("[id=\(p)] agent record /tmp/popup.mov"))
    #expect(h.desktop.recording == [p: "/tmp/popup.mov"])

    // A window that is not in the tree and not an agent's is looked at by its number, and not worked.
    let before = h.desktop.posted.count
    let refused = h.reply(to: "[id=\(own)] agent click 1 2")[0]["error"] as? String
    #expect(refused?.contains("agent launch did not start") == true)
    #expect(h.desktop.posted.count == before)
    #expect(h.run("[id=\(own)] agent shot /tmp/own.png"))
    #expect(h.desktop.captured.map(\.window) == [p, own])
    let theirs = h.reply(to: "agent windows \(h.desktop.windows[t]!.pid)")[0]["windows"] as? [[String: Any]] ?? []
    #expect(theirs.map { $0["id"] as? Int } == [Int(t), Int(own)])
    #expect(h.tree.focused === h.con(t))
    h.expectSound()
}

@Test func agentLaunchPassesArgumentsToTheApp() {
    let h = Harness(config: plain)
    h.start()
    #expect(h.run("agent launch Calculator -- --user-data-dir=/tmp/profile --verbose"))
    #expect(h.launchArguments == ["--user-data-dir=/tmp/profile", "--verbose"])
    #expect(h.desktop.apps.values.contains { $0.name == "Calculator" })
}

@Test func agentLaunchSaysWhenThereIsNoSuchApp() {
    let h = Harness(config: plain)
    h.start()
    let reply = h.reply(to: "agent launch Nowhere")
    #expect(reply[0]["success"] as? Bool == false)
    #expect(reply[0]["error"] as? String == "No app named \"Nowhere\"")
    #expect(h.wm.agents.isEmpty)
}

@Test func anAgentsWindowThatAccessibilityCannotFindStaysOutOfSight() {
    let (h, t, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    let agentSpace = h.backstage()!
    let unseen = h.desktop.open(pid, "unseen", inBackground: true) { window in
        window.space = agentSpace
        window.askedAboutByAccessibility = false
    }
    h.wait(2)
    let shown = h.desktop.displays[0].shown
    #expect(!h.desktop.log.contains("move \(unseen) > \(shown)"))
    #expect(h.desktop.space(of: unseen) == agentSpace)
    #expect(h.desktop.space(of: w) == agentSpace)
    expectUndisturbed(h, t)
    h.expectSound()
}

private func openUnmanageable(_ h: Harness, _ pid: Int32, inBackground: Bool = true) -> UInt32 {
    h.desktop.open(pid, "panel", inBackground: inBackground) { $0.movable = false }
}

private func listed(_ h: Harness, _ window: UInt32) -> (workspace: String?, visible: Bool?) {
    let windows = h.reply(to: "agent windows")[0]["windows"] as? [[String: Any]] ?? []
    let entry = windows.first { $0["id"] as? Int == Int(window) }
    return (entry?["workspace"] as? String, entry?["visible"] as? Bool)
}

@Test func aStandardWindowWithAnotherRoleIsTiledOnTheAgentWorkspace() {
    let (h, t, pid) = agentDesktop()
    let emacs = h.desktop.open(pid, "*scratch*", inBackground: true) { $0.role = "AXTextField" }
    h.wait(1)
    #expect(h.con(emacs).workspace?.name == "agent")
    #expect(!h.con(emacs).isInsideFloating)
    #expect(listed(h, emacs) == ("agent", false))
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func anAgentsWindowThatIsNotManagedIsHiddenAllTheSame() {
    let (h, t, pid) = agentDesktop()
    let panel = openUnmanageable(h, pid)
    h.wait(1)
    #expect(h.tree.con(window: panel) == nil)
    #expect(h.desktop.space(of: panel) == h.backstage())
    #expect(listed(h, panel) == (nil, false))
    #expect(h.run("[id=\(panel)] agent click 5 6"))
    expectUndisturbed(h, t)

    let p = popup(h, pid)
    h.wait(0.5)
    #expect(h.desktop.space(of: p) == h.backstage())
    expectUndisturbed(h, t)

    let main = h.desktop.open(pid, "main", inBackground: true)
    h.wait(1)
    #expect(h.con(main).workspace?.name == "agent")
    #expect(Set([main, panel, p].map(h.desktop.space)) == [h.backstage()!])
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func theKeyboardIsTakenBackFromAnAgentsWindowThatIsNotManaged() {
    let (h, t, pid) = agentDesktop()
    let panel = openUnmanageable(h, pid, inBackground: false)
    #expect(h.desktop.keyWindow == panel)
    h.wait(1)
    expectUndisturbed(h, t)

    h.input.userActedRecently = true
    h.desktop.activatesItself(pid, window: panel)
    h.wait(0.5)
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func theKeyboardIsTakenBackFromAnAgentsAppWithNoKeyWindow() {
    let (h, t, pid) = agentDesktop()
    h.desktop.switchTo(pid)
    h.wait(0.5)
    expectUndisturbed(h, t)

    let bare = h.desktop.open(pid) {
        $0.movable = false
        $0.canBecomeKey = false
    }
    h.wait(1)
    #expect(h.desktop.space(of: bare) == h.backstage())
    expectUndisturbed(h, t)

    h.input.userActedRecently = true
    h.desktop.switchTo(pid)
    h.wait(0.5)
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func anAgentsWindowWhoseAppNeverAnswersIsHidden() {
    let (h, t, pid) = agentDesktop()
    h.desktop.setHung(pid, true)
    let w = h.desktop.open(pid, "slow", inBackground: true)
    h.wait(1)
    #expect(listed(h, w) == (nil, true))
    h.wait(15)
    #expect(listed(h, w) == (nil, false))
    expectUndisturbed(h, t)

    h.desktop.setHung(pid, false)
    h.wait(40)
    #expect(h.con(w).workspace?.name == "agent")
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func anAgentsPopupNobodyAnnouncedIsHiddenAtTheNextLook() {
    let (h, t, pid) = agentDesktop()
    h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    h.desktop.ignoresAssignments = true
    h.desktop.announcesNewWindows = false
    let p = popup(h, pid)
    #expect(h.desktop.onScreen() == [p, t])
    h.wait(6)
    #expect(h.desktop.space(of: p) == h.backstage())
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func agentWindowsSaysWhichWindowsTheUserSees() {
    let (h, t, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    #expect(listed(h, w) == ("agent", false))
    #expect(h.run("workspace agent"))
    h.wait(1)
    #expect(listed(h, w) == ("agent", true))
    let users = h.reply(to: "agent windows \(h.desktop.windows[t]!.pid)")[0]["windows"] as? [[String: Any]] ?? []
    #expect(users.first?["workspace"] as? String == "1")
    #expect(users.first?["visible"] as? Bool == false)
    #expect(h.run("[id=\(w)] move container to workspace 1; workspace 1"))
    h.wait(1)
    #expect(listed(h, w) == ("1", true))
    h.expectSound()
}

@Test func anAgentsAppIsStillItsAfterARestart() throws {
    let (h, t, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(1)
    let ended = Int32(try #require(h.reply(to: "agent launch Notes")[0]["pid"] as? Int))
    let saved = try h.saved()
    h.wm.stop()
    h.desktop.reusePID(ended, for: "Mail")
    let mail = h.desktop.open(ended, "inbox", inBackground: true)

    let next = Harness(continuing: h, config: plain)
    next.wm.start(restored: try next.restored(saved))
    next.wait(1)
    #expect(next.wm.agents.keys.sorted() == [pid])
    #expect(next.run("[id=\(w)] agent type hello"))
    #expect(!next.run("[id=\(mail)] agent type hello"))
    #expect(next.con(w).workspace?.name == "agent")
    let panel = openUnmanageable(next, pid)
    next.wait(1)
    #expect(next.desktop.space(of: panel) == next.backstage())
    #expect(next.desktop.onScreen().contains(t))
    next.expectSound()
}

@Test func anAppThatQuitsWithoutAWindowIsForgotten() {
    let (h, _, pid) = agentDesktop()
    h.desktop.quit(pid)
    h.wait(0.5)
    #expect(h.wm.agents.isEmpty)

    h.engine.launch = { _, _, done in done(9999, nil) }
    let reply = h.reply(to: "agent launch Crasher")
    #expect(reply[0]["success"] as? Bool == false)
    #expect(reply[0]["error"] as? String == "Crasher quit as soon as it started")
}

@Test func aProcessIsKnownByWhenItStarted() throws {
    let started = try #require(Session.processStart(getpid()))
    #expect(started == Session.processStart(getpid()))
    #expect(started < Date().timeIntervalSince1970)
    #expect(Session.processStart(Int32.max) == nil)
}

@Test func aWindowAfterAHiddenSplashScreenIsManagedBeforeItIsMoved() {
    let (h, t, pid) = agentDesktop()
    let splash = openUnmanageable(h, pid)
    h.wait(1)
    #expect(h.desktop.space(of: splash) == h.backstage())
    h.desktop.accessibility.answerDelay = 0.3
    let main = h.desktop.open(pid, "main", inBackground: true) { $0.askedAboutByAccessibility = false }
    h.wait(2)
    #expect(h.tree.con(window: main)?.workspace?.name == "agent")
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func agentClickGlidesAndLandsBeforeMouseDownWhileRecordingWithCursor() throws {
    let (h, _, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(w)] agent record /tmp/demo.mov"))
    #expect(h.desktop.recordingCursor.contains(w))

    let target = CGPoint(x: 200, y: 150)
    let startTime = h.scheduler.now
    var reply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 200 150") { reply = $0 }
    h.settle()

    #expect(reply == nil)
    #expect(!h.desktop.posted.contains { if case .mouseDown = $0.input { true } else { false } })
    #expect(!h.desktop.posted.contains { if case .click = $0.input { true } else { false } })

    h.wait(0.05)
    #expect(reply == nil)
    #expect(!h.desktop.posted.contains { if case .mouseDown = $0.input { true } else { false } })

    h.wait(0.5)
    #expect(reply?.first?["success"] as? Bool == true)

    let downIndex = try #require(h.desktop.posted.firstIndex { $0.input == .mouseDown(target, right: false, count: 1) })
    let upIndex = try #require(h.desktop.posted.firstIndex { $0.input == .mouseUp(target, right: false, count: 1) })
    let downTime = h.desktop.postedTimes[downIndex]
    let upTime = h.desktop.postedTimes[upIndex]

    let moveUpdates = h.desktop.cursorUpdates.compactMap { entry -> (TimeInterval, CGPoint)? in
        guard entry.window == w, case .move(let point) = entry.update else { return nil }
        return (entry.time, point)
    }
    let firstMove = try #require(moveUpdates.first)
    let arrival = try #require(moveUpdates.last { $0.0 <= downTime })

    #expect(hypot(firstMove.1.x - target.x, firstMove.1.y - target.y) > 60)
    #expect(moveUpdates.count >= 8)
    #expect(arrival.1 == target)
    #expect(downTime - arrival.0 >= AgentPointerAnimator.landPause - 0.002)
    #expect(downTime > startTime + 0.14)
    #expect(upTime - downTime >= AgentPointerAnimator.clickHold - 0.002)

    let pressUpdate = try #require(h.desktop.cursorUpdates.first { $0.update == .press(target, ripple: true) })
    let releaseUpdate = try #require(h.desktop.cursorUpdates.first { $0.update == .release(target) })
    #expect(abs(pressUpdate.time - downTime) < 1e-6)
    #expect(abs(releaseUpdate.time - upTime) < 1e-6)

    let beforeType = h.desktop.posted.count
    var typeReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent type hi") { typeReply = $0 }
    h.settle()
    #expect(typeReply?.first?["success"] as? Bool == true)
    #expect(h.desktop.posted.count == beforeType + 1)
    #expect(h.desktop.posted.last?.input == .text("hi"))
    h.expectSound()
}

@Test func agentRecordRawKeepsPointerActionsInstantWithoutCursor() {
    let (h, _, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(w)] agent record raw /tmp/raw.mov"))
    #expect(h.desktop.recording[w] == "/tmp/raw.mov")
    #expect(!h.desktop.recordingCursor.contains(w))

    var reply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 200 150") { reply = $0 }
    h.settle()

    #expect(reply?.first?["success"] as? Bool == true)
    #expect(h.desktop.posted.last?.input == .click(CGPoint(x: 200, y: 150), right: false, count: 1))
    #expect(h.desktop.cursorUpdates.isEmpty)
    h.expectSound()
}

@Test func agentDragAndScrollSynchronizeWithVirtualCursorDuringRecording() throws {
    let (h, _, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(w)] agent record /tmp/drag.mov"))

    let dragStart = CGPoint(x: 100, y: 120)
    let dragEnd = CGPoint(x: 340, y: 120)
    var dragReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent drag 100 120 340 120") { dragReply = $0 }
    h.settle()
    #expect(dragReply == nil)

    h.wait(1.0)
    #expect(dragReply?.first?["success"] as? Bool == true)

    let downIdx = try #require(h.desktop.posted.firstIndex { $0.input == .mouseDown(dragStart, right: false, count: 1) })
    let upIdx = try #require(h.desktop.posted.firstIndex { $0.input == .mouseUp(dragEnd, right: false, count: 1) })
    let dragPoints = h.desktop.posted[downIdx..<upIdx].compactMap { item -> CGPoint? in
        if case .mouseDragged(let point) = item.input { return point }
        return nil
    }
    #expect(dragPoints.count >= 10)
    #expect(dragPoints.last == dragEnd)
    #expect(h.desktop.postedTimes[upIdx] > h.desktop.postedTimes[downIdx] + 0.14)

    let beforeScroll = h.desktop.posted.count
    let scrollTarget = CGPoint(x: 220, y: 280)
    var scrollReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent scroll 220 280 down 4") { scrollReply = $0 }
    h.settle()
    #expect(scrollReply == nil)

    h.wait(0.6)
    #expect(scrollReply?.first?["success"] as? Bool == true)

    let scrollSlice = Array(h.desktop.posted[beforeScroll...])
    let scrollOffset = try #require(scrollSlice.firstIndex { $0.input == .scroll(scrollTarget, lines: -4) })
    let scrollTime = h.desktop.postedTimes[beforeScroll + scrollOffset]
    let arrivedBeforeScroll = try #require(h.desktop.cursorUpdates.last { $0.time <= scrollTime && $0.update == .move(scrollTarget) })
    #expect(scrollTime - arrivedBeforeScroll.time >= AgentPointerAnimator.landPause - 0.002)
    h.expectSound()
}

@Test func stoppingRecordingMidGlideCancelsCleanlyWithoutLateClicksOrStuckButtons() throws {
    let (h, _, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(w)] agent record /tmp/chained-stop.mov"))

    let stopTarget = CGPoint(x: 240, y: 200)
    var chainedStopReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 240 200, agent record stop") { chainedStopReply = $0 }
    h.settle()
    h.wait(0.05)
    #expect(chainedStopReply == nil)
    #expect(h.desktop.recording[w] != nil)

    h.wait(0.8)
    #expect(chainedStopReply?.map { $0["success"] as? Bool } == [true, true])
    #expect(h.desktop.recording[w] == nil)
    let stopClickDownIdx = try #require(h.desktop.posted.lastIndex { $0.input == .mouseDown(stopTarget, right: false, count: 1) })
    let stopClickUpIdx = try #require(h.desktop.posted.lastIndex { $0.input == .mouseUp(stopTarget, right: false, count: 1) })
    let stoppedTime = try #require(h.desktop.recordingStoppedTimes.last { $0.window == w }?.time)
    #expect(stopClickDownIdx < stopClickUpIdx)
    #expect(h.desktop.postedTimes[stopClickUpIdx] <= stoppedTime)

    #expect(h.run("[id=\(w)] agent record /tmp/chained-shot.mov"))
    let shotTarget = CGPoint(x: 260, y: 220)
    var chainedShotReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 260 220, agent shot /tmp/after.png") { chainedShotReply = $0 }
    h.settle()
    h.wait(0.05)
    #expect(chainedShotReply == nil)
    #expect(h.desktop.captured.isEmpty)

    h.wait(0.8)
    #expect(chainedShotReply?.map { $0["success"] as? Bool } == [true, true])
    #expect(h.desktop.captured.map(\.path) == ["/tmp/after.png"])
    let shotClickDownIdx = try #require(h.desktop.posted.lastIndex { $0.input == .mouseDown(shotTarget, right: false, count: 1) })
    let shotClickUpIdx = try #require(h.desktop.posted.lastIndex { $0.input == .mouseUp(shotTarget, right: false, count: 1) })
    let shotTime = try #require(h.desktop.capturedTimes.last)
    #expect(shotClickDownIdx < shotClickUpIdx)
    #expect(shotTime >= h.desktop.postedTimes[shotClickUpIdx])
    #expect(h.run("[id=\(w)] agent record stop"))

    #expect(h.run("[id=\(w)] agent record /tmp/unexpected-end.mov"))
    let beforeUnexpected = h.desktop.posted.count
    var unexpectedReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 240 200, agent type hello") { unexpectedReply = $0 }
    h.settle()
    h.wait(0.05)
    #expect(unexpectedReply == nil)

    h.desktop.endRecordingUnexpectedly(w)
    h.wait(0.5)
    #expect(unexpectedReply?.map { $0["success"] as? Bool } == [false, false])
    #expect(unexpectedReply?.compactMap { $0["error"] as? String } == [
        "recording ended before action could be sent",
        "recording ended before action could be sent",
    ])
    let afterUnexpected = h.desktop.posted.dropFirst(beforeUnexpected)
    #expect(!afterUnexpected.contains { if case .mouseDown = $0.input { true } else { false } })
    #expect(!afterUnexpected.contains { $0.input == .text("hello") })

    #expect(h.run("[id=\(w)] agent record /tmp/unexpected-after-click.mov"))
    let afterClickTarget = CGPoint(x: 240, y: 200)
    var settledClickReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 240 200, agent type late") { settledClickReply = $0 }
    h.settle()
    let postedBeforeSettle = h.desktop.posted.count
    var step = 0
    while !h.desktop.posted.dropFirst(postedBeforeSettle).contains(where: { $0.input == .mouseUp(afterClickTarget, right: false, count: 1) }),
          step < 40 {
        h.wait(0.01)
        step += 1
    }
    #expect(settledClickReply == nil)
    h.desktop.endRecordingUnexpectedly(w)
    h.wait(0.2)
    #expect(settledClickReply?.map { $0["success"] as? Bool } == [true, false])
    #expect(settledClickReply?.last?["error"] as? String == "recording ended before action could be sent")
    #expect(!h.desktop.posted.contains { $0.input == .text("late") })

    #expect(h.run("[id=\(w)] agent record /tmp/unexpected-drag.mov"))
    let beforeDrag = h.desktop.posted.count
    var dragReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent drag 100 100 500 100") { dragReply = $0 }
    h.settle()
    h.wait(0.26)
    #expect(dragReply == nil)
    #expect(h.desktop.posted.dropFirst(beforeDrag).contains { $0.input == .mouseDown(CGPoint(x: 100, y: 100), right: false, count: 1) })

    h.desktop.endRecordingUnexpectedly(w)
    h.wait(0.2)
    #expect(dragReply?.first?["success"] as? Bool == false)
    #expect(dragReply?.first?["error"] as? String == "recording ended before action could be sent")
    #expect(h.desktop.posted.dropFirst(beforeDrag).contains { if case .mouseUp = $0.input { true } else { false } })
    h.expectSound()
}

@Test func agentMoveDoubleClickAndWindowCloseDuringRecording() throws {
    let (h, _, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(w)] agent record /tmp/extra.mov"))

    var moveReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent move 120 140") { moveReply = $0 }
    h.settle()
    #expect(moveReply == nil)
    h.wait(0.4)
    #expect(moveReply?.first?["success"] as? Bool == true)
    #expect(h.desktop.cursorUpdates.last?.update == .move(CGPoint(x: 120, y: 140)))

    let beforeDouble = h.desktop.cursorUpdates.count
    let doubleTarget = CGPoint(x: 320, y: 140)
    var doubleReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 320 140 double") { doubleReply = $0 }
    h.settle()
    h.wait(0.8)
    #expect(doubleReply?.first?["success"] as? Bool == true)

    let firstDoubleMove = try #require(h.desktop.cursorUpdates.dropFirst(beforeDouble).first)
    #expect(firstDoubleMove.update == .move(CGPoint(x: 120, y: 140)))
    #expect(h.desktop.posted.contains { $0.input == .mouseDown(doubleTarget, right: false, count: 1) })
    #expect(h.desktop.posted.contains { $0.input == .mouseUp(doubleTarget, right: false, count: 1) })
    #expect(h.desktop.posted.contains { $0.input == .mouseDown(doubleTarget, right: false, count: 2) })
    #expect(h.desktop.posted.contains { $0.input == .mouseUp(doubleTarget, right: false, count: 2) })

    var vanishReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 600 400") { vanishReply = $0 }
    h.settle()
    h.wait(0.05)
    #expect(vanishReply == nil)
    h.desktop.close(w)
    h.wait(0.1)
    #expect(vanishReply?.first?["success"] as? Bool == false)
    #expect(vanishReply?.first?["error"] as? String == "recording ended before action could be sent")
    h.expectSound()
}

@Test func chainedKeyboardCommandsWaitForActiveGlideDuringRecording() throws {
    let (h, _, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(w)] agent record /tmp/chained.mov"))

    let target = CGPoint(x: 200, y: 150)
    var reply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 200 150 right, agent key Down, agent key Return") { reply = $0 }
    h.settle()

    #expect(reply == nil)
    #expect(!h.desktop.posted.contains { $0.input == .key(125, []) || $0.input == .key(36, []) })

    h.wait(0.6)
    #expect(reply?.map { $0["success"] as? Bool } == [true, true, true])

    let downIdx = try #require(h.desktop.posted.firstIndex { $0.input == .mouseDown(target, right: true, count: 1) })
    let upIdx = try #require(h.desktop.posted.firstIndex { $0.input == .mouseUp(target, right: true, count: 1) })
    let keyDownIdx = try #require(h.desktop.posted.firstIndex { $0.input == .key(125, []) })
    let keyReturnIdx = try #require(h.desktop.posted.firstIndex { $0.input == .key(36, []) })
    #expect(downIdx < upIdx)
    #expect(upIdx < keyDownIdx)
    #expect(keyDownIdx < keyReturnIdx)

    let beforeTypeChain = h.desktop.posted.count
    var typeChainReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 280 210, agent type hello") { typeChainReply = $0 }
    h.settle()
    #expect(typeChainReply == nil)
    #expect(!h.desktop.posted.dropFirst(beforeTypeChain).contains { $0.input == .text("hello") })

    h.wait(0.6)
    #expect(typeChainReply?.map { $0["success"] as? Bool } == [true, true])
    let chainSlice = Array(h.desktop.posted.dropFirst(beforeTypeChain))
    let clickUpIdx = try #require(chainSlice.firstIndex { $0.input == .mouseUp(CGPoint(x: 280, y: 210), right: false, count: 1) })
    let textIdx = try #require(chainSlice.firstIndex { $0.input == .text("hello") })
    #expect(clickUpIdx < textIdx)

    var immediateReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent key Return, agent type now") { immediateReply = $0 }
    h.settle()
    #expect(immediateReply?.map { $0["success"] as? Bool } == [true, true])
    #expect(h.desktop.posted.suffix(2).map(\.input) == [.key(36, []), .text("now")])
    h.expectSound()
}

@Test func postFailureReleasesCursorVisualAndUnexpectedEndClearsCursorState() throws {
    let (h, _, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(w)] agent record /tmp/failures.mov"))

    h.desktop.shouldPost = { _, input in
        if case .mouseDown = input { return false }
        return true
    }
    var clickReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 200 150") { clickReply = $0 }
    h.wait(0.6)
    #expect(clickReply?.first?["success"] as? Bool == false)
    let clickPressIdx = try #require(h.desktop.cursorUpdates.lastIndex { $0.update == .press(CGPoint(x: 200, y: 150), ripple: true) })
    let clickReleaseIdx = try #require(h.desktop.cursorUpdates.lastIndex { $0.update == .release(CGPoint(x: 200, y: 150)) })
    #expect(clickPressIdx < clickReleaseIdx)

    let beforeDrag = h.desktop.cursorUpdates.count
    h.desktop.shouldPost = { _, input in
        if case .mouseDragged = input { return false }
        return true
    }
    var dragReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent drag 100 100 300 100") { dragReply = $0 }
    h.wait(0.8)
    #expect(dragReply?.first?["success"] as? Bool == false)
    let dragUpdates = Array(h.desktop.cursorUpdates.dropFirst(beforeDrag))
    let dragPressIdx = try #require(dragUpdates.firstIndex { if case .press = $0.update { true } else { false } })
    let dragReleaseIdx = try #require(dragUpdates.lastIndex { if case .release = $0.update { true } else { false } })
    #expect(dragPressIdx < dragReleaseIdx)
    #expect(h.desktop.posted.contains { if case .mouseUp = $0.input { true } else { false } })

    h.desktop.shouldPost = { _, _ in true }
    var moveReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent move 120 140") { moveReply = $0 }
    h.wait(0.6)
    #expect(moveReply?.first?["success"] as? Bool == true)

    h.desktop.endRecordingUnexpectedly(w)
    #expect(h.run("[id=\(w)] agent record /tmp/restarted.mov"))
    let beforeSecond = h.desktop.cursorUpdates.count
    var secondMoveReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent move 400 300") { secondMoveReply = $0 }
    h.wait(0.6)
    #expect(secondMoveReply?.first?["success"] as? Bool == true)
    let firstMove = try #require(h.desktop.cursorUpdates.dropFirst(beforeSecond).first)
    #expect(firstMove.update != .move(CGPoint(x: 120, y: 140)))
    h.expectSound()
}

@Test func concurrentAgentSlotsIsolateWorkspacesAndSizes() throws {
    let h = Harness(config: plain)
    let t = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pidA = Int32(try #require(h.reply(to: "agent @a launch Calculator")[0]["pid"] as? Int))
    let pidB = Int32(try #require(h.reply(to: "agent @b launch Notes")[0]["pid"] as? Int))
    let wA = h.desktop.open(pidA, "calc", inBackground: true)
    let wB = h.desktop.open(pidB, "notes", inBackground: true)
    h.wait(0.5)

    #expect(h.con(wA).workspace?.name == "agent-a")
    #expect(h.con(wB).workspace?.name == "agent-b")
    let screenFrame = h.desktop.displays[0].frame
    #expect(h.desktop.frame(of: wA) == screenFrame)
    #expect(h.desktop.frame(of: wB) == screenFrame)
    expectUndisturbed(h, t)

    let secondA = h.desktop.open(pidA, "calc-2", inBackground: true)
    h.wait(0.5)
    #expect(h.con(secondA).workspace?.name == "agent-a")
    expectUndisturbed(h, t)

    #expect(h.run("workspace agent-a"))
    h.wait(0.5)
    let popupA = popup(h, pidA)
    let popupB = popup(h, pidB)
    h.wait(0.5)
    #expect(h.desktop.space(of: popupA) == h.desktop.space(of: wA))
    #expect(h.desktop.space(of: popupB) == h.desktop.space(of: wB))
    #expect(h.desktop.space(of: popupA) != h.desktop.space(of: popupB))
    #expect(h.desktop.onScreen().sorted() == [wA, secondA, popupA].sorted())
    h.expectSound()
}

@Test func agentSlotWindowsAndReleaseAreIsolated() throws {
    let h = Harness(config: plain)
    let t = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pidDefault = Int32(try #require(h.reply(to: "agent launch Safari")[0]["pid"] as? Int))
    let pidA = Int32(try #require(h.reply(to: "agent @a launch Calculator")[0]["pid"] as? Int))
    let pidB = Int32(try #require(h.reply(to: "agent @b launch Notes")[0]["pid"] as? Int))
    let wDefault = h.desktop.open(pidDefault, "safari", inBackground: true)
    let wA = h.desktop.open(pidA, "calc", inBackground: true)
    let wB = h.desktop.open(pidB, "notes", inBackground: true)
    h.wait(0.5)

    func windowIDs(for command: String) -> [Int] {
        let windows = h.reply(to: command)[0]["windows"] as? [[String: Any]] ?? []
        return windows.compactMap { $0["id"] as? Int }.sorted()
    }

    #expect(windowIDs(for: "agent @a windows") == [Int(wA)])
    #expect(windowIDs(for: "agent @b windows") == [Int(wB)])
    #expect(windowIDs(for: "agent @missing windows").isEmpty)
    #expect(windowIDs(for: "agent windows") == [Int(wDefault), Int(wA), Int(wB)].sorted())

    func releasedWindows(after command: String) -> [UInt32] {
        let before = h.desktop.posted.count
        #expect(h.run(command))
        let slice = h.desktop.posted.dropFirst(before)
        #expect(slice.allSatisfy { $0.input == .active(false) })
        return slice.map(\.window).sorted()
    }

    #expect(releasedWindows(after: "agent @a release") == [wA])
    #expect(releasedWindows(after: "agent release") == [wDefault])
    #expect(releasedWindows(after: "agent release all") == [wDefault, wA, wB].sorted())
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func agentSessionsReportsLiveGroupedSessionsRecordingAndVisibility() throws {
    let h = Harness(config: plain)
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let initial = try #require(h.reply(to: "agent sessions")[0]["sessions"] as? [[String: Any]])
    #expect(initial.isEmpty)

    let pidZeta = Int32(try #require(h.reply(to: "agent @zeta launch Notes")[0]["pid"] as? Int))
    let pidDefault = Int32(try #require(h.reply(to: "agent launch Safari")[0]["pid"] as? Int))
    let pidAlpha1 = Int32(try #require(h.reply(to: "agent @alpha launch Calculator")[0]["pid"] as? Int))
    let pidAlpha2 = Int32(try #require(h.reply(to: "agent @alpha launch TextEdit")[0]["pid"] as? Int))

    let wZeta = h.desktop.open(pidZeta, "notes", inBackground: true)
    let wDefault = h.desktop.open(pidDefault, "safari", inBackground: true)
    let wAlpha1 = h.desktop.open(pidAlpha1, "calc", inBackground: true)
    let wAlpha2 = h.desktop.open(pidAlpha2, "text", inBackground: true)
    h.wait(0.5)

    func sessions() throws -> [[String: Any]] {
        try #require(h.reply(to: "agent sessions")[0]["sessions"] as? [[String: Any]])
    }

    let first = try sessions()
    #expect(first.map { $0["workspace"] as? String } == ["agent", "agent-alpha", "agent-zeta"])
    #expect(first[0]["slot"] is NSNull)
    #expect(first[1]["slot"] as? String == "alpha")
    #expect(first[2]["slot"] as? String == "zeta")
    #expect(first[0]["pids"] as? [Int] == [Int(pidDefault)])
    #expect(first[1]["pids"] as? [Int] == [Int(pidAlpha1), Int(pidAlpha2)].sorted())
    #expect(first[2]["pids"] as? [Int] == [Int(pidZeta)])
    #expect(first[0]["window_ids"] as? [Int] == [Int(wDefault)])
    #expect(first[1]["window_ids"] as? [Int] == [Int(wAlpha1), Int(wAlpha2)].sorted())
    #expect(first[2]["window_ids"] as? [Int] == [Int(wZeta)])
    #expect(first.map { $0["recording"] as? Bool } == [false, false, false])
    #expect(first.map { $0["visible"] as? Bool } == [false, false, false])

    #expect(h.run("[id=\(wAlpha1)] agent record /tmp/alpha.mov"))
    #expect(h.run("[id=\(wZeta)] agent record raw /tmp/zeta.mov"))
    #expect(h.run("workspace agent-alpha"))
    h.wait(0.5)

    let active = try sessions()
    #expect(active.map { $0["recording"] as? Bool } == [false, true, true])
    #expect(active.map { $0["visible"] as? Bool } == [false, true, false])

    #expect(h.run("[id=\(wAlpha1)] agent record stop"))
    h.desktop.quit(pidZeta)
    h.wait(0.5)

    let afterQuit = try sessions()
    #expect(afterQuit.map { $0["workspace"] as? String } == ["agent", "agent-alpha"])
    #expect(afterQuit.map { $0["recording"] as? Bool } == [false, false])
    #expect(afterQuit.map { $0["visible"] as? Bool } == [false, true])

    #expect(h.run("[id=\(wAlpha1)] move container to workspace 1; workspace 1"))
    h.wait(0.5)
    let movedToVisible = try sessions()
    #expect(movedToVisible.map { $0["visible"] as? Bool } == [false, true])

    #expect(h.run("[id=\(wAlpha1)] move container to workspace agent-alpha"))
    h.wait(0.5)
    let hiddenAgain = try sessions()
    #expect(hiddenAgain.map { $0["visible"] as? Bool } == [false, false])

    let saved = try h.saved()
    h.wm.stop()
    let next = Harness(continuing: h, config: plain)
    next.wm.start(restored: try next.restored(saved))
    next.wait(0.5)

    let restoredSessions = try #require(next.reply(to: "agent sessions")[0]["sessions"] as? [[String: Any]])
    #expect(restoredSessions.map { $0["workspace"] as? String } == ["agent", "agent-alpha"])
    #expect(restoredSessions[1]["slot"] as? String == "alpha")
    let wAlpha3 = next.desktop.open(pidAlpha1, "calc-after-restart", inBackground: true)
    next.wait(0.5)
    #expect(next.con(wAlpha3).workspace?.name == "agent-alpha")
    next.expectSound()
}

@Test func legacySavedStateWithoutAgentSlotsDecodesAsDefaultAgentWorkspace() throws {
    let (h, _, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    let encoded = try h.saved()
    var object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object.removeValue(forKey: "agentSlots")
    let legacyData = try JSONSerialization.data(withJSONObject: object)

    let decoded = try JSONDecoder().decode(SavedState.self, from: legacyData)
    #expect(decoded.agentSlots == nil)
    #expect(decoded.agents[pid] != nil)

    h.wm.stop()
    let next = Harness(continuing: h, config: plain)
    let desktop = try decoded.desktop(settings: next.tree.settings)
    #expect(desktop.agentSlots.isEmpty)
    next.wm.start(restored: desktop)
    next.wait(0.5)

    #expect(next.wm.agents[pid]?.slot == nil)
    #expect(next.wm.agents[pid]?.workspace == "agent")
    #expect(next.con(w).workspace?.name == "agent")
    let second = next.desktop.open(pid, "calc-2", inBackground: true)
    next.wait(0.5)
    #expect(next.con(second).workspace?.name == "agent")
    next.expectSound()
}

private let noSpaceCapabilities = ServerCapabilities(
    moveToSpace: false,
    createSpace: false,
    destroySpace: false,
    focus: true,
    stages: false
)

@Test func agentSessionsAndSlotsWorkWithoutSpacesWithAttachedChildrenAndHelpers() throws {
    let h = Harness(config: plain)
    h.desktop.capabilities = noSpaceCapabilities
    let terminal = h.desktop.launch("Ghostty")
    let t = h.desktop.open(terminal, "t")
    h.start()

    let pidA = Int32(try #require(h.reply(to: "agent @a launch Calculator")[0]["pid"] as? Int))
    let pidB = Int32(try #require(h.reply(to: "agent @b launch Notes")[0]["pid"] as? Int))
    let wA = h.desktop.open(pidA, "calc", inBackground: true)
    let wB = h.desktop.open(pidB, "notes", inBackground: true)
    h.wait(0.5)

    #expect(h.con(wA).workspace?.name == "agent-a")
    #expect(h.con(wB).workspace?.name == "agent-b")
    #expect(h.wm.cornerParked.contains(wA))
    #expect(h.wm.cornerParked.contains(wB))
    #expect(h.tree.focused === h.con(t))
    #expect(h.desktop.keyWindow == t)

    let child = popup(h, pidA, attachedTo: wA)
    let grandchild = popup(h, pidA, attachedTo: child)
    let tinyHelper = h.desktop.open(pidA, frame: CGRect(x: 0, y: 0, width: 12, height: 12), inBackground: true) {
        $0.level = 0
        $0.isDocument = false
    }
    let systemOverlay = h.desktop.open(pidA, frame: CGRect(x: 0, y: 0, width: 200, height: 120), inBackground: true) {
        $0.level = Int(CGWindowLevelForKey(.popUpMenuWindow)) + 1
        $0.isDocument = false
    }
    let belowNormal = h.desktop.open(pidA, frame: CGRect(x: 0, y: 0, width: 200, height: 120), inBackground: true) {
        $0.level = -1
        $0.isDocument = false
    }
    let selfCycle = h.desktop.open(pidA, frame: CGRect(x: 0, y: 0, width: 200, height: 120), inBackground: true) {
        $0.level = 101
        $0.isDocument = false
        $0.parentID = $0.id
    }
    let orphanChild = h.desktop.open(pidA, frame: CGRect(x: 0, y: 0, width: 200, height: 120), inBackground: true) {
        $0.level = 101
        $0.isDocument = false
        $0.parentID = 999_999
    }
    h.wait(0.5)

    func session(_ workspace: String) throws -> [String: Any] {
        let sessions = try #require(h.reply(to: "agent sessions")[0]["sessions"] as? [[String: Any]])
        return try #require(sessions.first { $0["workspace"] as? String == workspace })
    }

    #expect(try session("agent-a")["visible"] as? Bool == false)
    #expect(try session("agent-b")["visible"] as? Bool == false)
    #expect(listed(h, wA) == ("agent-a", false))
    #expect(listed(h, child) == (nil, false))
    #expect(listed(h, grandchild) == (nil, false))
    #expect(listed(h, tinyHelper) == (nil, false))
    #expect(listed(h, systemOverlay) == (nil, false))
    #expect(listed(h, belowNormal) == (nil, false))
    #expect(listed(h, selfCycle) == (nil, false))
    #expect(listed(h, orphanChild) == (nil, false))

    let movablePopup = popup(h, pidA)
    h.wait(0.5)
    #expect(listed(h, movablePopup) == (nil, false))
    #expect(try session("agent-a")["visible"] as? Bool == false)
    h.desktop.close(movablePopup)
    h.wait(0.5)

    let unmovablePopup = h.desktop.open(pidA, frame: CGRect(x: 300, y: 200, width: 134, height: 98), inBackground: true) {
        $0.level = 101
        $0.isDocument = false
        $0.movable = false
    }
    h.wait(0.5)
    #expect(listed(h, unmovablePopup) == (nil, true))
    #expect(try session("agent-a")["visible"] as? Bool == true)
    #expect(try session("agent-b")["visible"] as? Bool == false)

    h.desktop.close(unmovablePopup)
    h.wait(0.5)
    #expect(try session("agent-a")["visible"] as? Bool == false)

    #expect(h.run("workspace agent-a"))
    h.wait(0.5)
    #expect(listed(h, wA) == ("agent-a", true))
    #expect(listed(h, child) == (nil, true))
    #expect(listed(h, grandchild) == (nil, true))
    #expect(listed(h, tinyHelper) == (nil, false))
    #expect(try session("agent-a")["visible"] as? Bool == true)
    #expect(try session("agent-b")["visible"] as? Bool == false)
    h.expectSound()
}

@Test func recordStopAndUnexpectedEndSequenceQueuedBarriersAndInputsCleanly() throws {
    let (h, _, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(w)] agent record /tmp/stop-then-shots.mov"))
    let target1 = CGPoint(x: 200, y: 150)
    var stopShotReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 200 150, agent record stop, agent shot /tmp/after.png, agent shot /tmp/after2.png") {
        stopShotReply = $0
    }
    h.settle()
    h.wait(0.05)
    #expect(stopShotReply == nil)
    #expect(h.desktop.captured.isEmpty)

    h.wait(1.2)
    #expect(stopShotReply?.map { $0["success"] as? Bool } == [true, true, true, true])
    #expect(h.desktop.recording[w] == nil)
    #expect(h.desktop.captured.map(\.path) == ["/tmp/after.png", "/tmp/after2.png"])
    let clickUpIdx1 = try #require(h.desktop.posted.lastIndex { $0.input == .mouseUp(target1, right: false, count: 1) })
    let stopStartTime = try #require(h.desktop.recordingStoppedTimes.last { $0.window == w }?.time)
    #expect(h.desktop.postedTimes[clickUpIdx1] <= stopStartTime)
    #expect(h.desktop.capturedTimes.count == 2)
    #expect(h.desktop.capturedTimes[0] >= stopStartTime + 0.1 - 1e-6)
    #expect(h.desktop.capturedTimes[1] >= h.desktop.capturedTimes[0] + 0.1 - 1e-6)

    #expect(h.run("[id=\(w)] agent record /tmp/stop-then-type.mov"))
    let beforeType = h.desktop.posted.count
    var stopTypeReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 200 150, agent record stop, agent type after") { stopTypeReply = $0 }
    h.settle()
    h.wait(1.0)
    #expect(stopTypeReply?.map { $0["success"] as? Bool } == [true, true, true])
    #expect(h.desktop.recording[w] == nil)
    let typeIdx = try #require(h.desktop.posted.dropFirst(beforeType).firstIndex { $0.input == .text("after") })
    let stopStartTime2 = try #require(h.desktop.recordingStoppedTimes.last { $0.window == w }?.time)
    #expect(h.desktop.postedTimes[typeIdx] >= stopStartTime2 + 0.1 - 1e-6)

    #expect(h.run("[id=\(w)] agent record /tmp/error-then-shots.mov"))
    let capturedBeforeError = h.desktop.captured.count
    var errorShotReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 200 150, agent shot /tmp/a.png, agent shot /tmp/b.png") { errorShotReply = $0 }
    h.settle()
    h.wait(0.05)
    #expect(errorShotReply == nil)
    #expect(h.desktop.captured.count == capturedBeforeError)

    h.desktop.endRecordingUnexpectedly(w)
    h.wait(0.5)
    #expect(errorShotReply?.map { $0["success"] as? Bool } == [false, true, true])
    #expect(errorShotReply?.first?["error"] as? String == "recording ended before action could be sent")
    let afterErrorCaptures = Array(h.desktop.captured.dropFirst(capturedBeforeError))
    let afterErrorTimes = Array(h.desktop.capturedTimes.dropFirst(capturedBeforeError))
    #expect(afterErrorCaptures.map(\.path) == ["/tmp/a.png", "/tmp/b.png"])
    #expect(afterErrorTimes.count == 2)
    #expect(afterErrorTimes[1] >= afterErrorTimes[0] + 0.1 - 1e-6)
    h.expectSound()
}

@Test func pointerActionAfterRecordStopAndBackToBackRecordSequenceCleanly() throws {
    let (h, _, pid) = agentDesktop()
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(w)] agent record /tmp/stop-then-click.mov"))
    let beforeFirstChain = h.desktop.posted.count
    var clickStopClickReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent click 200 150, agent record stop, agent click 300 300") {
        clickStopClickReply = $0
    }
    h.settle()
    h.wait(1.0)

    #expect(clickStopClickReply?.map { $0["success"] as? Bool } == [true, true, true])
    #expect(h.desktop.recording[w] == nil)
    let firstClickUpIdx = try #require(
        h.desktop.posted.dropFirst(beforeFirstChain).firstIndex {
            $0.input == .mouseUp(CGPoint(x: 200, y: 150), right: false, count: 1)
        }
    )
    let postStopClickIdx = try #require(
        h.desktop.posted.dropFirst(beforeFirstChain).firstIndex {
            $0.input == .click(CGPoint(x: 300, y: 300), right: false, count: 1)
        }
    )
    let stopStartTime = try #require(h.desktop.recordingStoppedTimes.last { $0.window == w }?.time)
    #expect(h.desktop.postedTimes[firstClickUpIdx] <= stopStartTime)
    #expect(h.desktop.postedTimes[postStopClickIdx] >= stopStartTime + 0.1 - 1e-6)

    #expect(h.run("[id=\(w)] agent record /tmp/first.mov"))
    var stopThenRecordReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent record stop, agent record /tmp/next.mov") {
        stopThenRecordReply = $0
    }
    h.settle()
    h.wait(0.5)

    #expect(stopThenRecordReply?.map { $0["success"] as? Bool } == [true, true])
    #expect(h.desktop.recording[w] == "/tmp/next.mov")
    #expect(h.run("[id=\(w)] agent record stop"))

    let zeroPid = h.reply(to: "agent windows 0")
    #expect(zeroPid[0]["success"] as? Bool == false)
    #expect(zeroPid[0]["error"] as? String == "invalid pid 0")

    let overflowPid = h.reply(to: "agent windows 999999999999")
    #expect(overflowPid[0]["success"] as? Bool == false)
    #expect(overflowPid[0]["error"] as? String == "invalid pid 999999999999")

    var closeDuringShotReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent shot /tmp/before-close.png, agent type after-close") {
        closeDuringShotReply = $0
    }
    h.settle()
    h.desktop.close(w)
    h.wait(0.3)

    #expect(closeDuringShotReply?.map { $0["success"] as? Bool } == [true, false])
    #expect(closeDuringShotReply?.last?["error"] as? String == "window \(w) closed before action could be sent")
    h.expectSound()
}

@Test func aBorrowedWindowTakesInputUntilItIsReleasedAndTheAppsOtherWindowsDoNot() {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let borrowed = h.desktop.open(zen, "borrowed")
    let other = h.desktop.open(zen, "other")
    let t = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()
    #expect(h.run("[id=\(borrowed)] move container to workspace 2"))
    h.wait(0.5)

    let denied = h.reply(to: "[id=\(borrowed)] agent type hello")
    #expect(denied[0]["success"] as? Bool == false)
    #expect((denied[0]["error"] as? String)?.contains("[id=\(borrowed)] agent borrow") == true)

    #expect(h.run("[id=\(borrowed)] agent borrow"))
    #expect(h.run("[id=\(borrowed)] agent type hello"))
    #expect(h.desktop.posted.last?.window == borrowed)
    #expect(h.desktop.posted.last?.input == .text("hello"))
    #expect(!h.run("[id=\(other)] agent type hello"))
    #expect(!h.run("[id=\(t)] agent type hello"))
    #expect(h.con(borrowed).workspace?.name == "2")

    let menu = popup(h, zen)
    h.wait(0.5)
    #expect(h.run("[id=\(menu)] agent click 5 6"))

    #expect(h.run("agent release"))
    #expect(h.desktop.posted.last?.window == borrowed)
    #expect(h.desktop.posted.last?.input == .active(false))
    #expect(!h.run("[id=\(borrowed)] agent type hello"))
    #expect(!h.run("[id=\(menu)] agent click 5 6"))

    #expect(h.run("[id=\(borrowed)] agent borrow"))
    h.desktop.click(other)
    h.wait(0.5)
    let beforeFrontRelease = h.desktop.posted.count
    #expect(h.run("agent release"))
    #expect(h.desktop.posted.count == beforeFrontRelease)
    h.expectSound()
}

@Test func aBorrowedWindowTakesNoInputWhileTheUserWorksInAnotherWindowOfItsApp() {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let borrowed = h.desktop.open(zen, "borrowed")
    let other = h.desktop.open(zen, "other")
    let ghostty = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()
    #expect(h.run("[id=\(borrowed)] agent borrow"))
    h.desktop.click(other)
    h.wait(0.5)
    let reply = h.reply(to: "[id=\(borrowed)] agent type hello")
    #expect(reply[0]["error"] as? String == "the user is working in another window of Zen")
    #expect(h.desktop.posted.isEmpty)

    h.desktop.click(borrowed)
    h.wait(0.5)
    #expect(h.run("[id=\(borrowed)] agent type hello"))
    #expect(h.desktop.posted.map(\.input) == [.text("hello")])

    h.desktop.click(ghostty)
    h.wait(0.5)
    #expect(h.run("[id=\(borrowed)] agent record /tmp/borrowed.mov"))
    let beforeGlide = h.desktop.posted.count
    var midGlideReply: [[String: Any]]?
    h.engine.run("[id=\(borrowed)] agent click 240 200, agent type late") { midGlideReply = $0 }
    h.settle()
    h.wait(0.05)
    #expect(midGlideReply == nil)

    h.desktop.click(other)
    h.wait(0.6)
    #expect(midGlideReply?.map { $0["success"] as? Bool } == [false, false])
    #expect(midGlideReply?.compactMap { $0["error"] as? String } == [
        "the user is working in another window of Zen",
        "the user is working in another window of Zen",
    ])
    let afterGlide = h.desktop.posted.dropFirst(beforeGlide)
    #expect(!afterGlide.contains { if case .mouseDown = $0.input { true } else { false } })
    #expect(!afterGlide.contains { $0.input == .text("late") })
    #expect(h.run("[id=\(borrowed)] agent record stop"))
    h.expectSound()
}

@Test func slotScopedBorrowOwnershipConflictsWindowsSessionsAndRelease() throws {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let w1 = h.desktop.open(zen, "tab-one")
    let w2 = h.desktop.open(zen, "tab-two")
    let other = h.desktop.open(zen, "private")
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()
    #expect(h.run("[id=\(w1)] move container to workspace 2; [id=\(w2)] move container to workspace 3"))
    h.wait(0.5)

    let bareBorrow = h.reply(to: "agent borrow")
    #expect(bareBorrow[0]["success"] as? Bool == false)
    #expect(bareBorrow[0]["error"] as? String == "agent borrow requires explicit window criteria such as [id=<window>]")
    let bareSlottedBorrow = h.reply(to: "agent @alpha borrow")
    #expect(bareSlottedBorrow[0]["success"] as? Bool == false)
    #expect(bareSlottedBorrow[0]["error"] as? String == "agent borrow requires explicit window criteria such as [id=<window>]")
    #expect(h.wm.borrowedWindows.isEmpty)

    let defaultPID = Int32(try #require(h.reply(to: "agent launch Safari")[0]["pid"] as? Int))
    let safari = h.desktop.open(defaultPID, "safari", inBackground: true)
    let calcPID = Int32(try #require(h.reply(to: "agent @alpha launch Calculator")[0]["pid"] as? Int))
    let calc = h.desktop.open(calcPID, "calc", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(w1)] agent @alpha borrow"))
    #expect(h.run("[id=\(w1)] agent @alpha borrow"))
    #expect(h.run("[id=\(w2)] agent borrow"))
    #expect(h.run("[id=\(calc)] agent @alpha borrow"))
    #expect(h.wm.borrowedWindows[calc] == nil)

    let crossSlotLaunched = h.reply(to: "[id=\(calc)] agent @beta borrow")
    #expect(crossSlotLaunched[0]["success"] as? Bool == false)
    #expect(crossSlotLaunched[0]["error"] as? String == "window \(calc) belongs to @alpha")

    let crossDefaultLaunched = h.reply(to: "[id=\(safari)] agent @alpha borrow")
    #expect(crossDefaultLaunched[0]["success"] as? Bool == false)
    #expect(crossDefaultLaunched[0]["error"] as? String == "window \(safari) belongs to the default agent session")

    h.desktop.quit(defaultPID)
    h.wait(0.5)

    let conflictBeta = h.reply(to: "[id=\(w1)] agent @beta borrow")
    #expect(conflictBeta[0]["success"] as? Bool == false)
    #expect(conflictBeta[0]["error"] as? String == "window \(w1) is already borrowed by @alpha")

    let conflictDefault = h.reply(to: "[id=\(w1)] agent borrow")
    #expect(conflictDefault[0]["success"] as? Bool == false)
    #expect(conflictDefault[0]["error"] as? String == "window \(w1) is already borrowed by @alpha")

    let conflictFromDefault = h.reply(to: "[id=\(w2)] agent @beta borrow")
    #expect(conflictFromDefault[0]["success"] as? Bool == false)
    #expect(conflictFromDefault[0]["error"] as? String == "window \(w2) is already borrowed by the default slot")

    let alphaWindows = try #require(h.reply(to: "agent @alpha windows")[0]["windows"] as? [[String: Any]])
    #expect(alphaWindows.compactMap { $0["id"] as? Int }.sorted() == [Int(calc), Int(w1)].sorted())
    let alphaBorrowed = Dictionary(uniqueKeysWithValues: alphaWindows.compactMap { entry -> (Int, Bool)? in
        guard let id = entry["id"] as? Int, let borrowed = entry["borrowed"] as? Bool else { return nil }
        return (id, borrowed)
    })
    #expect(alphaBorrowed == [Int(calc): false, Int(w1): true])

    let allWindows = try #require(h.reply(to: "agent windows")[0]["windows"] as? [[String: Any]])
    #expect(allWindows.compactMap { $0["id"] as? Int }.sorted() == [Int(calc), Int(w1), Int(w2)].sorted())
    #expect(!allWindows.contains { $0["id"] as? Int == Int(other) })

    let sessions = try #require(h.reply(to: "agent sessions")[0]["sessions"] as? [[String: Any]])
    #expect(sessions.count == 2)
    #expect(sessions[0]["slot"] is NSNull)
    #expect(sessions[0]["workspace"] as? String == "3")
    #expect(sessions[0]["pids"] as? [Int] == [])
    #expect(sessions[0]["borrowed_pids"] as? [Int] == [Int(zen)])
    #expect(sessions[0]["window_ids"] as? [Int] == [Int(w2)])
    #expect(sessions[0]["borrowed_window_ids"] as? [Int] == [Int(w2)])
    #expect(sessions[0]["visible"] as? Bool == false)
    #expect(sessions[0]["recording"] as? Bool == false)

    #expect(sessions[1]["slot"] as? String == "alpha")
    #expect(sessions[1]["workspace"] as? String == "agent-alpha")
    #expect(sessions[1]["pids"] as? [Int] == [Int(calcPID)])
    #expect(sessions[1]["borrowed_pids"] as? [Int] == [Int(zen)])
    #expect(sessions[1]["window_ids"] as? [Int] == [Int(w1), Int(calc)].sorted())
    #expect(sessions[1]["borrowed_window_ids"] as? [Int] == [Int(w1)])
    #expect(sessions[1]["visible"] as? Bool == false)

    #expect(h.run("[id=\(w2)] agent record raw /tmp/w2.mov"))
    #expect(h.run("workspace 3"))
    h.wait(0.5)
    let visibleDefault = try #require(h.reply(to: "agent sessions")[0]["sessions"] as? [[String: Any]])[0]
    #expect(visibleDefault["visible"] as? Bool == true)
    #expect(visibleDefault["recording"] as? Bool == true)
    #expect(h.run("[id=\(w2)] agent record stop; workspace 1"))
    h.wait(0.5)

    let beforeAlphaRelease = h.desktop.posted.count
    #expect(h.run("agent @alpha release"))
    let alphaReleased = h.desktop.posted.dropFirst(beforeAlphaRelease)
    #expect(alphaReleased.allSatisfy { $0.input == .active(false) })
    #expect(alphaReleased.map(\.window) == [calc])
    #expect(!h.run("[id=\(w1)] agent type nope"))
    #expect(h.run("[id=\(w2)] agent type still-mine"))

    #expect(h.run("[id=\(w1)] agent @beta borrow"))
    #expect(h.run("agent release all"))
    #expect(!h.run("[id=\(w1)] agent type nope"))
    #expect(!h.run("[id=\(w2)] agent type nope"))
    #expect(h.wm.borrowedWindows.isEmpty)
    h.expectSound()
}

@Test func closingABorrowedWindowAutomaticallyPrunesIt() throws {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let borrowed = h.desktop.open(zen, "borrowed")
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    #expect(h.run("[id=\(borrowed)] agent @demo borrow"))
    #expect(h.wm.borrowedWindows[borrowed] == BorrowedWindow(pid: zen, slot: "demo"))

    h.desktop.close(borrowed)
    h.wait(0.5)

    #expect(h.wm.borrowedWindows.isEmpty)
    let sessions = try #require(h.reply(to: "agent sessions")[0]["sessions"] as? [[String: Any]])
    #expect(sessions.isEmpty)
    let demoWindows = try #require(h.reply(to: "agent @demo windows")[0]["windows"] as? [[String: Any]])
    #expect(demoWindows.isEmpty)
    h.expectSound()
}

@Test func textIsTypedOnlyOnceTheAppGivesTheNamedWindowTheKeyboard() {
    let (h, t, pid) = agentDesktop()
    let one = h.desktop.open(pid, "one", inBackground: true)
    let two = h.desktop.open(pid, "two", inBackground: true)
    h.wait(0.5)
    func posted(_ command: String) -> [String] {
        let before = h.desktop.posted.count
        var reply: [[String: Any]]?
        h.engine.run(command) { reply = $0 }
        h.wait(1)
        #expect(reply?.allSatisfy { $0["success"] as? Bool == true } == true)
        return h.desktop.posted.dropFirst(before).map { "\($0.window == one ? "one" : "two") \($0.input)" }
    }
    #expect(posted("[id=\(two)] agent type a").last == "two text(\"a\")")
    #expect(posted("[id=\(one)] agent type b") == ["two active(false)", "one active(true)", "one text(\"b\")"])
    #expect(posted("[id=\(one)] agent type c") == ["one text(\"c\")"])
    #expect(posted("[id=\(two)] agent type d; [id=\(two)] agent key Return; [id=\(one)] agent type e").filter { !$0.contains("active") }
        == ["two text(\"d\")", "two key(36, __C.CGEventFlags(rawValue: 0))", "one text(\"e\")"])
    expectUndisturbed(h, t)

    h.engine.run("[id=\(two)] agent type \(String(repeating: "f", count: 300)); [id=\(one)] agent type g") { _ in }
    h.wait(0.3)
    #expect(h.desktop.posted.last?.window == two)
    h.wait(0.5)
    #expect(h.desktop.posted.last?.input == .text("g"))

    h.desktop.ignoresAgentActivation = true
    var reply: [[String: Any]]?
    h.engine.run("[id=\(two)] agent type lost") { reply = $0 }
    h.wait(3)
    #expect((reply?.first?["error"] as? String)?.contains("so nothing was typed") == true)
    #expect(h.desktop.posted.last?.input == .active(true))
    #expect(h.run("[id=\(two)] agent click 5 6"))
}

@Test func multiWindowGiveKeyboardWorksWithCursorSyncedRecording() throws {
    let (h, t, pid) = agentDesktop()
    let one = h.desktop.open(pid, "one", inBackground: true)
    let two = h.desktop.open(pid, "two", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(one)] agent type focus-one"))
    #expect(h.run("[id=\(two)] agent record /tmp/multi.mov"))

    let before = h.desktop.posted.count
    var reply: [[String: Any]]?
    h.engine.run("[id=\(two)] agent click 200 150, agent type hello, agent shot /tmp/multi.png, agent record stop") {
        reply = $0
    }
    h.settle()
    #expect(reply == nil)

    h.wait(1.2)
    #expect(reply?.map { $0["success"] as? Bool } == [true, true, true, true])
    #expect(h.desktop.recording[two] == nil)
    #expect(h.desktop.captured.map(\.path) == ["/tmp/multi.png"])

    let slice = Array(h.desktop.posted.dropFirst(before))
    let times = Array(h.desktop.postedTimes.dropFirst(before))
    let clickUpIdx = try #require(slice.firstIndex { $0.window == two && $0.input == .mouseUp(CGPoint(x: 200, y: 150), right: false, count: 1) })
    let deactivateOneIdx = try #require(slice.firstIndex { $0.window == one && $0.input == .active(false) })
    let activateTwoIdx = try #require(slice.firstIndex { $0.window == two && $0.input == .active(true) })
    let textIdx = try #require(slice.firstIndex { $0.window == two && $0.input == .text("hello") })
    #expect(clickUpIdx < deactivateOneIdx)
    #expect(deactivateOneIdx < activateTwoIdx)
    #expect(activateTwoIdx < textIdx)

    let shotTime = try #require(h.desktop.capturedTimes.last)
    let stopTime = try #require(h.desktop.recordingStoppedTimes.last { $0.window == two }?.time)
    #expect(shotTime >= times[textIdx])
    #expect(stopTime >= shotTime)
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func agentLaunchSaysWhenARunningCopyTookItOver() {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let users = h.desktop.open(zen, "user's")
    h.start()
    h.engine.launch = { [unowned h] _, _, done in
        let pid = h.desktop.launch("Zen")
        done(pid, nil)
        h.desktop.scheduler.after(0.7) { h.desktop.quit(pid) }
    }
    var reply: [[String: Any]]?
    h.engine.run("agent launch Zen") { reply = $0 }
    h.wait(3)
    #expect(reply?[0]["success"] as? Bool == false)
    #expect((reply?[0]["error"] as? String)?.contains("already running") == true)
    #expect((reply?[0]["error"] as? String)?.contains("[id=<window>] agent borrow") == true)
    #expect(h.wm.agents.isEmpty)
    #expect(h.con(users).workspace?.name == "1")

    var slottedReply: [[String: Any]]?
    h.engine.run("agent @demo launch Zen") { slottedReply = $0 }
    h.wait(3)
    #expect(slottedReply?[0]["success"] as? Bool == false)
    #expect((slottedReply?[0]["error"] as? String)?.contains("[id=<window>] agent @demo borrow") == true)
    #expect(h.wm.agents.isEmpty)
    #expect(h.con(users).workspace?.name == "1")

    h.engine.launch = { [unowned h] _, _, done in
        let pid = h.desktop.launch("Zen")
        done(pid, nil)
        h.desktop.scheduler.after(0.7) { h.desktop.reusePID(pid, for: "Other") }
    }
    var recycledReply: [[String: Any]]?
    h.engine.run("agent launch Zen") { recycledReply = $0 }
    h.wait(3)
    #expect(recycledReply?[0]["success"] as? Bool == false)
    #expect((recycledReply?[0]["error"] as? String)?.contains("already running") == true)
    #expect(h.wm.agents.isEmpty)
}

@Test func activeUserGuardRefusesOtherBorrowedSlotAndStaleFocus() {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let w1 = h.desktop.open(zen, "alpha-win")
    let w2 = h.desktop.open(zen, "beta-win")
    let other = h.desktop.open(zen, "private")
    let ghostty = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    #expect(h.run("[id=\(w1)] agent @alpha borrow"))
    #expect(h.run("[id=\(w2)] agent @beta borrow"))

    h.desktop.click(w1)
    h.wait(0.5)
    let crossSlot = h.reply(to: "[id=\(w2)] agent type nope")
    #expect(crossSlot[0]["success"] as? Bool == false)
    #expect(crossSlot[0]["error"] as? String == "the user is working in another window of Zen")
    #expect(h.desktop.posted.isEmpty)

    #expect(h.run("[id=\(w1)] agent type ok"))
    #expect(h.desktop.posted.last?.window == w1)
    #expect(h.desktop.posted.last?.input == .text("ok"))

    let menu = h.desktop.open(zen, frame: CGRect(x: 300, y: 200, width: 134, height: 98), inBackground: true) {
        $0.level = 101
        $0.isDocument = false
        $0.canBecomeKey = false
    }
    h.wait(0.5)
    #expect(h.run("[id=\(menu)] agent click 10 10"))

    h.desktop.click(other)
    h.wait(0.5)
    let popupWhileUnborrowedFocused = h.reply(to: "[id=\(menu)] agent click 10 10")
    #expect(popupWhileUnborrowedFocused[0]["success"] as? Bool == false)
    #expect(popupWhileUnborrowedFocused[0]["error"] as? String == "the user is working in another window of Zen")

    h.desktop.click(ghostty)
    h.wait(0.5)
    #expect(h.tree.focused === h.con(ghostty))
    h.desktop.accessibility.answerDelay = 0.5
    h.desktop.click(w1)
    h.settle()
    #expect(h.desktop.frontPID == zen)
    #expect(h.tree.focused === h.con(ghostty))

    let beforeStale = h.desktop.posted.count
    var staleReply: [[String: Any]]?
    h.engine.run("[id=\(w1)] agent type stale") { staleReply = $0 }
    h.settle()
    #expect(staleReply?[0]["success"] as? Bool == false)
    #expect(staleReply?[0]["error"] as? String == "the user is working in another window of Zen")
    #expect(h.desktop.posted.count == beforeStale)

    h.wait(1)
    h.expectSound()
}

@Test func popupDetectionRefusesSuspendedDormantPrivateWindowsAndAllowsElevatedOrChildPopups() {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let w1 = h.desktop.open(zen, "borrowed")
    let minimizedWin = h.desktop.open(zen, "minimized")
    let dormantWin = h.desktop.open(zen, "dormant")
    let privateWin = h.desktop.open(zen, "private")
    let ghostty = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    #expect(h.run("[id=\(w1)] agent borrow"))
    h.desktop.minimize(minimizedWin)
    h.desktop.orderOut(dormantWin)
    h.desktop.click(ghostty)
    h.wait(0.5)

    #expect(h.wm.records[minimizedWin]?.stage == .suspended(.minimized))
    #expect(h.wm.records[dormantWin]?.stage == .dormant)

    let before = h.desktop.posted.count
    let refusedMinimized = h.reply(to: "[id=\(minimizedWin)] agent click 10 10")
    #expect(refusedMinimized[0]["success"] as? Bool == false)
    #expect((refusedMinimized[0]["error"] as? String)?.contains("agent launch did not start") == true)

    let refusedDormant = h.reply(to: "[id=\(dormantWin)] agent click 10 10")
    #expect(refusedDormant[0]["success"] as? Bool == false)
    #expect((refusedDormant[0]["error"] as? String)?.contains("agent launch did not start") == true)

    let unattachedPanel = h.desktop.open(zen, "panel", inBackground: true) {
        $0.movable = false
        $0.canBecomeKey = false
    }
    let privateSheet = h.desktop.open(zen, "private-sheet", inBackground: true) {
        $0.movable = false
        $0.canBecomeKey = false
        $0.parentID = privateWin
    }
    let selfCycle = h.desktop.open(zen, "cycle", inBackground: true) {
        $0.movable = false
        $0.canBecomeKey = false
        $0.parentID = $0.id
    }
    let elevatedPopup = h.desktop.open(zen, frame: CGRect(x: 300, y: 200, width: 134, height: 98), inBackground: true) {
        $0.level = 101
        $0.isDocument = false
        $0.canBecomeKey = false
    }
    let childSheet = h.desktop.open(zen, "sheet", inBackground: true) {
        $0.movable = false
        $0.canBecomeKey = false
        $0.parentID = w1
    }
    h.wait(0.5)

    #expect(!h.run("[id=\(unattachedPanel)] agent click 10 10"))
    #expect(!h.run("[id=\(privateSheet)] agent click 10 10"))
    #expect(!h.run("[id=\(selfCycle)] agent click 10 10"))
    #expect(h.desktop.posted.count == before)

    #expect(h.run("[id=\(elevatedPopup)] agent click 20 20"))
    #expect(h.desktop.posted.last?.window == elevatedPopup)
    #expect(h.run("[id=\(childSheet)] agent click 30 30"))
    #expect(h.desktop.posted.last?.window == childSheet)
    h.expectSound()
}

@Test func openMenuRefusesUnfocusedTopLevelTypingAndAllowsFocusedWindowMenuNavigation() {
    let (h, t, pid) = agentDesktop()
    let w1 = h.desktop.open(pid, "one", inBackground: true)
    let w2 = h.desktop.open(pid, "two", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(w2)] agent type focus-two"))
    let menu = h.desktop.open(pid, frame: CGRect(x: 300, y: 200, width: 134, height: 98), inBackground: true) {
        $0.level = 101
        $0.isDocument = false
        $0.canBecomeKey = false
    }
    h.wait(0.5)
    #expect(h.desktop.apps[pid]?.keyWindow == w2)

    let beforeRefused = h.desktop.posted.count
    var refusedReply: [[String: Any]]?
    h.engine.run("[id=\(w1)] agent type leak") { refusedReply = $0 }
    h.wait(0.5)
    #expect(refusedReply?[0]["success"] as? Bool == false)
    #expect(refusedReply?[0]["error"] as? String == "a menu is open in Calculator")
    #expect(h.desktop.posted.count == beforeRefused)

    let beforeNav = h.desktop.posted.count
    var navReply: [[String: Any]]?
    h.engine.run("[id=\(w2)] agent key Down") { navReply = $0 }
    h.wait(0.5)
    #expect(navReply?[0]["success"] as? Bool == true)
    let navPosted = h.desktop.posted.dropFirst(beforeNav)
    #expect(navPosted.count == 1)
    #expect(navPosted.first?.window == w2)
    #expect(navPosted.first?.input == .key(125, []))

    h.desktop.close(menu)
    h.wait(0.5)
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func partialSlotReleaseDoesNotDeactivateSharedPIDUntilLastSlotReleases() {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let w1 = h.desktop.open(zen, "alpha")
    let w2 = h.desktop.open(zen, "beta")
    let ghostty = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()
    h.desktop.click(ghostty)
    h.wait(0.5)

    #expect(h.run("[id=\(w1)] agent @alpha borrow"))
    #expect(h.run("[id=\(w2)] agent @beta borrow"))

    let beforeAlpha = h.desktop.posted.count
    #expect(h.run("agent @alpha release"))
    #expect(h.desktop.posted.count == beforeAlpha)
    #expect(!h.run("[id=\(w1)] agent type nope"))
    #expect(h.run("[id=\(w2)] agent type still-borrowed"))

    let beforeBeta = h.desktop.posted.count
    #expect(h.run("agent @beta release"))
    let betaPosted = h.desktop.posted.dropFirst(beforeBeta)
    #expect(betaPosted.count == 1)
    #expect(betaPosted.first?.window == w2)
    #expect(betaPosted.first?.input == .active(false))
    h.expectSound()
}

@Test func droppedFocusedWindowCompletionTimesOutIndependentlyAndUnblocksQueue() {
    let (h, t, pid) = agentDesktop()
    let one = h.desktop.open(pid, "one", inBackground: true)
    let two = h.desktop.open(pid, "two", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(one)] agent type ready"))
    h.desktop.accessibility.dropFocusedWindowForPIDs.insert(pid)

    var reply: [[String: Any]]?
    h.engine.run("[id=\(two)] agent type stuck") { reply = $0 }
    h.wait(1.9)
    #expect(reply == nil)

    h.wait(0.2)
    #expect(reply?[0]["success"] as? Bool == false)
    #expect((reply?[0]["error"] as? String)?.contains("so nothing was typed") == true)

    h.desktop.accessibility.dropFocusedWindowForPIDs.remove(pid)
    #expect(h.run("[id=\(two)] agent click 5 6"))
    #expect(h.desktop.posted.last?.window == two)
    #expect(h.desktop.posted.last?.input == .click(CGPoint(x: 5, y: 6), right: false, count: 1))
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func borrowedWindowsWithoutSpacesUnhideOnBorrowAndCornerParkInsteadOfAppHiding() {
    let h = Harness(config: plain)
    h.desktop.capabilities = noSpaceCapabilities
    let zen = h.desktop.launch("Zen")
    let w = h.desktop.open(zen, "tab")
    h.start()

    h.show("2")
    let ghostty = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.wait(1)
    #expect(h.wm.ringHiddenPIDs.contains(zen))
    #expect(h.desktop.apps[zen]?.hidden == true)
    #expect(!h.wm.cornerParked.contains(w))

    #expect(h.run("[id=\(w)] agent @demo borrow"))
    h.wait(0.5)
    #expect(!h.wm.ringHiddenPIDs.contains(zen))
    #expect(h.desktop.apps[zen]?.hidden == false)
    #expect(h.wm.cornerParked.contains(w))
    #expect(h.tree.focused === h.con(ghostty))
    #expect(h.desktop.keyWindow == ghostty)

    h.show("1")
    h.wait(0.5)
    #expect(!h.wm.cornerParked.contains(w))
    h.show("2")
    h.wait(0.5)
    #expect(!h.wm.ringHiddenPIDs.contains(zen))
    #expect(h.desktop.apps[zen]?.hidden == false)
    #expect(h.wm.cornerParked.contains(w))

    #expect(h.run("agent @demo release"))
    h.wait(0.5)
    #expect(h.wm.ringHiddenPIDs.contains(zen))
    #expect(h.desktop.apps[zen]?.hidden == true)
    h.expectSound()
}

@Test func agentDisplayIsCreatedLazilyOnLaunchAndBorrowOnly() throws {
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    let terminal = h.desktop.launch("Ghostty")
    let t = h.desktop.open(terminal, "t")
    h.start()

    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayCreateCount == 0)
    #expect(h.input.allowedPointerRects.isEmpty)

    #expect(h.run("workspace 2; workspace 1"))
    #expect(!h.run("agent launch Nowhere"))
    #expect(!h.run("agent borrow"))
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayCreateCount == 0)
    #expect(h.input.allowedPointerRects.isEmpty)

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let ad = try #require(h.desktop.agentDisplay)
    #expect(h.desktop.agentDisplayCreateCount == 1)
    #expect(h.desktop.assigned[pid] == ad.spaceID)
    #expect(h.input.allowedPointerRects == [h.desktop.displays[0].frame])

    _ = h.reply(to: "agent @b launch Notes")
    #expect(h.desktop.agentDisplayCreateCount == 1)
    #expect(h.run("[id=\(t)] agent borrow"))
    #expect(h.desktop.agentDisplayCreateCount == 1)
    h.expectSound()

    let borrowHarness = Harness(config: plain)
    borrowHarness.desktop.supportsAgentDisplay = true
    let zen = borrowHarness.desktop.launch("Zen")
    let z = borrowHarness.desktop.open(zen, "tab")
    borrowHarness.start()
    #expect(borrowHarness.desktop.agentDisplay == nil)
    #expect(borrowHarness.run("[id=\(z)] agent borrow"))
    #expect(borrowHarness.desktop.agentDisplay != nil)
    #expect(borrowHarness.desktop.agentDisplayCreateCount == 1)
    #expect(borrowHarness.input.allowedPointerRects == [borrowHarness.desktop.displays[0].frame])
    borrowHarness.expectSound()
}

@Test func agentLaunchRoutesToVirtualDisplayAndReturnsWhenWorkspaceShown() throws {
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    let terminal = h.desktop.launch("Ghostty")
    let t = h.desktop.open(terminal, "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let ad = try #require(h.desktop.agentDisplay)
    #expect(h.desktop.assigned[pid] == ad.spaceID)

    let w = h.desktop.open(pid, "calc", inBackground: true)
    #expect(h.desktop.space(of: w) == ad.spaceID)
    h.wait(0.5)

    #expect(h.con(w).workspace?.name == "agent")
    #expect(h.desktop.space(of: w) == ad.spaceID)
    #expect(ad.frame.contains(h.desktop.frame(of: w)))
    #expect(!h.wm.cornerParked.contains(w))
    #expect(listed(h, w) == ("agent", false))
    let hiddenSessions = try #require(h.reply(to: "agent sessions")[0]["sessions"] as? [[String: Any]])
    #expect(hiddenSessions.first?["visible"] as? Bool == false)
    expectUndisturbed(h, t)

    #expect(h.run("workspace agent"))
    h.wait(0.5)
    #expect(h.desktop.space(of: w) != ad.spaceID)
    #expect(h.desktop.displays[0].frame.contains(h.desktop.frame(of: w)))
    #expect(h.desktop.assigned[pid] == h.desktop.space(of: w))
    #expect(listed(h, w) == ("agent", true))
    let shownSessions = try #require(h.reply(to: "agent sessions")[0]["sessions"] as? [[String: Any]])
    #expect(shownSessions.first?["visible"] as? Bool == true)

    #expect(h.run("workspace 1"))
    h.wait(0.5)
    #expect(h.desktop.space(of: w) == ad.spaceID)
    #expect(ad.frame.contains(h.desktop.frame(of: w)))
    #expect(h.desktop.assigned[pid] == ad.spaceID)
    #expect(listed(h, w) == ("agent", false))
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func agentLaunchUsesVirtualDisplayFrameWithoutSpaces() throws {
    let h = Harness(config: plain)
    h.desktop.capabilities = noSpaceCapabilities
    h.desktop.supportsAgentDisplay = true
    let terminal = h.desktop.launch("Ghostty")
    let t = h.desktop.open(terminal, "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let ad = try #require(h.desktop.agentDisplay)
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    #expect(h.con(w).workspace?.name == "agent")
    #expect(ad.frame.contains(h.desktop.frame(of: w)))
    #expect(!h.wm.cornerParked.contains(w))
    #expect(h.desktop.apps[pid]?.hidden == false)
    #expect(listed(h, w) == ("agent", false))
    let hiddenSessions = try #require(h.reply(to: "agent sessions")[0]["sessions"] as? [[String: Any]])
    #expect(hiddenSessions.first?["visible"] as? Bool == false)
    #expect(h.tree.focused === h.con(t))
    #expect(h.desktop.keyWindow == t)

    #expect(h.run("workspace agent"))
    h.wait(0.5)
    #expect(h.desktop.displays[0].frame.contains(h.desktop.frame(of: w)))
    #expect(listed(h, w) == ("agent", true))

    #expect(h.run("workspace 1"))
    h.wait(0.5)
    #expect(ad.frame.contains(h.desktop.frame(of: w)))
    #expect(!h.wm.cornerParked.contains(w))
    #expect(listed(h, w) == ("agent", false))
    h.expectSound()
}

@Test func borrowingHiddenUserWindowMovesToVirtualDisplayAndRestoresOnVisitAndRelease() throws {
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    let zen = h.desktop.launch("Zen")
    let borrowed = h.desktop.open(zen, "docs")
    let t = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    #expect(h.run("[id=\(borrowed)] move container to workspace 2"))
    h.wait(0.5)
    let normalHiddenSpace = h.desktop.space(of: borrowed)
    #expect(normalHiddenSpace == h.backstage())

    #expect(h.run("[id=\(borrowed)] agent borrow"))
    h.wait(0.5)
    let ad = try #require(h.desktop.agentDisplay)
    #expect(h.desktop.space(of: borrowed) == ad.spaceID)
    #expect(ad.frame.contains(h.desktop.frame(of: borrowed)))
    #expect(listed(h, borrowed) == ("2", false))
    let hiddenSessions = try #require(h.reply(to: "agent sessions")[0]["sessions"] as? [[String: Any]])
    #expect(hiddenSessions.first?["visible"] as? Bool == false)
    expectUndisturbed(h, t)

    #expect(h.run("workspace 2"))
    h.wait(0.5)
    #expect(h.desktop.space(of: borrowed) != ad.spaceID)
    #expect(h.desktop.displays[0].frame.contains(h.desktop.frame(of: borrowed)))
    #expect(listed(h, borrowed) == ("2", true))

    #expect(h.run("workspace 1"))
    h.wait(0.5)
    #expect(h.desktop.space(of: borrowed) == ad.spaceID)
    #expect(ad.frame.contains(h.desktop.frame(of: borrowed)))
    #expect(listed(h, borrowed) == ("2", false))

    #expect(h.run("agent release"))
    h.wait(0.5)
    #expect(h.desktop.space(of: borrowed) == h.backstage())
    #expect(h.desktop.displays[0].frame.contains(h.desktop.frame(of: borrowed)))
    expectUndisturbed(h, t)
    h.expectSound()
}

@Test func borrowingHiddenUserWindowWithoutSpacesMovesToVirtualDisplayAndReleasesCleanly() throws {
    let h = Harness(config: plain)
    h.desktop.capabilities = noSpaceCapabilities
    h.desktop.supportsAgentDisplay = true
    let zen = h.desktop.launch("Zen")
    let borrowed = h.desktop.open(zen, "docs")
    h.start()

    h.show("2")
    let t = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.wait(1)
    #expect(h.wm.ringHiddenPIDs.contains(zen))
    #expect(h.desktop.apps[zen]?.hidden == true)

    #expect(h.run("[id=\(borrowed)] agent @demo borrow"))
    h.wait(0.5)
    let ad = try #require(h.desktop.agentDisplay)
    #expect(!h.wm.ringHiddenPIDs.contains(zen))
    #expect(h.desktop.apps[zen]?.hidden == false)
    #expect(!h.wm.cornerParked.contains(borrowed))
    #expect(ad.frame.contains(h.desktop.frame(of: borrowed)))
    #expect(listed(h, borrowed) == ("1", false))
    #expect(h.tree.focused === h.con(t))

    h.show("1")
    h.wait(0.5)
    #expect(h.desktop.displays[0].frame.contains(h.desktop.frame(of: borrowed)))
    #expect(listed(h, borrowed) == ("1", true))

    h.show("2")
    h.wait(0.5)
    #expect(ad.frame.contains(h.desktop.frame(of: borrowed)))
    #expect(!h.wm.cornerParked.contains(borrowed))

    h.desktop.clearLog()
    #expect(h.run("agent @demo release"))
    h.wait(0.5)
    #expect(!ad.frame.intersects(h.desktop.frame(of: borrowed)))
    #expect(h.desktop.displays[0].frame.intersects(h.desktop.frame(of: borrowed)))
    #expect(h.wm.ringHiddenPIDs.contains(zen))
    #expect(h.desktop.apps[zen]?.hidden == true)
    let frameIndex = try #require(h.desktop.log.firstIndex(where: { $0.hasPrefix("frame \(borrowed) ") }))
    let hideIndex = try #require(h.desktop.log.firstIndex(of: "hide app \(zen)"))
    #expect(frameIndex < hideIndex)
    h.expectSound()
}

@Test func stopEvacuatesWindowsOffVirtualDisplayBeforeReleasingIt() throws {
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let ad = try #require(h.desktop.agentDisplay)
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    #expect(h.desktop.space(of: w) == ad.spaceID)
    #expect(ad.frame.contains(h.desktop.frame(of: w)))

    h.desktop.clearLog()
    h.wm.stop()
    h.settle()

    let moveIndex = try #require(h.desktop.log.firstIndex(where: { $0.hasPrefix("move \(w) > ") }))
    let releaseIndex = try #require(h.desktop.log.firstIndex(of: "release agent display"))
    #expect(moveIndex < releaseIndex)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayReleaseCount == 1)
    #expect(h.desktop.space(of: w) == h.home())
    #expect(h.desktop.displays[0].frame.contains(h.desktop.frame(of: w)))
    #expect(h.input.allowedPointerRects.isEmpty)
}

@Test func displaysChangedRepositionsVirtualDisplayAndUpdatesPointerFence() throws {
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    #expect(h.desktop.agentDisplay?.frame.origin == CGPoint(x: 1440, y: 900))
    #expect(h.input.allowedPointerRects == [CGRect(x: 0, y: 0, width: 1440, height: 900)])

    let second = FakeDesktop.Display(key: "B", frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                                     spaces: [.init(id: 2)], shown: 2)
    h.desktop.setDisplays([h.desktop.displays[0], second])
    h.wm.displaysChanged()
    h.wait(0.5)

    #expect(h.desktop.agentDisplayRepositionCount == 1)
    #expect(h.desktop.agentDisplay?.frame.origin == CGPoint(x: 3360, y: 1080))
    #expect(h.input.allowedPointerRects == [
        CGRect(x: 0, y: 0, width: 1440, height: 900),
        CGRect(x: 1440, y: 0, width: 1920, height: 1080),
    ])
    #expect(h.desktop.agentDisplay!.frame.contains(h.desktop.frame(of: w)))

    h.wm.displaysChanged()
    h.wait(0.5)
    #expect(h.desktop.agentDisplayRepositionCount == 1)

    let shorterRight = FakeDesktop.Display(key: "B", frame: CGRect(x: 1440, y: 0, width: 1920, height: 900),
                                           spaces: [.init(id: 2)], shown: 2)
    let tallerLeft = FakeDesktop.Display(key: "A", frame: CGRect(x: 0, y: 0, width: 1440, height: 1080),
                                         spaces: h.desktop.displays[0].spaces, shown: h.desktop.displays[0].shown)
    h.desktop.setDisplays([tallerLeft, shorterRight])
    h.wm.displaysChanged()
    h.wait(0.5)
    #expect(h.desktop.agentDisplayRepositionCount == 2)
    #expect(h.desktop.agentDisplay?.frame.origin == CGPoint(x: 3360, y: 900))
    h.expectSound()
}

@Test func hostedWindowsCascadeBelowMenuBarWithoutFullOcclusionAndKeep1920Width() throws {
    let wideDisplay = FakeDesktop.Display(key: "A", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                          spaces: [.init(id: 1)], shown: 1)
    let h = Harness(config: plain, displays: [wideDisplay])
    h.desktop.supportsAgentDisplay = true
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pidA = Int32(try #require(h.reply(to: "agent @a launch Calculator")[0]["pid"] as? Int))
    let wA = h.desktop.open(pidA, "a", inBackground: true)
    h.wait(0.5)

    let ad = try #require(h.desktop.agentDisplay)
    let singleFrame = h.desktop.frame(of: wA)
    #expect(singleFrame.origin == CGPoint(x: ad.frame.minX, y: ad.frame.minY + 32))
    #expect(singleFrame.width == 1920)
    #expect(singleFrame.height == ad.frame.height - 32)

    let pidB = Int32(try #require(h.reply(to: "agent @b launch Notes")[0]["pid"] as? Int))
    let wB = h.desktop.open(pidB, "b", inBackground: true)
    h.wait(0.5)

    let frameA = h.desktop.frame(of: wA)
    let frameB = h.desktop.frame(of: wB)
    let usable = CGRect(x: ad.frame.minX, y: ad.frame.minY + 32,
                        width: ad.frame.width, height: ad.frame.height - 32)
    #expect(usable.contains(frameA))
    #expect(usable.contains(frameB))
    #expect(frameA.origin == CGPoint(x: usable.minX, y: usable.minY))
    #expect(frameB.origin == CGPoint(x: usable.minX + 24, y: usable.minY + 24))
    #expect(frameB.minX - frameA.minX == 24)
    #expect(frameB.minY - frameA.minY == 24)
    #expect(frameB.maxX - frameA.maxX == 24)
    #expect(frameB.maxY - frameA.maxY == 24)
    #expect(!frameB.contains(frameA))
    #expect(!frameA.contains(frameB))
    h.expectSound()
}

@Test func cornerParkedUserWindowAvoidsActiveVirtualDisplay() throws {
    let h = Harness(config: plain)
    h.desktop.capabilities = noSpaceCapabilities
    h.desktop.supportsAgentDisplay = true
    let editor = h.desktop.launch("Editor")
    let visibleEditor = h.desktop.open(editor, "main")
    let hiddenEditor = h.desktop.open(editor, "aux")
    h.start()

    #expect(h.run("[id=\(hiddenEditor)] move container to workspace 2"))
    h.wait(0.5)
    #expect(h.wm.cornerParked.contains(hiddenEditor))
    #expect(h.desktop.frame(of: hiddenEditor).origin == CGPoint(x: 1439, y: 899))

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let _ = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    let ad = try #require(h.desktop.agentDisplay)
    let parkedFrame = h.desktop.frame(of: hiddenEditor)
    #expect(h.wm.cornerParked.contains(hiddenEditor))
    #expect(!parkedFrame.intersects(ad.frame))
    #expect(parkedFrame.origin.x < 0)
    #expect(h.desktop.displays[0].frame.contains(h.desktop.frame(of: visibleEditor)))
    h.expectSound()
}

@Test func evacuationStopsRecordingsAndWaitsForAxWritesBeforeReleasingVirtualDisplay() throws {
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    #expect(h.run("[id=\(w)] agent record /tmp/evac.mov"))
    h.wait(0.2)
    #expect(h.desktop.recording[w] == "/tmp/evac.mov")

    h.desktop.accessibility.answerDelay = 0.2
    h.desktop.clearLog()
    let beforeStop = h.scheduler.now
    h.wm.stop()

    let stopRecIndex = try #require(h.desktop.log.firstIndex(of: "stop recordings \(w)"))
    let moveIndex = try #require(h.desktop.log.firstIndex(where: { $0.hasPrefix("move \(w) > ") }))
    let frameIndex = try #require(h.desktop.log.firstIndex(where: { $0.hasPrefix("frame \(w) ") }))
    let releaseIndex = try #require(h.desktop.log.firstIndex(of: "release agent display"))
    #expect(stopRecIndex < releaseIndex)
    #expect(moveIndex < releaseIndex)
    #expect(frameIndex < releaseIndex)
    #expect(h.scheduler.now - beforeStop >= 0.2)
    #expect(h.scheduler.now - beforeStop < 0.5)
    #expect(h.desktop.recording.isEmpty)
    #expect(h.desktop.agentDisplay == nil)

    let hung = Harness(config: plain)
    hung.desktop.supportsAgentDisplay = true
    let _ = hung.desktop.open(hung.desktop.launch("Ghostty"), "t")
    hung.start()
    let hungPID = Int32(try #require(hung.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let _ = hung.desktop.open(hungPID, "calc", inBackground: true)
    hung.wait(0.5)
    hung.desktop.setHung(hungPID, true)
    let beforeHungStop = hung.scheduler.now
    hung.wm.stop()
    #expect(hung.scheduler.now - beforeHungStop >= 0.5)
    #expect(hung.desktop.agentDisplay == nil)
    #expect(hung.desktop.agentDisplayReleaseCount == 1)
}

@Test func delayedVirtualDisplayNeverLeaksDuplicateAndMovesWindowsOnDisplaysChanged() throws {
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    h.desktop.agentDisplayReady = false
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pid1 = Int32(try #require(h.reply(to: "agent @a launch Calculator")[0]["pid"] as? Int))
    let w1 = h.desktop.open(pid1, "calc", inBackground: true)
    h.wait(0.5)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayCreateCount == 1)
    #expect(h.input.allowedPointerRects == [h.desktop.displays[0].frame])

    let pid2 = Int32(try #require(h.reply(to: "agent @b launch Notes")[0]["pid"] as? Int))
    let w2 = h.desktop.open(pid2, "notes", inBackground: true)
    h.wait(0.5)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayCreateCount == 1)

    h.desktop.finishAgentDisplayInitialization()
    h.wm.displaysChanged()
    h.wait(0.5)

    let ad = try #require(h.desktop.agentDisplay)
    #expect(h.desktop.agentDisplayCreateCount == 1)
    #expect(h.desktop.agentDisplayRepositionCount == 0)
    #expect(h.input.allowedPointerRects == [h.desktop.displays[0].frame])
    #expect(h.desktop.space(of: w1) == ad.spaceID)
    #expect(h.desktop.space(of: w2) == ad.spaceID)
    #expect(ad.frame.contains(h.desktop.frame(of: w1)))
    #expect(ad.frame.contains(h.desktop.frame(of: w2)))
    h.expectSound()
}

@Test func virtualDisplayGracefullyFallsBackWhenUnavailable() throws {
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = false
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.space(of: w) == h.backstage())
    #expect(h.input.allowedPointerRects.isEmpty)
    h.expectSound()

    let noSpaces = Harness(config: plain)
    noSpaces.desktop.capabilities = noSpaceCapabilities
    noSpaces.desktop.supportsAgentDisplay = false
    let _ = noSpaces.desktop.open(noSpaces.desktop.launch("Ghostty"), "t")
    noSpaces.start()
    let pid2 = Int32(try #require(noSpaces.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let w2 = noSpaces.desktop.open(pid2, "calc", inBackground: true)
    noSpaces.wait(0.5)
    #expect(noSpaces.desktop.agentDisplay == nil)
    #expect(noSpaces.wm.cornerParked.contains(w2))
    #expect(noSpaces.input.allowedPointerRects.isEmpty)
    noSpaces.expectSound()
}

@Test func hostedCascadeSortsByAscendingClampedAreaAndScalesStepForLargeCounts() throws {
    let display = FakeDesktop.Display(key: "A", frame: CGRect(x: 0, y: 0, width: 1440, height: 875),
                                      spaces: [.init(id: 1)], shown: 1)
    let h = Harness(config: plain, displays: [display])
    h.desktop.supportsAgentDisplay = true
    let browserPID = h.desktop.launch("Zen")
    let browser = h.desktop.open(browserPID, "browser", frame: CGRect(x: 0, y: 0, width: 1440, height: 875))
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    #expect(h.run("[id=\(browser)] move container to workspace 2"))
    #expect(h.run("[id=\(browser)] agent @web borrow"))
    h.wait(0.5)

    let smallPID = Int32(try #require(h.reply(to: "agent @calc launch Calculator")[0]["pid"] as? Int))
    let small = h.desktop.open(smallPID, "calc", frame: CGRect(x: 100, y: 100, width: 232, height: 322), inBackground: true) {
        $0.resizable = false
    }
    h.wait(0.5)

    #expect(browser < small)
    let ad = try #require(h.desktop.agentDisplay)
    let browserFrame = h.desktop.frame(of: browser)
    let smallFrame = h.desktop.frame(of: small)
    let usable = h.wm.agentDisplayUsableFrame(on: ad)
    #expect(usable.contains(browserFrame))
    #expect(usable.contains(smallFrame))
    #expect(smallFrame.origin == usable.origin)
    #expect(browserFrame.origin == CGPoint(x: usable.minX + 24, y: usable.minY + 24))
    #expect(browserFrame.size == CGSize(width: 1440, height: 875))
    #expect(smallFrame.size == CGSize(width: 232, height: 322))
    #expect(!browserFrame.contains(smallFrame))
    #expect(!smallFrame.contains(browserFrame))

    let placement = try #require(h.wm.lastRender?.placement(of: small))
    let count = 40
    let frames = (0..<count).map { h.wm.agentDisplayFrame(for: placement, on: ad, index: $0, count: count) }
    #expect(frames.allSatisfy { usable.contains($0) })
    #expect(frames[1].minX - frames[0].minX < 24)
    #expect(frames[1].minX - frames[0].minX >= 4)
    #expect(frames.last!.minX > frames[count - 2].minX)
    h.expectSound()
}

@Test func wakeAndInitialRepositionFailureRepositionOnceWithoutLooping() throws {
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    h.desktop.agentDisplayNeedsReposition = true
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let _ = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    #expect(h.desktop.agentDisplayRepositionCount == 0)

    h.wm.displaysChanged()
    h.wait(0.5)
    #expect(h.desktop.agentDisplayRepositionCount == 1)
    #expect(!h.desktop.agentDisplayNeedsReposition)

    h.wm.displaysChanged()
    h.wait(0.5)
    #expect(h.desktop.agentDisplayRepositionCount == 1)

    h.wm.displaysChanged(afterWake: true)
    h.wait(0.5)
    #expect(h.desktop.agentDisplayRepositionCount == 2)

    h.wm.displaysChanged()
    h.wait(0.5)
    #expect(h.desktop.agentDisplayRepositionCount == 2)
    h.expectSound()
}

@Test func stopUnhidesBeforeEvacuationAndSkipsAxWritesWhenUntrusted() throws {
    let h = Harness(config: plain)
    h.desktop.capabilities = noSpaceCapabilities
    h.desktop.supportsAgentDisplay = true
    let editor = h.desktop.launch("Editor")
    let _ = h.desktop.open(editor, "doc")
    h.start()

    h.show("2")
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.wait(0.5)
    #expect(h.wm.ringHiddenPIDs.contains(editor))

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    h.desktop.clearLog()
    h.wm.stop()
    let unhideIndex = try #require(h.desktop.log.firstIndex(of: "unhide app \(editor)"))
    let frameIndex = try #require(h.desktop.log.firstIndex(where: { $0.hasPrefix("frame \(w) ") }))
    let releaseIndex = try #require(h.desktop.log.firstIndex(of: "release agent display"))
    #expect(unhideIndex < frameIndex)
    #expect(frameIndex < releaseIndex)

    let untrusted = Harness(config: plain)
    untrusted.desktop.supportsAgentDisplay = true
    let _ = untrusted.desktop.open(untrusted.desktop.launch("Ghostty"), "t")
    untrusted.start()
    let untrustedPID = Int32(try #require(untrusted.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let uw = untrusted.desktop.open(untrustedPID, "calc", inBackground: true)
    untrusted.wait(0.5)
    untrusted.desktop.setHung(untrustedPID, true)
    untrusted.desktop.accessibility.isTrusted = false
    untrusted.desktop.clearLog()
    let beforeStop = untrusted.scheduler.now
    untrusted.wm.stop()
    #expect(untrusted.scheduler.now == beforeStop)
    #expect(!untrusted.desktop.log.contains(where: { $0.hasPrefix("frame \(uw) ") }))
    #expect(untrusted.desktop.space(of: uw) == untrusted.home())
    #expect(untrusted.desktop.agentDisplay == nil)
}

@Test func agentSlotDoneTerminatesOnlySlotLaunchedPIDsUnborrowsSlotAndStopsSlotRecording() throws {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let zA = h.desktop.open(zen, "zen-a")
    let zB = h.desktop.open(zen, "zen-b")
    let terminal = h.desktop.launch("Ghostty")
    let t = h.desktop.open(terminal, "t")
    h.start()
    h.desktop.click(t)
    h.wait(0.5)

    let pidA = Int32(try #require(h.reply(to: "agent @a launch Calculator")[0]["pid"] as? Int))
    let wA = h.desktop.open(pidA, "calc-a", inBackground: true)
    let pidB = Int32(try #require(h.reply(to: "agent @b launch Notes")[0]["pid"] as? Int))
    let wB = h.desktop.open(pidB, "notes-b", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(zA)] agent @a borrow"))
    #expect(h.run("[id=\(zB)] agent @b borrow"))
    #expect(h.run("[id=\(wA)] agent record /tmp/a.mov"))
    #expect(h.run("[id=\(zA)] agent record /tmp/za.mov"))
    #expect(h.run("[id=\(wB)] agent record /tmp/b.mov"))
    #expect(h.run("[id=\(zB)] agent record /tmp/zb.mov"))

    var clickReplyA: [[String: Any]]?
    h.engine.run("[id=\(wA)] agent click 240 180") { clickReplyA = $0 }
    h.settle()
    h.wait(0.05)
    #expect(clickReplyA == nil)

    let postedBeforeDone = h.desktop.posted.count
    #expect(h.run("agent @a done"))
    h.wait(0.2)

    #expect(clickReplyA?.first?["success"] as? Bool == false)
    #expect(h.desktop.terminatedPIDs == [pidA])
    #expect(h.desktop.apps[pidA] == nil)
    #expect(h.desktop.apps[pidB] != nil)
    #expect(h.desktop.apps[zen] != nil)
    #expect(h.wm.agents.keys.sorted() == [pidB])
    #expect(h.wm.borrowedWindows[zA] == nil)
    #expect(h.wm.borrowedWindows[zB] == BorrowedWindow(pid: zen, slot: "b"))
    #expect(h.desktop.recording[wA] == nil)
    #expect(h.desktop.recording[zA] == nil)
    #expect(h.desktop.recording[wB] == "/tmp/b.mov")
    #expect(h.desktop.recording[zB] == "/tmp/zb.mov")
    #expect(!h.desktop.posted.dropFirst(postedBeforeDone).contains { $0.window == zA && $0.input == .active(false) })
    #expect(!h.run("[id=\(zA)] agent type nope"))
    #expect(h.run("[id=\(wB)] agent type still-b"))
    #expect(h.run("[id=\(zB)] agent type still-zb"))
    #expect(h.run("agent @a done"))
    #expect(h.tree.focusedWorkspace?.name == "1")
    #expect(h.tree.focused === h.con(t))
    #expect(h.desktop.keyWindow == t)
    h.expectSound()
}

@Test func agentDoneAndAllDoneTargetDefaultAndAllSlotsIdempotently() throws {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let zDefault = h.desktop.open(zen, "zen-default")
    let editor = h.desktop.launch("Editor")
    let zB = h.desktop.open(editor, "ed-b")
    let terminal = h.desktop.launch("Ghostty")
    let t = h.desktop.open(terminal, "t")
    h.start()
    h.desktop.click(t)
    h.wait(0.5)

    let pidDefault = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let _ = h.desktop.open(pidDefault, "calc", inBackground: true)
    let pidB = Int32(try #require(h.reply(to: "agent @b launch Notes")[0]["pid"] as? Int))
    let _ = h.desktop.open(pidB, "notes", inBackground: true)
    h.wait(0.5)

    #expect(h.run("[id=\(zDefault)] agent borrow"))
    #expect(h.run("[id=\(zB)] agent @b borrow"))
    #expect(h.run("[id=\(t)] agent @front borrow"))

    let beforeDefault = h.desktop.posted.count
    #expect(h.run("agent done"))
    h.wait(0.2)
    #expect(h.desktop.terminatedPIDs == [pidDefault])
    #expect(h.desktop.apps[pidDefault] == nil)
    #expect(h.desktop.apps[zen] != nil)
    #expect(h.desktop.apps[pidB] != nil)
    #expect(h.wm.borrowedWindows[zDefault] == nil)
    #expect(h.wm.borrowedWindows[zB]?.slot == "b")
    #expect(h.desktop.posted.dropFirst(beforeDefault).contains { $0.window == zDefault && $0.input == .active(false) })

    let beforeAll = h.desktop.posted.count
    #expect(h.run("agent all done"))
    h.wait(0.2)
    #expect(h.desktop.terminatedPIDs == [pidDefault, pidB])
    #expect(h.desktop.apps[pidB] == nil)
    #expect(h.desktop.apps[editor] != nil)
    #expect(h.desktop.apps[terminal] != nil)
    #expect(h.wm.agents.isEmpty)
    #expect(h.wm.borrowedWindows.isEmpty)
    #expect(h.desktop.posted.dropFirst(beforeAll).contains { $0.window == zB && $0.input == .active(false) })
    #expect(!h.desktop.posted.dropFirst(beforeAll).contains { $0.window == t && $0.input == .active(false) })

    #expect(h.run("agent done"))
    #expect(h.run("agent @missing done"))
    #expect(h.run("agent all done"))
    #expect(h.tree.focusedWorkspace?.name == "1")
    #expect(h.tree.focused === h.con(t))
    #expect(h.desktop.keyWindow == t)
    h.expectSound()
}

@Test func virtualDisplayAutoTeardownWaitsGracePeriodAndCancelsOnNewSessionWithoutFlapping() throws {
    let delay = WindowManager.agentDisplayIdleTeardownDelay
    #expect(delay == 30.0)
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    let zen = h.desktop.launch("Zen")
    let z = h.desktop.open(zen, "tab")
    let terminal = h.desktop.launch("Ghostty")
    let t = h.desktop.open(terminal, "t")
    h.start()
    h.desktop.click(t)
    h.wait(0.5)

    let pidA = Int32(try #require(h.reply(to: "agent @a launch Calculator")[0]["pid"] as? Int))
    let _ = h.desktop.open(pidA, "calc", inBackground: true)
    h.wait(0.5)
    #expect(h.desktop.agentDisplayCreateCount == 1)
    #expect(h.input.allowedPointerRects == [h.desktop.displays[0].frame])

    #expect(h.run("agent @a done"))
    h.wait(delay - 1.0)
    #expect(h.desktop.agentDisplay != nil)
    #expect(h.desktop.agentDisplayReleaseCount == 0)

    let pidB = Int32(try #require(h.reply(to: "agent @b launch Notes")[0]["pid"] as? Int))
    let _ = h.desktop.open(pidB, "notes", inBackground: true)
    h.wait(delay + 1.0)
    #expect(h.desktop.agentDisplay != nil)
    #expect(h.desktop.agentDisplayCreateCount == 1)
    #expect(h.desktop.agentDisplayReleaseCount == 0)
    #expect(h.input.allowedPointerRects == [h.desktop.displays[0].frame])

    #expect(h.run("agent @b done"))
    h.wait(delay - 0.5)
    #expect(h.desktop.agentDisplay != nil)
    #expect(h.desktop.agentDisplayReleaseCount == 0)
    h.wait(0.6)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayReleaseCount == 1)
    #expect(h.input.allowedPointerRects.isEmpty)

    #expect(h.run("[id=\(z)] move container to workspace 2"))
    #expect(h.run("[id=\(z)] agent borrow"))
    h.wait(0.5)
    #expect(h.desktop.agentDisplay != nil)
    #expect(h.desktop.agentDisplayCreateCount == 2)
    #expect(h.run("agent release"))
    h.wait(delay - 0.5)
    #expect(h.desktop.agentDisplay != nil)
    h.wait(0.6)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayReleaseCount == 2)
    #expect(h.input.allowedPointerRects.isEmpty)
    h.expectSound()
}

@Test func virtualDisplayAutoTeardownTriggersWhenLaunchedAgentQuitsOnItsOwn() throws {
    let delay = WindowManager.agentDisplayIdleTeardownDelay
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let _ = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    #expect(h.desktop.agentDisplay != nil)
    #expect(h.input.allowedPointerRects == [h.desktop.displays[0].frame])

    h.desktop.quit(pid)
    h.wait(delay - 1.0)
    #expect(h.wm.agents.isEmpty)
    #expect(h.desktop.agentDisplay != nil)
    #expect(h.desktop.agentDisplayReleaseCount == 0)

    h.wait(1.5)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayReleaseCount == 1)
    #expect(h.input.allowedPointerRects.isEmpty)
    h.expectSound()
}

@Test func virtualDisplayAutoTeardownDefersUntilReleasedWindowClearsVirtualDisplay() throws {
    let delay = WindowManager.agentDisplayIdleTeardownDelay
    let h = Harness(config: plain)
    h.desktop.capabilities = noSpaceCapabilities
    h.desktop.supportsAgentDisplay = true
    let zen = h.desktop.launch("Zen")
    let borrowed = h.desktop.open(zen, "docs")
    h.start()

    h.show("2")
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.wait(1.0)

    #expect(h.run("[id=\(borrowed)] agent @demo borrow"))
    h.wait(0.5)
    let ad = try #require(h.desktop.agentDisplay)
    #expect(ad.frame.contains(h.desktop.frame(of: borrowed)))

    h.desktop.accessibility.answerDelay = delay + 1.0
    #expect(h.run("agent @demo release"))
    h.wait(delay + 0.1)
    #expect(h.desktop.agentDisplay != nil)
    #expect(h.desktop.agentDisplayReleaseCount == 0)

    h.wait(delay + 2.0)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayReleaseCount == 1)
    #expect(h.input.allowedPointerRects.isEmpty)
    #expect(!ad.frame.intersects(h.desktop.frame(of: borrowed)))
    h.expectSound()
}

@Test func virtualDisplayAutoTeardownDefersWhileStubbornAppOrRecordingRemains() throws {
    let delay = WindowManager.agentDisplayIdleTeardownDelay
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    let t = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    let ad = try #require(h.desktop.agentDisplay)
    #expect(h.desktop.space(of: w) == ad.spaceID)

    h.desktop.refusesTerminatePIDs.insert(pid)
    h.desktop.refusesSigtermPIDs.insert(pid)
    var doneReply: [[String: Any]]?
    h.engine.run("agent done") { doneReply = $0 }
    h.wait(1.2)
    #expect(doneReply?[0]["success"] as? Bool == false)
    #expect((doneReply?[0]["error"] as? String)?.contains("\(pid)") == true)
    #expect(h.desktop.terminatedPIDs == [pid])
    #expect(h.desktop.signaledTermPIDs == [pid])
    #expect(h.wm.agents[pid] != nil)
    #expect(h.desktop.assigned[pid] == nil)
    h.wait(delay + 0.5)
    #expect(h.desktop.agentDisplay != nil)
    #expect(h.desktop.agentDisplayReleaseCount == 0)

    h.desktop.quit(pid)
    h.wait(delay + 0.5)
    #expect(h.wm.agents.isEmpty)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayReleaseCount == 1)
    #expect(h.input.allowedPointerRects.isEmpty)

    let pid2 = Int32(try #require(h.reply(to: "agent launch Notes")[0]["pid"] as? Int))
    let _ = h.desktop.open(pid2, "notes", inBackground: true)
    h.wait(0.5)
    #expect(h.run("[id=\(t)] agent record /tmp/user.mov"))
    #expect(h.run("agent done"))
    h.wait(delay + 0.5)
    #expect(h.desktop.agentDisplay != nil)
    #expect(h.desktop.agentDisplayReleaseCount == 1)

    #expect(h.run("[id=\(t)] agent record stop"))
    h.wait(delay + 0.5)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayReleaseCount == 2)
    #expect(h.input.allowedPointerRects.isEmpty)
    h.expectSound()
}

@Test func doneCancelsStartingRecordingWaitsForStopCompletionAndPropagatesErrors() throws {
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent @a launch Calculator")[0]["pid"] as? Int))
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    h.desktop.recordingStartDelay = 0.5
    h.desktop.recordingStopDelay = 0.3
    var recordReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent record /tmp/starting.mov") { recordReply = $0 }
    h.wait(0.1)
    #expect(recordReply == nil)
    #expect(h.desktop.startingRecordings[w] == "/tmp/starting.mov")
    #expect(h.desktop.server.isRecording(w))
    #expect(h.desktop.server.hasActiveRecordings)

    var doneReply: [[String: Any]]?
    h.engine.run("agent @a done") { doneReply = $0 }
    h.settle()
    #expect(doneReply == nil)

    let rejectedWhileClosing = h.reply(to: "[id=\(w)] agent click 10 10")
    #expect(rejectedWhileClosing[0]["success"] as? Bool == false)
    #expect((rejectedWhileClosing[0]["error"] as? String)?.contains("closing") == true)
    let rejectedLaunch = h.reply(to: "agent @a launch Notes")
    #expect(rejectedLaunch[0]["success"] as? Bool == false)
    #expect((rejectedLaunch[0]["error"] as? String)?.contains("agent done") == true)

    h.wait(0.15)
    #expect(doneReply == nil)

    h.wait(0.2)
    #expect(doneReply?[0]["success"] as? Bool == true)
    #expect(recordReply?[0]["success"] as? Bool == false)
    #expect(h.desktop.recording.isEmpty)
    #expect(h.desktop.startingRecordings.isEmpty)
    #expect(!h.desktop.server.hasActiveRecordings)
    #expect(h.desktop.apps[pid] == nil)

    h.wait(WindowManager.agentDisplayIdleTeardownDelay + 0.1)
    #expect(h.desktop.agentDisplay == nil)

    let pid2 = Int32(try #require(h.reply(to: "agent @b launch Notes")[0]["pid"] as? Int))
    let w2 = h.desktop.open(pid2, "notes", inBackground: true)
    h.wait(0.5)
    h.desktop.recordingStartDelay = 0.5
    h.desktop.recordingStopDelay = 0.25
    h.desktop.recordingStopErrors[w2] = "disk full"

    var recordReply2: [[String: Any]]?
    h.engine.run("[id=\(w2)] agent record /tmp/fail.mov") { recordReply2 = $0 }
    h.wait(0.1)

    var doneReply2: [[String: Any]]?
    h.engine.run("agent @b done") { doneReply2 = $0 }
    h.wait(0.1)
    #expect(doneReply2 == nil)
    h.wait(0.2)
    #expect(doneReply2?[0]["success"] as? Bool == false)
    #expect((doneReply2?[0]["error"] as? String)?.contains("disk full") == true)
    #expect(recordReply2?[0]["success"] as? Bool == false)
    #expect(h.desktop.recording.isEmpty)
    #expect(h.desktop.startingRecordings.isEmpty)
    #expect(h.desktop.apps[pid2] == nil)
    h.expectSound()
}

@Test func doneDropsQueuedRecordingBarrierBehindActiveCommand() throws {
    let h = Harness(config: plain)
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent @a launch Calculator")[0]["pid"] as? Int))
    let w = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)

    var chainReply: [[String: Any]]?
    h.engine.run("[id=\(w)] agent shot /tmp/first.png; [id=\(w)] agent record /tmp/queued.mov") {
        chainReply = $0
    }
    h.wait(0.02)
    #expect(chainReply == nil)
    #expect(h.desktop.recording.isEmpty)
    #expect(h.desktop.startingRecordings.isEmpty)

    #expect(h.run("agent @a done"))
    h.wait(0.5)
    #expect(chainReply?[1]["success"] as? Bool == false)
    #expect((chainReply?[1]["error"] as? String)?.contains("agent done") == true)
    #expect(h.desktop.recording.isEmpty)
    #expect(h.desktop.startingRecordings.isEmpty)
    #expect(!h.desktop.server.hasActiveRecordings)
    h.expectSound()
}

@Test func doneCancelsQueuedClicksOnSecondWindowOfSameAppAtomicallyWithoutTouchingOtherSlot() throws {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let wA = h.desktop.open(zen, "win-a")
    let wB = h.desktop.open(zen, "win-b")
    let wC = h.desktop.open(zen, "win-c")
    let t = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()
    h.desktop.click(t)
    h.wait(0.5)

    #expect(h.run("[id=\(wA)] agent @a borrow"))
    #expect(h.run("[id=\(wB)] agent @a borrow"))
    #expect(h.run("[id=\(wC)] agent @b borrow"))
    #expect(h.run("[id=\(wA)] agent record /tmp/wa.mov"))

    var replyA: [[String: Any]]?
    var replyB: [[String: Any]]?
    var replyC: [[String: Any]]?
    h.engine.run("[id=\(wA)] agent click 200 160") { replyA = $0 }
    h.engine.run("[id=\(wB)] agent click 120 80") { replyB = $0 }
    h.engine.run("[id=\(wC)] agent click 50 50") { replyC = $0 }
    h.wait(0.05)
    #expect(replyA == nil)
    #expect(replyB == nil)
    #expect(replyC == nil)

    let beforeDone = h.desktop.posted.count
    #expect(h.run("agent @a done"))
    h.wait(0.4)

    let postedAfterDone = Array(h.desktop.posted.dropFirst(beforeDone))
    #expect(replyA?[0]["success"] as? Bool == false)
    #expect(replyB?[0]["success"] as? Bool == false)
    #expect(replyC?[0]["success"] as? Bool == true)
    #expect(!postedAfterDone.contains { $0.window == wB })
    #expect(postedAfterDone.contains { $0.window == wC && $0.input == .click(CGPoint(x: 50, y: 50), right: false, count: 1) })
    h.expectSound()
}

@Test func doneCancelsInFlightAgentLaunchAndHandoverWithoutTerminatingPreExistingApp() throws {
    let h = Harness(config: plain)
    let zen = h.desktop.launch("Zen")
    let _ = h.desktop.open(zen, "user-zen")
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    var pendingFinish: ((Int32?, String?) -> Void)?
    h.engine.launch = { _, _, done in pendingFinish = done }

    var launchReply: [[String: Any]]?
    h.engine.run("agent @a launch Calculator") { launchReply = $0 }
    h.settle()
    #expect(launchReply == nil)

    #expect(h.run("agent @a done"))
    let latePID = h.desktop.launch("Calculator")
    pendingFinish?(latePID, nil)
    h.wait(0.2)

    #expect(launchReply?[0]["success"] as? Bool == false)
    #expect(launchReply?[0]["error"] as? String == "agent launch was cancelled by agent done")
    #expect(h.wm.agents[latePID] == nil)
    #expect(h.desktop.terminatedPIDs.contains(latePID))
    #expect(h.desktop.apps[latePID] == nil)

    pendingFinish = nil
    var preExistingCancelReply: [[String: Any]]?
    h.engine.run("agent @a launch Zen") { preExistingCancelReply = $0 }
    h.settle()
    #expect(h.run("agent @a done"))
    pendingFinish?(zen, nil)
    h.wait(0.2)

    #expect(preExistingCancelReply?[0]["success"] as? Bool == false)
    #expect(preExistingCancelReply?[0]["error"] as? String == "agent launch was cancelled by agent done")
    #expect(h.wm.agents[zen] == nil)
    #expect(!h.desktop.terminatedPIDs.contains(zen))
    #expect(h.desktop.apps[zen] != nil)

    h.engine.launch = { _, _, done in done(zen, nil) }
    let directExistingReply = h.reply(to: "agent @a launch Zen")
    #expect(directExistingReply[0]["success"] as? Bool == false)
    #expect((directExistingReply[0]["error"] as? String)?.contains("already running") == true)
    #expect(h.wm.agents[zen] == nil)
    #expect(h.desktop.apps[zen] != nil)

    var handoverPID: Int32 = 0
    h.engine.launch = { [unowned h] _, _, done in
        handoverPID = h.desktop.launch("Zen")
        done(handoverPID, nil)
    }
    var handoverLaunchReply: [[String: Any]]?
    h.engine.run("agent @b launch Zen") { handoverLaunchReply = $0 }
    h.wait(0.5)
    #expect(handoverLaunchReply == nil)
    #expect(h.wm.agents[handoverPID]?.slot == "b")

    #expect(h.run("agent @b done"))
    h.wait(2.5)
    #expect(handoverLaunchReply?[0]["success"] as? Bool == false)
    #expect(handoverLaunchReply?[0]["error"] as? String == "agent launch was cancelled by agent done")
    #expect(h.wm.agents[handoverPID] == nil)
    #expect(h.desktop.apps[handoverPID] == nil)
    h.expectSound()
}

@Test func doneEscalatesToSigtermForStubbornLaunchedAppWhileKillClientStaysPolite() throws {
    let h = Harness(config: plain)
    let editor = h.desktop.launch("Editor")
    let editorWindow = h.desktop.open(editor, "doc")
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    h.desktop.refusesTerminatePIDs.insert(editor)
    #expect(h.run("[id=\(editorWindow)] kill client"))
    h.wait(1.2)
    #expect(h.desktop.terminatedPIDs == [editor])
    #expect(h.desktop.signaledTermPIDs.isEmpty)
    #expect(h.desktop.apps[editor] != nil)

    let pidSigterm = Int32(try #require(h.reply(to: "agent @a launch Calculator")[0]["pid"] as? Int))
    let _ = h.desktop.open(pidSigterm, "calc", inBackground: true)
    h.wait(0.5)
    h.desktop.refusesTerminatePIDs.insert(pidSigterm)

    var replySigterm: [[String: Any]]?
    h.engine.run("agent @a done") { replySigterm = $0 }
    h.wait(0.4)
    #expect(replySigterm == nil)
    #expect(h.desktop.terminatedPIDs.contains(pidSigterm))
    #expect(!h.desktop.signaledTermPIDs.contains(pidSigterm))

    h.wait(0.4)
    #expect(replySigterm?[0]["success"] as? Bool == true)
    #expect(h.desktop.signaledTermPIDs == [pidSigterm])
    #expect(h.desktop.apps[pidSigterm] == nil)
    #expect(h.wm.agents[pidSigterm] == nil)

    let pidStubborn = Int32(try #require(h.reply(to: "agent @b launch Notes")[0]["pid"] as? Int))
    let _ = h.desktop.open(pidStubborn, "notes", inBackground: true)
    h.wait(0.5)
    h.desktop.refusesTerminatePIDs.insert(pidStubborn)
    h.desktop.refusesSigtermPIDs.insert(pidStubborn)

    var replyStubborn: [[String: Any]]?
    h.engine.run("agent @b done") { replyStubborn = $0 }
    h.wait(0.8)
    #expect(replyStubborn == nil)
    h.wait(0.4)
    #expect(replyStubborn?[0]["success"] as? Bool == false)
    #expect((replyStubborn?[0]["error"] as? String)?.contains("\(pidStubborn)") == true)
    #expect(h.wm.agents[pidStubborn] != nil)
    #expect(h.desktop.apps[pidStubborn] != nil)
    h.expectSound()
}

@Test func closedButKeptWindowInSpacesModeDoesNotHoldVirtualDisplayAndHeartbeatTearsDownLate() throws {
    let delay = WindowManager.agentDisplayIdleTeardownDelay
    let h = Harness(config: plain)
    h.desktop.supportsAgentDisplay = true
    let zen = h.desktop.launch("Zen")
    let ghost = h.desktop.open(zen, "ghost")
    let _ = h.desktop.open(h.desktop.launch("Ghostty"), "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let _ = h.desktop.open(pid, "calc", inBackground: true)
    h.wait(0.5)
    let ad = try #require(h.desktop.agentDisplay)

    h.desktop.setWindowSpace(ghost, ad.spaceID)
    h.desktop.orderOut(ghost)
    h.wait(0.5)
    #expect(h.wm.records[ghost]?.stage == .dormant)
    #expect(h.desktop.space(of: ghost) == ad.spaceID)

    #expect(h.run("agent done"))
    h.wait(delay + 0.2)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayReleaseCount == 1)

    let pid2 = Int32(try #require(h.reply(to: "agent launch Notes")[0]["pid"] as? Int))
    let _ = h.desktop.open(pid2, "notes", inBackground: true)
    h.wait(0.5)
    let ad2 = try #require(h.desktop.agentDisplay)
    let popup = h.desktop.open(zen, "popup", frame: CGRect(x: ad2.frame.minX + 40, y: ad2.frame.minY + 40, width: 200, height: 120), inBackground: true) {
        $0.level = 101
        $0.isDocument = false
        $0.canBecomeKey = false
        $0.space = ad2.spaceID
    }
    h.wait(0.5)
    #expect(h.run("agent done"))

    h.wait(delay + WindowManager.heartbeatInterval)
    #expect(h.desktop.agentDisplay != nil)
    #expect(h.desktop.agentDisplayReleaseCount == 1)

    h.desktop.setWindowOrderedIn(popup, false)
    h.wait(WindowManager.heartbeatInterval + delay + 1.0)
    #expect(h.desktop.agentDisplay == nil)
    #expect(h.desktop.agentDisplayReleaseCount == 2)
    #expect(h.input.allowedPointerRects.isEmpty)
    h.expectSound()
}

@Test func evacuateAgentDisplayWaitsForPendingVirtualDisplayRestoreUpToTimeout() throws {
    let settled = Harness(config: plain)
    settled.desktop.supportsAgentDisplay = true
    settled.desktop.agentDisplayRestoreDelay = 0.25
    let _ = settled.desktop.open(settled.desktop.launch("Ghostty"), "t")
    settled.start()

    let pid = Int32(try #require(settled.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let _ = settled.desktop.open(pid, "calc", inBackground: true)
    settled.wait(0.5)

    let beforeSettledStop = settled.scheduler.now
    settled.wm.stop()
    let settledElapsed = settled.scheduler.now - beforeSettledStop
    #expect(settledElapsed >= 0.25)
    #expect(settledElapsed < WindowManager.agentDisplayRestoreWaitTimeout)
    #expect(!settled.desktop.hasPendingVirtualDisplayRestore)
    #expect(settled.desktop.agentDisplay == nil)

    let timedOut = Harness(config: plain)
    timedOut.desktop.supportsAgentDisplay = true
    timedOut.desktop.agentDisplayRestoreDelay = .infinity
    let _ = timedOut.desktop.open(timedOut.desktop.launch("Ghostty"), "t")
    timedOut.start()

    let pid2 = Int32(try #require(timedOut.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let _ = timedOut.desktop.open(pid2, "calc", inBackground: true)
    timedOut.wait(0.5)

    let beforeTimedOutStop = timedOut.scheduler.now
    timedOut.wm.stop()
    let timedOutElapsed = timedOut.scheduler.now - beforeTimedOutStop
    #expect(abs(timedOutElapsed - WindowManager.agentDisplayRestoreWaitTimeout) < 1e-6)
    #expect(timedOut.desktop.hasPendingVirtualDisplayRestore)
    #expect(timedOut.desktop.agentDisplay == nil)

    let idle = Harness(config: plain)
    idle.desktop.supportsAgentDisplay = true
    idle.desktop.agentDisplayRestoreDelay = .infinity
    let _ = idle.desktop.open(idle.desktop.launch("Ghostty"), "t")
    idle.start()

    let pid3 = Int32(try #require(idle.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let _ = idle.desktop.open(pid3, "calc", inBackground: true)
    idle.wait(0.5)
    #expect(idle.run("agent done"))
    let beforeIdleTeardown = idle.scheduler.now
    idle.wait(WindowManager.agentDisplayIdleTeardownDelay)
    #expect(idle.desktop.agentDisplay == nil)
    #expect(idle.desktop.hasPendingVirtualDisplayRestore)
    #expect(abs((idle.scheduler.now - beforeIdleTeardown) - WindowManager.agentDisplayIdleTeardownDelay) < 1e-6)
}

@Test func newAgentWindowsAndStrayPopupsMoveToVirtualDisplayImmediatelyWithoutSpaces() throws {
    let h = Harness(config: plain)
    h.desktop.capabilities = noSpaceCapabilities
    h.desktop.supportsAgentDisplay = true
    let terminal = h.desktop.launch("Ghostty")
    let t = h.desktop.open(terminal, "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let ad = try #require(h.desktop.agentDisplay)
    let originalFloat = CGRect(x: 210, y: 140, width: 260, height: 340)

    h.desktop.accessibility.answerDelay = 0.2
    let w = h.desktop.open(pid, "calc", frame: originalFloat, inBackground: true) { $0.resizable = false }
    h.wait(0.05)
    #expect(h.wm.records[w]?.stage == .describing)
    #expect(h.wm.hiddenAgentFrames[w] == originalFloat)
    #expect(h.wm.inFlightAgentStrayMoves[w] != nil)
    h.wait(0.25)
    #expect(h.wm.records[w]?.stage == .managed)
    #expect(h.wm.hiddenAgentFrames[w] == nil)
    #expect(ad.frame.contains(h.desktop.frame(of: w)))
    #expect(h.tree.focused === h.con(t))
    #expect(h.desktop.keyWindow == t)

    h.desktop.accessibility.answerDelay = 0
    let popupFrame = CGRect(x: 320, y: 180, width: 150, height: 110)
    let p = h.desktop.open(pid, frame: popupFrame, inBackground: true) {
        $0.level = 101
        $0.isDocument = false
    }
    h.wait(0.2)
    #expect(ad.frame.contains(h.desktop.frame(of: p)))
    #expect(listed(h, p) == (nil, false))

    #expect(h.run("workspace agent"))
    h.wait(0.5)
    #expect(h.desktop.frame(of: w) == originalFloat)
    #expect(h.desktop.frame(of: p) == popupFrame)
    #expect(listed(h, p) == (nil, true))

    #expect(h.run("workspace 1"))
    h.wait(0.5)
    #expect(ad.frame.contains(h.desktop.frame(of: w)))
    #expect(ad.frame.contains(h.desktop.frame(of: p)))
    #expect(listed(h, p) == (nil, false))

    h.wm.stop()
    #expect(h.desktop.frame(of: p) == popupFrame)
}

@Test func strayAgentWindowsCornerParkAndRestoreWithoutVirtualDisplayOrSpaces() throws {
    let h = Harness(config: plain)
    h.desktop.capabilities = noSpaceCapabilities
    h.desktop.supportsAgentDisplay = false
    let terminal = h.desktop.launch("Ghostty")
    let t = h.desktop.open(terminal, "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let originalFloat = CGRect(x: 180, y: 120, width: 280, height: 320)
    let w = h.desktop.open(pid, "calc", frame: originalFloat, inBackground: true) { $0.resizable = false }
    h.wait(0.5)
    #expect(h.wm.cornerParked.contains(w))
    #expect(h.tree.focused === h.con(t))

    let popupFrame = CGRect(x: 300, y: 200, width: 134, height: 98)
    let p = h.desktop.open(pid, frame: popupFrame, inBackground: true) {
        $0.level = 101
        $0.isDocument = false
    }
    let stuck = h.desktop.open(pid, frame: CGRect(x: 420, y: 240, width: 140, height: 90), inBackground: true) {
        $0.level = 101
        $0.isDocument = false
        $0.movable = false
    }
    h.wait(0.5)
    #expect(h.desktop.frame(of: p).origin == CGPoint(x: 1439, y: 899))
    #expect(listed(h, p) == (nil, false))
    #expect(listed(h, stuck) == (nil, true))

    h.desktop.clearLog()
    h.wm.sync()
    h.wait(0.2)
    #expect(!h.desktop.log.contains { $0.hasPrefix("frame \(stuck) ") })

    #expect(h.run("workspace agent"))
    h.wait(0.5)
    #expect(h.desktop.frame(of: w) == originalFloat)
    #expect(h.desktop.frame(of: p) == popupFrame)
    #expect(listed(h, p) == (nil, true))

    #expect(h.run("workspace 1"))
    h.wait(0.5)
    #expect(h.desktop.frame(of: p).origin == CGPoint(x: 1439, y: 899))

    var released = false
    h.wm.release { released = true }
    h.wait(1)
    #expect(released)
    #expect(h.desktop.frame(of: p) == popupFrame)
}

@Test func resolveLaunchAppURLRejectsNonAppTargetsAndAcceptsValidBundles() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("ring-launch-target-\(UUID().uuidString)")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    let validApp = root.appendingPathComponent("Demo.app")
    let contentsDir = validApp.appendingPathComponent("Contents")
    try fm.createDirectory(at: contentsDir, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: contentsDir.appendingPathComponent("Info.plist"))

    let linkedApp = root.appendingPathComponent("Linked.app")
    try fm.createSymbolicLink(at: linkedApp, withDestinationURL: validApp)

    let emptyAppDir = root.appendingPathComponent("Fake.app")
    try fm.createDirectory(at: emptyAppDir, withIntermediateDirectories: true)

    let plainFile = root.appendingPathComponent("script")
    try Data("#!/bin/sh\n".utf8).write(to: plainFile)

    let plainDir = root.appendingPathComponent("folder")
    try fm.createDirectory(at: plainDir, withIntermediateDirectories: true)

    let byPath = Ring.resolveLaunchAppURL(validApp.path, searchFolders: [], bundleLookup: { _ in nil })
    #expect(byPath.url?.path == validApp.path)
    #expect(byPath.error == nil)

    let bySymlink = Ring.resolveLaunchAppURL(linkedApp.path, searchFolders: [], bundleLookup: { _ in nil })
    #expect(bySymlink.url?.path == linkedApp.path)
    #expect(bySymlink.error == nil)

    let byFolder = Ring.resolveLaunchAppURL("Demo", searchFolders: [root.path], bundleLookup: { _ in nil })
    #expect(byFolder.url?.path == validApp.path)
    #expect(byFolder.error == nil)

    let byBundleID = Ring.resolveLaunchAppURL("com.example.demo", searchFolders: [], bundleLookup: { _ in validApp })
    #expect(byBundleID.url?.path == validApp.path)
    #expect(byBundleID.error == nil)

    let missing = Ring.resolveLaunchAppURL(root.appendingPathComponent("Missing.app").path, searchFolders: [], bundleLookup: { _ in nil })
    #expect(missing.url == nil)
    #expect(missing.error?.contains("No app at") == true)

    for invalid in [plainFile.path, plainDir.path, emptyAppDir.path, "/usr/bin/true"] {
        let result = Ring.resolveLaunchAppURL(invalid, searchFolders: [], bundleLookup: { _ in nil })
        #expect(result.url == nil, "\(invalid)")
        #expect(result.error?.contains("not a macOS application bundle") == true, "\(invalid)")
    }

    let missingName = Ring.resolveLaunchAppURL("Nowhere", searchFolders: [root.path], bundleLookup: { _ in nil })
    #expect(missingName.url == nil)
    #expect(missingName.error == "No app named \"Nowhere\"")
}


@Test func restoringAgentStrayWhileHideIsInFlightDoesNotStrandOrReParkIt() throws {
    let h = Harness(config: plain)
    h.desktop.capabilities = noSpaceCapabilities
    h.desktop.supportsAgentDisplay = true
    let terminal = h.desktop.launch("Ghostty")
    _ = h.desktop.open(terminal, "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let ad = try #require(h.desktop.agentDisplay)
    let popupFrame = CGRect(x: 300, y: 180, width: 160, height: 110)

    h.desktop.accessibility.answerDelay = 0.2
    let p = h.desktop.open(pid, frame: popupFrame, inBackground: true) {
        $0.level = 101
        $0.isDocument = false
    }
    h.wait(0.05)
    #expect(h.wm.inFlightAgentStrayMoves[p] != nil)

    #expect(h.run("workspace agent"))
    h.wait(0.3)
    #expect(h.wm.inFlightAgentStrayMoves[p] == nil)
    #expect(!h.wm.parkedAgentStrays.contains(p))
    #expect(h.desktop.frame(of: p) == popupFrame)

    h.desktop.accessibility.answerDelay = 0
    #expect(h.run("workspace 1"))
    h.wait(0.2)
    #expect(ad.frame.contains(h.desktop.frame(of: p)))

    h.desktop.close(p)
    h.wm.scheduleCommit()
    h.wait(0.1)
    #expect(!h.wm.parkedAgentStrays.contains(p))
    #expect(h.wm.hiddenAgentFrames[p] == nil)
    #expect(!h.wm.unmovableAgentStrays.contains(p))
    #expect(h.wm.inFlightAgentStrayMoves[p] == nil)
}

@Test func parkedAgentStrayReturnedToPhysicalScreenIsReHiddenWithoutSpaces() throws {
    let h = Harness(config: plain)
    h.desktop.capabilities = noSpaceCapabilities
    h.desktop.supportsAgentDisplay = false
    let terminal = h.desktop.launch("Ghostty")
    _ = h.desktop.open(terminal, "t")
    h.start()

    let pid = Int32(try #require(h.reply(to: "agent launch Calculator")[0]["pid"] as? Int))
    let popupFrame = CGRect(x: 320, y: 180, width: 150, height: 110)
    let p = h.desktop.open(pid, frame: popupFrame, inBackground: true) {
        $0.level = 101
        $0.isDocument = false
    }
    h.wait(0.2)
    #expect(h.wm.parkedAgentStrays.contains(p))
    #expect(h.desktop.frame(of: p).minX >= 1432 && h.desktop.frame(of: p).minY >= 892)

    h.desktop.setFrame(p, popupFrame)
    h.wm.scheduleCommit()
    h.wait(0.2)
    #expect(h.wm.parkedAgentStrays.contains(p))
    #expect(h.desktop.frame(of: p).minX >= 1432 && h.desktop.frame(of: p).minY >= 892)
}
