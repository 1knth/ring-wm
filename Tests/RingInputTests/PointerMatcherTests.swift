import CoreGraphics
import RingInput
import Testing

private let mod: Modifiers = .command
private let here = CGPoint(x: 100, y: 200)

/// Owner answers the tests set up, counting how often each is asked.
private final class Owner {
    var region: PointerRegion? = .titlebar
    var claimsDrag = true
    var swallows = false
    var regionAsked = 0
    var dragAsked: [DragButton] = []
    var swallowAsked: [(button: Int, location: CGPoint, modifiers: Modifiers)] = []

    var queries: PointerMatcher.Queries {
        PointerMatcher.Queries(
            region: { [unowned self] _ in regionAsked += 1; return region },
            shouldBeginDrag: { [unowned self] button, _ in dragAsked.append(button); return claimsDrag },
            shouldSwallowMouseDown: { [unowned self] button, location, modifiers in
                swallowAsked.append((button, location, modifiers))
                return swallows
            })
    }
}

private func mouse(_ button: Int, _ modifiers: Modifiers = mod, _ flags: MouseBinding.Flags = [], id: Int) -> MouseBinding {
    MouseBinding(button: button, modifiers: modifiers, flags: flags, id: BindingID(id))
}

@Suite struct MouseBindingRegionTests {
    @Test func plainBindingCountsOnTheTitlebarOnly() {
        let binding = mouse(2, id: 1)
        #expect(binding.applies(in: .titlebar))
        #expect(!binding.applies(in: .content))
        #expect(!binding.applies(in: .border))
        #expect(!binding.applies(in: .root))
    }

    @Test func wholeWindowAddsTheInsideAndTheDesktop() {
        let binding = mouse(2, mod, .wholeWindow, id: 1)
        #expect(binding.applies(in: .titlebar))
        #expect(binding.applies(in: .content))
        #expect(binding.applies(in: .root))
        #expect(!binding.applies(in: .border))
    }

    @Test func borderAndExcludeTitlebar() {
        #expect(mouse(1, mod, .border, id: 1).applies(in: .border))
        let excluded = mouse(1, mod, [.wholeWindow, .excludeTitlebar], id: 1)
        #expect(!excluded.applies(in: .titlebar))
        #expect(excluded.applies(in: .content))
    }

    @Test func buttonNumbers() {
        #expect(MouseButton.number(forQuartzButton: 0) == 1)
        #expect(MouseButton.number(forQuartzButton: 1) == 3)
        #expect(MouseButton.number(forQuartzButton: 2) == 2)
        #expect(MouseButton.number(forQuartzButton: 3) == 8)
        #expect(MouseButton.number(forQuartzButton: 4) == 9)
        for number in [1, 2, 3, 8, 9, 10] {
            #expect(MouseButton.number(forQuartzButton: MouseButton.quartzButton(for: number)!) == number)
        }
        for scroll in 4...7 {
            #expect(MouseButton.quartzButton(for: scroll) == nil)
            #expect(MouseButton.isScroll(scroll))
        }
        #expect(!MouseButton.isScroll(3))
        #expect(MouseButton.number(named: "button1") == 1)
        #expect(MouseButton.number(named: "Button9") == 9)
        #expect(MouseButton.number(named: "button0") == nil)
        #expect(MouseButton.number(named: "button") == nil)
        #expect(MouseButton.number(named: "buttonx") == nil)
        #expect(MouseButton.number(named: "mouse1") == nil)
    }
}

@Suite struct PointerMatcherButtonTests {
    @Test func pressBindingFiresAndSwallowsPressDragsAndRelease() {
        let kill = mouse(2, mod, .wholeWindow, id: 1)
        var matcher = PointerMatcher(bindings: [kill])
        let owner = Owner()
        owner.region = .content
        #expect(matcher.buttonDown(2, at: here, modifiers: mod, queries: owner.queries) == .binding(fired: kill, region: .content))
        #expect(matcher.swallowedButtons == [2])
        #expect(matcher.dragged(2) == .swallowed)
        #expect(matcher.buttonUp(2, modifiers: mod) == PointerMatcher.Release(swallow: true))
        #expect(matcher.swallowedButtons.isEmpty)
        #expect(owner.swallowAsked.isEmpty)
    }

