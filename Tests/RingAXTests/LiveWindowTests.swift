import AppKit
import Testing
@testable import RingAX

/// Tests against live AXTestHost processes. They run one at a time: several measure timing, and each starts and
/// kills its own hosts.
@Suite(.serialized, .timeLimit(.minutes(2))) @MainActor struct LiveTests {
    @Test func processIsTrusted() {
        #expect(AXRegistry.isTrusted(prompt: false))
    }
}

extension LiveTests {
    @Test func listsWindowsWithTheirFacts() async throws {
        let f = try await Fixture(windows: 2)
        defer { f.tearDown() }
        let ids = [try f.id("w1"), try f.id("w2")]
        let listed = try await value { f.app.listWindows(completion: $0) }
        #expect(Set(listed.map(\.windowID)) == Set(ids))
        for key in ["w1", "w2"] {
            let id = try f.id(key)
            let facts = try #require(listed.first { $0.windowID == id })
            #expect(facts.role == "AXWindow")
            #expect(facts.subrole == "AXStandardWindow")
            #expect(facts.title == "\(f.host.prefix) \(key)")
            #expect(facts.identifier == "axtesthost.\(key)")
            #expect(facts.isPositionSettable && facts.isSizeSettable)
            #expect(facts.closeButton == .enabled && facts.minimizeButton == .enabled && facts.zoomButton == .enabled)
            #expect(facts.fullScreenButton.exists)
            #expect(!facts.isMinimized && !facts.isFullScreen && !facts.isModal)
            #expect(nearlyEqual(try #require(facts.frame), try await f.host.frame(key)))
        }

        let main = try await value { f.app.mainWindow(completion: $0) }
        let focused = try await value { f.app.focusedWindow(completion: $0) }
        #expect(listed.filter(\.isMain).map(\.windowID) == (main.map { [$0] } ?? []))
        #expect(listed.filter(\.isFocused).map(\.windowID) == (focused.map { [$0] } ?? []))

        // Described alone, a window says what it said in the listing. The frame is left out: it was checked
        // against the host above, and nothing here promises it stays put between two reads.
        var alone = try await value { f.app.describeWindow(ids[1], completion: $0) }
        var inList = try #require(listed.first { $0.windowID == ids[1] })
        alone.frame = nil
        inList.frame = nil
        #expect(alone == inList)

        var batch: [CGWindowID: Result<AXWindowFacts, AXFailure>]?
        f.app.describeWindows([ids[0], unknownWindow]) { batch = $0 }
        try await eventually("the batch", timeout: 10) { batch != nil }
        #expect((try? batch?[ids[0]]?.get())?.title == "\(f.host.prefix) w1")
        #expect(batch?[unknownWindow]?.failure == .windowNotFound)
    }

    @Test func fixedWindowReportsItsLimitsAndCannotBeClosed() async throws {
        let f = try await Fixture()
        defer { f.tearDown() }
        let fixed = try await f.host.open("fixed", fixed: true)
        let facts = try await value { f.app.describeWindow(fixed, completion: $0) }
        #expect(facts.isPositionSettable)
        #expect(!facts.isSizeSettable)
        #expect(facts.closeButton == .disabled)
        #expect(facts.zoomButton == .disabled)
        #expect(facts.minimizeButton == .enabled)
        #expect(facts.fullScreenButton == .missing)
        #expect(try await result { f.app.close(fixed, completion: $0) }.failure == .noCloseButton)
        #expect(try await f.host.isVisible("fixed"))
    }

    @Test func tabCountTellsTabsFromPlainWindowsAndTitleIsRead() async throws {
        let f = try await Fixture(windows: 3)
        defer { f.tearDown() }
        let w1 = try f.id("w1"), w2 = try f.id("w2"), w3 = try f.id("w3")
        _ = try await value { f.app.listWindows(completion: $0) }
        #expect(try await value { f.app.tabCount(of: w1, completion: $0) } == 0)
        _ = try await f.host.send("tab w1 w2")
        // The tab bar is built by AppKit after the merge.
        var counted = 0
        for _ in 0..<40 where counted != 2 {
            counted = try await value { f.app.tabCount(of: w1, completion: $0) }
            if counted != 2 { try await Task.sleep(nanoseconds: 50_000_000) }
        }
        #expect(counted == 2)
        #expect(try await value { f.app.tabCount(of: w3, completion: $0) } == 0)
        _ = try await f.host.send("title w3 A new name")
        #expect(try await value { f.app.title(of: w3, completion: $0) } == "A new name")
        _ = w2
    }

