import CoreGraphics
import Darwin
@testable import RingInput
import Testing

private let mod: Modifiers = .command
private let cmd: CGEventFlags = .maskCommand
private let p1 = CGPoint(x: 10, y: 20)
private let p2 = CGPoint(x: 30, y: 40)
private let p3 = CGPoint(x: 50, y: 60)
private let p4 = CGPoint(x: 70, y: 80)

private func bind(_ keyCode: CGKeyCode, _ modifiers: Modifiers = mod, _ flags: KeyBinding.Flags = [], id: Int) -> KeyBinding {
    KeyBinding(keyCode: keyCode, modifiers: modifiers, flags: flags, id: BindingID(id))
}

@Suite struct InputTapKeyTests {
    let manual = ManualEnvironment()
    let recorder = Recorder()

    @Test func boundKeyIsSwallowedAndDeliveredLaterOnTheMainQueue() {
        let tap = makeTap(manual, recorder)
        let focus = bind(Code.l, id: 1)
        tap.setBindings(BindingSet(keys: [focus]))
        #expect(tap.press(Code.l, cmd))
        // Decided synchronously, delivered only once the callback returned.
        #expect(recorder.events.isEmpty)
        #expect(manual.pendingAsync == 1)
        manual.runQueue()
        #expect(recorder.take() == [.keyBinding(focus)])
        #expect(tap.repeatKey(Code.l, cmd))
        #expect(tap.release(Code.l, cmd))
        manual.runQueue()
        #expect(recorder.take() == [.keyBinding(focus)])
    }

    @Test func unboundKeysPassAndDeliverNothing() {
        let tap = makeTap(manual, recorder)
        tap.setBindings(BindingSet(keys: [bind(Code.l, id: 1)]))
        #expect(!tap.press(Code.k, cmd))
        #expect(!tap.repeatKey(Code.k, cmd))
        #expect(!tap.release(Code.k, cmd))
        #expect(!tap.press(Code.l))
        #expect(!tap.release(Code.l))
        manual.runQueue()
        #expect(recorder.events.isEmpty)
    }

    @Test func ignoredFlagBitsOnArrowAndFunctionKeys() {
        let tap = makeTap(manual, recorder)
        let left = bind(Code.left, .control, id: 1)
        let f5 = bind(Code.f5, .option, id: 2)
        tap.setBindings(BindingSet(keys: [left, f5]))
        // Arrow keys arrive with the numeric-pad and fn bits set, function keys with fn; Caps Lock may be on.
        #expect(tap.press(Code.left, [.maskControl, .maskNumericPad, .maskSecondaryFn]))
        #expect(tap.release(Code.left, [.maskControl, .maskNumericPad, .maskSecondaryFn]))
        #expect(tap.press(Code.f5, [.maskAlternate, .maskSecondaryFn, .maskAlphaShift]))
        #expect(tap.release(Code.f5, [.maskAlternate, .maskSecondaryFn, .maskAlphaShift]))
        // Device bits that say which side's key is down do not matter either.
        #expect(tap.press(Code.left, [.maskControl, CGEventFlags(rawValue: 0x2000)]))
        manual.runQueue()
        #expect(recorder.take() == [.keyBinding(left), .keyBinding(f5), .keyBinding(left)])
    }

    @Test func releaseBindingThroughEvents() {
        let tap = makeTap(manual, recorder)
        let shot = bind(Code.x, mod, .onRelease, id: 1)
        let focus = bind(Code.j, id: 2)
        tap.setBindings(BindingSet(keys: [shot, focus]))
        #expect(tap.press(Code.x, cmd))
        manual.runQueue()
        #expect(recorder.take().isEmpty)
        // Command comes up before x.
        #expect(tap.release(Code.x))
        manual.runQueue()
        #expect(recorder.take() == [.keyBinding(shot)])

        // Interrupted by another bound key, the modifier let go first no longer counts.
        tap.press(Code.x, cmd)
        tap.press(Code.j, cmd)
        tap.release(Code.j, cmd)
        #expect(tap.release(Code.x))
        manual.runQueue()
        #expect(recorder.take() == [.keyBinding(focus)])
    }

    @Test func modeSwitchOnKeyDownDoesNotLeakTheKeyUp() {
        let tap = makeTap(manual, recorder)
        let enterResize = bind(Code.r, id: 1)
        tap.setBindings(BindingSet(keys: [enterResize]))
        tap.onEvent = { event in
            recorder.events.append(event)
            // The owner runs the command on the main queue and switches mode.
            if event == .keyBinding(enterResize) { tap.setBindings(BindingSet(keys: [bind(Code.escape, [], id: 2)])) }
        }
        #expect(tap.press(Code.r, cmd))
        manual.runQueue()
        #expect(tap.bindings.keys.map(\.id) == [BindingID(2)])
        #expect(tap.swallowedKeys == [Code.r])
        #expect(tap.repeatKey(Code.r, cmd))
        #expect(tap.release(Code.r, cmd))
        #expect(tap.swallowedKeys.isEmpty)
        manual.runQueue()
        #expect(recorder.take() == [.keyBinding(enterResize)])
    }

