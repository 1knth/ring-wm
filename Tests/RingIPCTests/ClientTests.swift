import Foundation
import Testing
@testable import RingIPC

@Suite struct ClientTests {
    @Test func reportsNotRunningWhenNothingListens() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let path = directory.file("s")
        #expect(throws: IPCClientError.notRunning(path: path)) { try IPCClient(path: path) }
        try makeStaleSocket(at: path)
        #expect(throws: IPCClientError.notRunning(path: path)) { try IPCClient(path: path) }
        #expect(descriptorCount(matching: directory.marker) == 0)
    }

    @Test func reportsPathsThatCannotBeConnectedTo() throws {
        let long = "/tmp/" + String(repeating: "x", count: 120)
        #expect(throws: IPCClientError.connectFailed(path: long, code: ENAMETOOLONG)) { try IPCClient(path: long) }
        let directory = try TestDirectory()
        defer { directory.remove() }
        let file = directory.file("f")
        #expect(FileManager.default.createFile(atPath: file, contents: Data()))
        #expect(throws: IPCClientError.connectFailed(path: file + "/s", code: ENOTDIR)) {
            try IPCClient(path: file + "/s")
        }
    }

    @Test func knowsWhichProcessServesIt() throws {
        let harness = try Harness()
        defer { harness.stop() }
        let client = try harness.client()
        #expect(client.serverPID == getpid())
        client.close()
        #expect(client.serverPID == nil)
    }

    @Test func errorsDescribeThemselves() {
        #expect(IPCClientError.notRunning(path: "/p").description.contains("/p"))
        #expect(IPCClientError.timeout.description.contains("timed out"))
        #expect(IPCClientError.connectFailed(path: "/p", code: EACCES).description.contains("Permission denied"))
        #expect(IPCServerError.addressInUse(path: "/p").description.contains("already listening"))
        #expect(IPCFramingError.badMagic.description.contains("i3-ipc"))
    }

    @Test func timesOutAndSkipsTheLateReply() throws {
        let slow = Locked<[IPCServer.Reply]>([])
        let harness = try Harness { _, payload, reply in
            if payload.text.hasPrefix("slow") {
                slow.withLock { $0.append(reply) }
            } else {
                reply(payload)
            }
        }
        defer { harness.stop() }
        let client = try harness.client()

        client.timeout = 0.05
        #expect(throws: IPCClientError.timeout) { try client.request(.runCommand, "slow 1") }
        #expect(client.isConnected)
        #expect(eventually { slow.current.count == 1 })
        slow.current[0]("late 1".data)
        client.timeout = patience
        #expect(try client.request(.runCommand, "next") == "next")

        // A raw receive skips a late reply too.
        client.timeout = 0.05
        #expect(throws: IPCClientError.timeout) { try client.request(.runCommand, "slow 2") }
        #expect(eventually { slow.current.count == 2 })
        client.timeout = patience
        try client.send(type: .getMarks, payload: "after".data)
        slow.current[1]("late 2".data)
        #expect(try client.receive() == IPCMessage(type: .getMarks, payload: "after".data))
    }

    @Test func receiveTimesOutWhenNothingArrives() throws {
        let harness = try Harness()
        defer { harness.stop() }
        let client = try harness.client()
        #expect(throws: IPCClientError.timeout) { try client.receive(timeout: 0.02) }
        #expect(throws: IPCClientError.timeout) { try client.nextEvent(timeout: 0) }
        #expect(client.isConnected)
        #expect(try client.request(.runCommand, "ok") == "ok")
    }

    @Test func keepsEventsThatArriveBeforeAReply() throws {
        let server = Locked<IPCServer?>(nil)
        let harness = try Harness { _, payload, reply in
            server.current?.broadcast(event: .workspace, payload: "event-".data + payload)
            reply(payload)
        }
        defer { harness.stop() }
        server.withLock { $0 = harness.server }
        let client = try harness.client()
        try client.subscribe(events: [.workspace])
        #expect(try client.request(.runCommand, "a") == "a")
        #expect(try client.request(.runCommand, "b") == "b")
        #expect(try client.nextEvent(timeout: patience) == IPCMessage(event: .workspace, payload: "event-a".data))
        #expect(try client.receive() == IPCMessage(event: .workspace, payload: "event-b".data))
        server.withLock { $0 = nil }
    }

    @Test func reportsTheServerClosingTheConnection() throws {
        let held = HeldReplies()
        let harness = try Harness(handler: held.handler)
        defer { harness.stop() }
        let client = try harness.client()
        try client.send(type: .runCommand, payload: "x".data)
        #expect(held.waitFor(1))
        harness.server.stop()
        #expect(throws: IPCClientError.connectionClosed) { try client.receive() }
        #expect(!client.isConnected)
        #expect(throws: IPCClientError.connectionClosed) { try client.request(.runCommand, "y") }
        #expect(throws: IPCClientError.connectionClosed) { try client.send(type: .getTree) }
    }

    @Test func reportsAConnectionThatEndsMidMessage() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let path = directory.file("s")
        let fake = try FakeServer(path: path) { fd in
            guard FakeServer.readRequest(fd) != nil else { return }
            FakeServer.write(Data(frameHeader(length: 50, type: 4) + [1, 2, 3]), to: fd)
        }
        defer { fake.close() }
        let client = try IPCClient(path: path, timeout: patience)
        #expect(throws: IPCClientError.connectionClosed) { try client.request(type: .getTree) }
    }

    @Test func reportsMalformedReplies() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let path = directory.file("s")
        let fake = try FakeServer(path: path) { fd in
            guard let request = FakeServer.readRequest(fd) else { return }
            switch request.text {
            case "magic": FakeServer.write(Data("HTTP/1.1 400 Bad Request\r\n\r\n".utf8), to: fd)
            case "type": FakeServer.write(IPCFraming.encode(type: 3, payload: "[]".data), to: fd)
            case "size": FakeServer.write(Data(frameHeader(length: 2000, type: 0)), to: fd)
            case "event": FakeServer.write(IPCFraming.encode(type: 1, payload: "[]".data), to: fd)
            default: FakeServer.write(IPCFraming.encode(type: 2, payload: #"{"success":false}"#.data), to: fd)
            }
            // Wait for the client to hang up.
            _ = FakeServer.readRequest(fd)
        }
        defer { fake.close() }

        let magic = try IPCClient(path: path, timeout: patience)
        #expect(throws: IPCClientError.protocolError(IPCFramingError.badMagic.description)) {
            try magic.request(.getTree, "magic")
        }
        #expect(!magic.isConnected)

        let type = try IPCClient(path: path, timeout: patience)
        #expect(throws: IPCClientError.protocolError("received a reply of type 3 but expected 4")) {
            try type.request(.getTree, "type")
        }
        #expect(!type.isConnected)

        let size = try IPCClient(path: path, timeout: patience, maxPayloadSize: 1000)
        let tooLarge = IPCFramingError.payloadTooLarge(length: 2000, limit: 1000)
        #expect(throws: IPCClientError.protocolError(tooLarge.description)) { try size.request(.runCommand, "size") }

        let event = try IPCClient(path: path, timeout: patience)
        try event.send(.runCommand, "event")
        #expect(throws: IPCClientError.protocolError("received a reply of type 1 but expected an event")) {
            try event.nextEvent(timeout: patience)
        }

        let rejected = try IPCClient(path: path, timeout: patience)
        #expect(throws: IPCClientError.subscriptionRejected) { try rejected.subscribe(events: [.window]) }
        #expect(rejected.isConnected)
    }

    @Test func doesNotLeakDescriptors() throws {
        let harness = try Harness()
        defer { harness.stop() }
        for index in 0 ..< 100 {
            let client = try harness.client()
            if index % 2 == 0 { #expect(try client.request(.runCommand, "x") == "x") }
            // Half are closed explicitly, half by releasing the client.
            if index % 4 < 2 { client.close() }
        }
        // Connections are accepted in order: once this one is answered, all of the above were seen.
        #expect(try harness.client().request(.runCommand, "last") == "last")
        #expect(eventually { descriptorCount(matching: harness.directory.marker) == 2 })
    }
}
