import AppKit
import Testing
@testable import RingAX

extension LiveTests {
    @Test func hungAppTimesOutWithoutDelayingAnother() async throws {
        let f = try await Fixture(configuration: AXConfiguration(messagingTimeout: 1))
        defer { f.tearDown() }
        let (other, otherApp) = try await f.addHost()
        defer { other.kill() }
        let w1 = try f.id("w1"), otherW1 = try other.id("w1")
        _ = try await value { f.app.listWindows(completion: $0) }
        _ = try await value { otherApp.listWindows(completion: $0) }

        try await f.host.send("block 3")
        let started = Date()
        var hung: [(request: String, failure: AXFailure?, after: TimeInterval)] = []
        var healthy: [(request: String, failure: AXFailure?, after: TimeInterval)] = []
        func elapsed() -> TimeInterval { Date().timeIntervalSince(started) }

        f.app.describeWindow(w1) { hung.append(("describe", $0.failure, elapsed())) }
        f.app.listWindows { hung.append(("list", $0.failure, elapsed())) }
        f.app.setFrame(targetFrame(1), of: w1) { hung.append(("frame", $0.failure, elapsed())) }
        f.app.focusedWindow { hung.append(("focused", $0.failure, elapsed())) }
        otherApp.describeWindow(otherW1) { healthy.append(("describe", $0.failure, elapsed())) }
        otherApp.setFrame(targetFrame(2), of: otherW1) { healthy.append(("frame", $0.failure, elapsed())) }
        otherApp.focusedWindow { healthy.append(("focused", $0.failure, elapsed())) }

        try await eventually("the healthy host's answers", timeout: 5) { healthy.count == 3 }
        try await eventually("the hung host's answers", timeout: 5) { hung.count == 4 }
        for answer in healthy {
            #expect(answer.failure == nil, "\(answer.request) to the healthy host failed")
            #expect(answer.after < 0.5, "\(answer.request) to the healthy host took \(answer.after) s")
        }
        for answer in hung {
            #expect(answer.failure == .cannotComplete, "\(answer.request) to the hung host: \(String(describing: answer.failure))")
            // The first waits out the timeout; those queued behind it fail right after without being sent.
            #expect(answer.after > 0.8 && answer.after < 2, "\(answer.request) to the hung host took \(answer.after) s")
        }

        // Once the host answers again, a new request is sent and succeeds.
        #expect(try await f.host.nextLine(timeout: 5) == "unblocked")
        #expect(try await value { f.app.describeWindow(w1, completion: $0) }.windowID == w1)
    }

    @Test func callsThroughCachedWindowElementsAreBoundedByTheTimeout() async throws {
        // Shorter than Accessibility's default (1.5 s measured on macOS 15.7), so an element object that missed
        // the timeout shows.
        let f = try await Fixture(windows: 2, configuration: AXConfiguration(messagingTimeout: 0.3))
        defer { f.tearDown() }
        // Listing caches the main window's element twice: from the window list, then from the app's AXMainWindow
        // answer, a new object for the same element. The timeout belongs to the object, so the second must be
        // prepared too.
        let listed = try await value { f.app.listWindows(completion: $0) }
        let main = try #require(listed.first(where: \.isMain)?.windowID)
        try await f.host.send("block 3")
        let started = Date()
        let raised = try await result { f.app.raise(main, completion: $0) }
        let took = Date().timeIntervalSince(started)
        #expect(raised.failure == .cannotComplete)
        #expect(took < 0.9, "raise took \(took) s against a 0.3 s timeout")
        #expect(try await f.host.nextLine(timeout: 5) == "unblocked")
    }

    @Test func stopEndsEveryCallback() async throws {
        let f = try await Fixture(windows: 2)
        defer { f.tearDown() }
        let w1 = try f.id("w1")
        _ = try await value { f.app.listWindows(completion: $0) }
        var callbacks = 0
        f.app.describeWindow(w1) { _ in callbacks += 1 }
        f.app.setFrame(targetFrame(1), of: w1) { _ in callbacks += 1 }
        f.app.focusedWindow { _ in callbacks += 1 }
        f.registry.stop()
        let eventsAtStop = f.log.events.count
        #expect(!f.app.isObserving)

        try await f.host.send("title w1 After stop")
        _ = try await f.host.open("w7")
        try await f.host.send("miniaturize w2")
        let late = f.registry.application(for: f.pid)
        late.describeWindow(w1) { _ in callbacks += 1 }
        late.setFrame(targetFrame(2), of: w1) { _ in callbacks += 1 }
        f.app.raise(w1) { _ in callbacks += 1 }
        try await Task.sleep(for: .seconds(1.5))
        #expect(callbacks == 0)
        #expect(f.log.events.count == eventsAtStop)
        #expect(f.registry.existingApplication(for: f.pid) == nil)
    }

    @Test func terminationIsReported() async throws {
        let f = try await Fixture()
        defer { f.tearDown() }
        let w1 = try f.id("w1")
        _ = try await value { f.app.listWindows(completion: $0) }
        f.host.post("quit")
        try await f.log.wait(for: .applicationTerminated, pid: f.pid)
        #expect(f.registry.existingApplication(for: f.pid) == nil)
        #expect(try await result { f.app.describeWindow(w1, completion: $0) }.failure == .applicationTerminated)
        #expect(try await result { f.app.setFrame(targetFrame(1), of: w1, completion: $0) }.failure == .applicationTerminated)
        try await Task.sleep(for: .milliseconds(200))
        #expect(f.log.events.last?.kind == .applicationTerminated)
    }
}