    @Test func suspensionKeepsTheTapButMatchesNothing() {
        let tap = makeTap(manual, recorder)
        let focus = bind(Code.l, id: 1)
        tap.setBindings(BindingSet(keys: [focus]))
        tap.press(Code.l, cmd)
        tap.isSuspended = true
        #expect(tap.isSuspended)
        // The key taken before suspension is finished off.
        #expect(tap.release(Code.l, cmd))
        #expect(!tap.press(Code.l, cmd))
        #expect(!tap.release(Code.l, cmd))
        tap.isSuspended = false
        #expect(tap.press(Code.l, cmd))
        manual.runQueue()
        #expect(recorder.take() == [.keyBinding(focus), .keyBinding(focus)])
    }

    @Test func deliveriesKeepTheirOrderAndShareOneQueueHop() {
        let tap = makeTap(manual, recorder)
        let a = bind(Code.a, id: 1)
        let s = bind(Code.s, id: 2)
        tap.setBindings(BindingSet(keys: [a, s]))
        tap.press(Code.a, cmd)
        tap.press(Code.s, cmd)
        tap.repeatKey(Code.s, cmd)
        #expect(manual.pendingAsync == 1)
        manual.runQueue()
        #expect(recorder.take() == [.keyBinding(a), .keyBinding(s), .keyBinding(s)])
    }

    @Test func eventsThisProcessPostedPassUntouched() {
        let tap = makeTap(manual, recorder)
        tap.setBindings(BindingSet(keys: [bind(Code.l, id: 1)]))
        tap.dragModifier = mod
        tap.shouldBeginDrag = { _, _ in true }
        let ownKey = CGEvent(keyboardEventSource: nil, virtualKey: Code.l, keyDown: true)!
        ownKey.flags = cmd
        #expect(ownKey.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()))
        #expect(!tap.feed(ownKey))
        let ownClick = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p1, mouseButton: .left)!
        ownClick.flags = cmd
        #expect(!tap.feed(ownClick))
        manual.runQueue()
        #expect(recorder.events.isEmpty)
        #expect(tap.activity == UserActivity())
        #expect(tap.swallowedKeys.isEmpty)
        #expect(tap.activeDrag == nil)
    }

    @Test func noOwnerMeansNothingIsDeliveredButDecisionsStand() {
        let tap = InputTap(mode: .active, environment: manual.environment)
        tap.setBindings(BindingSet(keys: [bind(Code.l, id: 1)]))
        #expect(tap.press(Code.l, cmd))
        manual.runQueue()
        #expect(tap.release(Code.l, cmd))
    }
}

@Suite struct InputTapMouseTests {
    let manual = ManualEnvironment()
    let recorder = Recorder()

