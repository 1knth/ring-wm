import AppKit
import Testing
@testable import RingOverlay

private func sample(
    bar: Int = 1,
    dx: CGFloat = 0,
    dy: CGFloat = 0,
    precise: Bool = true,
    phase: ScrollAccumulator.Phase = .changed,
    momentum: Bool = false,
    at time: TimeInterval
) -> ScrollAccumulator.Sample {
    ScrollAccumulator.Sample(barID: bar, deltaX: dx, deltaY: dy, isPrecise: precise, phase: phase, isMomentum: momentum, timestamp: time)
}

@Test func eachWheelNotchIsOneStep() {
    var scroll = ScrollAccumulator()
    #expect(scroll.consume(sample(dy: 1, precise: false, phase: .none, at: 0)) == [.up])
    #expect(scroll.consume(sample(dy: -3, precise: false, phase: .none, at: 0.01)) == [.down])
    #expect(scroll.consume(sample(dx: 2, precise: false, phase: .none, at: 0.02)) == [.left])
    #expect(scroll.consume(sample(dx: -0.5, precise: false, phase: .none, at: 0.03)) == [.right])
    #expect(scroll.consume(sample(precise: false, phase: .none, at: 0.04)) == [])
    #expect(scroll.consume(sample(dx: .nan, dy: .infinity, precise: false, phase: .none, at: 0.05)) == [])
}

@Test func trackpadDistanceAddsUpToSteps() {
    var scroll = ScrollAccumulator()
    #expect(scroll.consume(sample(dy: 10, phase: .began, at: 0)) == [])
    #expect(scroll.consume(sample(dy: 10, at: 0.016)) == [])
    #expect(scroll.consume(sample(dy: 10, at: 0.032)) == [.up])
    #expect(scroll.consume(sample(dy: 70, at: 0.048)) == [.up, .up])
    #expect(scroll.consume(sample(dy: -15, at: 0.064)) == [])
    #expect(scroll.consume(sample(dy: -40, at: 0.080)) == [.down])
}

@Test func momentumNeverSwitchesTabs() {
    var scroll = ScrollAccumulator()
    #expect(scroll.consume(sample(dy: 25, phase: .began, at: 0)) == [])
    #expect(scroll.consume(sample(dy: 0, phase: .ended, at: 0.02)) == [])
    for index in 0..<40 {
        #expect(scroll.consume(sample(dy: 80, phase: .none, momentum: true, at: 0.03 + Double(index) * 0.016)) == [])
    }
}

@Test func aNewGestureStartsFromNothing() {
    var scroll = ScrollAccumulator()
    #expect(scroll.consume(sample(dy: 25, phase: .began, at: 0)) == [])
    #expect(scroll.consume(sample(dy: 0, phase: .ended, at: 0.02)) == [])
    #expect(scroll.consume(sample(dy: 25, phase: .began, at: 0.5)) == [])
    #expect(scroll.consume(sample(dy: 4, at: 0.52)) == [])
    #expect(scroll.consume(sample(dy: 1, at: 0.54)) == [.up])
}

@Test func movingToAnotherBarStartsFromNothing() {
    var scroll = ScrollAccumulator()
    #expect(scroll.consume(sample(bar: 1, dy: 25, phase: .began, at: 0)) == [])
    #expect(scroll.consume(sample(bar: 2, dy: 25, at: 0.016)) == [])
    #expect(scroll.consume(sample(bar: 2, dy: 5, at: 0.032)) == [.up])
}

@Test func pausesSeparatePhaselessSmoothScrolling() {
    var scroll = ScrollAccumulator()
    #expect(scroll.consume(sample(dy: 20, phase: .none, at: 0)) == [])
    #expect(scroll.consume(sample(dy: 20, phase: .none, at: 1)) == [])
    #expect(scroll.consume(sample(dy: 20, phase: .none, at: 1.1)) == [.up])
}

@Test func theDominantAxisDecidesTheDirection() {
    var scroll = ScrollAccumulator()
    #expect(scroll.consume(sample(dx: -35, dy: 12, phase: .began, at: 0)) == [.right])
    #expect(scroll.consume(sample(dx: 0, dy: 20, at: 0.016)) == [])
    #expect(scroll.consume(sample(dx: 0, dy: 15, at: 0.032)) == [.up])
}

@Test func eventPhasesMapToGesturePhases() {
    #expect(ScrollAccumulator.Phase(NSEvent.Phase.began) == .began)
    #expect(ScrollAccumulator.Phase(NSEvent.Phase.changed) == .changed)
    #expect(ScrollAccumulator.Phase(NSEvent.Phase.stationary) == .changed)
    #expect(ScrollAccumulator.Phase(NSEvent.Phase.ended) == .ended)
    #expect(ScrollAccumulator.Phase(NSEvent.Phase.cancelled) == .cancelled)
    #expect(ScrollAccumulator.Phase(NSEvent.Phase.mayBegin) == .mayBegin)
    #expect(ScrollAccumulator.Phase(NSEvent.Phase()) == .none)
}

@Test func dragBeginsOnlyPastTheThreshold() {
    var drag = DragTracker(barID: 1, tabID: 2, origin: CGPoint(x: 100, y: 100), threshold: 4)
    #expect(drag.moved(to: CGPoint(x: 102, y: 102)) == nil)
    #expect(drag.moved(to: CGPoint(x: 104, y: 100)) == nil)
    #expect(!drag.isDragging)
    #expect(drag.released() == nil)
    #expect(drag.cancelled() == nil)
    #expect(drag.moved(to: CGPoint(x: 103, y: 103)) == .began)
    #expect(drag.isDragging)
    #expect(drag.moved(to: CGPoint(x: 100, y: 100)) == .changed)
    #expect(drag.released() == .ended)
    #expect(drag.cancelled() == .cancelled)
}

@Test func dragThresholdIsSanitised() {
    var negative = DragTracker(barID: 1, tabID: nil, origin: .zero, threshold: -10)
    #expect(negative.moved(to: CGPoint(x: 0.5, y: 0)) == .began)
    var notANumber = DragTracker(barID: 1, tabID: nil, origin: .zero, threshold: .nan)
    #expect(notANumber.moved(to: CGPoint(x: 0.5, y: 0)) == .began)
}

@Test func buttonNumbersMapToButtons() {
    #expect(MouseButton(buttonNumber: 0) == .left)
    #expect(MouseButton(buttonNumber: 1) == .right)
    #expect(MouseButton(buttonNumber: 2) == .middle)
    #expect(MouseButton(buttonNumber: 4) == .other(4))
}
