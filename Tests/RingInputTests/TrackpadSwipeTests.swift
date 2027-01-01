import CoreGraphics
import Darwin
import Foundation
@testable import RingInput
import Testing

private func touches(_ ids: ClosedRange<Int>, x: CGFloat, y: CGFloat = 0.5) -> [TrackpadTouchSample] {
    ids.map { TrackpadTouchSample(id: $0, x: x + CGFloat($0) * 0.05, y: y) }
}

private let restingThumb = TrackpadTouchSample(id: 9, x: 0.3, y: 0.1)

private struct Trackpad {
    var recognizer: TrackpadSwipeRecognizer
    var time: TimeInterval = 100
    var fired: [TrackpadSwipeDirection] = []

    init(fingers: Int = 3, natural: Bool = true, threshold: CGFloat = TrackpadSwipeRecognizer.defaultThreshold) {
        recognizer = TrackpadSwipeRecognizer(fingers: fingers, natural: natural, threshold: threshold)
    }

    mutating func frame(_ touches: [TrackpadTouchSample], after gap: TimeInterval = 0.008, buttonsPressed: Bool = false) {
        time += gap
        if let direction = recognizer.process(touches: touches, now: time, buttonsPressed: buttonsPressed) {
            fired.append(direction)
        }
    }

    mutating func slide(_ ids: ClosedRange<Int>, from start: CGPoint = CGPoint(x: 0.5, y: 0.5), by travel: CGVector,
                        with others: [TrackpadTouchSample] = [], steps: Int = 10, buttonsPressed: Bool = false) {
        for step in 0...steps {
            let part = CGFloat(step) / CGFloat(steps)
            frame(touches(ids, x: start.x + travel.dx * part, y: start.y + travel.dy * part) + others,
                  buttonsPressed: buttonsPressed)
        }
    }

    mutating func lift() { frame([]) }
}

@Suite struct TrackpadSwipeRecognizerTests {
    @Test func naturalAndReversedSwipesFireExpectedDirections() {
        var pad = Trackpad()
        pad.slide(1...3, by: CGVector(dx: -0.2, dy: 0))
        pad.lift()
        pad.time += 0.15
        pad.slide(1...3, by: CGVector(dx: 0.2, dy: 0))
        #expect(pad.fired == [.next, .previous])

        var reversed = Trackpad(natural: false)
        reversed.slide(1...3, by: CGVector(dx: -0.2, dy: 0))
        reversed.lift()
        reversed.time += 0.15
        reversed.slide(1...3, by: CGVector(dx: 0.2, dy: 0))
        #expect(reversed.fired == [.previous, .next])
    }

    @Test func swipeFiresOnceTheThresholdIsReached() {
        var pad = Trackpad()
        pad.frame(touches(1...3, x: 0.50))
        pad.frame(touches(1...3, x: 0.37))
        #expect(pad.fired.isEmpty)
        pad.frame(touches(1...3, x: 0.35))
        #expect(pad.fired == [.next])
    }

    @Test(arguments: [(3, 2), (3, 4), (4, 3), (4, 5), (0, 3)])
    func anotherNumberOfFingersDoesNotFire(expected: Int, used: Int) {
        var pad = Trackpad(fingers: expected)
        pad.slide(1...used, by: CGVector(dx: -0.4, dy: 0))
        pad.lift()
        #expect(pad.fired.isEmpty)
    }

    @Test func offModeIgnoresStationaryAndEmptyFramesWithoutNaN() {
        var pad = Trackpad(fingers: 0)
        pad.frame([restingThumb])
        pad.frame([restingThumb])
        pad.lift()
        #expect(pad.fired.isEmpty)
    }

    @Test func fourFingerModeFiresOnFourFingers() {
        var pad = Trackpad(fingers: 4)
        pad.slide(1...4, by: CGVector(dx: -0.2, dy: 0))
        #expect(pad.fired == [.next])
    }

    @Test(arguments: [CGVector(dx: 0, dy: 0.4), CGVector(dx: 0, dy: -0.4), CGVector(dx: -0.2, dy: 0.2), CGVector(dx: 0.2, dy: -0.15)])
    func verticalAndDiagonalSwipesDoNotFire(travel: CGVector) {
        var pad = Trackpad()
        pad.slide(1...3, by: travel)
        #expect(pad.fired.isEmpty)
    }