    @Test func everyPressIsReportedWithItsOutcome() {
        let tap = makeTap(manual, recorder)
        var asked: [(Int, CGPoint, Modifiers)] = []
        tap.shouldSwallowMouseDown = { button, location, modifiers in
            asked.append((button, location, modifiers))
            return button == 8
        }
        #expect(!tap.feed(Synth.mouse(.leftMouseDown, at: p1, flags: .maskAlternate, quartzButton: 0, clickCount: 2)))
        #expect(!tap.feed(Synth.mouse(.rightMouseDown, at: p2, quartzButton: 1)))
        #expect(!tap.feed(Synth.mouse(.otherMouseDown, at: p3, quartzButton: 2)))
        #expect(tap.feed(Synth.mouse(.otherMouseDown, at: p4, quartzButton: 3)))
        #expect(asked.map { $0.0 } == [1, 3, 2, 8])
        #expect(asked[0].1 == p1)
        #expect(asked[0].2 == .option)
        manual.runQueue()
        #expect(recorder.take() == [
            .mouseDown(MouseDown(button: 1, location: p1, modifiers: .option, clickCount: 2, outcome: .passed)),
            .mouseDown(MouseDown(button: 3, location: p2, modifiers: [], clickCount: 1, outcome: .passed)),
            .mouseDown(MouseDown(button: 2, location: p3, modifiers: [], clickCount: 1, outcome: .passed)),
            .mouseDown(MouseDown(button: 8, location: p4, modifiers: [], clickCount: 1, outcome: .ownerSwallowed)),
        ])
        // The swallowed back button's drags and release stay swallowed; it is not the left button.
        #expect(tap.feed(Synth.mouse(.otherMouseDragged, at: p4, quartzButton: 3)))
        #expect(tap.feed(Synth.mouse(.otherMouseUp, at: p4, quartzButton: 3)))
        #expect(!tap.feed(Synth.mouse(.otherMouseUp, at: p3, quartzButton: 2)))
        manual.runQueue()
        #expect(recorder.take().isEmpty)
    }

    @Test func mouseBindingFiresWithItsRegion() {
        let tap = makeTap(manual, recorder)
        let kill = MouseBinding(button: 2, modifiers: [], flags: [], id: 7)
        let release = MouseBinding(button: 3, modifiers: mod, flags: [.onRelease, .wholeWindow], id: 8)
        tap.setBindings(BindingSet(mouse: [kill, release]))
        tap.pointerRegion = { $0 == p1 ? .titlebar : .content }
        #expect(tap.feed(Synth.mouse(.otherMouseDown, at: p1, quartzButton: 2)))
        #expect(tap.feed(Synth.mouse(.otherMouseUp, at: p1, quartzButton: 2)))
        #expect(!tap.feed(Synth.mouse(.otherMouseDown, at: p2, quartzButton: 2)))
        #expect(!tap.feed(Synth.mouse(.otherMouseUp, at: p2, quartzButton: 2)))
        #expect(tap.feed(Synth.mouse(.rightMouseDown, at: p2, flags: cmd, quartzButton: 1)))
        #expect(tap.feed(Synth.mouse(.rightMouseUp, at: p3, quartzButton: 1)))
        manual.runQueue()
        #expect(recorder.take() == [
            .mouseDown(MouseDown(button: 2, location: p1, modifiers: [], clickCount: 1,
                                 outcome: .binding(fired: kill, region: .titlebar))),
            .mouseBinding(kill, location: p1, region: .titlebar),
            .mouseDown(MouseDown(button: 2, location: p2, modifiers: [], clickCount: 1, outcome: .passed)),
            .mouseDown(MouseDown(button: 3, location: p2, modifiers: mod, clickCount: 1,
                                 outcome: .binding(fired: nil, region: .content))),
            .mouseBinding(release, location: p3, region: .content),
        ])
    }

    @Test func dragSessionIsClaimedSwallowedAndCoalesced() {
        let tap = makeTap(manual, recorder)
        tap.dragModifier = mod
        #expect(tap.dragModifier == mod)
        var claims: [(DragButton, CGPoint)] = []
        tap.shouldBeginDrag = { button, location in
            claims.append((button, location))
            return true
        }
        #expect(tap.feed(Synth.mouse(.leftMouseDown, at: p1, flags: cmd)))
        #expect(claims.count == 1)
        #expect(claims[0].0 == .left)
        #expect(claims[0].1 == p1)
        #expect(tap.activeDrag == .left)
        for x in stride(from: 11.0, through: 15.0, by: 1) {
            #expect(tap.feed(Synth.mouse(.leftMouseDragged, at: CGPoint(x: x, y: 20), flags: cmd)))
        }
        // Five drags, one pending move carrying the newest location.
        manual.runQueue()
        #expect(recorder.take() == [
            .mouseDown(MouseDown(button: 1, location: p1, modifiers: mod, clickCount: 1, outcome: .dragBegan(.left))),
            .dragBegan(.left, location: p1),
            .dragMoved(.left, location: CGPoint(x: 15, y: 20)),
        ])
        tap.feed(Synth.mouse(.leftMouseDragged, at: p2))
        tap.feed(Synth.mouse(.leftMouseDragged, at: p3))
        #expect(tap.feed(Synth.mouse(.leftMouseUp, at: p3)))
        #expect(tap.activeDrag == nil)
        manual.runQueue()
        #expect(recorder.take() == [
            .dragMoved(.left, location: p3),
            .dragEnded(.left, location: p3),
            .leftMouseUp(location: p3),
        ])
        // After the drag, plain drags pass again.
        #expect(!tap.feed(Synth.mouse(.leftMouseDragged, at: p4)))
    }

    @Test func movesAreNeverMergedAcrossDragSessions() {
        let tap = makeTap(manual, recorder)
        tap.dragModifier = mod
        tap.shouldBeginDrag = { _, _ in true }
        tap.feed(Synth.mouse(.rightMouseDown, at: p1, flags: cmd, quartzButton: 1))
        tap.feed(Synth.mouse(.rightMouseDragged, at: p2, quartzButton: 1))
        tap.feed(Synth.mouse(.rightMouseUp, at: p2, quartzButton: 1))
        tap.feed(Synth.mouse(.rightMouseDown, at: p3, flags: cmd, quartzButton: 1))
        tap.feed(Synth.mouse(.rightMouseDragged, at: p4, quartzButton: 1))
        manual.runQueue()
        let drags = recorder.take().filter { if case .mouseDown = $0 { false } else { true } }
        #expect(drags == [
            .dragBegan(.right, location: p1), .dragMoved(.right, location: p2), .dragEnded(.right, location: p2),
            .dragBegan(.right, location: p3), .dragMoved(.right, location: p4),
        ])
    }

    @Test func unclaimedModifierPressPassesAndLeftUpIsAlwaysReported() {
        let tap = makeTap(manual, recorder)
        tap.dragModifier = mod
        tap.shouldBeginDrag = { _, _ in false }
        #expect(!tap.feed(Synth.mouse(.leftMouseDown, at: p1, flags: cmd)))
        #expect(!tap.feed(Synth.mouse(.leftMouseDragged, at: p2, flags: cmd)))
        #expect(!tap.feed(Synth.mouse(.leftMouseUp, at: p2)))
        manual.runQueue()
        #expect(recorder.take() == [
            .mouseDown(MouseDown(button: 1, location: p1, modifiers: mod, clickCount: 1, outcome: .passed)),
            .leftMouseUp(location: p2),
        ])
    }

    @Test func cancelledDragReportsNoEnd() {
        let tap = makeTap(manual, recorder)
        tap.dragModifier = mod
        tap.shouldBeginDrag = { _, _ in true }
        tap.feed(Synth.mouse(.leftMouseDown, at: p1, flags: cmd))
        tap.cancelDrag()
        #expect(tap.feed(Synth.mouse(.leftMouseDragged, at: p2)))
        #expect(tap.feed(Synth.mouse(.leftMouseUp, at: p2)))
        manual.runQueue()
        let events = recorder.take()
        #expect(events.last == .leftMouseUp(location: p2))
        #expect(!events.contains { if case .dragEnded = $0 { true } else { false } })
    }

    @Test func scrollBindingsFirePerNotchAndOwnerScrollIsReported() {
        let tap = makeTap(manual, recorder)
        let next = MouseBinding(button: 5, modifiers: mod, flags: .wholeWindow, id: 3)
        tap.setBindings(BindingSet(mouse: [next]))
        tap.pointerRegion = { _ in .content }
        tap.shouldSwallowMouseDown = { button, _, modifiers in button == 4 && modifiers == .control }
        #expect(tap.feed(Synth.wheel(vertical: -1, at: p1, flags: cmd)))
        #expect(!tap.feed(Synth.wheel(vertical: -1, at: p1)))
        #expect(tap.feed(Synth.wheel(vertical: 2, at: p2, flags: .maskControl)))
        #expect(!tap.feed(Synth.wheel(vertical: 2, at: p2, flags: .maskAlternate)))
        manual.runQueue()
        #expect(recorder.take() == [
            .mouseBinding(next, location: p1, region: .content),
            .scroll(ScrollStep(button: 4, clicks: 1, location: p2, modifiers: .control)),
        ])

        // A trackpad: 40 points per press unless set.
        tap.scrollPointsPerClick = 20
        #expect(tap.scrollPointsPerClick == 20)
        #expect(tap.feed(Synth.trackpad(vertical: -45, phase: 1, at: p3, flags: cmd)))
        manual.runQueue()
        #expect(recorder.take() == [
            .mouseBinding(next, location: p3, region: .content), .mouseBinding(next, location: p3, region: .content),
        ])
    }

    @Test func suspendedTapPassesPressesWithoutAskingTheOwner() {
        let tap = makeTap(manual, recorder)
        tap.dragModifier = mod
        var asked = 0
        tap.shouldBeginDrag = { _, _ in asked += 1; return true }
        tap.shouldSwallowMouseDown = { _, _, _ in asked += 1; return true }
        tap.isSuspended = true
        #expect(!tap.feed(Synth.mouse(.leftMouseDown, at: p1, flags: cmd)))
        #expect(!tap.feed(Synth.mouse(.leftMouseUp, at: p1, flags: cmd)))
        #expect(asked == 0)
        manual.runQueue()
        #expect(recorder.take() == [
            .mouseDown(MouseDown(button: 1, location: p1, modifiers: mod, clickCount: 1, outcome: .passed)),
            .leftMouseUp(location: p1),
        ])
    }

    @Test func lostReleaseIsRecoveredByTheNextPress() {
        let tap = makeTap(manual, recorder)
        tap.dragModifier = mod
        tap.shouldBeginDrag = { _, _ in true }
        tap.feed(Synth.mouse(.leftMouseDown, at: p1, flags: cmd))
        // The up was lost; the next press ends the stale drag before it is matched itself.
        #expect(!tap.feed(Synth.mouse(.leftMouseDown, at: p2)))
        manual.runQueue()
        #expect(recorder.take() == [
            .mouseDown(MouseDown(button: 1, location: p1, modifiers: mod, clickCount: 1, outcome: .dragBegan(.left))),
            .dragBegan(.left, location: p1),
            .dragEnded(.left, location: p2),
            .mouseDown(MouseDown(button: 1, location: p2, modifiers: [], clickCount: 1, outcome: .passed)),
        ])
    }
}

