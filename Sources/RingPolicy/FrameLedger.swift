import CoreGraphics
import Foundation

// Whose frame is it? ring asks apps to move and resize their windows, apps answer late and not always with
// the frame asked for (a terminal rounds to its character grid, a browser has a minimum width), and windows
// also move without ring: the user drags one, an app resizes itself. All of these arrive as the same
// WindowServer event, "the window has a new frame".
//
// The ledger keeps, per window, the frame ring asked for last and where the app put the window in answer. A
// frame WindowServer reports is then one of three things: expected (what was asked, or the app's answer to
// it), in flight (a write is under way, so this may be a frame in between), or foreign (somebody else did it).
// Only foreign frames call for a decision, and that keeps ring from fighting an app over a frame the app will
// never take, or treating its own writes as the user's.

public struct FrameLedger: Sendable {
    public enum Sighting: Equatable, Sendable {
        case expected
        case inFlight
        case foreign
    }

    /// How many times a frame is put back within `reassertWindow` seconds before ring gives the window its way.
    public static let reassertLimit = 3
    public static let reassertWindow: TimeInterval = 2
    static let tolerance: CGFloat = 1

    private struct Entry: Sendable {
        var requested: CGRect
        /// The write for `requested` has not reported back yet.
        var inFlight: Bool
        /// Where the app put the window in answer to `requested`.
        var settled: CGRect?
        var reasserts: [TimeInterval] = []
    }

    private var entries: [UInt32: Entry] = [:]

    public init() {}

    /// The frame last asked for, nil for a window ring never placed.
    public func requested(_ window: UInt32) -> CGRect? { entries[window]?.requested }

    /// Where the window is believed to be: the app's answer to the last request when there is one.
    public func settled(_ window: UInt32) -> CGRect? { entries[window]?.settled }

    /// The layout wants `target` for the window. True when that needs a write: the target is new, or the last
    /// write for it failed. False when it was asked for already, whatever the app made of it.
    public mutating func want(_ window: UInt32, _ target: CGRect) -> Bool {
        if let entry = entries[window], Self.same(entry.requested, target), entry.inFlight || entry.settled != nil {
            return false
        }
        entries[window] = Entry(requested: target, inFlight: true, settled: nil, reasserts: entries[window]?.reasserts ?? [])
        return true
    }

    /// The write of `requested` finished and the window is at `actual`. An answer to an older request than the
    /// newest is ignored: the newest one is still on its way.
    public mutating func wrote(_ window: UInt32, requested: CGRect, actual: CGRect) {
        guard var entry = entries[window], Self.same(entry.requested, requested) else { return }
        entry.inFlight = false
        entry.settled = actual
        entries[window] = entry
    }

    /// The write of `requested` failed (the app did not answer, or the window is gone). The next `want` for the
    /// same frame writes again.
    public mutating func failed(_ window: UInt32, requested: CGRect) {
        guard var entry = entries[window], Self.same(entry.requested, requested) else { return }
        entry.inFlight = false
        entry.settled = nil
        entries[window] = entry
    }

    /// WindowServer reports the window at `frame`.
    public func sighted(_ window: UInt32, at frame: CGRect) -> Sighting {
        guard let entry = entries[window] else { return .foreign }
        if Self.same(entry.requested, frame) { return .expected }
        if let settled = entry.settled, Self.same(settled, frame) { return .expected }
        return entry.inFlight ? .inFlight : .foreign
    }

    @discardableResult
    public mutating func reconcile(_ window: UInt32, at frame: CGRect) -> Bool {
        guard var entry = entries[window], Self.same(entry.requested, frame),
              let settled = entry.settled, !Self.same(settled, frame) else { return false }
        entry.settled = frame
        entries[window] = entry
        return true
    }

    /// A foreign frame on a window that belongs where the layout put it. True: write the requested frame again
    /// (the caller writes `requested(window)`). False: it was put back too often in a short time, which means
    /// the app keeps moving it; the app's frame is accepted until the layout asks for a different one.
    public mutating func reassert(_ window: UInt32, foreign frame: CGRect, now: TimeInterval) -> Bool {
        guard var entry = entries[window] else { return false }
        entry.reasserts.removeAll { now - $0 > Self.reassertWindow }
        guard entry.reasserts.count < Self.reassertLimit else {
            entry.inFlight = false
            entry.settled = frame
            entries[window] = entry
            return false
        }
        entry.reasserts.append(now)
        entry.inFlight = true
        entry.settled = nil
        entries[window] = entry
        return true
    }

    /// The window's frame is now somebody else's choice that ring goes along with (a floating window the user
    /// dragged): it becomes the frame of record, so the layout asking for it again writes nothing.
    public mutating func adopt(_ window: UInt32, _ frame: CGRect) {
        entries[window] = Entry(requested: frame, inFlight: false, settled: frame, reasserts: [])
    }

    /// Forget the window's last request, so the next `want` writes even for the same frame. For a window that
    /// came back from somewhere ring does not control (minimized, another app's doing).
    public mutating func invalidate(_ window: UInt32) {
        entries[window] = nil
    }

    public mutating func forget(_ window: UInt32) {
        entries[window] = nil
    }

    public mutating func retry(_ window: UInt32, now: TimeInterval) {
        guard var entry = entries[window] else { return }
        entry.reasserts = Array(repeating: now, count: Self.reassertLimit)
        entry.inFlight = true
        entry.settled = nil
        entries[window] = entry
    }

    public static func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}