    @Test func verticalExcursionBlocksLaterHorizontalDriftEvenWhenYReturns() {
        for direction in [CGFloat(1), -1] {
            var pad = Trackpad()
            pad.slide(1...3, by: CGVector(dx: 0, dy: 0.2 * direction))
            pad.slide(1...3, from: CGPoint(x: 0.5, y: 0.5 + 0.2 * direction), by: CGVector(dx: -0.45, dy: -0.2 * direction))
            #expect(pad.fired.isEmpty)
            pad.lift()
            pad.slide(1...3, by: CGVector(dx: -0.2, dy: 0))
            #expect(pad.fired == [.next])
        }

        var peek = Trackpad()
        peek.frame(touches(1...3, x: 0.50, y: 0.25))
        peek.frame(touches(1...3, x: 0.48, y: 0.37))
        peek.frame(touches(1...3, x: 0.34, y: 0.25))
        #expect(peek.fired.isEmpty)
    }

    @Test func slightlyArcedSwipeFires() {
        var pad = Trackpad()
        pad.slide(1...3, by: CGVector(dx: -0.25, dy: 0.08))
        #expect(pad.fired == [.next])
    }

    @Test func swipeAndCancelNeverMisfires() {
        var pad = Trackpad()
        pad.slide(1...3, from: CGPoint(x: 0.40, y: 0.5), by: CGVector(dx: 0.10, dy: 0))
        pad.slide(1...3, from: CGPoint(x: 0.50, y: 0.5), by: CGVector(dx: -0.16, dy: 0))
        #expect(pad.fired.isEmpty)

        pad.lift()
        pad.frame(touches(1...3, x: 0.50))
        pad.frame(touches(1...3, x: 0.60))
        pad.frame(touches(1...3, x: 0.35))
        #expect(pad.fired == [.next])
    }

    @Test func oneSwipeFiresOnceEvenAfterHoldingStillAndReversing() {
        var pad = Trackpad()
        pad.slide(1...3, from: CGPoint(x: 0.8, y: 0.5), by: CGVector(dx: -0.7, dy: 0), steps: 60)
        pad.frame(touches(1...3, x: 0.1), after: 2)
        pad.slide(1...3, from: CGPoint(x: 0.1, y: 0.5), by: CGVector(dx: 0.7, dy: 0), steps: 60)
        #expect(pad.fired == [.next])
    }

    @Test func cooldownBlocksMidFlickBounceWhileFastDoubleSwipesFire() {
        var pad = Trackpad()
        pad.frame(touches(1...3, x: 0.60))
        pad.frame(touches(1...3, x: 0.44))
        #expect(pad.fired == [.next])
        pad.lift()

        pad.frame(touches(10...12, x: 0.60), after: 0.03)
        pad.frame(touches(10...12, x: 0.40), after: 0.03)
        pad.frame(touches(10...12, x: 0.39), after: 0.08)
        #expect(pad.fired == [.next])

        pad.lift()
        pad.slide(20...22, by: CGVector(dx: -0.2, dy: 0), steps: 5)
        #expect(pad.fired == [.next, .next])
    }

    @Test func quickSwipesEachFireWhileAThumbStaysDown() {
        var pad = Trackpad()
        pad.frame([restingThumb])
        for _ in 1...3 {
            pad.slide(1...3, by: CGVector(dx: -0.2, dy: 0), with: [restingThumb], steps: 5)
            pad.frame([restingThumb])
            pad.time += 0.14
        }
        #expect(pad.fired == [.next, .next, .next])
    }

    @Test func restingThumbDoesNotTurnATwoFingerScrollIntoASwipe() {
        var pad = Trackpad()
        pad.slide(1...2, by: CGVector(dx: -0.5, dy: 0), with: [restingThumb], steps: 40)
        #expect(pad.fired.isEmpty)
    }