    @Test func bindingOutsideItsRegionPasses() {
        let titlebarOnly = mouse(2, id: 1)
        var matcher = PointerMatcher(bindings: [titlebarOnly])
        let owner = Owner()
        owner.region = .content
        #expect(matcher.buttonDown(2, at: here, modifiers: mod, queries: owner.queries) == .passed)
        owner.region = nil
        #expect(matcher.buttonDown(2, at: here, modifiers: mod, queries: owner.queries) == .passed)
        #expect(matcher.dragged(2) == .passed)
        #expect(matcher.buttonUp(2, modifiers: mod) == .passed)
    }

    @Test func regionIsOnlyAskedWhenABindingCouldApply() {
        var matcher = PointerMatcher(bindings: [mouse(2, id: 1)])
        let owner = Owner()
        _ = matcher.buttonDown(1, at: here, modifiers: mod, queries: owner.queries)
        _ = matcher.buttonDown(2, at: here, modifiers: .option, queries: owner.queries)
        #expect(owner.regionAsked == 0)
        _ = matcher.buttonDown(2, at: here, modifiers: mod, queries: owner.queries)
        #expect(owner.regionAsked == 1)
    }

    @Test func mouseBindingModifiersMatchExactly() {
        let binding = mouse(3, mod, .wholeWindow, id: 1)
        var matcher = PointerMatcher(bindings: [binding])
        let owner = Owner()
        owner.region = .content
        #expect(matcher.buttonDown(3, at: here, modifiers: [.command, .shift], queries: owner.queries) == .passed)
        #expect(matcher.buttonDown(3, at: here, modifiers: [], queries: owner.queries) == .passed)
        // Caps lock and fn never got this far: the tap reduces flags to `Modifiers` first.
        #expect(matcher.buttonDown(3, at: here, modifiers: Modifiers([.maskCommand, .maskAlphaShift, .maskSecondaryFn]),
                                   queries: owner.queries) == .binding(fired: binding, region: .content))
    }

    @Test func releaseBindingFiresOnTheButtonUp() {
        let onRelease = mouse(2, mod, .onRelease, id: 1)
        var matcher = PointerMatcher(bindings: [onRelease])
        let owner = Owner()
        #expect(matcher.buttonDown(2, at: here, modifiers: mod, queries: owner.queries) == .binding(fired: nil, region: .titlebar))
        #expect(matcher.buttonUp(2, modifiers: mod) == PointerMatcher.Release(swallow: true, fired: onRelease, region: .titlebar))
    }

    @Test func releaseBindingToleratesModifiersLetGoFirstUntilInterrupted() {
        let onRelease = mouse(2, mod, .onRelease, id: 1)
        let other = mouse(1, mod, [], id: 2)
        var matcher = PointerMatcher(bindings: [onRelease, other])
        let owner = Owner()
        _ = matcher.buttonDown(2, at: here, modifiers: mod, queries: owner.queries)
        #expect(matcher.buttonUp(2, modifiers: []).fired == onRelease)

        _ = matcher.buttonDown(2, at: here, modifiers: mod, queries: owner.queries)
        #expect(matcher.buttonDown(1, at: here, modifiers: mod, queries: owner.queries) == .binding(fired: other, region: .titlebar))
        _ = matcher.buttonUp(1, modifiers: mod)
        #expect(matcher.buttonUp(2, modifiers: []).fired == nil)
    }

    @Test func pressAndReleaseBindingsOnOneButtonBothFire() {
        let onPress = mouse(2, mod, [], id: 1)
        let onRelease = mouse(2, mod, .onRelease, id: 2)
        var matcher = PointerMatcher(bindings: [onRelease, onPress])
        let owner = Owner()
        #expect(matcher.buttonDown(2, at: here, modifiers: mod, queries: owner.queries) == .binding(fired: onPress, region: .titlebar))
        #expect(matcher.buttonUp(2, modifiers: mod).fired == onRelease)
    }

    @Test func ownerDecidesUnboundPresses() {
        var matcher = PointerMatcher()
        let owner = Owner()
        #expect(matcher.buttonDown(1, at: here, modifiers: .option, queries: owner.queries) == .passed)
        #expect(owner.swallowAsked.count == 1)
        #expect(owner.swallowAsked[0].button == 1)
        #expect(owner.swallowAsked[0].location == here)
        #expect(owner.swallowAsked[0].modifiers == .option)
        #expect(matcher.buttonUp(1, modifiers: .option) == .passed)

        owner.swallows = true
        #expect(matcher.buttonDown(8, at: here, modifiers: [], queries: owner.queries) == .ownerSwallowed)
        #expect(matcher.dragged(8) == .swallowed)
        #expect(matcher.buttonUp(8, modifiers: []) == PointerMatcher.Release(swallow: true))
    }

    @Test func bindingSwapDoesNotFireTheOldReleaseBinding() {
        let onRelease = mouse(2, mod, .onRelease, id: 1)
        var matcher = PointerMatcher(bindings: [onRelease])
        let owner = Owner()
        _ = matcher.buttonDown(2, at: here, modifiers: mod, queries: owner.queries)
        matcher.replaceBindings([onRelease])
        #expect(matcher.buttonUp(2, modifiers: mod) == PointerMatcher.Release(swallow: true))
    }

    @Test func suspensionPassesNewPressesAndFinishesTakenOnes() {
        var matcher = PointerMatcher(bindings: [mouse(2, mod, [.wholeWindow, .onRelease], id: 1)])
        matcher.dragModifier = mod
        let owner = Owner()
        owner.swallows = true
        _ = matcher.buttonDown(2, at: here, modifiers: mod, queries: owner.queries)
        matcher.isSuspended = true
        #expect(matcher.buttonDown(1, at: here, modifiers: mod, queries: owner.queries) == .passed)
        #expect(owner.dragAsked.isEmpty)
        #expect(owner.swallowAsked.isEmpty)
        #expect(matcher.dragged(2) == .swallowed)
        #expect(matcher.buttonUp(2, modifiers: mod) == PointerMatcher.Release(swallow: true))
    }
}

