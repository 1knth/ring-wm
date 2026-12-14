import AppKit
import Testing
@testable import RingAX

extension LiveTests {
    @Test func frameWriteLandsAndIsReadBack() async throws {
        let f = try await Fixture()
        defer { f.tearDown() }
        let w1 = try f.id("w1")
        _ = try await value { f.app.describeWindow(w1, completion: $0) }
        f.log.clear()
        let target = targetFrame(1)
        let written = try await value { f.app.setFrame(target, of: w1, completion: $0) }
        #expect(written.windowID == w1)
        #expect(written.requested == target)
        #expect(nearlyEqual(written.actual, target))
        #expect(nearlyEqual(try await f.host.frame("w1"), target))
        #expect(f.app.statistics.frameWrites == 1)
        try await f.log.wait(for: .windowMoved, pid: f.pid, window: w1)
        try await f.log.wait(for: .windowResized, pid: f.pid, window: w1)
    }

    @Test func burstOfFrameRequestsIsCoalesced() async throws {
        let f = try await Fixture()
        defer { f.tearDown() }
        let w1 = try f.id("w1")
        _ = try await value { f.app.describeWindow(w1, completion: $0) }
        let targets = (0..<200).map {
            targetFrame($0, size: CGSize(width: 400 + CGFloat($0), height: 300 + CGFloat($0 / 2)))
        }
        var outcomes: [Int: Result<AXFrameResult, AXFailure>] = [:]
        for (index, target) in targets.enumerated() {
            f.app.setFrame(target, of: w1) { outcomes[index] = $0 }
        }
        try await eventually("200 completions", timeout: 10) { outcomes.count == 200 }

        let last = try #require(try outcomes[199]?.get())
        #expect(nearlyEqual(last.actual, targets[199]))
        #expect(nearlyEqual(try await f.host.frame("w1"), targets[199]))
        let applied = outcomes.values.filter { (try? $0.get()) != nil }.count
        let superseded = outcomes.values.filter { $0.failure == .superseded }.count
        let statistics = f.app.statistics
        #expect(applied + superseded == 200)
        #expect(statistics.frameRequests == 200)
        #expect(statistics.frameWrites == applied)
        #expect(statistics.supersededRequests == superseded)
        #expect(statistics.frameWrites < 20)
    }

    @Test func positionWriteReplacesAWaitingFrameWrite() async throws {
        let f = try await Fixture()
        defer { f.tearDown() }
        let w1 = try f.id("w1")
        let size = try #require(try await value { f.app.describeWindow(w1, completion: $0) }.frame).size
        // While the worker waits on the host, both writes queue up, so which one wins does not depend on timing.
        try await f.host.send("block 0.6")
        var described: Result<AXWindowFacts, AXFailure>?
        var frameOutcome: Result<AXFrameResult, AXFailure>?
        var positionOutcome: Result<AXFrameResult, AXFailure>?
        let origin = targetFrame(4).origin
        f.app.describeWindow(w1) { described = $0 }
        f.app.setFrame(targetFrame(2, size: CGSize(width: 500, height: 380)), of: w1) { frameOutcome = $0 }
        f.app.setPosition(origin, of: w1) { positionOutcome = $0 }
        #expect(try await f.host.nextLine() == "unblocked")
        try await eventually("every completion") { described != nil && frameOutcome != nil && positionOutcome != nil }

        #expect((try? described?.get()) != nil)
        #expect(frameOutcome?.failure == .superseded)
        let moved = try #require(try positionOutcome?.get())
        #expect(moved.requested == CGRect(origin: origin, size: moved.actual.size))
        #expect(nearlyEqual(moved.actual, CGRect(origin: origin, size: size)))
        #expect(f.app.statistics.frameWrites == 1)
    }

    @Test func minimumSizeShowsInTheActualFrame() async throws {
        let f = try await Fixture()
        defer { f.tearDown() }
        let w1 = try f.id("w1")
        try await f.host.send("minsize w1 450 340")
        let target = targetFrame(5, size: CGSize(width: 200, height: 150))
        let written = try await value { f.app.setFrame(target, of: w1, completion: $0) }
        #expect(written.requested == target)
        #expect(written.actual.width >= 449 && written.actual.height >= 339)
        #expect(abs(written.actual.minX - target.minX) <= 1 && abs(written.actual.minY - target.minY) <= 1)
        #expect(nearlyEqual(try await f.host.frame("w1"), written.actual))
    }

    @Test func forgetWindowDropsAWaitingWriteAndTheCachedElement() async throws {
        let f = try await Fixture()
        defer { f.tearDown() }
        let w1 = try f.id("w1")
        _ = try await value { f.app.describeWindow(w1, completion: $0) }
        let lookups = f.app.statistics.elementLookups
        try await f.host.send("block 0.5")
        var described: Result<AXWindowFacts, AXFailure>?
        var outcome: Result<AXFrameResult, AXFailure>?
        f.app.describeWindow(w1) { described = $0 }
        f.app.setFrame(targetFrame(6), of: w1) { outcome = $0 }
        f.app.forgetWindow(w1)
        try await eventually("the dropped write's completion") { outcome != nil }
        #expect(outcome?.failure == .windowNotFound)
        #expect(try await f.host.nextLine() == "unblocked")
        try await eventually("the description") { described != nil }
        try await eventually("the cached element dropped") { f.app.cachedElement(w1) == nil }
        _ = try await value { f.app.describeWindow(w1, completion: $0) }
        #expect(f.app.statistics.elementLookups == lookups + 1)
        #expect(f.app.statistics.frameWrites == 0)
    }

    @Test func enhancedUserInterfaceIsTurnedOffForWritesAndRestored() async throws {
        let f = try await Fixture(configuration: AXConfiguration(assistiveTechnologyIsRunning: { false }))
        defer { f.tearDown() }
        let w1 = try f.id("w1")
        let host = EnhancedUI(pid: f.pid)
        host.set(true)
        #expect(host.value == true)
        let target = targetFrame(7)
        let written = try await value { f.app.setFrame(target, of: w1, completion: $0) }
        #expect(nearlyEqual(written.actual, target))
        #expect(f.app.statistics.enhancedUISuspensions == 1)
        try await eventually("Enhanced User Interface back on") { host.value == true }
    }

    @Test func enhancedUserInterfaceIsLeftAloneForAssistiveTechnology() async throws {
        let f = try await Fixture(configuration: AXConfiguration(assistiveTechnologyIsRunning: { true }))
        defer { f.tearDown() }
        let w1 = try f.id("w1")
        let host = EnhancedUI(pid: f.pid)
        host.set(true)
        // With the attribute on, AppKit animates the change, so the frame read back right after the write can
        // still be the old one: exactly why writes turn it off when they may.
        _ = try await value { f.app.setFrame(targetFrame(8), of: w1, completion: $0) }
        #expect(f.app.statistics.frameWrites == 1)
        #expect(f.app.statistics.enhancedUISuspensions == 0)
        #expect(host.value == true)
    }
}

/// Reads and writes a host's `AXEnhancedUserInterface` directly, as VoiceOver would.
private struct EnhancedUI {
    let element: AXUIElement

    init(pid: pid_t) {
        element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 1)
    }

    var value: Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXEnhancedUserInterface" as CFString, &value) == .success else {
            return nil
        }
        return value as? Bool
    }

    func set(_ on: Bool) {
        // AppKit answers `.notImplemented` and applies the value anyway.
        _ = AXUIElementSetAttributeValue(element, "AXEnhancedUserInterface" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
    }
}