    @Test func liftingOneOfFourFingersDoesNotFinishAsAThreeFingerSwipe() {
        var pad = Trackpad()
        pad.slide(1...4, from: CGPoint(x: 0.7, y: 0.5), by: CGVector(dx: -0.3, dy: 0))
        pad.slide(1...3, from: CGPoint(x: 0.4, y: 0.5), by: CGVector(dx: -0.3, dy: 0))
        #expect(pad.fired.isEmpty)
    }

    @Test func travelBeforeTheThirdFingerLandsDoesNotCount() {
        var pad = Trackpad()
        pad.slide(1...2, from: CGPoint(x: 0.8, y: 0.5), by: CGVector(dx: -0.4, dy: 0))
        pad.slide(1...3, from: CGPoint(x: 0.4, y: 0.5), by: CGVector(dx: -0.1, dy: 0))
        #expect(pad.fired.isEmpty)
    }

    @Test func fingerThatLosesContactDuringASwipeDoesNotFireASecondTime() {
        var pad = Trackpad()
        pad.slide(1...3, from: CGPoint(x: 0.9, y: 0.5), by: CGVector(dx: -0.2, dy: 0))
        pad.frame(touches(1...2, x: 0.7))
        pad.slide(1...3, from: CGPoint(x: 0.7, y: 0.5), by: CGVector(dx: -0.5, dy: 0))
        #expect(pad.fired == [.next])
    }

    @Test func fingerThatLandsElsewhereUnderTheSameNumberIsNotTravel() {
        var pad = Trackpad()
        pad.frame(touches(1...3, x: 0.6))
        pad.frame(touches(1...2, x: 0.6))
        pad.frame(touches(1...2, x: 0.6) + [TrackpadTouchSample(id: 3, x: 0.1, y: 0.5)])
        pad.frame(touches(1...2, x: 0.55) + [TrackpadTouchSample(id: 3, x: 0.05, y: 0.5)])
        #expect(pad.fired.isEmpty)
    }

    @Test func pinchingWithThreeFingersDoesNotFire() {
        var pad = Trackpad()
        for step in 0...10 {
            let part = CGFloat(step) / 10
            pad.frame([
                TrackpadTouchSample(id: 1, x: 0.4 - 0.1 * part, y: 0.5),
                TrackpadTouchSample(id: 2, x: 0.5 + 0.4 * part, y: 0.5),
                TrackpadTouchSample(id: 3, x: 0.55 + 0.4 * part, y: 0.5),
            ])
        }
        #expect(pad.fired.isEmpty)
    }

    @Test func fingersThatDraggedDoNotSwipeUntilTheyLift() {
        var pad = Trackpad()
        pad.slide(1...3, from: CGPoint(x: 0.8, y: 0.5), by: CGVector(dx: -0.2, dy: 0), buttonsPressed: true)
        pad.slide(1...3, from: CGPoint(x: 0.6, y: 0.5), by: CGVector(dx: -0.4, dy: 0))
        #expect(pad.fired.isEmpty)
        pad.lift()
        pad.slide(1...3, by: CGVector(dx: -0.2, dy: 0))
        #expect(pad.fired == [.next])
    }

    @Test func droppedTouchUpUnlatchesOnDisjointIDsOrStaleReland() {
        var disjoint = Trackpad()
        disjoint.frame(touches(1...3, x: 0.60))
        disjoint.frame(touches(1...3, x: 0.44))
        #expect(disjoint.fired == [.next])
        disjoint.frame(touches(20...22, x: 0.60), after: 0.15)
        disjoint.frame(touches(20...22, x: 0.44))
        #expect(disjoint.fired == [.next, .next])

        var reused = Trackpad()
        reused.frame(touches(1...3, x: 0.60))
        reused.frame(touches(1...3, x: 0.44))
        #expect(reused.fired == [.next])
        reused.frame(touches(1...3, x: 0.60), after: 0.45)
        reused.frame(touches(1...3, x: 0.44))
        #expect(reused.fired == [.next, .next])
    }

    @Test func liftLostToSleepDoesNotBecomeTravel() {
        var pad = Trackpad()
        pad.frame(touches(1...3, x: 0.8))
        pad.frame(touches(1...3, x: 0.3), after: 5)
        #expect(pad.fired.isEmpty)
        pad.slide(1...3, from: CGPoint(x: 0.3, y: 0.5), by: CGVector(dx: -0.2, dy: 0))
        #expect(pad.fired == [.next])
    }

