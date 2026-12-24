import RingIPC
import Foundation
import Testing
@testable import RingApp

@Suite struct HandoverTests {
    /// A directory of its own for one test's socket, with a path short enough for a socket address.
    private struct SocketDirectory {
        let directory: String
        var path: String { directory + "/s" }

        init() throws {
            var base = NSTemporaryDirectory()
            if base.utf8.count > 64 { base = "/tmp/" }
            if !base.hasSuffix("/") { base += "/" }
            directory = base + "dho-" + UUID().uuidString.prefix(8)
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        }

        func remove() {
            try? FileManager.default.removeItem(atPath: directory)
        }
    }

    private func serve(_ path: String) throws -> IPCServer {
        let server = try IPCServer(path: path)
        server.start(queue: DispatchQueue(label: "test.handover")) { _, payload, _, reply in reply(payload) }
        return server
    }

    @Test func asksTheProcessThatServesTheSocket() throws {
        let socket = try SocketDirectory()
        defer { socket.remove() }
        let server = try serve(socket.path)
        defer { server.stop() }

        var asked: [(pid: pid_t, signal: Int32)] = []
        let answered = Handover.ask(path: socket.path) { pid, signal in
            asked.append((pid, signal))
            return 0
        }
        #expect(answered)
        #expect(asked.count == 1)
        #expect(asked.first?.pid == getpid())
        #expect(asked.first?.signal == SIGUSR1)
    }

    @Test func asksNobodyWhenNothingListens() throws {
        let socket = try SocketDirectory()
        defer { socket.remove() }
        var asked = 0
        let answered = Handover.ask(path: socket.path) { _, _ in
            asked += 1
            return 0
        }
        #expect(!answered)
        #expect(asked == 0)
    }

    @Test func saysSoWhenTheRunningRingCannotBeSignalled() throws {
        let socket = try SocketDirectory()
        defer { socket.remove() }
        let server = try serve(socket.path)
        defer { server.stop() }
        #expect(Handover.ask(path: socket.path) { _, _ in -1 } == false)
    }

    @Test func triesAgainWhileTheSocketIsTaken() throws {
        var attempts = 0
        var pauses = 0
        try Handover.retry(pause: { pauses += 1 }) {
            attempts += 1
            if attempts < 4 { throw IPCServerError.addressInUse(path: "/p") }
        }
        #expect(attempts == 4)
        #expect(pauses == 3)
    }

    @Test func givesUpWhenTheSocketStaysTaken() {
        var clock = Date(timeIntervalSince1970: 0)
        var attempts = 0
        #expect(throws: IPCServerError.addressInUse(path: "/p")) {
            try Handover.retry(patience: 1, pause: { clock += 0.25 }, now: { clock }) {
                attempts += 1
                throw IPCServerError.addressInUse(path: "/p")
            }
        }
        // At 0, 0.25, 0.5 and 0.75 seconds, and once more when the time is up.
        #expect(attempts == 5)
    }

    @Test func doesNotTryAgainAfterAnotherError() {
        var attempts = 0
        #expect(throws: IPCServerError.notASocket(path: "/p")) {
            try Handover.retry(pause: {}) {
                attempts += 1
                throw IPCServerError.notASocket(path: "/p")
            }
        }
        #expect(attempts == 1)
    }

    /// The whole exchange with a real socket: the server lets go when asked, and the newcomer gets the path.
    @Test func theNewcomerGetsTheSocketOnceTheOtherLetsGo() throws {
        let socket = try SocketDirectory()
        defer { socket.remove() }
        let running = try serve(socket.path)
        #expect(throws: IPCServerError.addressInUse(path: socket.path)) { _ = try IPCServer(path: socket.path) }

        var newcomer: IPCServer?
        let asked = Handover.ask(path: socket.path) { _, _ in
            // What the running ring does when the signal arrives, a moment later.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { running.stop() }
            return 0
        }
        #expect(asked)
        try Handover.retry { newcomer = try IPCServer(path: socket.path) }
        #expect(newcomer != nil)
        newcomer?.stop()
    }
}
