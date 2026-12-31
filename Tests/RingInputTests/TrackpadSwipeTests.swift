import CoreGraphics
import Foundation
@testable import RingInput
import Testing

private func touches(_ count: Int, x: CGFloat, y: CGFloat = 0.5, idOffset: Int = 0) -> [TrackpadTouchSample] {
    (0..<count).map { index in
        TrackpadTouchSample(id: index + idOffset, x: x + CGFloat(index) * 0.05, y: y)
    }
}

private func gestureEvent() -> CGEvent {
    Synth.fromHardware(CGEvent(source: nil)!)
}

@Suite struct TrackpadSwipeRecognizerTests {
    @Test func threeFingerNaturalSwipesFireNextLeftAndPreviousRight() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 3, natural: true)

        #expect(recognizer.process(touches: touches(3, x: 0.50), now: 1.00) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.42), now: 1.02) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.34), now: 1.04) == .next)

        #expect(recognizer.process(touches: [], now: 1.10) == nil)

        #expect(recognizer.process(touches: touches(3, x: 0.30), now: 1.40) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.38), now: 1.42) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.46), now: 1.44) == .previous)
    }

    @Test func reversedDirectionFlipsNextAndPrevious() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 3, natural: false)

        #expect(recognizer.process(touches: touches(3, x: 0.50), now: 1.00) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.34), now: 1.02) == .previous)

        #expect(recognizer.process(touches: [], now: 1.05) == nil)

        #expect(recognizer.process(touches: touches(3, x: 0.30), now: 1.40) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.46), now: 1.42) == .next)
    }

    @Test func fourFingerModeIgnoresThreeAndFiresOnFour() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 4, natural: true)

        #expect(recognizer.process(touches: touches(3, x: 0.50), now: 1.00) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.20), now: 1.02) == nil)

        #expect(recognizer.process(touches: touches(4, x: 0.50), now: 1.04) == nil)
        #expect(recognizer.process(touches: touches(4, x: 0.35), now: 1.06) == .next)
    }

    @Test func offModeNeverFires() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 0, natural: true)

        #expect(recognizer.process(touches: touches(3, x: 0.50), now: 1.00) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.10), now: 1.02) == nil)
        #expect(recognizer.process(touches: touches(4, x: 0.50), now: 1.04) == nil)
        #expect(recognizer.process(touches: touches(4, x: 0.10), now: 1.06) == nil)
    }

    @Test func verticalAndDiagonalSwipesAreRejected() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 3, natural: true)

        #expect(recognizer.process(touches: touches(3, x: 0.50, y: 0.25), now: 1.00) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.48, y: 0.625), now: 1.02) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.3125, y: 0.625), now: 1.04) == nil)

        #expect(recognizer.process(touches: [], now: 1.10) == nil)

        #expect(recognizer.process(touches: touches(3, x: 0.50, y: 0.25), now: 1.20) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.3125, y: 0.375), now: 1.22) == nil)

        #expect(recognizer.process(touches: [], now: 1.25) == nil)

        #expect(recognizer.process(touches: touches(3, x: 0.50, y: 0.25), now: 1.30) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.3125, y: 0.35), now: 1.32) == .next)
    }

    @Test func thresholdAndTwoFingerRejection() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 3, natural: true, threshold: 0.14)

        #expect(recognizer.process(touches: touches(2, x: 0.50), now: 1.00) == nil)
        #expect(recognizer.process(touches: touches(2, x: 0.10), now: 1.02) == nil)

        #expect(recognizer.process(touches: touches(3, x: 0.50), now: 1.04) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.37), now: 1.06) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.35), now: 1.08) == .next)
    }

    @Test func touchIDReplacementDoesNotProduceCentroidJump() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 3, natural: true)

        let frame1 = [
            TrackpadTouchSample(id: 1, x: 0.50, y: 0.50),
            TrackpadTouchSample(id: 2, x: 0.55, y: 0.50),
            TrackpadTouchSample(id: 3, x: 0.90, y: 0.50),
        ]
        let frame2 = [
            TrackpadTouchSample(id: 1, x: 0.49, y: 0.50),
            TrackpadTouchSample(id: 2, x: 0.54, y: 0.50),
            TrackpadTouchSample(id: 4, x: 0.10, y: 0.50),
        ]
        #expect(recognizer.process(touches: frame1, now: 1.00) == nil)
        #expect(recognizer.process(touches: frame2, now: 1.02) == nil)

        let frame3 = [
            TrackpadTouchSample(id: 1, x: 0.34, y: 0.50),
            TrackpadTouchSample(id: 2, x: 0.39, y: 0.50),
            TrackpadTouchSample(id: 4, x: -0.05, y: 0.50),
        ]
        #expect(recognizer.process(touches: frame3, now: 1.04) == .next)
    }

    @Test func buttonsPressedProtectsThreeFingerDrag() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 3, natural: true)

        #expect(recognizer.process(touches: touches(3, x: 0.50), now: 1.00, buttonsPressed: true) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.20), now: 1.02, buttonsPressed: true) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.15), now: 1.04, buttonsPressed: false) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.10), now: 1.06, buttonsPressed: false) == nil)
    }

    @Test func latchPersistsAcrossPartialLiftAndClearsOnlyOnFullLiftOrStaleGap() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 3, natural: true)

        #expect(recognizer.process(touches: touches(3, x: 0.60), now: 1.00) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.44), now: 1.02) == .next)
        #expect(recognizer.process(touches: touches(3, x: 0.20), now: 1.04) == nil)
        #expect(recognizer.process(touches: touches(2, x: 0.20), now: 1.06) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.50), now: 1.35) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.30), now: 1.37) == nil)

        #expect(recognizer.process(touches: [], now: 1.40) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.50), now: 1.42) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.34), now: 1.44) == .next)
    }

    @Test func staleFrameGapUnlatchesWhenTouchUpWasDropped() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 3, natural: true)

        #expect(recognizer.process(touches: touches(3, x: 0.60), now: 1.00) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.44), now: 1.02) == .next)

        #expect(recognizer.process(touches: touches(3, x: 0.60), now: 1.36) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.44), now: 1.38) == nil)

        #expect(recognizer.process(touches: touches(3, x: 0.60), now: 1.80) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.44), now: 1.82) == .next)
    }

    @Test func sustainedOneOrTwoFingerActivityAfterSwipeUnlatchesForNextSwipe() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 3, natural: true)

        #expect(recognizer.process(touches: touches(3, x: 0.60), now: 1.00) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.44), now: 1.02) == .next)

        #expect(recognizer.process(touches: touches(2, x: 0.44), now: 1.10) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.60), now: 1.20) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.44), now: 1.22) == nil)

        for step in 1...9 {
            let t = 1.22 + Double(step) * 0.05
            let fingerCount = step.isMultiple(of: 2) ? 2 : 1
            #expect(recognizer.process(touches: touches(fingerCount, x: 0.30 + CGFloat(step) * 0.02), now: t) == nil)
        }

        #expect(recognizer.process(touches: touches(3, x: 0.60), now: 1.70) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.44), now: 1.72) == .next)
    }

    @Test func cooldownBlocksBouncyLiftOffWithoutPreAccumulating() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 3, natural: true)

        #expect(recognizer.process(touches: touches(3, x: 0.60), now: 1.00) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.44), now: 1.02) == .next)
        #expect(recognizer.process(touches: [], now: 1.05) == nil)

        #expect(recognizer.process(touches: touches(3, x: 0.60), now: 1.12) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.40), now: 1.16) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.39), now: 1.28) == nil)

        #expect(recognizer.process(touches: touches(3, x: 0.24), now: 1.30) == .next)
    }

    @Test func disjointTouchIDsResetAccumulatedDeltas() {
        var recognizer = TrackpadSwipeRecognizer(fingers: 3, natural: true)

        #expect(recognizer.process(touches: touches(3, x: 0.50, idOffset: 0), now: 1.00) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.40, idOffset: 0), now: 1.02) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.50, idOffset: 10), now: 1.10) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.42, idOffset: 10), now: 1.12) == nil)
        #expect(recognizer.process(touches: touches(3, x: 0.35, idOffset: 10), now: 1.14) == .next)
    }
}

