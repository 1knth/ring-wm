import CoreGraphics
import Foundation

// Native tab groups. AppKit keeps every tab of a window as a window of its own and shows one of them: the
// others are ordered out and on no Space. Selecting a tab gives the new tab the group's frame, orders it in,
// and only then orders the old one out. To the tree a tab group is one container, so the window that comes in
// must take the place of the one that goes out instead of being tiled beside it for a moment.
//
// Nothing in WindowServer says "these two windows are one tab group". What can be seen is a window of the same
// app arriving at exactly the frame of a window ring already manages, and the managed one leaving right after.
// So a newcomer that could be a tab is held out of the tree briefly:
//   - the managed window leaves while the newcomer is held: a tab switch, the newcomer takes its place;
//   - the managed window stays: the newcomer is a window of its own and is managed like any other.
// The other order happens too (the selected tab is closed: it goes first, its neighbour is shown after), so a
// window that leaves is remembered for the same short time and a newcomer at its frame is put where it was.
//
// Pure bookkeeping: the caller reports arrivals and departures with the time, and acts on the answers.

public struct TabTracker: Sendable {
    /// How long a possible tab waits for the window it may be replacing to leave, and how long a place is kept
    /// for a successor after a window left.
    public static let patience: TimeInterval = 0.25
    /// How far two frames may differ and still count as the same place.
    public static let tolerance: CGFloat = 1

    public struct Tile: Equatable, Sendable {
        public var id: UInt32
        public var pid: Int32
        public var frame: CGRect
        public init(id: UInt32, pid: Int32, frame: CGRect) {
            self.id = id
            self.pid = pid
            self.frame = frame
        }
    }

    public enum Arrival: Equatable, Sendable {
        /// A window of its own: manage it the normal way.
        case manage
        /// Possibly the next tab of the managed window `tile`: keep it out of the tree and ask `settle` later.
        case hold(tile: UInt32)
        /// The successor of a window that just left: put it where `departed` was.
        case replace(departed: UInt32)
    }

    private struct Held: Sendable {
        var tile: UInt32
        var since: TimeInterval
    }

    private struct Ghost: Sendable {
        var tile: Tile
        var since: TimeInterval
    }

    private var held: [UInt32: Held] = [:]
    private var ghosts: [Ghost] = []
    /// Windows that were held once and turned out to be windows of their own. They are not held again: an app
    /// that opens every window at the previous window's frame would otherwise wait each time it is shown.
    private var settled: Set<UInt32> = []

    public init() {}

    /// The windows being held, for the caller's bookkeeping.
    public var heldWindows: Set<UInt32> { Set(held.keys) }

    public func isHeld(_ window: UInt32) -> Bool { held[window] != nil }

    /// A window that is not in the tree is there to be managed. `tiles` are the windows the tree manages now,
    /// with the frames they have on screen. `mayBeTab` is false when the caller knows the window is not part of
    /// a tab group (its app reports no tab bar): it is then never held.
    public mutating func arrived(_ window: UInt32, pid: Int32, frame: CGRect, tiles: [Tile], mayBeTab: Bool = true,
                                 now: TimeInterval) -> Arrival {
        if let current = held[window] { return .hold(tile: current.tile) }
        if let index = ghosts.firstIndex(where: {
            now - $0.since <= Self.patience && $0.tile.pid == pid && Self.same($0.tile.frame, frame)
        }) {
            let ghost = ghosts.remove(at: index)
            settled.insert(window)
            return .replace(departed: ghost.tile.id)
        }
        guard mayBeTab, !settled.contains(window),
              let tile = tiles.first(where: { $0.id != window && $0.pid == pid && Self.same($0.frame, frame) }),
              !held.values.contains(where: { $0.tile == tile.id }) else {
            settled.insert(window)
            return .manage
        }
        held[window] = Held(tile: tile.id, since: now)
        return .hold(tile: tile.id)
    }

    /// A managed window is no longer there to be managed (closed, ordered out, or now an unselected tab).
    /// Returns the held window that takes its place in the tree. With none, the place is remembered for a
    /// successor that has not arrived yet; the caller removes the window from the tree as usual and keeps
    /// what it needs to put a successor there.
    public mutating func departed(_ tile: Tile, now: TimeInterval) -> UInt32? {
        settled.remove(tile.id)
        if let successor = held.first(where: { $0.value.tile == tile.id })?.key {
            held[successor] = nil
            settled.insert(successor)
            return successor
        }
        ghosts.append(Ghost(tile: tile, since: now))
        return nil
    }

    /// The held windows whose time is up: the window each might have replaced is still there, so they are
    /// windows of their own. The caller manages them the normal way.
    public mutating func settle(now: TimeInterval) -> [UInt32] {
        let due = held.filter { now - $0.value.since >= Self.patience }.keys.sorted()
        for window in due {
            held[window] = nil
            settled.insert(window)
        }
        return due
    }

    /// A held window turned out not to be a tab (its app says it has no tab bar): it is a window of its own
    /// right away. False if it was not held.
    public mutating func release(_ window: UInt32) -> Bool {
        guard held.removeValue(forKey: window) != nil else { return false }
        settled.insert(window)
        return true
    }

    /// The departed windows whose place is no longer kept. The caller drops what it saved for them. Every
    /// departure `departed` answered with nil is reported here once, unless a successor took its place.
    public mutating func expiredDepartures(now: TimeInterval) -> [UInt32] {
        let expired = ghosts.filter { now - $0.since > Self.patience }.map(\.tile.id)
        ghosts.removeAll { now - $0.since > Self.patience }
        return expired
    }

    /// When to call `settle` and `expiredDepartures` next, nil when nothing is waiting.
    public var nextDeadline: TimeInterval? {
        let times = held.values.map(\.since) + ghosts.map(\.since)
        return times.min().map { $0 + Self.patience }
    }

    /// A window is gone for good: forget everything about it.
    public mutating func forget(_ window: UInt32) {
        held[window] = nil
        settled.remove(window)
    }

    static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
