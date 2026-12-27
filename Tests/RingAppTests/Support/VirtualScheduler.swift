import Foundation
@testable import RingApp

/// The main run loop with a clock the test turns by hand. Work asked for `soon` runs on `settle()`; timers
/// run when `advance(by:)` reaches them, in order, each followed by whatever it scheduled for soon.
final class VirtualScheduler: Scheduler {
    private(set) var now: TimeInterval = 1000
    private var queue: [() -> Void] = []
    private var timers: [(due: TimeInterval, order: Int, work: ScheduledWork, body: () -> Void)] = []
    private var order = 0

    func soon(_ work: @escaping () -> Void) {
        queue.append(work)
    }

    @discardableResult func after(_ delay: TimeInterval, _ work: @escaping () -> Void) -> ScheduledWork {
        let scheduled = ScheduledWork()
        order += 1
        timers.append((now + max(delay, 0), order, scheduled, work))
        return scheduled
    }

    /// Runs everything that is due now, including work that work schedules, until nothing is left.
    func settle(file: StaticString = #file, line: UInt = #line) {
        var turns = 0
        while !queue.isEmpty || timers.contains(where: { $0.due <= now && !$0.work.isCancelled }) {
            turns += 1
            precondition(turns < 100_000, "the run loop never goes idle", file: file, line: line)
            if !queue.isEmpty {
                queue.removeFirst()()
                continue
            }
            runNextTimer(dueBy: now)
        }
        timers.removeAll { $0.work.isCancelled }
    }

    /// Moves the clock forward, running each timer at its time.
    func advance(by seconds: TimeInterval) {
        settle()
        let end = now + seconds
        while let next = timers.filter({ !$0.work.isCancelled && $0.due <= end }).min(by: { ($0.due, $0.order) < ($1.due, $1.order) }) {
            now = max(now, next.due)
            settle()
        }
        now = end
        settle()
    }

    func pump(until done: () -> Bool, timeout: TimeInterval) {
        let end = now + max(timeout, 0)
        settle()
        while !done() {
            guard let next = timers.filter({ !$0.work.isCancelled && $0.due <= end })
                .min(by: { ($0.due, $0.order) < ($1.due, $1.order) }) else {
                break
            }
            now = max(now, next.due)
            settle()
        }
        if !done(), now < end {
            now = end
            settle()
        }
    }

    /// The number of timers still waiting.
    var pendingTimers: Int { timers.filter { !$0.work.isCancelled }.count }

    private func runNextTimer(dueBy time: TimeInterval) {
        guard let index = timers.indices.filter({ !timers[$0].work.isCancelled && timers[$0].due <= time })
            .min(by: { (timers[$0].due, timers[$0].order) < (timers[$1].due, timers[$1].order) }) else { return }
        let timer = timers.remove(at: index)
        timer.body()
    }
}
