import AppKit

/// Turns scroll events into discrete steps, the way i3 treats wheel clicks.
///
/// A mouse wheel without precise deltas gives one step per event, which is one notch. A trackpad
/// or a smooth-scrolling mouse reports distances, which add up within a gesture and give a step
/// every `stepDistance` points along the dominant axis. Momentum events, the inertia after the
/// fingers lift, are ignored entirely, so that a flick does not race through all the tabs.
struct ScrollAccumulator {
    enum Phase: Equatable {
        /// Not part of a gesture: a wheel, or a device that reports no phases.
        case none
        case mayBegin
        case began
        case changed
        case ended
        case cancelled

        init(_ phase: NSEvent.Phase) {
            if phase.contains(.began) {
                self = .began
            } else if phase.contains(.mayBegin) {
                self = .mayBegin
            } else if phase.contains(.ended) {
                self = .ended
            } else if phase.contains(.cancelled) {
                self = .cancelled
            } else if phase.contains(.changed) || phase.contains(.stationary) {
                self = .changed
            } else {
                self = .none
            }
        }
    }

    struct Sample: Equatable {
        /// The bar under the mouse; moving to another bar starts afresh.
        var barID: Int
        /// AppKit's scrolling deltas: positive y scrolls towards the top, positive x to the left.
        var deltaX: CGFloat
        var deltaY: CGFloat
        var isPrecise: Bool
        var phase: Phase
        var isMomentum: Bool
        var timestamp: TimeInterval
    }

    /// Points of precise scrolling per step.
    var stepDistance: CGFloat = 30
    /// A pause this long between precise events without phases starts a new gesture.
    var idleInterval: TimeInterval = 0.3

    private var accumulatedX: CGFloat = 0
    private var accumulatedY: CGFloat = 0
    private var barID: Int?
    private var lastTimestamp: TimeInterval?

    mutating func consume(_ sample: Sample) -> [ScrollDirection] {
        guard !sample.isMomentum else { return [] }
        let isIdle = lastTimestamp.map { sample.timestamp < $0 || sample.timestamp - $0 > idleInterval } ?? true
        if sample.barID != barID || sample.phase == .began || sample.phase == .mayBegin || isIdle {
            reset()
        }
        barID = sample.barID
        lastTimestamp = sample.timestamp
        defer {
            if sample.phase == .ended || sample.phase == .cancelled { reset() }
        }
        let dx = sample.deltaX.isFinite ? sample.deltaX : 0
        let dy = sample.deltaY.isFinite ? sample.deltaY : 0
        guard sample.isPrecise else {
            if dy != 0, abs(dy) >= abs(dx) {
                return [dy > 0 ? .up : .down]
            }
            if dx != 0 {
                return [dx > 0 ? .left : .right]
            }
            return []
        }
        accumulatedX += dx
        accumulatedY += dy
        let step = stepDistance.isFinite ? max(stepDistance, 1) : 30
        var steps: [ScrollDirection] = []
        if abs(accumulatedY) >= abs(accumulatedX) {
            while abs(accumulatedY) >= step {
                steps.append(accumulatedY > 0 ? .up : .down)
                accumulatedY -= accumulatedY > 0 ? step : -step
            }
            if !steps.isEmpty { accumulatedX = 0 }
        } else {
            while abs(accumulatedX) >= step {
                steps.append(accumulatedX > 0 ? .left : .right)
                accumulatedX -= accumulatedX > 0 ? step : -step
            }
            if !steps.isEmpty { accumulatedY = 0 }
        }
        return steps
    }

    private mutating func reset() {
        accumulatedX = 0
        accumulatedY = 0
    }
}

/// Follows the left button after it went down on a title bar and decides when that is a drag.
struct DragTracker: Equatable {
    let barID: Int
    let tabID: Int?
    /// Where the button went down, in global points, top-left origin.
    let origin: CGPoint
    /// How far the mouse has to move before the drag begins.
    let threshold: CGFloat
    private(set) var isDragging = false

    init(barID: Int, tabID: Int?, origin: CGPoint, threshold: CGFloat) {
        self.barID = barID
        self.tabID = tabID
        self.origin = origin
        self.threshold = threshold.isFinite ? max(threshold, 0) : 0
    }

    /// The phase to report for the mouse moving to `point`, if any.
    mutating func moved(to point: CGPoint) -> DragPhase? {
        if isDragging { return .changed }
        let dx = point.x - origin.x
        let dy = point.y - origin.y
        guard (dx * dx + dy * dy).squareRoot() > threshold else { return nil }
        isDragging = true
        return .began
    }

    /// The phase to report for the button going up.
    func released() -> DragPhase? {
        isDragging ? .ended : nil
    }

    /// The phase to report when tracking stops without the button going up.
    func cancelled() -> DragPhase? {
        isDragging ? .cancelled : nil
    }
}