    @Test func nonFiniteCoordinatesDuplicateIDsAndBackwardClockJumpsAreHandled() {
        var pad = Trackpad()
        pad.frame(touches(1...3, x: 0.80))
        pad.time = 10
        pad.frame(touches(1...3, x: 0.30), after: 0)
        #expect(pad.fired.isEmpty)

        pad.frame([
            TrackpadTouchSample(id: 1, x: .nan, y: 0.5),
            TrackpadTouchSample(id: 2, x: 0.5, y: 0.5),
            TrackpadTouchSample(id: 3, x: 0.6, y: 0.5),
        ])
        #expect(pad.fired.isEmpty)

        pad.lift()
        pad.frame(touches(1...3, x: 0.60))
        pad.frame([
            TrackpadTouchSample(id: 1, x: 0.40, y: 0.5),
            TrackpadTouchSample(id: 2, x: 0.40, y: 0.5),
            TrackpadTouchSample(id: 2, x: 0.40, y: 0.5),
        ])
        #expect(pad.fired.isEmpty)

        pad.lift()
        pad.slide(10...12, by: CGVector(dx: -0.2, dy: 0))
        #expect(pad.fired == [.next])
    }
}

private enum HID {
    typealias CreateCollection = @convention(c) (
        CFAllocator?, UInt64, UInt32, UInt32, UInt32, UInt32, UInt32, Double, Double, Double, Double, Double, Bool, Bool, UInt32
    ) -> Unmanaged<CFTypeRef>
    typealias CreateFinger = @convention(c) (
        CFAllocator?, UInt64, UInt32, UInt32, UInt32, Double, Double, Double, Double, Double, Bool, Bool, UInt32
    ) -> Unmanaged<CFTypeRef>
    typealias Append = @convention(c) (CFTypeRef, CFTypeRef, UInt32) -> Void
    typealias Attach = @convention(c) (CGEvent, CFTypeRef) -> Void

    static func function<T>(_ name: String, as type: T.Type) throws -> T {
        unsafeBitCast(try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)), to: type)
    }

    struct Finger {
        var number: UInt32
        var x: Double
        var y: Double = 0.5
        var isTouching = true
        var isResting = false
        var options: UInt32 = 0
    }

    static func gesture(_ fingers: [Finger], collectionOptions: UInt32 = 0) throws -> CGEvent {
        let createCollection = try function("IOHIDEventCreateDigitizerEvent", as: CreateCollection.self)
        let createFinger = try function("IOHIDEventCreateDigitizerFingerEvent", as: CreateFinger.self)
        let append = try function("IOHIDEventAppendEvent", as: Append.self)
        let attach = try function("SLEventSetIOHIDEvent", as: Attach.self)
        let collection = createCollection(nil, 1, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, true, true, collectionOptions).takeRetainedValue()
        for finger in fingers {
            let mask: UInt32 = finger.isResting ? 1 << 9 : 0
            append(collection, createFinger(nil, 1, finger.number, 2, mask, finger.x, finger.y, 0, 0, 0,
                                            finger.isTouching, finger.isTouching, finger.options).takeRetainedValue(), 0)
        }
        let event = gestureEvent()
        attach(event, collection)
        return event
    }
}

private func gestureEvent() -> CGEvent {
    let event = Synth.fromHardware(CGEvent(source: nil)!)
    event.type = InputTap.gestureEventType
    return event
}

