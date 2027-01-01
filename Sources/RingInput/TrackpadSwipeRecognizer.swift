import CoreGraphics
import Foundation

public enum TrackpadSwipeDirection: Equatable, Sendable {
    case next
    case previous
}

public struct TrackpadTouchSample: Equatable, Sendable {
    public var id: Int
    public var x: CGFloat
    public var y: CGFloat

    public init(id: Int, x: CGFloat, y: CGFloat) {
        self.id = id
        self.x = x
        self.y = y
    }
}

public struct TrackpadSwipeRecognizer {
    public static let defaultThreshold: CGFloat = 0.14
    public static let staleGap: TimeInterval = 0.35
    public static let cooldown: TimeInterval = 0.12
    public static let horizontalDominance: CGFloat = 1.5

    public var fingers: Int {
        didSet {
            if oldValue != fingers { reset() }
        }
    }
    public var natural: Bool
    public var threshold: CGFloat

    private var origins: [Int: CGPoint] = [:]
    private var lastPositions: [Int: CGPoint] = [:]
    private var touching: Set<Int> = []
    private var spent: Set<Int> = []
    private var maxAbsY: CGFloat = 0
    private var lastFrameTime: TimeInterval?
    private var lastFireTime: TimeInterval?

    public init(fingers: Int = 3, natural: Bool = true, threshold: CGFloat = defaultThreshold) {
        self.fingers = fingers
        self.natural = natural
        self.threshold = threshold
    }

    public mutating func reset() {
        origins.removeAll()
        lastPositions.removeAll()
        touching.removeAll()
        spent.removeAll()
        maxAbsY = 0
        lastFrameTime = nil
        lastFireTime = nil
    }

    public mutating func cancelActiveGesture() {
        spent.formUnion(touching)
    }

    public mutating func process(
        touches: [TrackpadTouchSample],
        now: TimeInterval,
        buttonsPressed: Bool = false
    ) -> TrackpadSwipeDirection? {
        guard fingers > 0 else { return nil }

        if let lastFireTime, now < lastFireTime {
            self.lastFireTime = nil
        }

        var currentPositions: [Int: CGPoint] = [:]
        currentPositions.reserveCapacity(touches.count)
        for touch in touches {
            guard touch.x.isFinite, touch.y.isFinite else {
                origins.removeAll()
                maxAbsY = 0
                return nil
            }
            currentPositions[touch.id] = CGPoint(x: touch.x, y: touch.y)
        }
        guard currentPositions.count == touches.count else {
            origins.removeAll()
            maxAbsY = 0
            return nil
        }

        let current = Set(currentPositions.keys)
        let isStale = lastFrameTime.map { now < $0 || now - $0 > Self.staleGap } ?? false
        if isStale {
            let stayedPut = !current.isEmpty
                && current.isSubset(of: touching)
                && currentPositions.allSatisfy { id, point in
                    lastPositions[id].map { hypot(point.x - $0.x, point.y - $0.y) < threshold / 2 } ?? false
                }
            if !stayedPut {
                spent.removeAll()
            }
            origins = currentPositions
            maxAbsY = 0
        } else if !current.isSubset(of: touching) {
            origins = currentPositions
            maxAbsY = 0
        }
        lastFrameTime = now
        lastPositions = currentPositions
        touching = current
        spent.formIntersection(current)
        if buttonsPressed { spent = current }

        if let lastFireTime, now - lastFireTime < Self.cooldown {
            origins = currentPositions
            maxAbsY = 0
            return nil
        }

        guard !current.isEmpty, spent.isEmpty, currentPositions.count == origins.count else { return nil }

        var moving: [(id: Int, x: CGFloat, y: CGFloat)] = []
        moving.reserveCapacity(currentPositions.count)
        for (id, point) in currentPositions {
            guard let origin = origins[id] else { return nil }
            let dx = point.x - origin.x
            let dy = point.y - origin.y
            let distance = hypot(dx, dy)
            if distance >= threshold / 2 {
                moving.append((id: id, x: dx, y: dy))
            } else if distance >= threshold / 4 {
                return nil
            }
        }
        guard moving.count == fingers else { return nil }

        var sumX: CGFloat = 0
        var sumY: CGFloat = 0
        for finger in moving {
            sumX += finger.x
            sumY += finger.y
        }
        let x = sumX / CGFloat(fingers)
        let y = sumY / CGFloat(fingers)
        maxAbsY = max(maxAbsY, abs(y))

        let movesTogether = moving.allSatisfy { ($0.x < 0) == (x < 0) }
        if movesTogether, abs(x) >= threshold, abs(x) > maxAbsY * Self.horizontalDominance {
            spent = Set(moving.map(\.id))
            lastFireTime = now
            maxAbsY = 0
            return (x < 0) == natural ? .next : .previous
        }
        if maxAbsY >= threshold {
            spent = Set(moving.map(\.id))
        }
        return nil
    }
}