@Suite struct InputTapTrackpadSwipeTests {
    let manual = ManualEnvironment()
    let recorder = Recorder()

    @Test func tappedEventsIncludeGestureAndEventTapSetsBit29() {
        #expect(InputTap.tappedEvents.contains(InputTap.gestureEventType))
        let tap = EventTap(mode: .listenOnly, events: InputTap.tappedEvents) { _, _ in false }
        #expect((tap.eventMask & (CGEventMask(1) << 29)) != 0)
    }

    @Test func gestureEventsAreNeverSwallowedAndDeliverAsynchronously() {
        let tap = makeTap(manual, recorder)
        tap.trackpadSwipeFingers = 3
        tap.trackpadSwipeNatural = true

        var currentTouches: [TrackpadTouchSample] = []
        manual.gestureTouches = { _ in currentTouches }

        currentTouches = touches(3, x: 0.60)
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))
        manual.time += 0.02
        currentTouches = touches(3, x: 0.44)
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))

        #expect(recorder.events.isEmpty)
        #expect(manual.pendingAsync == 1)
        manual.runQueue()
        #expect(recorder.take() == [.trackpadSwipe(.next)])

        let ownGesture = CGEvent(source: nil)!
        currentTouches = touches(3, x: 0.10)
        #expect(!tap.handle(InputTap.gestureEventType, ownGesture))
        manual.runQueue()
        #expect(recorder.take().isEmpty)
    }

    @Test func fastEarlyReturnWhenDisabledOrSuspended() {
        let tap = makeTap(manual, recorder)
        var extractCalls = 0
        manual.gestureTouches = { _ in
            extractCalls += 1
            return touches(3, x: 0.50)
        }

        #expect(tap.trackpadSwipeFingers == 0)
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))
        #expect(extractCalls == 0)

        tap.trackpadSwipeFingers = 3
        tap.isSuspended = true
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))
        #expect(extractCalls == 0)
    }

    @Test func buttonsAndActiveDragSuppressTrackpadSwipe() {
        let tap = makeTap(manual, recorder)
        tap.trackpadSwipeFingers = 3
        tap.dragModifier = .command
        tap.shouldBeginDrag = { _, _ in true }

        var currentTouches: [TrackpadTouchSample] = []
        manual.gestureTouches = { _ in currentTouches }

        manual.pressedMouseButtons = true
        currentTouches = touches(3, x: 0.60)
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))
        manual.time += 0.02
        currentTouches = touches(3, x: 0.40)
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))
        manual.pressedMouseButtons = false
        manual.runQueue()
        #expect(recorder.take().isEmpty)

        #expect(tap.feed(Synth.mouse(.leftMouseDown, at: CGPoint(x: 10, y: 10), flags: .maskCommand)))
        #expect(tap.activeDrag == .left)
        currentTouches = touches(3, x: 0.60)
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))
        manual.time += 0.02
        currentTouches = touches(3, x: 0.40)
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))
        manual.runQueue()
        #expect(!recorder.take().contains {
            if case .trackpadSwipe = $0 { true } else { false }
        })
        #expect(tap.feed(Synth.mouse(.leftMouseUp, at: CGPoint(x: 10, y: 10))))
        manual.runQueue()
        _ = recorder.take()

        tap.shouldSwallowMouseDown = { button, _, _ in button == 8 }
        #expect(tap.feed(Synth.mouse(.otherMouseDown, at: CGPoint(x: 10, y: 10), quartzButton: 3)))
        #expect(tap.activeDrag == nil)
        #expect(tap.swallowedButtons == [8])
        currentTouches = touches(3, x: 0.60)
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))
        manual.time += 0.02
        currentTouches = touches(3, x: 0.40)
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))
        manual.runQueue()
        #expect(!recorder.take().contains {
            if case .trackpadSwipe = $0 { true } else { false }
        })
        #expect(tap.feed(Synth.mouse(.otherMouseUp, at: CGPoint(x: 10, y: 10), quartzButton: 3)))
        manual.time += 0.40
        currentTouches = touches(3, x: 0.60)
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))
        manual.time += 0.02
        currentTouches = touches(3, x: 0.40)
        #expect(!tap.handle(InputTap.gestureEventType, gestureEvent()))
        manual.runQueue()
        #expect(recorder.take() == [.trackpadSwipe(.next)])
    }

    @Test func resetsOnDisableSuspendStopAndConfigChange() {
        let tap = makeTap(manual, recorder)
        tap.trackpadSwipeFingers = 3

        var currentTouches: [TrackpadTouchSample] = []
        manual.gestureTouches = { _ in currentTouches }

        func feedPartialSwipe() {
            currentTouches = []
            _ = tap.handle(InputTap.gestureEventType, gestureEvent())
            manual.time += 0.30
            currentTouches = touches(3, x: 0.60)
            _ = tap.handle(InputTap.gestureEventType, gestureEvent())
            manual.time += 0.02
            currentTouches = touches(3, x: 0.50)
            _ = tap.handle(InputTap.gestureEventType, gestureEvent())
            manual.time += 0.02
        }

        feedPartialSwipe()
        #expect(!tap.handle(.tapDisabledByTimeout, CGEvent(source: nil)!))
        currentTouches = touches(3, x: 0.42)
        _ = tap.handle(InputTap.gestureEventType, gestureEvent())
        manual.runQueue()
        #expect(recorder.take().isEmpty)

        feedPartialSwipe()
        #expect(!tap.handle(.tapDisabledByUserInput, CGEvent(source: nil)!))
        currentTouches = touches(3, x: 0.42)
        _ = tap.handle(InputTap.gestureEventType, gestureEvent())
        manual.runQueue()
        #expect(recorder.take().isEmpty)

        feedPartialSwipe()
        tap.isSuspended = true
        tap.isSuspended = false
        currentTouches = touches(3, x: 0.42)
        _ = tap.handle(InputTap.gestureEventType, gestureEvent())
        manual.runQueue()
        #expect(recorder.take().isEmpty)

        feedPartialSwipe()
        tap.stop()
        currentTouches = touches(3, x: 0.42)
        _ = tap.handle(InputTap.gestureEventType, gestureEvent())
        manual.runQueue()
        #expect(recorder.take().isEmpty)

        feedPartialSwipe()
        tap.trackpadSwipeNatural = false
        currentTouches = touches(3, x: 0.42)
        _ = tap.handle(InputTap.gestureEventType, gestureEvent())
        manual.runQueue()
        #expect(recorder.take().isEmpty)
    }
}