@Suite struct GestureTouchTests {
    @Test func fingersOnTheTrackpadAreReadWithoutThrowing() throws {
        let event = try HID.gesture([.init(number: 1, x: 0.25), .init(number: 2, x: 0.5), .init(number: 3, x: 0.75)])
        #expect(InputTap.Environment.extractGestureTouches(event) == [
            TrackpadTouchSample(id: 1, x: 0.25, y: 0.5),
            TrackpadTouchSample(id: 2, x: 0.5, y: 0.5),
            TrackpadTouchSample(id: 3, x: 0.75, y: 0.5),
        ])
    }

    @Test func restingLiftedCollectionAndDisplayIntegratedTouchesAreFiltered() throws {
        let event = try HID.gesture([
            .init(number: 1, x: 0.25),
            .init(number: 2, x: 0.5, isTouching: false),
            .init(number: 3, x: 0.75, isResting: true),
            .init(number: 4, x: 0.4, options: 1 << 1),
            .init(number: 5, x: 0.6, options: 0x80000),
        ])
        #expect(InputTap.Environment.extractGestureTouches(event)?.map(\.id) == [1])

        let directSurface = try HID.gesture([.init(number: 1, x: 0.5)], collectionOptions: 0x80000)
        #expect(InputTap.Environment.extractGestureTouches(directSurface) == nil)
    }

    @Test func aLiftIsToldApartFromAnEventWithoutFingersOrNonFiniteCoords() throws {
        let lift = try HID.gesture([.init(number: 1, x: 0.5, isTouching: false)])
        #expect(InputTap.Environment.extractGestureTouches(lift) == [])
        #expect(InputTap.Environment.extractGestureTouches(try HID.gesture([])) == nil)
        #expect(InputTap.Environment.extractGestureTouches(gestureEvent()) == nil)

        let nonFinite = try HID.gesture([.init(number: 1, x: .nan), .init(number: 2, x: 0.5)])
        #expect(InputTap.Environment.extractGestureTouches(nonFinite) == nil)
    }
}

@Suite struct TrackpadSwipeInputTapTests {
    let manual = ManualEnvironment()
    let recorder = Recorder()

