import CoreGraphics
import RingInput
import Testing

private let mod: Modifiers = .command
private let none: Modifiers = []

private func bind(_ keyCode: CGKeyCode, _ modifiers: Modifiers = mod, _ flags: KeyBinding.Flags = [], id: Int) -> KeyBinding {
    KeyBinding(keyCode: keyCode, modifiers: modifiers, flags: flags, id: BindingID(id))
}

private func fires(_ binding: KeyBinding) -> KeyMatcher.Decision {
    KeyMatcher.Decision(swallow: true, fired: binding)
}

@Suite struct KeyMatcherPressTests {
    let focusRight = bind(Code.l, id: 1)
    let moveRight = bind(Code.l, [.command, .shift], id: 2)
    let terminal = bind(Code.returnKey, id: 3)

    @Test func pressBindingFiresOnDownAndSwallowsTheWholeKeyPress() {
        var matcher = KeyMatcher(bindings: [focusRight, terminal])
        #expect(matcher.keyDown(Code.l, modifiers: mod, isRepeat: false) == fires(focusRight))
        #expect(matcher.swallowedKeys == [Code.l])
        #expect(matcher.keyUp(Code.l, modifiers: mod) == .swallowed)
        #expect(matcher.swallowedKeys.isEmpty)
    }

    @Test func unboundKeysPassUntouched() {
        var matcher = KeyMatcher(bindings: [focusRight])
        #expect(matcher.keyDown(Code.k, modifiers: mod, isRepeat: false) == .pass)
        #expect(matcher.keyDown(Code.k, modifiers: mod, isRepeat: true) == .pass)
        #expect(matcher.keyUp(Code.k, modifiers: mod) == .pass)
        #expect(matcher.keyDown(Code.l, modifiers: none, isRepeat: false) == .pass)
        #expect(matcher.keyUp(Code.l, modifiers: none) == .pass)
        #expect(matcher.swallowedKeys.isEmpty)
    }

    @Test func modifiersMustMatchExactly() {
        var matcher = KeyMatcher(bindings: [focusRight])
        #expect(matcher.keyDown(Code.l, modifiers: [.command, .option], isRepeat: false) == .pass)
        #expect(matcher.keyDown(Code.l, modifiers: .option, isRepeat: false) == .pass)
        #expect(matcher.keyDown(Code.l, modifiers: none, isRepeat: false) == .pass)
        #expect(matcher.keyDown(Code.l, modifiers: mod, isRepeat: false) == fires(focusRight))
    }

    @Test func sameKeyWithDifferentModifiersIsADifferentBinding() {
        var matcher = KeyMatcher(bindings: [focusRight, moveRight])
        #expect(matcher.keyDown(Code.l, modifiers: [.command, .shift], isRepeat: false) == fires(moveRight))
        #expect(matcher.keyUp(Code.l, modifiers: [.command, .shift]) == .swallowed)
        #expect(matcher.keyDown(Code.l, modifiers: mod, isRepeat: false) == fires(focusRight))
    }

    @Test func pressBindingFiresOnEveryRepeat() {
        var matcher = KeyMatcher(bindings: [focusRight])
        #expect(matcher.keyDown(Code.l, modifiers: mod, isRepeat: false) == fires(focusRight))
        for _ in 0..<5 {
            #expect(matcher.keyDown(Code.l, modifiers: mod, isRepeat: true) == fires(focusRight))
        }
        #expect(matcher.keyUp(Code.l, modifiers: mod) == .swallowed)
    }

    @Test func noRepeatBindingFiresOnceButSwallowsItsRepeats() {
        let once = bind(Code.returnKey, mod, .noRepeat, id: 9)
        var matcher = KeyMatcher(bindings: [once])
        #expect(once.noRepeat)
        #expect(matcher.keyDown(Code.returnKey, modifiers: mod, isRepeat: false) == fires(once))
        #expect(matcher.keyDown(Code.returnKey, modifiers: mod, isRepeat: true) == .swallowed)
        #expect(matcher.keyDown(Code.returnKey, modifiers: mod, isRepeat: true) == .swallowed)
        #expect(matcher.keyUp(Code.returnKey, modifiers: mod) == .swallowed)
        // The next press fires again.
        #expect(matcher.keyDown(Code.returnKey, modifiers: mod, isRepeat: false) == fires(once))
    }