@Suite struct InputTapMoveTests {
    let manual = ManualEnvironment()
    let recorder = Recorder()

    @discardableResult
    private func move(_ tap: InputTap, _ point: CGPoint) -> Bool {
        tap.feed(Synth.mouse(.mouseMoved, at: point))
    }

    @Test func movesAreReportedOnlyWhileEnabled() {
        let tap = makeTap(manual, recorder)
        #expect(!move(tap, p1))
        manual.advance(by: 1)
        #expect(recorder.events.isEmpty)
        #expect(manual.pendingTimers.isEmpty)
    }

    @Test func movesAreThrottledAndCoalescedToTheNewest() {
        let tap = makeTap(manual, recorder)
        tap.reportsMouseMoves = true
        #expect(tap.mouseMoveInterval == 0.05)
        // The first move after a quiet spell goes out at once (one main queue hop).
        #expect(!move(tap, p1))
        manual.advance(by: 0)
        #expect(recorder.take() == [.mouseMoved(location: p1)])
        // Moves inside the interval wait for its end and only the newest is sent.
        manual.advance(by: 0.01)
        #expect(!move(tap, p2))
        manual.advance(by: 0.01)
        #expect(!move(tap, p3))
        #expect(manual.pendingTimers.count == 1)
        manual.advance(by: 0.02)
        #expect(recorder.events.isEmpty)
        manual.advance(by: 0.02)
        #expect(recorder.take() == [.mouseMoved(location: p3)])
        // Long after, immediate again.
        manual.advance(by: 1)
        move(tap, p4)
        manual.advance(by: 0)
        #expect(recorder.take() == [.mouseMoved(location: p4)])
    }

    @Test func intervalIsConfigurable() {
        let tap = makeTap(manual, recorder)
        tap.reportsMouseMoves = true
        tap.mouseMoveInterval = 0.2
        move(tap, p1)
        manual.advance(by: 0)
        move(tap, p2)
        manual.advance(by: 0.15)
        #expect(recorder.take() == [.mouseMoved(location: p1)])
        manual.advance(by: 0.1)
        #expect(recorder.take() == [.mouseMoved(location: p2)])
    }