    private func makePort() -> CFMachPort? {
        CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil)
    }

    private func makeRunningTap() -> InputTap {
        let tap = makeTap(manual, recorder)
        tap.tap.createPort = { _ in makePort() }
        tap.gestureTap.createPort = { _ in makePort() }
        tap.trackpadSwipeFingers = 3
        #expect(tap.start())
        return tap
    }

    private func slide(_ tap: InputTap, from start: CGFloat, to end: CGFloat, ids: ClosedRange<Int> = 1...3) {
        for x in [start, end] {
            manual.gestureTouches = { _ in touches(ids, x: x) }
            _ = tap.gestureTap.handle(InputTap.gestureEventType, gestureEvent())
            manual.time += 0.02
        }
    }

    private func lift(_ tap: InputTap) {
        manual.gestureTouches = { _ in [] }
        _ = tap.gestureTap.handle(InputTap.gestureEventType, gestureEvent())
        manual.time += 0.02
    }

    @Test func onlyTheListenOnlyTapAsksForGestures() {
        let gestureBit = CGEventMask(1) << CGEventMask(InputTap.gestureEventType.rawValue)
        let tap = makeTap(manual, recorder)
        #expect(!InputTap.tappedEvents.contains(InputTap.gestureEventType))
        #expect(tap.tap.eventMask & gestureBit == 0)
        #expect(tap.gestureTap.mode == .listenOnly)
        #expect(tap.gestureTap.eventMask == gestureBit)
        #expect(!tap.isGestureTapRunning)

        var allowed = true
        tap.shouldReenable = { allowed }
        #expect(tap.tap.shouldReenable?() == true)
        #expect(tap.gestureTap.shouldReenable?() == true)
        allowed = false
        #expect(tap.tap.shouldReenable?() == false)
        #expect(tap.gestureTap.shouldReenable?() == false)
    }

    @Test func gestureTapRunsOnlyWhileSwipesAreWanted() {
        let tap = makeTap(manual, recorder)
        tap.tap.createPort = { _ in makePort() }
        tap.gestureTap.createPort = { _ in makePort() }
        tap.trackpadSwipeFingers = 3
        #expect(!tap.gestureTap.isRunning)

        tap.trackpadSwipeFingers = 0
        #expect(tap.start())
        #expect(!tap.gestureTap.isRunning)

        tap.trackpadSwipeFingers = 4
        #expect(tap.gestureTap.isRunning)
        tap.isSuspended = true
        #expect(!tap.gestureTap.isRunning)
        #expect(tap.isRunning)
        tap.isSuspended = false
        #expect(tap.gestureTap.isRunning)
        tap.trackpadSwipeFingers = 0
        #expect(!tap.gestureTap.isRunning)
        #expect(tap.isRunning)

        tap.trackpadSwipeFingers = 3
        tap.stop()
        #expect(!tap.gestureTap.isRunning)
        #expect(!tap.isRunning)
    }

    @Test func refusedGestureTapReportsOnceLeavesKeyBindingsActiveAndRetriesOnWake() {
        let tap = makeTap(manual, recorder)
        tap.tap.createPort = { _ in makePort() }
        var attempts = 0
        tap.gestureTap.createPort = { _ in
            attempts += 1
            return nil
        }
        var failures = 0
        tap.onGestureTapFailed = { failures += 1 }
        tap.trackpadSwipeFingers = 3
        tap.setBindings(BindingSet(keys: [KeyBinding(keyCode: Code.h, modifiers: .option, id: 1)], mouse: []))

        #expect(tap.start())
        #expect(tap.isRunning)
        #expect(!tap.gestureTap.isRunning)
        #expect(attempts == 1)
        #expect(failures == 1)
        #expect(tap.press(Code.h, .maskAlternate))
        manual.runQueue()
        #expect(recorder.take().count == 1)

        tap.checkGestureTap()
        #expect(attempts == 1)
        #expect(failures == 1)

        tap.gestureTap.createPort = { _ in
            attempts += 1
            return makePort()
        }
        tap.resetTrackpadSwipe()
        #expect(attempts == 2)
        #expect(tap.gestureTap.isRunning)
    }

    @Test func disabledGestureTapLeavesPrimaryTapAndHeldKeysAlone() {
        let tap = makeRunningTap()
        tap.dragModifier = .command
        tap.shouldBeginDrag = { _, _ in true }
        tap.setBindings(BindingSet(keys: [KeyBinding(keyCode: Code.h, modifiers: .option, id: 1)], mouse: []))
        #expect(tap.press(Code.h, .maskAlternate))
        #expect(tap.feed(Synth.mouse(.leftMouseDown, at: CGPoint(x: 10, y: 10), flags: .maskCommand)))
        manual.runQueue()
        _ = recorder.take()

        let disabled = CGEvent(source: nil)!
        #expect(tap.gestureTap.handle(.tapDisabledByTimeout, disabled)?.takeUnretainedValue() === disabled)
        #expect(tap.gestureTap.isRunning)
        #expect(tap.swallowedKeys == [Code.h])
        #expect(tap.activeDrag == .left)

        tap.shouldReenable = { false }
        #expect(tap.gestureTap.handle(.tapDisabledByUserInput, disabled)?.takeUnretainedValue() === disabled)
        #expect(!tap.gestureTap.isRunning)
        #expect(tap.isRunning)
        #expect(tap.swallowedKeys == [Code.h])
        #expect(tap.activeDrag == .left)
    }

    @Test func gestureTapStopsWithTheKeyTap() {
        let tap = makeRunningTap()
        tap.shouldReenable = { false }
        _ = tap.tap.handle(.tapDisabledByUserInput, gestureEvent())
        #expect(!tap.isRunning)
        #expect(!tap.gestureTap.isRunning)
    }

    @Test func gestureTapDeliversAsynchronouslyAndIgnoresOwnProcessAndNonFingerEvents() {
        let tap = makeRunningTap()
        for x in [CGFloat(0.80), 0.72, 0.64, 0.56, 0.48, 0.40, 0.32, 0.24] {
            manual.gestureTouches = { _ in touches(1...3, x: x) }
            let event = gestureEvent()
            #expect(tap.gestureTap.handle(InputTap.gestureEventType, event)?.takeUnretainedValue() === event)
            manual.gestureTouches = { _ in nil }
            _ = tap.gestureTap.handle(InputTap.gestureEventType, gestureEvent())
        }
        #expect(recorder.events.isEmpty)
        #expect(!tap.userInputHappened(within: 1))
        manual.runQueue()
        #expect(recorder.take() == [.trackpadSwipe(.next)])

        lift(tap)
        manual.time += 0.20
        let ownGesture = CGEvent(source: nil)!
        ownGesture.type = InputTap.gestureEventType
        manual.gestureTouches = { _ in touches(10...12, x: 0.60) }
        _ = tap.gestureTap.handle(InputTap.gestureEventType, ownGesture)
        manual.gestureTouches = { _ in touches(10...12, x: 0.40) }
        _ = tap.gestureTap.handle(InputTap.gestureEventType, ownGesture)
        manual.runQueue()
        #expect(recorder.take().isEmpty)
    }

    @Test func nativeLeftMousePressAndDragCancelSwipeAndMouseMovedSelfHeals() {
        let tap = makeRunningTap()
        slide(tap, from: 0.60, to: 0.52)

        #expect(!tap.feed(Synth.mouse(.leftMouseDown, at: CGPoint(x: 20, y: 20))))
        slide(tap, from: 0.50, to: 0.30)
        #expect(!tap.feed(Synth.mouse(.leftMouseDragged, at: CGPoint(x: 50, y: 20))))
        #expect(!tap.feed(Synth.mouse(.leftMouseUp, at: CGPoint(x: 50, y: 20))))
        slide(tap, from: 0.30, to: 0.10)
        manual.runQueue()
        #expect(!recorder.take().contains {
            if case .trackpadSwipe = $0 { true } else { false }
        })

        lift(tap)
        _ = tap.feed(Synth.mouse(.leftMouseDown, at: CGPoint(x: 20, y: 20)))
        _ = tap.feed(Synth.mouse(.mouseMoved, at: CGPoint(x: 30, y: 20)))
        manual.runQueue()
        _ = recorder.take()

        slide(tap, from: 0.60, to: 0.40, ids: 10...12)
        manual.runQueue()
        #expect(recorder.take() == [.trackpadSwipe(.next)])
    }

    @Test func pressedAndSwallowedButtonsKeepFingersFromSwiping() {
        let tap = makeRunningTap()
        manual.pressedMouseButtons = true
        slide(tap, from: 0.60, to: 0.40)
        manual.pressedMouseButtons = false
        lift(tap)

        tap.shouldSwallowMouseDown = { button, _, _ in button == 8 }
        #expect(tap.feed(Synth.mouse(.otherMouseDown, at: .zero, quartzButton: 3)))
        slide(tap, from: 0.60, to: 0.40)
        #expect(tap.feed(Synth.mouse(.otherMouseUp, at: .zero, quartzButton: 3)))
        slide(tap, from: 0.40, to: 0.20)
        lift(tap)
        manual.runQueue()
        #expect(!recorder.take().contains(.trackpadSwipe(.next)))

        slide(tap, from: 0.60, to: 0.40)
        manual.runQueue()
        #expect(recorder.take() == [.trackpadSwipe(.next)])
    }

    @Test func fastEarlyReturnWhenDisabledOrSuspended() {
        let tap = makeTap(manual, recorder)
        var extractCalls = 0
        manual.gestureTouches = { _ in
            extractCalls += 1
            return touches(1...3, x: 0.50)
        }

        #expect(tap.trackpadSwipeFingers == 0)
        _ = tap.gestureTap.handle(InputTap.gestureEventType, gestureEvent())
        #expect(extractCalls == 0)

        tap.trackpadSwipeFingers = 3
        tap.isSuspended = true
        _ = tap.gestureTap.handle(InputTap.gestureEventType, gestureEvent())
        #expect(extractCalls == 0)
    }

    @Test(arguments: ["disabled", "denied", "suspended", "stopped", "reconfigured", "wake"])
    func halfASwipeIsForgotten(when interruption: String) {
        let tap = makeRunningTap()
        slide(tap, from: 0.60, to: 0.50)
        switch interruption {
        case "disabled":
            _ = tap.gestureTap.handle(.tapDisabledByTimeout, gestureEvent())
        case "denied":
            tap.shouldReenable = { false }
            _ = tap.gestureTap.handle(.tapDisabledByUserInput, gestureEvent())
            tap.shouldReenable = { true }
            tap.checkGestureTap()
        case "suspended":
            tap.isSuspended = true
            tap.isSuspended = false
        case "stopped":
            tap.stop()
            #expect(tap.start())
        case "wake":
            tap.resetTrackpadSwipe()
        default:
            tap.trackpadSwipeFingers = 3
        }
        slide(tap, from: 0.42, to: 0.42)
        manual.runQueue()
        #expect(recorder.take().isEmpty)
    }
}
