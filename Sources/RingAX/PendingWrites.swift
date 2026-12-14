import CoreGraphics

/// What a write puts where.
enum WriteTarget: Equatable {
    /// Size and position.
    case frame(CGRect)
    /// Position only; the size is left as it is.
    case position(CGPoint)
}

/// The frame and position writes an app's worker has not got to yet: at most one per window, the newest.
///
/// A window manager asks for frames faster than apps take them, when it animates or when layout passes follow
/// each other closely. Only the last frame asked for matters, so a request for a window that already has one
/// waiting replaces it, whichever of the two kinds either is. The window keeps its place in line: the one that
/// has waited longest is still written first.
struct PendingWrites<Completion> {
    struct Entry {
        var target: WriteTarget
        /// When the request was made, on the `uptimeNanoseconds()` clock.
        var requestedAt: UInt64
        var completion: Completion?
    }

    private var entries: [CGWindowID: Entry] = [:]
    private var order: [CGWindowID] = []

    var isEmpty: Bool { order.isEmpty }

    /// The windows with a write waiting, longest-waiting first.
    var windows: [CGWindowID] { order }

    /// Queues `entry` for `window` and returns the entry it replaces, if one was waiting.
    mutating func put(_ entry: Entry, for window: CGWindowID) -> Entry? {
        let replaced = entries.updateValue(entry, forKey: window)
        if replaced == nil { order.append(window) }
        return replaced
    }

    /// Removes and returns what is waiting for `window`.
    mutating func take(_ window: CGWindowID) -> Entry? {
        guard let entry = entries.removeValue(forKey: window) else { return nil }
        if let index = order.firstIndex(of: window) { order.remove(at: index) }
        return entry
    }

    /// Removes and returns everything, longest-waiting first.
    mutating func takeAll() -> [(window: CGWindowID, entry: Entry)] {
        let all = order.compactMap { window in entries[window].map { (window: window, entry: $0) } }
        entries = [:]
        order = []
        return all
    }
}
