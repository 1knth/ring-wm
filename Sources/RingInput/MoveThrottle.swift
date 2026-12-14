import CoreGraphics
import Foundation

/// Rate limit for pointer-moved notifications (`focus_follows_mouse`). Pure: the caller supplies the
/// time and runs the timer, so tests drive it with a fake clock.
///
/// The first move after a quiet spell is delivered at once; moves inside `interval` of the last
/// delivery are coalesced into one delivery at the end of the interval, carrying the newest location.
/// The place the pointer comes to rest is therefore always delivered, at most `interval` late.
///
/// The protocol: `record` returns a delay when the caller must schedule a call to `flush` after that
/// long (nil when a flush is already scheduled); `flush` returns the location to deliver, if any.
public struct MoveThrottle: Sendable {
    /// The shortest time between two deliveries, in seconds. Zero delivers every move (still coalesced
    /// to one pending notification).
    public var interval: TimeInterval

    /// The newest location not delivered yet.
    public private(set) var pending: CGPoint?
    private var lastDelivery: TimeInterval?
    /// A flush has been asked for and has not happened.
    public private(set) var isFlushScheduled = false

    public init(interval: TimeInterval = 0.05) {
        self.interval = max(0, interval)
    }

    /// Notes a move to `location` at `now`. Returns how long to wait before calling `flush`, or nil when
    /// a flush is already on its way and will carry this location.
    public mutating func record(_ location: CGPoint, at now: TimeInterval) -> TimeInterval? {
        pending = location
        guard !isFlushScheduled else { return nil }
        isFlushScheduled = true
        guard let lastDelivery else { return 0 }
        return max(0, lastDelivery + interval - now)
    }

    /// The location to deliver now, if a move is pending. Call when the delay `record` returned is up.
    public mutating func flush(at now: TimeInterval) -> CGPoint? {
        isFlushScheduled = false
        guard let location = pending else { return nil }
        pending = nil
        lastDelivery = now
        return location
    }

    /// Drops the pending move and forgets the last delivery. A flush already scheduled finds nothing.
    public mutating func reset() {
        pending = nil
        lastDelivery = nil
        isFlushScheduled = false
    }
}
