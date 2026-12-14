/// Keeps one app's events in the order the app sent them while some of them wait to learn their window id.
///
/// A notification about a window whose element is already known is ready when it arrives. One about a new
/// element has to ask the app which window that is, on the worker, and is ready only when the answer is back.
/// Events behind it are held until then, so "focused the new window" cannot be overtaken by the "focused the old
/// one" that followed it. Used on the main thread only.
struct EventSequencer<Event> {
    private var slots: [(ticket: UInt64, event: Event?)] = []
    private var nextTicket: UInt64 = 1

    var isEmpty: Bool { slots.isEmpty }

    /// Adds an event that is ready. Returns the events to deliver now, in order: this one, unless an earlier
    /// event is still waiting.
    mutating func append(_ event: Event) -> [Event] {
        guard !slots.isEmpty else { return [event] }
        slots.append((ticket: 0, event: event))
        return []
    }

    /// Holds a place for an event that is not ready. Pass the ticket to `resolve` when it is.
    mutating func reserve() -> UInt64 {
        let ticket = nextTicket
        nextTicket += 1
        slots.append((ticket: ticket, event: nil))
        return ticket
    }

    /// Fills the place `ticket` holds, or gives it up when `event` is nil. Returns the events to deliver now, in
    /// order: everything from the front of the line that is ready.
    mutating func resolve(_ ticket: UInt64, with event: Event?) -> [Event] {
        guard let index = slots.firstIndex(where: { $0.ticket == ticket }) else { return [] }
        if let event {
            slots[index] = (ticket: 0, event: event)
        } else {
            slots.remove(at: index)
        }
        var ready: [Event] = []
        while let event = slots.first?.event {
            ready.append(event)
            slots.removeFirst()
        }
        return ready
    }

    /// Forgets everything held.
    mutating func removeAll() {
        slots = []
    }
}