    @Test func closePressesTheCloseButton() async throws {
        let f = try await Fixture(windows: 2)
        defer { f.tearDown() }
        let w1 = try f.id("w1"), w2 = try f.id("w2")
        _ = try await value { f.app.listWindows(completion: $0) }
        try await value { f.app.close(w2, completion: $0) }
        try await f.log.wait(for: .windowDestroyed, pid: f.pid, window: w2)
        #expect(try await f.host.isVisible("w2") == false)
        let remaining = try await value { f.app.listWindows(completion: $0) }.map(\.windowID)
        #expect(remaining == [w1])
    }

    @Test func raiseBringsTheWindowInFrontOfItsSiblings() async throws {
        let f = try await Fixture(windows: 2)
        defer { f.tearDown() }
        let w1 = try f.id("w1"), w2 = try f.id("w2")
        func order() -> [CGWindowID] {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
            return list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
                .filter { $0 == w1 || $0 == w2 }
        }
        try await value { f.app.raise(w2, completion: $0) }
        try await eventually("w2 in front of w1") { order() == [w2, w1] }
        try await value { f.app.raise(w1, completion: $0) }
        try await eventually("w1 in front of w2") { order() == [w1, w2] }
    }

    @Test func staleElementIsLookedUpAgainAndRetried() async throws {
        let f = try await Fixture(windows: 2)
        defer { f.tearDown() }
        let w2 = try f.id("w2")
        _ = try await value { f.app.setFrame(targetFrame(1), of: w2, completion: $0) }
        let old = try #require(f.app.cachedElement(w2))

        // AppKit keeps the window id across close and reopen but gives the window a new element, as Slack does.
        try await f.host.send("close w2")
        #expect(try await f.host.send("reopen w2") == "opened w2 \(w2)")
        try await f.log.wait(for: .windowCreated, pid: f.pid, window: w2)
        // The created event already taught the cache the new element; put the old one back, as if the app had
        // replaced it without saying so.
        #expect(try #require(f.app.cachedElement(w2)) != old)
        f.app.remember(old, as: w2)

        let target = targetFrame(2)
        let written = try await value { f.app.setFrame(target, of: w2, completion: $0) }
        #expect(nearlyEqual(written.actual, target))
        #expect(f.app.statistics.staleElements == 1)
        #expect(try #require(f.app.cachedElement(w2)) != old)
    }

    @Test func remoteTokenSweepFindsWindowsTheListLeavesOut() async throws {
        var configuration = AXConfiguration()
        configuration.lookupStages = [.remoteTokens]
        let f = try await Fixture(windows: 2, configuration: configuration)
        defer { f.tearDown() }
        let w3 = try await f.host.open("w3")
        // Only elements the app has handed to some client have a token: let another client see the windows first,
        // as the window manager would have before a window moved to another Space.
        let other = AXRegistry()
        defer { other.stop() }
        _ = try await value { other.application(for: f.pid).listWindows(completion: $0) }

        let w2 = try f.id("w2")
        let started = Date()
        let facts = try await value { f.app.describeWindow(w2, completion: $0) }
        #expect(facts.title == "\(f.host.prefix) w2")
        #expect(f.app.statistics.remoteTokenSweeps == 1)
        // The sweep stops once the window is found, long before the end of the range.
        #expect(Date().timeIntervalSince(started) < 0.5)

        let missing = try await result(timeout: 15) { f.app.describeWindow(unknownWindow, completion: $0) }
        #expect(missing.failure == .windowNotFound)
        #expect(f.app.statistics.remoteTokenSweeps == 2)
        // Right after a full sweep came up short, another miss does not sweep again ...
        let again = try await result { f.app.describeWindow(unknownWindow + 1, completion: $0) }
        #expect(again.failure == .windowNotFound)
        #expect(f.app.statistics.remoteTokenSweeps == 2)
        // ... and every window the full sweep passed is cached.
        #expect(try await value { f.app.describeWindow(w3, completion: $0) }.title == "\(f.host.prefix) w3")
        #expect(f.app.statistics.remoteTokenSweeps == 2)
    }

    @Test func mainWindowIsFoundWithoutTheWindowList() async throws {
        var configuration = AXConfiguration()
        configuration.lookupStages = [.mainAndFocused]
        let f = try await Fixture(windows: 2, configuration: configuration)
        defer { f.tearDown() }
        let other = AXRegistry()
        defer { other.stop() }
        let main = try #require(try await value { other.application(for: f.pid).mainWindow(completion: $0) })
        let notMain = try [f.id("w1"), f.id("w2")].first { $0 != main }!
        #expect(try await value { f.app.describeWindow(main, completion: $0) }.isMain)
        #expect(try await result { f.app.describeWindow(notMain, completion: $0) }.failure == .windowNotFound)
    }
}