    @Test func disablingDropsAPendingMove() {
        let tap = makeTap(manual, recorder)
        tap.reportsMouseMoves = true
        move(tap, p1)
        manual.advance(by: 0)
        move(tap, p2)
        tap.reportsMouseMoves = false
        manual.advance(by: 1)
        #expect(recorder.take() == [.mouseMoved(location: p1)])
        // Re-enabled: the stale timer from before does nothing, a new move goes out at once.
        tap.reportsMouseMoves = true
        move(tap, p3)
        manual.advance(by: 0)
        #expect(recorder.take() == [.mouseMoved(location: p3)])
    }

    @Test func moveAlreadyQueuedIsDroppedWhenDisabledBeforeDelivery() {
        let tap = makeTap(manual, recorder)
        tap.reportsMouseMoves = true
        move(tap, p1)
        manual.advance(by: 0)
        manual.advance(by: 1)
        recorder.events.removeAll()
        move(tap, p2)
        // The flush fires and queues the notification; moves are turned off before the queue runs.
        manual.fireDueTimers()
        #expect(manual.pendingAsync == 1)
        tap.reportsMouseMoves = false
        manual.runQueue()
        #expect(recorder.events.isEmpty)
    }
}

@Suite struct InputTapActivityTests {
    let manual = ManualEnvironment()
    let recorder = Recorder()

    @Test func keyAndMouseDownTimesAreRecorded() {
        let tap = makeTap(manual, recorder)
        #expect(tap.activity == UserActivity())
        manual.time = 10
        tap.press(Code.k)
        manual.time = 11
        tap.release(Code.k)
        #expect(tap.activity.lastKeyDown == 10)
        manual.time = 12
        tap.feed(Synth.mouse(.rightMouseDown, at: p1, quartzButton: 1))
        #expect(tap.activity.lastMouseDown == 12)
        #expect(tap.activity.lastInput == 12)
        manual.time = 13
        tap.repeatKey(Code.k)
        #expect(tap.activity.lastKeyDown == 13)
        #expect(tap.userInputHappened(within: 0.5))
        manual.time = 14
        #expect(!tap.userInputHappened(within: 0.5))
        // Suspension does not stop the hints.
        tap.isSuspended = true
        tap.press(Code.k)
        #expect(tap.activity.lastKeyDown == 14)
    }

    @Test func commandTabIsRecognisedWithinTheWindow() {
        let tap = makeTap(manual, recorder)
        manual.time = 20
        tap.press(Code.tab)
        #expect(!tap.commandTabHappened(within: 1))
        tap.press(Code.tab, [.maskCommand, .maskShift])
        #expect(tap.commandTabHappened(within: 1))
        #expect(tap.activity.lastCommandTab == 20)
        manual.time = 20.8
        #expect(tap.commandTabHappened(within: 1))
        manual.time = 21.5
        #expect(!tap.commandTabHappened(within: 1))
        // Option-Tab is not the app switcher.
        tap.press(Code.tab, .maskAlternate)
        #expect(!tap.commandTabHappened(within: 1))
    }

    @Test func activityWindowsAreInclusive() {
        let activity = UserActivity(lastKeyDown: 5, lastMouseDown: 3, lastCommandTab: 4)
        #expect(activity.lastInput == 5)
        #expect(activity.commandTab(within: 1, of: 5))
        #expect(!activity.commandTab(within: 0.99, of: 5))
        #expect(activity.input(within: 0, of: 5))
        #expect(!UserActivity().input(within: 100, of: 5))
        #expect(!UserActivity().commandTab(within: 100, of: 5))
    }
}

@Suite struct InputTapRecoveryTests {
    let manual = ManualEnvironment()
    let recorder = Recorder()

    @Test func disabledTapForgetsWhatIsNoLongerHeld() {
        let tap = makeTap(manual, recorder)
        tap.dragModifier = mod
        tap.shouldBeginDrag = { _, _ in true }
        tap.setBindings(BindingSet(keys: [bind(Code.l, id: 1), bind(Code.j, id: 2)]))
        tap.press(Code.l, cmd)
        tap.press(Code.j, cmd)
        tap.feed(Synth.mouse(.leftMouseDown, at: p1, flags: cmd))
        tap.feed(Synth.mouse(.leftMouseDragged, at: p2, flags: cmd))
        manual.runQueue()
        recorder.events.removeAll()
        // macOS disabled the tap; meanwhile l and the mouse button came up unseen, j is still down.
        manual.keysDown = [Code.j]
        manual.buttonsDown = []
        let disabled = CGEvent(source: nil)!
        #expect(!tap.handle(.tapDisabledByTimeout, disabled))
        #expect(tap.swallowedKeys == [Code.j])
        #expect(tap.swallowedButtons.isEmpty)
        #expect(tap.activeDrag == nil)
        manual.runQueue()
        #expect(recorder.take() == [.dragEnded(.left, location: p2)])
        // The forgotten key's late up, if it ever comes, goes to the app; j is still finished off.
        #expect(!tap.release(Code.l, cmd))
        #expect(tap.release(Code.j, cmd))
    }

    @Test func userInputDisableIsHandledTheSameWay() {
        let tap = makeTap(manual, recorder)
        tap.setBindings(BindingSet(keys: [bind(Code.l, id: 1)]))
        tap.press(Code.l, cmd)
        manual.keysDown = []
        #expect(!tap.handle(.tapDisabledByUserInput, CGEvent(source: nil)!))
        #expect(tap.swallowedKeys.isEmpty)
    }