@Suite struct PointerMatcherDragTests {
    @Test func floatingModifierDragNeedsTheModifierAndTheOwner() {
        var matcher = PointerMatcher()
        matcher.dragModifier = mod
        let owner = Owner()
        // No modifier: not a drag, the owner is asked about a plain press instead.
        #expect(matcher.buttonDown(1, at: here, modifiers: [], queries: owner.queries) == .passed)
        #expect(owner.dragAsked.isEmpty)
        _ = matcher.buttonUp(1, modifiers: [])

        owner.claimsDrag = false
        #expect(matcher.buttonDown(1, at: here, modifiers: mod, queries: owner.queries) == .passed)
        #expect(owner.dragAsked == [.left])
        _ = matcher.buttonUp(1, modifiers: mod)

        owner.claimsDrag = true
        #expect(matcher.buttonDown(1, at: here, modifiers: [.command, .shift], queries: owner.queries) == .dragBegan(.left))
        #expect(matcher.drag == .left)
    }

    @Test func dragSwallowsItsEventsAndEndsOnRelease() {
        var matcher = PointerMatcher()
        matcher.dragModifier = mod
        let owner = Owner()
        #expect(matcher.buttonDown(3, at: here, modifiers: mod, queries: owner.queries) == .dragBegan(.right))
        #expect(matcher.dragged(3) == .dragMoved)
        #expect(matcher.dragged(1) == .passed)
        // The other button during a drag is not a second drag.
        #expect(matcher.buttonDown(1, at: here, modifiers: mod, queries: owner.queries) == .passed)
        #expect(matcher.buttonUp(1, modifiers: mod) == .passed)
        #expect(matcher.buttonUp(3, modifiers: []) == PointerMatcher.Release(swallow: true, endedDrag: .right))
        #expect(matcher.drag == nil)
        #expect(matcher.dragged(3) == .passed)
    }