    @Test func repeatsFollowTheModifiersHeldNow() {
        var matcher = KeyMatcher(bindings: [focusRight, moveRight])
        #expect(matcher.keyDown(Code.l, modifiers: mod, isRepeat: false) == fires(focusRight))
        // Shift added while holding: the repeats run the Shift binding, as in i3.
        #expect(matcher.keyDown(Code.l, modifiers: [.command, .shift], isRepeat: true) == fires(moveRight))
        // Every modifier let go: the key is still ring's, the repeats fire nothing.
        #expect(matcher.keyDown(Code.l, modifiers: none, isRepeat: true) == .swallowed)
        #expect(matcher.keyUp(Code.l, modifiers: none) == .swallowed)
    }

    @Test func keyThatWentDownUnboundStaysTheApps() {
        var matcher = KeyMatcher(bindings: [focusRight])
        #expect(matcher.keyDown(Code.l, modifiers: none, isRepeat: false) == .pass)
        // Command pressed while l repeats: the repeats and the up still go to the app.
        #expect(matcher.keyDown(Code.l, modifiers: mod, isRepeat: true) == .pass)
        #expect(matcher.keyUp(Code.l, modifiers: mod) == .pass)
    }

    @Test func firstBindingInConfigOrderWins() {
        let first = bind(Code.j, id: 1)
        let second = bind(Code.j, id: 2)
        var matcher = KeyMatcher(bindings: [first, second])
        #expect(matcher.keyDown(Code.j, modifiers: mod, isRepeat: false) == fires(first))
        #expect(matcher.keyDown(Code.j, modifiers: mod, isRepeat: true) == fires(first))
    }

    @Test func lostKeyUpIsCleanedUpByTheNextPress() {
        var matcher = KeyMatcher(bindings: [focusRight])
        _ = matcher.keyDown(Code.l, modifiers: mod, isRepeat: false)
        // Its up never came. Pressed again without the modifier, it is the app's key again.
        #expect(matcher.keyDown(Code.l, modifiers: none, isRepeat: false) == .pass)
        #expect(matcher.swallowedKeys.isEmpty)
        #expect(matcher.keyUp(Code.l, modifiers: none) == .pass)
    }

    @Test func forgetAndReset() {
        var matcher = KeyMatcher(bindings: [focusRight, terminal])
        _ = matcher.keyDown(Code.l, modifiers: mod, isRepeat: false)
        _ = matcher.keyDown(Code.returnKey, modifiers: mod, isRepeat: false)
        matcher.forgetKey(Code.l)
        #expect(matcher.swallowedKeys == [Code.returnKey])
        #expect(matcher.keyUp(Code.l, modifiers: mod) == .pass)
        matcher.reset()
        #expect(matcher.swallowedKeys.isEmpty)
        #expect(matcher.keyUp(Code.returnKey, modifiers: mod) == .pass)
    }
}

@Suite struct KeyMatcherReleaseTests {
    let screenshot = bind(Code.x, mod, .onRelease, id: 10)
    let focusLeft = bind(Code.j, id: 11)

    @Test func releaseBindingFiresOnTheUpNotTheDown() {
        var matcher = KeyMatcher(bindings: [screenshot])
        #expect(screenshot.onRelease)
        #expect(matcher.keyDown(Code.x, modifiers: mod, isRepeat: false) == .swallowed)
        #expect(matcher.keyDown(Code.x, modifiers: mod, isRepeat: true) == .swallowed)
        #expect(matcher.keyUp(Code.x, modifiers: mod) == fires(screenshot))
        // Once only.
        #expect(matcher.keyUp(Code.x, modifiers: mod) == .pass)
    }

    @Test func releaseStillFiresWhenTheModifierWasLetGoFirst() {
        var matcher = KeyMatcher(bindings: [screenshot])
        _ = matcher.keyDown(Code.x, modifiers: mod, isRepeat: false)
        #expect(matcher.keyUp(Code.x, modifiers: none) == fires(screenshot))
    }

    @Test func releaseFiresWhenSomeOfSeveralModifiersWereLetGo() {
        let wide = bind(Code.x, [.command, .shift, .option], .onRelease, id: 12)
        var matcher = KeyMatcher(bindings: [wide])
        _ = matcher.keyDown(Code.x, modifiers: [.command, .shift, .option], isRepeat: false)
        #expect(matcher.keyUp(Code.x, modifiers: .shift) == fires(wide))
    }

