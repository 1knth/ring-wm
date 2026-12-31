import CoreGraphics
import Foundation

public enum TrackpadSwipeDirection: Equatable, Sendable {
    case next
    case previous
}

public struct TrackpadTouchSample: Equatable {
    public var id: AnyHashable
    public var x: CGFloat
    public var y: CGFloat

    public init(id: AnyHashable, x: CGFloat, y: CGFloat) {
        self.id = id
        self.x = x
        self.y = y
    }
}

public struct TrackpadSwipeRecognizer {
    public static let defaultThreshold: CGFloat = 0.14
    public static let staleGap: TimeInterval = 0.35
    public static let cooldown: TimeInterval = 0.25
    public static let horizontalDominance: CGFloat = 1.5

    public var fingers: Int {
        didSet {
            if oldValue != fingers { reset() }
        }
    }
    public var natural: Bool
    public var threshold: CGFloat

    private var previousPositions: [AnyHashable: CGPoint] = [:]
    private var sumX: CGFloat = 0
    private var sumY: CGFloat = 0
    private var latched = false
    private var lastMatchingTouchTime: TimeInterval?
    private var lastFireTime: TimeInterval?

    public init(fingers: Int = 3, natural: Bool = true, threshold: CGFloat = defaultThreshold) {
        self.fingers = fingers
        self.natural = natural
        self.threshold = threshold
    }

    public mutating func reset() {
        clearTracking()
        latched = false
        lastMatchingTouchTime = nil
        lastFireTime = nil
    }

    private mutating func clearTracking() {
        previousPositions.removeAll()
        sumX = 0
        sumY = 0
    }

    public mutating func process(
        touches: [TrackpadTouchSample],
        now: TimeInterval,
        buttonsPressed: Bool = false
    ) -> TrackpadSwipeDirection? {
        guard fingers > 0 else { return nil }

        if let lastMatchingTouchTime, now - lastMatchingTouchTime > Self.staleGap {
            clearTracking()
            latched = false
            self.lastMatchingTouchTime = nil
        }

        if touches.isEmpty {
            clearTracking()
            latched = false
            lastMatchingTouchTime = nil
            return nil
        }

        if buttonsPressed || touches.count != fingers {
            clearTracking()
            return nil
        }

        var currentPositions: [AnyHashable: CGPoint] = [:]
        currentPositions.reserveCapacity(touches.count)
        for touch in touches {
            currentPositions[touch.id] = CGPoint(x: touch.x, y: touch.y)
        }
        guard currentPositions.count == fingers else {
            clearTracking()
            return nil
        }

        lastMatchingTouchTime = now

        if latched || (lastFireTime.map { now - $0 < Self.cooldown } ?? false) {
            previousPositions = currentPositions
            sumX = 0
            sumY = 0
            return nil
        }

        var deltaX: CGFloat = 0
        var deltaY: CGFloat = 0
        var matched = 0
        for (id, point) in currentPositions {
            if let previous = previousPositions[id] {
                deltaX += point.x - previous.x
                deltaY += point.y - previous.y
                matched += 1
            }
        }
        previousPositions = currentPositions

        guard matched > 0 else {
            sumX = 0
            sumY = 0
            return nil
        }

        sumX += deltaX / CGFloat(matched)
        sumY += deltaY / CGFloat(matched)

        guard abs(sumX) >= threshold, abs(sumX) > abs(sumY) * Self.horizontalDominance else {
            return nil
        }

        let movingLeft = sumX < 0
        let direction: TrackpadSwipeDirection = (movingLeft == natural) ? .next : .previous
        latched = true
        lastFireTime = now
        sumX = 0
        sumY = 0
        return direction
    }
}