    @Test func middleButtonNeverDrags() {
        var matcher = PointerMatcher()
        matcher.dragModifier = mod
        let owner = Owner()
        #expect(matcher.buttonDown(2, at: here, modifiers: mod, queries: owner.queries) == .passed)
        #expect(owner.dragAsked.isEmpty)
        #expect(DragButton(button: 2) == nil)
        #expect(DragButton.left.button == 1)
        #expect(DragButton.right.button == 3)
    }

    @Test func mouseBindingWinsOverTheDrag() {
        let binding = mouse(1, mod, .wholeWindow, id: 1)
        var matcher = PointerMatcher(bindings: [binding])
        matcher.dragModifier = mod
        let owner = Owner()
        owner.region = .content
        #expect(matcher.buttonDown(1, at: here, modifiers: mod, queries: owner.queries) == .binding(fired: binding, region: .content))
        #expect(owner.dragAsked.isEmpty)
    }

    @Test func emptyDragModifierTurnsTheDragOff() {
        var matcher = PointerMatcher()
        let owner = Owner()
        #expect(matcher.buttonDown(1, at: here, modifiers: [], queries: owner.queries) == .passed)
        #expect(owner.dragAsked.isEmpty)
    }

    @Test func cancelledDragStillSwallowsButReportsNoEnd() {
        var matcher = PointerMatcher()
        matcher.dragModifier = mod
        let owner = Owner()
        _ = matcher.buttonDown(1, at: here, modifiers: mod, queries: owner.queries)
        matcher.cancelDrag()
        #expect(matcher.drag == nil)
        #expect(matcher.dragged(1) == .swallowed)
        #expect(matcher.buttonUp(1, modifiers: mod) == PointerMatcher.Release(swallow: true))
    }

    @Test func forgettingTheButtonEndsTheDrag() {
        var matcher = PointerMatcher()
        matcher.dragModifier = mod
        let owner = Owner()
        _ = matcher.buttonDown(1, at: here, modifiers: mod, queries: owner.queries)
        #expect(matcher.forgetButton(2) == nil)
        #expect(matcher.forgetButton(1) == .left)
        #expect(matcher.drag == nil)
        #expect(matcher.swallowedButtons.isEmpty)
        _ = matcher.buttonDown(1, at: here, modifiers: mod, queries: owner.queries)
        matcher.reset()
        #expect(matcher.drag == nil)
        #expect(matcher.swallowedButtons.isEmpty)
    }
}

@Suite struct PointerMatcherScrollTests {
    private func wheel(_ vertical: Double = 0, _ horizontal: Double = 0, _ modifiers: Modifiers = mod) -> ScrollSample {
        ScrollSample(location: here, modifiers: modifiers, vertical: vertical, horizontal: horizontal)
    }

    private func pad(_ vertical: Double, phase: ScrollSample.Phase = .changed, momentum: ScrollSample.Momentum = .none,
                     _ modifiers: Modifiers = mod, at time: Double) -> ScrollSample {
        ScrollSample(location: here, modifiers: modifiers, vertical: vertical, isContinuous: true, phase: phase,
                     momentum: momentum, timestamp: time)
    }