    @Test func stopEndsTheDragAndForgetsHeldInput() {
        let tap = makeTap(manual, recorder)
        tap.dragModifier = mod
        tap.shouldBeginDrag = { _, _ in true }
        tap.setBindings(BindingSet(keys: [bind(Code.l, id: 1)]))
        tap.reportsMouseMoves = true
        tap.press(Code.l, cmd)
        tap.feed(Synth.mouse(.leftMouseDown, at: p1, flags: cmd))
        tap.feed(Synth.mouse(.leftMouseDragged, at: p3, flags: cmd))
        tap.stop()
        #expect(!tap.isRunning)
        #expect(tap.swallowedKeys.isEmpty)
        #expect(tap.swallowedButtons.isEmpty)
        manual.runQueue()
        #expect(recorder.take().suffix(2) == [.dragMoved(.left, location: p3), .dragEnded(.left, location: p3)])
    }

    @Test func deniedReenableStopsAndClearsHeldInput() {
        let tap = makeTap(manual, recorder)
        tap.dragModifier = mod
        tap.shouldBeginDrag = { _, _ in true }
        tap.shouldReenable = { false }
        tap.setBindings(BindingSet(keys: [bind(Code.l, id: 1)]))
        tap.press(Code.l, cmd)
        tap.feed(Synth.mouse(.leftMouseDown, at: p1, flags: cmd))
        tap.feed(Synth.mouse(.leftMouseDragged, at: p2, flags: cmd))
        manual.runQueue()
        recorder.events.removeAll()
        manual.keysDown = [Code.l]
        manual.buttonsDown = [MouseButton.left]

        let disabled = CGEvent(source: nil)!
        #expect(tap.tap.handle(.tapDisabledByUserInput, disabled)?.takeUnretainedValue() === disabled)
        #expect(tap.swallowedKeys.isEmpty)
        #expect(tap.swallowedButtons.isEmpty)
        #expect(tap.activeDrag == nil)
        manual.runQueue()
        #expect(recorder.take() == [.dragEnded(.left, location: p2)])
    }
}

@Suite struct DecodedEventTests {
    @Test func keysDecode() {
        let down = Synth.key(Code.h, down: true, flags: [.maskShift, .maskAlternate, .maskSecondaryFn])
        #expect(DecodedEvent(type: .keyDown, event: down) == .key(keyCode: Code.h, isDown: true, isRepeat: false,
                                                                  modifiers: [.shift, .option]))
        let repeated = Synth.key(Code.h, down: true, isRepeat: true)
        #expect(DecodedEvent(type: .keyDown, event: repeated) == .key(keyCode: Code.h, isDown: true, isRepeat: true, modifiers: []))
        let up = Synth.key(Code.h, down: false, flags: .maskCommand)
        #expect(DecodedEvent(type: .keyUp, event: up) == .key(keyCode: Code.h, isDown: false, isRepeat: false, modifiers: .command))
    }

    @Test func buttonsDecodeToX11Numbers() {
        #expect(DecodedEvent(type: .leftMouseDown, event: Synth.mouse(.leftMouseDown, at: p1, clickCount: 3))
            == .button(button: 1, isDown: true, location: p1, modifiers: [], clickCount: 3))
        #expect(DecodedEvent(type: .rightMouseUp, event: Synth.mouse(.rightMouseUp, at: p1, quartzButton: 1))
            == .button(button: 3, isDown: false, location: p1, modifiers: [], clickCount: 1))
        #expect(DecodedEvent(type: .otherMouseDown, event: Synth.mouse(.otherMouseDown, at: p1, quartzButton: 2))
            == .button(button: 2, isDown: true, location: p1, modifiers: [], clickCount: 1))
        #expect(DecodedEvent(type: .otherMouseDown, event: Synth.mouse(.otherMouseDown, at: p1, quartzButton: 4))
            == .button(button: 9, isDown: true, location: p1, modifiers: [], clickCount: 1))
        #expect(DecodedEvent(type: .otherMouseDragged, event: Synth.mouse(.otherMouseDragged, at: p2, flags: .maskControl,
                                                                          quartzButton: 3))
            == .dragged(button: 8, location: p2, modifiers: .control))
        #expect(DecodedEvent(type: .mouseMoved, event: Synth.mouse(.mouseMoved, at: p3)) == .moved(location: p3, modifiers: []))
    }

    @Test func wheelAndTrackpadDecode() {
        let wheel = DecodedEvent(type: .scrollWheel, event: Synth.wheel(vertical: -2, horizontal: 1, at: p1, flags: .maskCommand),
                                 timestamp: 7)
        #expect(wheel == .scroll(ScrollSample(location: p1, modifiers: .command, vertical: -2, horizontal: 1, timestamp: 7)))
        let pad = DecodedEvent(type: .scrollWheel, event: Synth.trackpad(vertical: 12, horizontal: -3, phase: 1, at: p2))
        #expect(pad == .scroll(ScrollSample(location: p2, vertical: 12, horizontal: -3, isContinuous: true, phase: .began)))
        let glide = DecodedEvent(type: .scrollWheel, event: Synth.trackpad(vertical: 4, phase: 0, momentum: 2, at: p2))
        guard case .scroll(let sample) = glide else {
            Issue.record("not a scroll: \(glide)")
            return
        }
        #expect(sample.momentum == .changed)
        #expect(sample.phase == .none)
    }

    @Test func otherEventsDecode() {
        let event = CGEvent(source: nil)!
        #expect(DecodedEvent(type: .tapDisabledByTimeout, event: event) == .tapDisabled(byTimeout: true))
        #expect(DecodedEvent(type: .tapDisabledByUserInput, event: event) == .tapDisabled(byTimeout: false))
        #expect(DecodedEvent(type: .tabletPointer, event: event) == .other(rawType: CGEventType.tabletPointer.rawValue))
        let flags = Synth.key(56, down: true, flags: .maskShift)
        #expect(DecodedEvent(type: .flagsChanged, event: flags) == .flagsChanged(keyCode: 56, modifiers: .shift, flags: .maskShift))
    }

    @Test func descriptionsAreReadable() {
        let key = DecodedEvent.key(keyCode: 4, isDown: true, isRepeat: true, modifiers: .command)
        #expect(key.description == "key repeat code=4 mods=Mod4")
        let button = DecodedEvent.button(button: 3, isDown: false, location: CGPoint(x: 1.6, y: 2), modifiers: [], clickCount: 1)
        #expect(button.description == "button3 up at=(2,2) mods=none clicks=1")
        #expect(DecodedEvent.tapDisabled(byTimeout: true).description == "tap disabled by timeout")
    }
}

