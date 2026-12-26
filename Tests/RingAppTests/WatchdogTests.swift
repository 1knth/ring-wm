import CoreGraphics
import Foundation
import RingPolicy
import Testing
@testable import RingApp

@Test func watchdogStateTracksLatestStagesAndDisarm() throws {
    var state = WatchdogState()
    var stages = Stages()
    stages.adopt(created: 51, on: "A", asStageOf: 1)

    let first = try JSONEncoder().encode(WatchdogMessage(stages: stages, statePath: "/tmp/state.json"))
    state.apply(first)
    #expect(state.stages == stages)
    #expect(state.statePath == "/tmp/state.json")
    #expect(!state.disarmed)

    stages.adopt(created: 52, on: "A", asStageOf: 2)
    let second = try JSONEncoder().encode(WatchdogMessage(stages: stages))
    state.apply(second)
    #expect(state.stages == stages)
    #expect(state.statePath == "/tmp/state.json")
    #expect(!state.disarmed)

    let disarmed = try JSONEncoder().encode(WatchdogMessage(disarm: true))
    state.apply(disarmed)
    #expect(state.disarmed)
}

@Test func watchdogRecoversStrandedSpacesAfterUncleanExit() throws {
    let h = Harness(config: "default_border none\nhide_method stage\n")
    let app = h.desktop.launch("Ghostty")
    let other = h.desktop.launch("Zen")
    let a = h.desktop.open(app, "a")
    let b = h.desktop.open(other, "b")
    h.start()
    h.run("workspace 2")
    let c = h.desktop.open(app, "c")
    h.wait(1)
    h.desktop.minimize(b)
    h.wait(0.5)

    let strandedStages = h.wm.stages
    let stage2 = try #require(h.stage("2"))
    #expect(!h.desktop.made.isEmpty)

    let stateURL = FileManager.default.temporaryDirectory.appendingPathComponent("ring-watchdog-test-\(UUID().uuidString).json")
    try Data("{}".utf8).write(to: stateURL)
    defer { try? FileManager.default.removeItem(at: stateURL) }

    h.wm.stop()
    h.desktop.server.setCurrentSpace(stage2, forDisplay: "A")
    #expect(h.desktop.displays[0].shown == stage2)
    h.desktop.clearLog()

    var recovered = false
    Watchdog.recover(
        stages: strandedStages,
        server: h.desktop.server,
        scheduler: h.scheduler,
        processStart: { h.desktop.apps[$0]?.startedAt },
        statePath: stateURL.path
    ) {
        recovered = true
    }
    h.wait(1)

    #expect(recovered)
    #expect(h.desktop.displays[0].spaces.map(\.id) == [1])
    #expect(h.desktop.displays[0].shown == 1)
    #expect(h.desktop.made.isEmpty)
    #expect([a, b, c].map { h.desktop.space(of: $0) } == [1, 1, 1])
    #expect(!FileManager.default.fileExists(atPath: stateURL.path))
    #expect(!h.desktop.log.contains("restart dock"))
    #expect(h.desktop.violations.isEmpty)

    h.desktop.enterNativeFullscreen(c)
    h.wait(0.6)
    #expect(h.desktop.facts(c)?.isOnFullscreenSpace == true)
}

@Test func watchdogRestartsDockWhenDockStartedDuringRing() {
    let h = Harness(config: "default_border none\n")
    let app = h.desktop.launch("Zen")
    let video = h.desktop.open(app, "video")
    h.start()
    h.wait(1)
    h.desktop.restartDock()
    h.wait(1)

    let strandedStages = h.wm.stages
    h.wm.stop()
    h.desktop.clearLog()

    var recovered = false
    Watchdog.recover(
        stages: strandedStages,
        server: h.desktop.server,
        scheduler: h.scheduler,
        processStart: { h.desktop.apps[$0]?.startedAt }
    ) {
        recovered = true
    }
    h.wait(1)

    #expect(recovered)
    #expect(h.desktop.log.filter { $0 == "restart dock" }.count == 1)
    #expect(h.desktop.made.isEmpty)
    #expect(h.desktop.displays[0].shown == 1)
    #expect(h.desktop.space(of: video) == 1)
    h.desktop.enterNativeFullscreen(video)
    h.wait(0.6)
    #expect(h.desktop.facts(video)?.isOnFullscreenSpace == true)
}