    @Test func releaseDoesNotFireWithOtherModifiers() {
        var matcher = KeyMatcher(bindings: [screenshot])
        _ = matcher.keyDown(Code.x, modifiers: mod, isRepeat: false)
        // Command let go but Option pressed: not a reduction.
        #expect(matcher.keyUp(Code.x, modifiers: .option) == .swallowed)
        _ = matcher.keyDown(Code.x, modifiers: mod, isRepeat: false)
        // A modifier added.
        #expect(matcher.keyUp(Code.x, modifiers: [.command, .shift]) == .swallowed)
    }

    @Test func anotherBoundKeyInBetweenCancelsTheLeniency() {
        var matcher = KeyMatcher(bindings: [screenshot, focusLeft])
        _ = matcher.keyDown(Code.x, modifiers: mod, isRepeat: false)
        #expect(matcher.keyDown(Code.j, modifiers: mod, isRepeat: false) == fires(focusLeft))
        #expect(matcher.keyUp(Code.j, modifiers: mod) == .swallowed)
        // The modifier let go first no longer counts...
        #expect(matcher.keyUp(Code.x, modifiers: none) == .swallowed)

        // ...but exactly the binding's modifiers at the release still fire, as in i3.
        _ = matcher.keyDown(Code.x, modifiers: mod, isRepeat: false)
        _ = matcher.keyDown(Code.j, modifiers: mod, isRepeat: false)
        _ = matcher.keyUp(Code.j, modifiers: mod)
        #expect(matcher.keyUp(Code.x, modifiers: mod) == fires(screenshot))
    }

    @Test func unboundKeyInBetweenDoesNotInterrupt() {
        var matcher = KeyMatcher(bindings: [screenshot])
        _ = matcher.keyDown(Code.x, modifiers: mod, isRepeat: false)
        #expect(matcher.keyDown(Code.k, modifiers: mod, isRepeat: false) == .pass)
        #expect(matcher.keyUp(Code.k, modifiers: mod) == .pass)
        #expect(matcher.keyUp(Code.x, modifiers: none) == fires(screenshot))
    }

    @Test func pressAndReleaseBindingsOnOneKeyBothFire() {
        let onPress = bind(Code.x, mod, [], id: 20)
        var matcher = KeyMatcher(bindings: [screenshot, onPress])
        #expect(matcher.keyDown(Code.x, modifiers: mod, isRepeat: false) == fires(onPress))
        #expect(matcher.keyDown(Code.x, modifiers: mod, isRepeat: true) == fires(onPress))
        #expect(matcher.keyUp(Code.x, modifiers: none) == fires(screenshot))
    }

    @Test func theBindingTheKeyWentDownForWinsTheRelease() {
        let plain = bind(Code.x, mod, .onRelease, id: 30)
        let shifted = bind(Code.x, [.command, .shift], .onRelease, id: 31)
        var matcher = KeyMatcher(bindings: [plain, shifted])
        _ = matcher.keyDown(Code.x, modifiers: [.command, .shift], isRepeat: false)
        // Shift let go first: the modifiers now equal `plain`'s, but `shifted` is what was pressed.
        #expect(matcher.keyUp(Code.x, modifiers: mod) == fires(shifted))
    }

    @Test func releaseWithExactModifiersFiresWithoutArming() {
        // i3 matches a release on the key code and the modifiers at that moment: $mod+x pressed for a
        // press binding, Command let go, and the plain x release binding runs.
        let onPress = bind(Code.x, mod, [], id: 40)
        let plainRelease = bind(Code.x, none, .onRelease, id: 41)
        var matcher = KeyMatcher(bindings: [onPress, plainRelease])
        #expect(matcher.keyDown(Code.x, modifiers: mod, isRepeat: false) == fires(onPress))
        #expect(matcher.keyUp(Code.x, modifiers: none) == fires(plainRelease))
    }

    @Test func releaseOfAKeyThatWentDownUnboundPasses() {
        var matcher = KeyMatcher(bindings: [screenshot])
        #expect(matcher.keyDown(Code.x, modifiers: none, isRepeat: false) == .pass)
        #expect(matcher.keyUp(Code.x, modifiers: mod) == .pass)
    }
}

@Suite struct KeyMatcherBindingSetTests {
    let enterResize = bind(Code.r, id: 1)
    let leaveResize = bind(Code.r, id: 2)
    let grow = bind(Code.l, none, id: 3)
    let escape = bind(Code.escape, none, id: 4)

    @Test func swallowedKeyUpStaysSwallowedAcrossASwap() {
        var matcher = KeyMatcher(bindings: [enterResize])
        #expect(matcher.keyDown(Code.r, modifiers: mod, isRepeat: false) == fires(enterResize))
        // The owner switches mode on the key down; the new mode does not bind $mod+r at all.
        matcher.replaceBindings([grow, escape])
        #expect(matcher.keyUp(Code.r, modifiers: mod) == .swallowed)
    }