@Suite struct MoveThrottleTests {
    @Test func firstMoveIsImmediateThenOnePerInterval() {
        var throttle = MoveThrottle(interval: 0.05)
        #expect(throttle.record(p1, at: 0) == 0)
        #expect(throttle.isFlushScheduled)
        #expect(throttle.flush(at: 0) == p1)
        #expect(!throttle.isFlushScheduled)
        let delay = throttle.record(p2, at: 0.01)
        #expect(abs((delay ?? -1) - 0.04) < 1e-9)
        // Already scheduled: coalesced into the flush on its way.
        #expect(throttle.record(p3, at: 0.02) == nil)
        #expect(throttle.pending == p3)
        #expect(throttle.flush(at: 0.05) == p3)
        #expect(throttle.flush(at: 0.06) == nil)
        #expect(throttle.record(p4, at: 0.5) == 0)
    }

    @Test func zeroIntervalStillCoalesces() {
        var throttle = MoveThrottle(interval: 0)
        #expect(throttle.record(p1, at: 0) == 0)
        #expect(throttle.record(p2, at: 0) == nil)
        #expect(throttle.flush(at: 0) == p2)
        #expect(throttle.record(p3, at: 0) == 0)
        #expect(MoveThrottle(interval: -1).interval == 0)
    }

    @Test func resetForgetsEverything() {
        var throttle = MoveThrottle()
        #expect(throttle.interval == 0.05)
        _ = throttle.record(p1, at: 0)
        _ = throttle.flush(at: 0)
        _ = throttle.record(p2, at: 0.01)
        throttle.reset()
        #expect(throttle.pending == nil)
        #expect(!throttle.isFlushScheduled)
        #expect(throttle.flush(at: 0.05) == nil)
        #expect(throttle.record(p3, at: 0.02) == 0)
    }
}

@Suite struct SecureInputTests {
    @Test func monitorReportsChangesOnly() {
        var state = false
        let monitor = SecureInputMonitor(interval: 1) { state }
        var reported: [Bool] = []
        monitor.onChange = { reported.append($0) }
        #expect(!monitor.isEnabled)
        #expect(!monitor.check())
        state = true
        #expect(monitor.check())
        #expect(monitor.check())
        state = false
        monitor.check()
        #expect(reported == [true, false])
        #expect(!monitor.isEnabled)
    }

    @MainActor @Test func monitorTimerStartsAndStops() {
        let monitor = SecureInputMonitor(interval: 5) { false }
        #expect(!monitor.isRunning)
        monitor.start()
        monitor.start()
        #expect(monitor.isRunning)
        monitor.stop()
        #expect(!monitor.isRunning)
    }

    @Test func systemStateCanBeRead() {
        // Whatever it is right now, asking is cheap and consistent with the holder lookup.
        let enabled = SecureInput.isEnabled
        if !enabled { #expect(SecureInput.holderProcessID == nil) }
        let tap = InputTap(mode: .listenOnly, environment: ManualEnvironment().environment)
        _ = tap.isSecureInputEnabled
    }
}

/// The tap's own logic. No tap is created here; the ones that are live in RingInputLiveTests.
@Suite struct EventTapTests {
    @Test func maskCoversTheTappedEvents() {
        let tap = EventTap(mode: .listenOnly, events: [.keyDown, .keyUp, .tapDisabledByTimeout]) { _, _ in false }
        #expect(tap.eventMask == (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue))
    }

    /// The callback body, without creating a tap: what it returns to the window server.
    @Test func callbackSwallowsOnlyInActiveMode() {
        let event = Synth.key(Code.l, down: true)
        var seen: [CGEventType] = []
        let active = EventTap(mode: .active, events: [.keyDown]) { type, _ in
            seen.append(type)
            return true
        }
        #expect(active.handle(.keyDown, event) == nil)
        let listening = EventTap(mode: .listenOnly, events: [.keyDown]) { _, _ in true }
        #expect(listening.handle(.keyDown, event)?.takeUnretainedValue() === event)
        let passing = EventTap(mode: .active, events: [.keyDown]) { _, _ in false }
        #expect(passing.handle(.keyDown, event)?.takeUnretainedValue() === event)
        // A disabled notice is passed on and shown to the handler, whatever it answers.
        #expect(active.handle(.tapDisabledByTimeout, event)?.takeUnretainedValue() === event)
        #expect(seen == [.keyDown, .tapDisabledByTimeout])
    }

