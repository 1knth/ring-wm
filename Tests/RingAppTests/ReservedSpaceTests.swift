import CoreGraphics
import RingIPC
import RingModel
import Foundation
import Testing
@testable import RingApp

private final class HarnessResponder: IPCResponder {
    let harness: Harness
    init(_ harness: Harness) { self.harness = harness }

    func runCommand(_ text: String, client: UInt64, reply: @escaping ([[String: Any]]) -> Void) {
        harness.engine.run(text, client: client, reply: reply)
    }
    var tree: Tree { harness.tree }
    func barConfig(id: String) -> [String: Any]? { nil }
    let barIDs: [String] = []
    let version: [String: Any] = [:]
    let bindingModes: [String] = []
    let bindingMode = "default"
    let configReply: [String: Any] = [:]
    func flush() { harness.wm.commit() }
    func flushIfNeeded() { harness.wm.commitIfNeeded() }
}

@MainActor
private final class Desk {
    let harness: Harness
    let window: UInt32
    private let responder: HarnessResponder
    private let service: IPCService
    private let directory: String

    init(config: String) throws {
        harness = Harness(config: "default_border none\n" + config)
        window = harness.desktop.open(harness.desktop.launch("Ghostty"), "a")
        harness.start()
        responder = HarnessResponder(harness)
        directory = "/tmp/dres-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        service = IPCService(path: directory + "/s")
        try service.start(responder: responder)
    }

    func stop() {
        service.stop()
        try? FileManager.default.removeItem(atPath: directory)
    }

    func connect() throws -> IPCClient { try IPCClient(path: service.path) }

    func send(_ command: String, over client: IPCClient) async throws -> String {
        try await Task.detached { try client.request(.runCommand, command) }.value
    }

    func reload(_ config: String) {
        harness.wm.apply(ConfigLoader.parse("default_border none\n" + config, path: "/config", fileSystem: .inMemory([:])))
    }

    var edges: [CGFloat] {
        harness.settle()
        let frame = harness.desktop.frame(of: window)
        return [frame.minY, 900 - frame.maxY]
    }

    func edgesBecome(_ wanted: [CGFloat]) async throws -> Bool {
        for _ in 0 ..< 200 where edges != wanted { try await Task.sleep(for: .milliseconds(10)) }
        return edges == wanted
    }
}

private let succeeded = #"[{"success":true}]"#

@MainActor
@Test func aClientReservesSpaceWithoutTouchingTheGaps() async throws {
    let desk = try Desk(config: "gaps outer 10")
    defer { desk.stop() }
    let bar = try desk.connect()
    #expect(desk.harness.run("gaps top current plus 5"))
    #expect(desk.edges == [15, 10])

    #expect(try await desk.send("reserve top 0 bottom 30", over: bar) == succeeded)
    #expect(desk.edges == [15, 40])
    #expect(try await desk.send("reserve top 20", over: bar) == succeeded)
    #expect(desk.edges == [35, 10])
    #expect(try await desk.send("reserve", over: bar) == succeeded)
    #expect(desk.edges == [15, 10])

    #expect(desk.harness.tree.settings.gaps == Gaps(top: 10, right: 10, bottom: 10, left: 10))
    #expect(desk.harness.tree.focusedWorkspace?.gapsOffset == Gaps(top: 5))
}

@MainActor
@Test func aReservationGoesWithItsConnection() async throws {
    let desk = try Desk(config: "output * reserve bottom 10")
    defer { desk.stop() }
    let low = try desk.connect()
    let high = try desk.connect()
    _ = try await desk.send("reserve bottom 20", over: low)
    _ = try await desk.send("reserve bottom 30", over: high)
    #expect(desk.edges == [0, 30])

    high.close()
    #expect(try await desk.edgesBecome([0, 20]))
    low.close()
    #expect(try await desk.edgesBecome([0, 10]))
    #expect(desk.harness.tree.clientReserved.isEmpty)
}

@MainActor
@Test func aReservationSurvivesReloads() async throws {
    let desk = try Desk(config: "gaps outer 10")
    defer { desk.stop() }
    let bar = try desk.connect()
    _ = try await desk.send("reserve bottom 30", over: bar)

    desk.reload("gaps outer 4")
    #expect(desk.edges == [4, 34])
    desk.reload("output * reserve bottom 50")
    #expect(desk.edges == [0, 50])
    desk.reload("")
    #expect(desk.edges == [0, 30])

    bar.close()
    #expect(try await desk.edgesBecome([0, 0]))
}

@Test func reservingWithoutAConnectionFails() throws {
    let harness = Harness()
    let reply = harness.reply(to: "reserve top 30")
    #expect(reply[0]["success"] as? Bool == false)
    #expect(try #require(reply[0]["error"] as? String).contains("IPC connection"))
    #expect(harness.tree.clientReserved.isEmpty)
}