    @Test func modeLeftOnEscapeDownDoesNotLeakTheEscapeUp() {
        var matcher = KeyMatcher(bindings: [grow, escape])
        #expect(matcher.keyDown(Code.escape, modifiers: none, isRepeat: false) == fires(escape))
        matcher.replaceBindings([enterResize])
        #expect(matcher.keyUp(Code.escape, modifiers: none) == .swallowed)
        #expect(matcher.keyDown(Code.escape, modifiers: none, isRepeat: false) == .pass)
    }

    @Test func heldKeyIsInertInTheNewSet() {
        var matcher = KeyMatcher(bindings: [enterResize])
        _ = matcher.keyDown(Code.r, modifiers: mod, isRepeat: false)
        matcher.replaceBindings([leaveResize, bind(Code.r, mod, .onRelease, id: 5)])
        // The new set binds the same key: holding it must not flip modes at the repeat rate...
        #expect(matcher.keyDown(Code.r, modifiers: mod, isRepeat: true) == .swallowed)
        // ...nor fire the new set's release binding.
        #expect(matcher.keyUp(Code.r, modifiers: mod) == .swallowed)
        // The next press is matched against the new set.
        #expect(matcher.keyDown(Code.r, modifiers: mod, isRepeat: false) == fires(leaveResize))
    }

    @Test func armedReleaseDoesNotSurviveASwap() {
        let release = bind(Code.x, mod, .onRelease, id: 6)
        var matcher = KeyMatcher(bindings: [release])
        _ = matcher.keyDown(Code.x, modifiers: mod, isRepeat: false)
        matcher.replaceBindings([release])
        #expect(matcher.keyUp(Code.x, modifiers: none) == .swallowed)
    }

    @Test func replacingKeepsTheNewBindings() {
        var matcher = KeyMatcher(bindings: [enterResize])
        matcher.replaceBindings([grow, escape])
        #expect(matcher.bindings == [grow, escape])
        #expect(matcher.keyDown(Code.r, modifiers: mod, isRepeat: false) == .pass)
        #expect(matcher.keyDown(Code.l, modifiers: none, isRepeat: false) == fires(grow))
    }
}

@Suite struct KeyMatcherSuspensionTests {
    let focusRight = bind(Code.l, id: 1)
    let screenshot = bind(Code.x, mod, .onRelease, id: 2)

    @Test func suspendedMatcherPassesEveryNewKey() {
        var matcher = KeyMatcher(bindings: [focusRight, screenshot])
        matcher.isSuspended = true
        #expect(matcher.keyDown(Code.l, modifiers: mod, isRepeat: false) == .pass)
        #expect(matcher.keyDown(Code.l, modifiers: mod, isRepeat: true) == .pass)
        #expect(matcher.keyUp(Code.l, modifiers: mod) == .pass)
        #expect(matcher.keyDown(Code.x, modifiers: mod, isRepeat: false) == .pass)
        #expect(matcher.keyUp(Code.x, modifiers: mod) == .pass)
    }

    @Test func suspensionFinishesKeysAlreadyTakenWithoutFiring() {
        var matcher = KeyMatcher(bindings: [focusRight, screenshot])
        _ = matcher.keyDown(Code.l, modifiers: mod, isRepeat: false)
        _ = matcher.keyDown(Code.x, modifiers: mod, isRepeat: false)
        matcher.isSuspended = true
        #expect(matcher.keyDown(Code.l, modifiers: mod, isRepeat: true) == .swallowed)
        #expect(matcher.keyUp(Code.l, modifiers: mod) == .swallowed)
        #expect(matcher.keyUp(Code.x, modifiers: mod) == .swallowed)
    }

    @Test func resumingMatchesAgain() {
        var matcher = KeyMatcher(bindings: [focusRight, screenshot])
        matcher.isSuspended = true
        matcher.isSuspended = false
        #expect(matcher.keyDown(Code.l, modifiers: mod, isRepeat: false) == fires(focusRight))
        _ = matcher.keyDown(Code.x, modifiers: mod, isRepeat: false)
        // Suspending and resuming in between disarms the lenient release.
        matcher.isSuspended = true
        matcher.isSuspended = false
        #expect(matcher.keyUp(Code.x, modifiers: none) == .swallowed)
    }
}