    @Test func deniedReenableCallsOnStoppedInsteadOfHandler() {
        let event = Synth.key(Code.l, down: true)
        var handlerCalled = false
        var stopped = false
        let tap = EventTap(mode: .active, events: [.keyDown]) { _, _ in
            handlerCalled = true
            return true
        }
        tap.shouldReenable = { false }
        tap.onStopped = { stopped = true }
        #expect(tap.handle(.tapDisabledByUserInput, event)?.takeUnretainedValue() === event)
        #expect(!handlerCalled)
        #expect(stopped)
    }

    @Test func clampPointKeepsPhysicalPointsAndClampsVirtualPointsToNearestEdge() {
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(EventTap.clampPoint(CGPoint(x: 500, y: 400), to: []) == CGPoint(x: 500, y: 400))
        #expect(EventTap.clampPoint(CGPoint(x: 0, y: 0), to: [primary]) == CGPoint(x: 0, y: 0))
        #expect(EventTap.clampPoint(CGPoint(x: 720, y: 450), to: [primary]) == CGPoint(x: 720, y: 450))
        #expect(EventTap.clampPoint(CGPoint(x: 1439.5, y: 899.5), to: [primary]) == CGPoint(x: 1439.5, y: 899.5))

        #expect(EventTap.clampPoint(CGPoint(x: 1440, y: 900), to: [primary]) == CGPoint(x: 1439, y: 899))
        #expect(EventTap.clampPoint(CGPoint(x: 1900, y: 1200), to: [primary]) == CGPoint(x: 1439, y: 899))
        #expect(EventTap.clampPoint(CGPoint(x: -50, y: 300), to: [primary]) == CGPoint(x: 0, y: 300))

        let secondary = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let monitors = [primary, secondary]
        #expect(EventTap.clampPoint(CGPoint(x: 1440, y: 500), to: monitors) == CGPoint(x: 1440, y: 500))
        #expect(EventTap.clampPoint(CGPoint(x: 3359, y: 1079), to: monitors) == CGPoint(x: 3359, y: 1079))
        #expect(EventTap.clampPoint(CGPoint(x: 3360, y: 1080), to: monitors) == CGPoint(x: 3359, y: 1079))
        #expect(EventTap.clampPoint(CGPoint(x: 4000, y: 1500), to: monitors) == CGPoint(x: 3359, y: 1079))
        #expect(EventTap.clampPoint(CGPoint(x: 500, y: 1000), to: monitors) == CGPoint(x: 500, y: 899))
        #expect(EventTap.clampPoint(CGPoint(x: 1430, y: 1000), to: monitors) == CGPoint(x: 1440, y: 1000))
    }

    @Test func pointerFenceClampsAndWarpsOutOfBoundsMovesAndDrags() {
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        var warped: [CGPoint] = []
        var seenLocations: [CGPoint] = []
        let active = EventTap(mode: .active, events: InputTap.tappedEvents) { _, event in
            seenLocations.append(event.location)
            return false
        }
        active.allowedPointerRects = [primary]
        active.warpCursor = { warped.append($0) }

        let inside = Synth.mouse(.mouseMoved, at: CGPoint(x: 400, y: 300))
        _ = active.handle(.mouseMoved, inside)
        #expect(warped.isEmpty)
        #expect(seenLocations.last == CGPoint(x: 400, y: 300))

        let outsideMove = Synth.mouse(.mouseMoved, at: CGPoint(x: 1500, y: 950))
        _ = active.handle(.mouseMoved, outsideMove)
        #expect(warped == [CGPoint(x: 1439, y: 899)])
        #expect(outsideMove.location == CGPoint(x: 1439, y: 899))
        #expect(seenLocations.last == CGPoint(x: 1439, y: 899))

        for pointerType in [CGEventType.leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                            .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                            .otherMouseDown, .otherMouseUp] {
            let event = Synth.mouse(pointerType, at: CGPoint(x: 1800, y: 1100))
            _ = active.handle(pointerType, event)
            #expect(event.location == CGPoint(x: 1439, y: 899))
        }
        let outsideScroll = Synth.wheel(vertical: -1, at: CGPoint(x: 1800, y: 1100))
        _ = active.handle(.scrollWheel, outsideScroll)
        #expect(outsideScroll.location == CGPoint(x: 1439, y: 899))
        #expect(warped.count == 11)

        let keyDown = Synth.key(Code.l, down: true)
        _ = active.handle(.keyDown, keyDown)
        #expect(warped.count == 11)

        let listenOnly = EventTap(mode: .listenOnly, events: [.mouseMoved]) { _, _ in false }
        listenOnly.allowedPointerRects = [primary]
        var listenWarped = 0
        listenOnly.warpCursor = { _ in listenWarped += 1 }
        let untouched = Synth.mouse(.mouseMoved, at: CGPoint(x: 1800, y: 1100))
        _ = listenOnly.handle(.mouseMoved, untouched)
        #expect(listenWarped == 0)
        #expect(untouched.location == CGPoint(x: 1800, y: 1100))
    }
}