    @Test func wheelDirectionsAreX11Buttons() {
        #expect(wheel(1).direction?.button == 4)
        #expect(wheel(-3).direction?.button == 5)
        #expect(wheel(-3).direction?.distance == 3)
        #expect(wheel(0, 1).direction?.button == 6)
        #expect(wheel(0, -1).direction?.button == 7)
        #expect(wheel(0, 0).direction == nil)
        // A notched wheel turned sideways by Shift still counts as up and down.
        #expect(wheel(0, 1, .shift).direction?.button == 4)
        #expect(wheel(0, -1, [.shift, .command]).direction?.button == 5)
        // A trackpad's sideways swipe with Shift really is sideways.
        let sideways = ScrollSample(location: here, modifiers: .shift, horizontal: 5, isContinuous: true)
        #expect(sideways.direction?.button == 6)
    }

    @Test func wheelNotchFiresAScrollBindingOnce() {
        let up = mouse(4, mod, .wholeWindow, id: 1)
        let down = mouse(5, mod, .wholeWindow, id: 2)
        var matcher = PointerMatcher(bindings: [up, down])
        let owner = Owner()
        owner.region = .content
        #expect(matcher.scroll(wheel(1), queries: owner.queries)
            == PointerMatcher.Scroll(swallow: true, clicks: 1, button: 4, target: .binding(up, region: .content)))
        #expect(matcher.scroll(wheel(-2), queries: owner.queries)
            == PointerMatcher.Scroll(swallow: true, clicks: 1, button: 5, target: .binding(down, region: .content)))
        // Wrong modifiers: the app scrolls.
        #expect(matcher.scroll(wheel(1, 0, .option), queries: owner.queries).swallow == false)
    }

    @Test func plainScrollingIsNotOfferedToTheOwner() {
        var matcher = PointerMatcher()
        let owner = Owner()
        owner.swallows = true
        #expect(matcher.scroll(wheel(1, 0, []), queries: owner.queries) == PointerMatcher.Scroll(swallow: false, button: 4))
        #expect(owner.swallowAsked.isEmpty)
        #expect(matcher.scroll(wheel(1, 0, .control), queries: owner.queries)
            == PointerMatcher.Scroll(swallow: true, clicks: 1, button: 4, target: .owner))
        #expect(owner.swallowAsked.map(\.button) == [4])
        #expect(owner.swallowAsked[0].modifiers == .control)
    }

    @Test func trackpadTravelBecomesClicks() {
        let down = mouse(5, mod, .wholeWindow, id: 1)
        var matcher = PointerMatcher(bindings: [down])
        matcher.scrollPointsPerClick = 40
        let owner = Owner()
        owner.region = .content
        #expect(matcher.scroll(pad(-10, phase: .began, at: 0), queries: owner.queries).clicks == 0)
        #expect(matcher.scroll(pad(-25, at: 0.01), queries: owner.queries).clicks == 0)
        let third = matcher.scroll(pad(-10, at: 0.02), queries: owner.queries)
        #expect(third.clicks == 1)
        #expect(third.swallow)
        // A huge jump is capped.
        #expect(matcher.scroll(pad(-1000, at: 0.03), queries: owner.queries).clicks == 4)
    }

    @Test func claimedGestureKeepsItsMomentumAndRemainder() {
        var matcher = PointerMatcher(bindings: [mouse(5, mod, .wholeWindow, id: 1)])
        let owner = Owner()
        owner.region = .content
        #expect(matcher.scroll(pad(-50, phase: .began, at: 0), queries: owner.queries).clicks == 1)
        // Command let go mid-gesture: the gesture is still ring's, the app never sees half of it.
        #expect(matcher.scroll(pad(-50, [], at: 0.01), queries: owner.queries) == PointerMatcher.Scroll(swallow: true, button: 5))
        #expect(matcher.scroll(pad(0, phase: .ended, at: 0.02), queries: owner.queries).swallow)
        // The glide is swallowed and never fires.
        let glide = matcher.scroll(pad(-200, phase: .none, momentum: .began, [], at: 0.03), queries: owner.queries)
        #expect(glide == PointerMatcher.Scroll(swallow: true))
        #expect(matcher.scroll(pad(-200, phase: .none, momentum: .changed, mod, at: 0.04), queries: owner.queries)
            == PointerMatcher.Scroll(swallow: true))
        #expect(matcher.scroll(pad(0, phase: .none, momentum: .ended, at: 0.05), queries: owner.queries).swallow)
        // A new gesture without the modifier is the app's.
        #expect(!matcher.scroll(pad(-50, phase: .began, [], at: 1), queries: owner.queries).swallow)
    }

    @Test func unclaimedGestureAndItsMomentumPass() {
        var matcher = PointerMatcher(bindings: [mouse(5, mod, .wholeWindow, id: 1)])
        let owner = Owner()
        owner.region = .content
        #expect(!matcher.scroll(pad(-50, phase: .began, [], at: 0), queries: owner.queries).swallow)
        #expect(!matcher.scroll(pad(0, phase: .ended, [], at: 0.01), queries: owner.queries).swallow)
        // Command pressed during the glide does not start firing.
        #expect(matcher.scroll(pad(-90, phase: .none, momentum: .changed, mod, at: 0.02), queries: owner.queries)
            == PointerMatcher.Scroll(swallow: false))
    }

    @Test func cancelledGestureEndsLikeAnEndedOne() {
        var matcher = PointerMatcher(bindings: [mouse(5, mod, .wholeWindow, id: 1)])
        let owner = Owner()
        owner.region = .content
        _ = matcher.scroll(pad(-50, phase: .began, at: 0), queries: owner.queries)
        _ = matcher.scroll(pad(0, phase: .cancelled, at: 0.01), queries: owner.queries)
        // The next phase-less event after the fingers lifted starts afresh.
        #expect(!matcher.scroll(pad(-50, phase: .changed, [], at: 0.02), queries: owner.queries).swallow)
    }

    @Test func phaselessSmoothScrollingIsOneGestureWhileEventsKeepComing() {
        var matcher = PointerMatcher(bindings: [mouse(5, mod, .wholeWindow, id: 1)])
        let owner = Owner()
        owner.region = .content
        #expect(matcher.scroll(pad(-30, phase: .none, at: 0), queries: owner.queries).clicks == 0)
        #expect(matcher.scroll(pad(-30, phase: .none, at: 0.1), queries: owner.queries).clicks == 1)
        // Modifier let go but the events keep coming: still claimed.
        #expect(matcher.scroll(pad(-30, phase: .none, [], at: 0.2), queries: owner.queries).swallow)
        // After a pause it is a new gesture, and without the modifier the app's.
        #expect(!matcher.scroll(pad(-30, phase: .none, [], at: 1.0), queries: owner.queries).swallow)
    }

    @Test func suspendedMatcherIgnoresScrolling() {
        var matcher = PointerMatcher(bindings: [mouse(4, mod, .wholeWindow, id: 1)])
        matcher.isSuspended = true
        let owner = Owner()
        owner.region = .content
        owner.swallows = true
        #expect(matcher.scroll(wheel(1), queries: owner.queries) == PointerMatcher.Scroll(swallow: false, button: 4))
        #expect(owner.swallowAsked.isEmpty)
    }

    @Test func scrollPhasesDecodeFromQuartzValues() {
        #expect(ScrollSample.Phase(scrollPhase: 1) == .began)
        #expect(ScrollSample.Phase(scrollPhase: 2) == .changed)
        #expect(ScrollSample.Phase(scrollPhase: 4) == .ended)
        #expect(ScrollSample.Phase(scrollPhase: 8) == .cancelled)
        #expect(ScrollSample.Phase(scrollPhase: 128) == .mayBegin)
        #expect(ScrollSample.Phase(scrollPhase: 0) == .none)
        #expect(ScrollSample.Momentum(momentumPhase: 1) == .began)
        #expect(ScrollSample.Momentum(momentumPhase: 2) == .changed)
        #expect(ScrollSample.Momentum(momentumPhase: 3) == .ended)
        #expect(ScrollSample.Momentum(momentumPhase: 0) == .none)
    }
}
