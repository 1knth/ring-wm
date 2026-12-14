import AppKit
import Testing
@testable import RingAX

extension LiveTests {
    @Test func titleMinimizeAndDestroyEventsArrive() async throws {
        let f = try await Fixture(windows: 2)
        defer { f.tearDown() }
        let w1 = try f.id("w1"), w2 = try f.id("w2")
        _ = try await value { f.app.listWindows(completion: $0) }

        try await f.host.send("title w1 Renamed by test")
        try await f.log.wait(for: .titleChanged, pid: f.pid, window: w1)
        #expect(try await value { f.app.describeWindow(w1, completion: $0) }.title == "Renamed by test")

        try await value { f.app.setMinimized(true, of: w1, completion: $0) }
        try await f.log.wait(for: .windowMiniaturized, pid: f.pid, window: w1)
        #expect(try await value { f.app.describeWindow(w1, completion: $0) }.isMinimized)
        try await f.host.send("deminiaturize w1")
        try await f.log.wait(for: .windowDeminiaturized, pid: f.pid, window: w1)
        #expect(try await value { f.app.describeWindow(w1, completion: $0) }.isMinimized == false)

        try await f.host.send("miniaturize w2")
        try await f.log.wait(for: .windowMiniaturized, pid: f.pid, window: w2)
        try await value { f.app.setMinimized(false, of: w2, completion: $0) }
        try await f.log.wait(for: .windowDeminiaturized, pid: f.pid, window: w2)

        try await f.host.send("close w2")
        try await f.log.wait(for: .windowDestroyed, pid: f.pid, window: w2)
    }

    @Test func createdAndFocusEventsCarryTheWindow() async throws {
        let f = try await Fixture(windows: 2)
        defer { f.tearDown() }
        let w2 = try f.id("w2")
        _ = try await value { f.app.listWindows(completion: $0) }
        let w3 = try await f.host.open("w3")
        try await f.log.wait(for: .windowCreated, pid: f.pid, window: w3)

        try await value { f.app.makeMainAndFocused(w3, completion: $0) }
        try await f.log.wait(for: .focusedWindowChanged, pid: f.pid, window: w3)
        try await f.log.wait(for: .mainWindowChanged, pid: f.pid, window: w3)

        try await value { f.app.makeMainAndFocused(w2, completion: $0) }
        try await f.log.wait(for: .focusedWindowChanged, pid: f.pid, window: w2)
        try await f.log.wait(for: .mainWindowChanged, pid: f.pid, window: w2)
        #expect(try await value { f.app.focusedWindow(completion: $0) } == w2)
        #expect(try await value { f.app.mainWindow(completion: $0) } == w2)
        let facts = try await value { f.app.describeWindow(w2, completion: $0) }
        #expect(facts.isFocused && facts.isMain)
    }

    @Test func hiddenAndShownEventsArriveAndUnhideWorks() async throws {
        let f = try await Fixture()
        defer { f.tearDown() }
        let running = try #require(NSRunningApplication(processIdentifier: f.pid))
        try await f.host.send("hide")
        try await f.log.wait(for: .applicationHidden, pid: f.pid)
        try await eventually("the host hidden") { running.isHidden }
        try await value { f.app.setHidden(false, completion: $0) }
        try await f.log.wait(for: .applicationShown, pid: f.pid)
        try await eventually("the host shown") { !running.isHidden }
        #expect(try await f.host.isVisible("w1"))
    }

    @Test func reopenedWindowIsFoundAndTrackedAgain() async throws {
        let f = try await Fixture(windows: 2)
        defer { f.tearDown() }
        let w2 = try f.id("w2")
        _ = try await value { f.app.listWindows(completion: $0) }
        try await f.host.send("close w2")
        try await f.log.wait(for: .windowDestroyed, pid: f.pid, window: w2)
        #expect(try await f.host.send("reopen w2") == "opened w2 \(w2)")
        try await f.log.wait(for: .windowCreated, pid: f.pid, window: w2)

        let target = targetFrame(3)
        let written = try await value { f.app.setFrame(target, of: w2, completion: $0) }
        #expect(nearlyEqual(written.actual, target))
        _ = try await value { f.app.describeWindow(w2, completion: $0) }
        try await f.host.send("title w2 Reopened")
        try await f.log.wait(for: .titleChanged, pid: f.pid, window: w2)
    }

    @Test func observesAnAppFromItsLaunch() async throws {
        let registry = AXRegistry()
        let log = EventLog()
        registry.onEvent = { log.record($0) }
        var launching: AXApplication?
        let host = try await TestHost.launch(windows: 1) { pid in launching = registry.application(for: pid) }
        defer {
            registry.stop()
            host.kill()
        }
        let app = try #require(launching)
        try await log.wait(for: .observingStarted, pid: host.pid, timeout: 10)
        #expect(!log.contains(.observingFailed, pid: host.pid))
        let w1 = try host.id("w1")
        _ = try await value { app.describeWindow(w1, completion: $0) }
        try await host.send("title w1 Seen from launch")
        try await log.wait(for: .titleChanged, pid: host.pid, window: w1)
    }
}
