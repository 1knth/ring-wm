import Foundation
import Testing
@testable import RingIPC

@Suite struct ServerTests {
    @Test func answersRequestsWithTheRequestType() throws {
        let seen = Locked<[UInt32]>([])
        let harness = try Harness { type, payload, reply in
            seen.withLock { $0.append(type) }
            reply(Data("\(type):".utf8) + payload)
        }
        defer { harness.stop() }
        let client = try harness.client()
        #expect(try client.request(type: .getVersion).text == "7:")
        #expect(try client.request(.runCommand, "focus left") == "0:focus left")
        // Types without a name reach the handler as their number, and the reply carries it back.
        try client.send(type: 99, payload: "x".data)
        #expect(try client.receive() == IPCMessage(type: 99, payload: "99:x".data))
        #expect(seen.current == [7, 0, 99])
    }

    @Test func repliesFollowRequestOrderWhateverOrderTheyComplete() throws {
        let held = HeldReplies()
        let harness = try Harness(handler: held.handler)
        defer { harness.stop() }
        let client = try harness.client()
        for index in 0 ..< 5 { try client.send(type: .runCommand, payload: "\(index)".data) }
        #expect(held.waitFor(5))
        #expect(held.payloads() == ["0", "1", "2", "3", "4"])
        for index in [4, 3, 1, 2] { held.reply(index, with: "r\(index)".data) }
        DispatchQueue.global().async { held.reply(0, with: "r0".data) }
        let replies = try (0 ..< 5).map { _ in try client.receive().text }
        #expect(replies == ["r0", "r1", "r2", "r3", "r4"])
    }

    @Test func subscribeRepliesTakeTheirTurnAmongHandledRequests() throws {
        let held = HeldReplies()
        let harness = try Harness(handler: held.handler)
        defer { harness.stop() }
        let client = try harness.client()
        try client.send(type: .getTree, payload: "a".data)
        try client.send(type: .subscribe, payload: #"["window"]"#.data)
        try client.send(type: .getMarks, payload: "b".data)
        #expect(held.waitFor(2))
        held.reply(1, with: "B".data)
        held.reply(0, with: "A".data)
        #expect(try client.receive() == IPCMessage(type: .getTree, payload: "A".data))
        #expect(try client.receive() == IPCMessage(type: .subscribe, payload: #"{"success":true}"#.data))
        #expect(try client.receive() == IPCMessage(type: .getMarks, payload: "B".data))
        // The server answered SUBSCRIBE itself.
        #expect(held.payloads() == ["a", "b"])
    }

    @Test func aDroppedReplySendsNothingAndLetsLaterRepliesThrough() throws {
        let harness = try Harness { type, payload, reply in
            // i3 does not answer message types it does not know.
            if type == 99 { return }
            reply(payload)
        }
        defer { harness.stop() }
        let client = try harness.client()
        try client.send(type: 99, payload: "ignored".data)
        #expect(try client.request(type: .getVersion, payload: "v".data).text == "v")
    }

    @Test func onlyTheFirstReplyCounts() throws {
        let harness = try Harness { _, payload, reply in
            reply(payload)
            reply("again".data)
        }
        defer { harness.stop() }
        let client = try harness.client()
        #expect(try client.request(.runCommand, "one") == "one")
        #expect(try client.request(.runCommand, "two") == "two")
    }

    @Test func handlerRunsOnTheChosenQueue() throws {
        let queue = DispatchQueue(label: "chosen")
        let key = DispatchSpecificKey<Int>()
        queue.setSpecific(key: key, value: 42)
        let harness = try Harness(queue: queue) { _, _, reply in
            reply(Data("\(DispatchQueue.getSpecific(key: key) ?? 0)".utf8))
        }
        defer { harness.stop() }
        let client = try harness.client()
        #expect(try client.request(.runCommand, "") == "42")
    }

    @Test func aDisconnectNamesTheClientAfterItsLastRequest() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let server = try IPCServer(path: directory.file("s"))
        defer { server.stop() }
        let log = Locked<[String]>([])
        server.start(queue: DispatchQueue(label: "h"), onDisconnect: { client in
            log.withLock { $0.append("\(client) gone") }
        }) { _, payload, client, reply in
            log.withLock { $0.append("\(client) \(payload.text)") }
            reply(payload)
        }
        let staying = try IPCClient(path: server.path, timeout: patience)
        #expect(try staying.request(.runCommand, "a") == "a")
        let leaving = try RawSocket(path: server.path)
        leaving.write(IPCMessage(type: .runCommand, payload: "b".data).encoded())
        #expect(leaving.readMessage()?.payload.text == "b")
        leaving.write(IPCMessage(type: .runCommand, payload: "c".data).encoded())
        leaving.close()
        #expect(eventually { log.current.count == 4 })
        #expect(log.current == ["1 a", "2 b", "2 c", "2 gone"])
    }

    @Test func broadcastsReachOnlySubscribersInOrder() throws {
        let harness = try Harness()
        defer { harness.stop() }
        let workspaces = try harness.client()
        let windows = try harness.client()
        let both = try harness.client()
        let none = try harness.client()
        try workspaces.subscribe(events: [.workspace])
        try windows.subscribe(events: [.window, .mode])
        try both.subscribe(events: [.workspace])
        // Subscriptions add up, as in i3.
        try both.subscribe(events: [.window])
        #expect(harness.server.subscriberCount(for: .workspace) == 2)
        #expect(harness.server.subscriberCount(for: .window) == 2)
        #expect(harness.server.subscriberCount(for: .tick) == 0)

        let count = 400
        func event(_ index: Int) -> IPCEventType { index % 4 == 3 ? .window : .workspace }
        for index in 0 ..< count {
            harness.server.broadcast(event: event(index), payload: "\(index)".data)
        }
        func events(_ client: IPCClient, _ count: Int) throws -> [IPCMessage] {
            try (0 ..< count).map { _ in try client.nextEvent(timeout: patience) }
        }
        let all = Array(0 ..< count)
        #expect(try events(workspaces, 300).map(\.text) == all.filter { event($0) == .workspace }.map(String.init))
        #expect(try events(windows, 100).map(\.text) == all.filter { event($0) == .window }.map(String.init))
        let mixed = try events(both, count)
        #expect(mixed.map(\.text) == all.map(String.init))
        #expect(mixed.compactMap(\.eventType) == all.map(event))

        // Nothing else was sent: whatever is broadcast arrives ahead of the reply to a later request.
        for client in [workspaces, windows, both, none] {
            _ = try client.request(type: .getVersion)
            #expect(throws: IPCClientError.timeout) { try client.nextEvent(timeout: 0) }
        }
    }

    @Test func broadcastsFromManyThreadsKeepEachThreadsOrder() throws {
        let harness = try Harness()
        defer { harness.stop() }
        let client = try harness.client()
        try client.subscribe(events: [.binding])
        DispatchQueue.concurrentPerform(iterations: 4) { thread in
            for index in 0 ..< 100 {
                harness.server.broadcast(event: .binding, payload: "\(thread) \(index)".data)
            }
        }
        var next = [Int](repeating: 0, count: 4)
        for _ in 0 ..< 400 {
            let parts = try client.nextEvent(timeout: patience).text.split(separator: " ").compactMap { Int($0) }
            try #require(parts.count == 2)
            #expect(parts[1] == next[parts[0]])
            next[parts[0]] += 1
        }
        #expect(next == [100, 100, 100, 100])
    }

    @Test func subscribingToTickSendsTheFirstTickOnce() throws {
        let harness = try Harness()
        defer { harness.stop() }
        let client = try harness.client()
        #expect(try client.request(type: .subscribe, payload: #"["tick"]"#.data).text == #"{"success":true}"#)
        let first = try client.nextEvent(timeout: patience)
        #expect(first.type == 0x8000_0007)
        #expect(first.text == #"{"first":true,"payload":""}"#)

        harness.server.broadcastTick(payload: "hello \"you\"")
        #expect(try client.nextEvent(timeout: patience).text == #"{"first":false,"payload":"hello \"you\""}"#)

        // Subscribing again does not repeat the first tick.
        try client.subscribe(events: [.tick, .workspace])
        _ = try client.request(type: .getVersion)
        #expect(throws: IPCClientError.timeout) { try client.nextEvent(timeout: 0) }

        // Every connection gets its own.
        let other = try harness.client()
        try other.subscribe(events: [.workspace, .tick])
        #expect(try other.nextEvent(timeout: patience).text == #"{"first":true,"payload":""}"#)
    }

    @Test func rejectsMalformedSubscriptions() throws {
        let seen = Locked<[UInt32]>([])
        let harness = try Harness { type, payload, reply in
            seen.withLock { $0.append(type) }
            reply(payload)
        }
        defer { harness.stop() }
        let client = try harness.client()
        for payload in [#"["workspace""#, #"["workspace","bogus"]"#, #"{"workspace":true}"#, "", "[1]", "null"] {
            let reply = try client.request(type: .subscribe, payload: payload.data)
            #expect(reply.text == #"{"success":false}"#, "payload \(payload)")
        }
        #expect(harness.server.subscriberCount(for: .workspace) == 0)
        // The connection stays usable.
        #expect(try client.request(type: .subscribe, payload: #"["workspace"]"#.data).text == #"{"success":true}"#)
        #expect(harness.server.subscriberCount(for: .workspace) == 1)
        #expect(seen.current.isEmpty)
    }

    @Test func servesManyClientsAtOnce() throws {
        // Replies complete on other threads after varying delays, so they finish out of order.
        let harness = try Harness(queue: DispatchQueue(label: "handlers", attributes: .concurrent)) { _, payload, reply in
            let delay = Int(payload.last ?? 0) % 3
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(delay)) { reply(payload) }
        }
        defer { harness.stop() }
        // Well under the system's listen queue limit of 128, so no connection is refused.
        let clients = try (0 ..< 64).map { _ in try harness.client() }
        #expect(eventually { harness.server.clientCount == 64 })
        for (index, client) in clients.enumerated() {
            for request in 0 ..< 20 { try client.send(type: .runCommand, payload: "\(index)-\(request)".data) }
        }
        for (index, client) in clients.enumerated() {
            let replies = try (0 ..< 20).map { _ in try client.receive().text }
            #expect(replies == (0 ..< 20).map { "\(index)-\($0)" })
        }
    }

    @Test func servesClientsOnManyThreads() throws {
        let harness = try Harness(queue: DispatchQueue(label: "handlers", attributes: .concurrent)) { _, payload, reply in
            reply(payload)
        }
        defer { harness.stop() }
        let failures = Locked<[String]>([])
        DispatchQueue.concurrentPerform(iterations: 32) { worker in
            do {
                let client = try harness.client()
                for request in 0 ..< 50 {
                    let payload = "\(worker):\(request)"
                    let reply = try client.request(.runCommand, payload)
                    if reply != payload { failures.withLock { $0.append("\(payload) got \(reply)") } }
                }
            } catch {
                failures.withLock { $0.append("worker \(worker): \(error)") }
            }
        }
        #expect(failures.current.isEmpty)
        #expect(eventually { harness.server.clientCount == 0 })
    }

    @Test func readsRequestsSplitAndJoinedArbitrarily() throws {
        let harness = try Harness()
        defer { harness.stop() }
        let raw = try RawSocket(path: harness.path)
        // Every type but SUBSCRIBE, which the server answers itself.
        let types: [UInt32] = [0, 1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 77]
        let requests = (0 ..< 40).map { IPCMessage(type: types[$0 % types.count], payload: Data(repeating: UInt8($0), count: $0 * 37)) }
        let stream = requests.reduce(into: Data()) { $0.append($1.encoded()) }
        var offset = 0
        var size = 1
        while offset < stream.count {
            let end = min(offset + size, stream.count)
            #expect(raw.write(stream.subdata(in: offset ..< end)))
            offset = end
            size = size % 97 + 1
        }
        for request in requests { #expect(raw.readMessage() == request) }
    }

    @Test func deliversLargeRepliesThroughPartialWrites() throws {
        var configuration = IPCServer.Configuration()
        configuration.maxOutboundBufferSize = 64 * 1024
        let big = Data((0 ..< 3 * 1024 * 1024).map { UInt8(truncatingIfNeeded: $0 % 251) })
        let harness = try Harness(configuration: configuration) { _, _, reply in reply(big) }
        defer { harness.stop() }
        let client = try harness.client()
        // One reply larger than the outbound limit still goes out to a client with nothing queued.
        #expect(try client.request(type: .getTree) == big)
        #expect(try client.request(type: .getTree) == big)
    }

    @Test func answersAClientThatShutDownWriting() throws {
        let harness = try Harness()
        defer { harness.stop() }
        let raw = try RawSocket(path: harness.path)
        let requests = [IPCMessage(type: .runCommand, payload: "a".data), IPCMessage(type: .getTree, payload: "b".data)]
        raw.write(requests[0].encoded() + requests[1].encoded())
        raw.shutdownWrite()
        // The replies it is owed come first, then the server closes the connection.
        let data = try #require(raw.readToEnd())
        var decoder = IPCDecoder()
        #expect(try decoder.decode(data) == requests)
        #expect(eventually { harness.server.clientCount == 0 })
    }

    @Test func survivesClientsThatDisconnectMidMessage() throws {
        let harness = try Harness()
        defer { harness.stop() }
        let frame = IPCMessage(type: .runCommand, payload: Data(repeating: 0x61, count: 1000)).encoded()
        for cut in [0, 1, 6, 9, 13, 14, 500, frame.count - 1] {
            let raw = try RawSocket(path: harness.path)
            #expect(eventually { harness.server.clientCount == 1 })
            raw.write(frame.prefix(cut))
            raw.close()
            #expect(eventually { harness.server.clientCount == 0 }, "cut at \(cut)")
        }
        let client = try harness.client()
        #expect(try client.request(.runCommand, "still here") == "still here")
    }

    @Test func dropsTheReplyForAClientThatLeft() throws {
        let held = HeldReplies()
        let harness = try Harness(handler: held.handler)
        defer { harness.stop() }
        let client = try harness.client()
        try client.send(type: .getTree)
        #expect(held.waitFor(1))
        client.close()
        held.reply(0, with: Data(repeating: 0x7B, count: 100_000))
        #expect(eventually { harness.server.clientCount == 0 })

        let other = try harness.client()
        try other.send(type: .getVersion)
        #expect(held.waitFor(2))
        held.reply(1, with: "ok".data)
        #expect(try other.receive().text == "ok")
    }

    @Test func dropsAClientThatStopsReadingWhileOthersCarryOn() throws {
        var configuration = IPCServer.Configuration()
        configuration.maxOutboundBufferSize = 64 * 1024
        let harness = try Harness(configuration: configuration)
        defer { harness.stop() }
        let slow = try harness.client()
        let fast = try harness.client()
        try slow.subscribe(events: [.window])
        try fast.subscribe(events: [.window])
        let filler = String(repeating: "x", count: 1000)

        // The fast client reads each event before the next is sent; the slow one never reads.
        var sent = 0
        while harness.server.subscriberCount(for: .window) == 2 {
            try #require(sent < 20_000, "the slow client was never dropped")
            harness.server.broadcast(event: .window, payload: "\(sent) \(filler)".data)
            #expect(try fast.nextEvent(timeout: patience).text == "\(sent) \(filler)")
            sent += 1
        }
        // More than the limit piled up before the server gave up on it.
        #expect(sent * filler.utf8.count > configuration.maxOutboundBufferSize)

        for index in sent ..< sent + 100 {
            harness.server.broadcast(event: .window, payload: "\(index) \(filler)".data)
            #expect(try fast.nextEvent(timeout: patience).text == "\(index) \(filler)")
        }
        #expect(try fast.request(.runCommand, "ok") == "ok")

        // The slow client got an unbroken run of the first events, then the end of the connection.
        var received = 0
        while true {
            do {
                let event = try slow.nextEvent(timeout: patience)
                #expect(event.text == "\(received) \(filler)")
                received += 1
            } catch IPCClientError.connectionClosed {
                break
            }
        }
        #expect(received < sent)
        #expect(harness.server.clientCount == 1)
    }

    @Test func limitsRequestsAwaitingReplies() throws {
        var configuration = IPCServer.Configuration()
        configuration.maxPendingRequests = 4
        let held = HeldReplies()
        let harness = try Harness(configuration: configuration, handler: held.handler)
        defer { harness.stop() }
        let client = try harness.client()
        for index in 0 ..< 12 { try client.send(type: .runCommand, payload: "\(index)".data) }
        #expect(held.waitFor(4))
        // Answered one at a time, the handler never has more than four requests outstanding.
        var mostOutstanding = 0
        for index in 0 ..< 12 {
            #expect(held.waitFor(index + 1))
            mostOutstanding = max(mostOutstanding, held.count - index)
            held.reply(index, with: "r\(index)".data)
            #expect(try client.receive().text == "r\(index)")
        }
        #expect(mostOutstanding == 4)
        #expect(held.payloads() == (0 ..< 12).map(String.init))
    }

    @Test func closesConnectionsBeyondTheClientLimit() throws {
        var configuration = IPCServer.Configuration()
        configuration.maxClients = 2
        let harness = try Harness(configuration: configuration)
        defer { harness.stop() }
        let first = try harness.client()
        let second = try harness.client()
        #expect(try first.request(.runCommand, "1") == "1")
        #expect(try second.request(.runCommand, "2") == "2")
        let third = try RawSocket(path: harness.path)
        #expect(third.readToEnd() == Data())
        first.close()
        #expect(eventually { harness.server.clientCount == 1 })
        let fourth = try harness.client()
        #expect(try fourth.request(.runCommand, "4") == "4")
        #expect(try second.request(.runCommand, "2") == "2")
    }

    @Test func dropsAClientThatAnnouncesAnOversizedPayload() throws {
        var configuration = IPCServer.Configuration()
        configuration.maxPayloadSize = 1024
        let harness = try Harness(configuration: configuration)
        defer { harness.stop() }
        let bystander = try harness.client()
        #expect(try bystander.request(type: .runCommand, payload: Data(count: 1024)).count == 1024)
        let raw = try RawSocket(path: harness.path)
        // The header alone is enough: the server must not wait for a payload it will not accept.
        raw.write(frameHeader(length: 1025, type: 0))
        #expect(raw.readToEnd() == Data())
        #expect(try bystander.request(.runCommand, "fine") == "fine")
    }

    @Test func dropsAClientThatSendsABadMagic() throws {
        let harness = try Harness()
        defer { harness.stop() }
        let bystander = try harness.client()
        let raw = try RawSocket(path: harness.path)
        raw.write(Data("GET / HTTP/1.1\r\n\r\n".utf8))
        #expect(raw.readToEnd() == Data())
        let late = try RawSocket(path: harness.path)
        late.write(IPCMessage(type: .runCommand, payload: "ok".data).encoded() + Data("i3-ipX".utf8) + Data(count: 8))
        #expect(late.readToEnd() != nil)
        #expect(try bystander.request(.runCommand, "fine") == "fine")
    }

    @Test func broadcastBeforeStartAndAfterStopIsHarmless() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let server = try IPCServer(path: directory.file("s"))
        server.broadcast(event: .workspace, payload: "{}".data)
        #expect(server.clientCount == 0)
        server.stop()
        server.broadcast(event: .workspace, payload: "{}".data)
        server.start(queue: DispatchQueue(label: "late")) { _, _, _, _ in }
        #expect(!fileExists(directory.file("s")))
    }
}

@Suite struct ServerLifecycleTests {
    @Test func createsTheDirectoryAndSocketWithPrivateModes() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let path = directory.file("a/b/ipc.sock")
        let server = try IPCServer(path: path)
        defer { server.stop() }
        #expect(mode(of: directory.file("a")) == 0o700)
        #expect(mode(of: directory.file("a/b")) == 0o700)
        var info = stat()
        #expect(lstat(path, &info) == 0)
        #expect(info.st_mode & S_IFMT == S_IFSOCK)
        #expect(mode(of: path) == 0o600)
        server.stop()
        #expect(!fileExists(path))
        #expect(!fileExists(path + ".lock"))
    }

    @Test func replacesAStaleSocketFile() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let path = directory.file("s")
        try makeStaleSocket(at: path)
        #expect(fileExists(path))
        #expect(throws: IPCClientError.notRunning(path: path)) { try IPCClient(path: path) }

        let server = try IPCServer(path: path)
        defer { server.stop() }
        server.start(queue: DispatchQueue(label: "h")) { _, payload, _, reply in reply(payload) }
        let client = try IPCClient(path: path, timeout: patience)
        #expect(try client.request(.runCommand, "hi") == "hi")
    }

    @Test func refusesToStealALiveSocket() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let path = directory.file("s")
        // Something that is not ring listens there and is too busy to accept.
        let other = try FakeServer(path: path)
        defer { other.close() }
        var before = stat()
        lstat(path, &before)
        #expect(throws: IPCServerError.addressInUse(path: path)) { try IPCServer(path: path) }
        var after = stat()
        #expect(lstat(path, &after) == 0)
        #expect(after.st_ino == before.st_ino)
        #expect(!fileExists(path + ".lock"))
        _ = try RawSocket(path: path)
    }

    @Test func refusesToStartTwiceOnOnePath() throws {
        let first = try Harness()
        defer { first.stop() }
        #expect(throws: IPCServerError.addressInUse(path: first.path)) { try IPCServer(path: first.path) }
        let client = try first.client()
        #expect(try client.request(.runCommand, "first") == "first")
        #expect(fileExists(first.path + ".lock"))
    }

    @Test func refusesToReplaceAFileThatIsNotASocket() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let path = directory.file("s")
        #expect(FileManager.default.createFile(atPath: path, contents: "keep".data))
        #expect(throws: IPCServerError.notASocket(path: path)) { try IPCServer(path: path) }
        #expect(FileManager.default.contents(atPath: path) == "keep".data)
        #expect(!fileExists(path + ".lock"))
    }

    @Test func rejectsPathsThatDoNotFitASocketAddress() {
        let long = "/tmp/" + String(repeating: "x", count: 120)
        #expect(throws: IPCServerError.invalidPath(path: long, limit: 103)) { try IPCServer(path: long) }
        #expect(throws: IPCServerError.invalidPath(path: "", limit: 103)) { try IPCServer(path: "") }
    }

    @Test func restartsOnTheSamePathAfterStopping() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let path = directory.file("s")
        for round in 0 ..< 3 {
            let server = try IPCServer(path: path)
            server.start(queue: DispatchQueue(label: "h")) { _, payload, _, reply in reply(payload) }
            let client = try IPCClient(path: path, timeout: patience)
            #expect(try client.request(.runCommand, "\(round)") == "\(round)")
            server.stop()
            #expect(!fileExists(path))
        }
    }

    @Test func stopClosesClientsAndIsIdempotent() throws {
        let held = HeldReplies()
        let harness = try Harness(handler: held.handler)
        defer { harness.stop() }
        let client = try harness.client()
        try client.send(type: .getTree)
        #expect(held.waitFor(1))
        harness.server.stop()
        #expect(throws: IPCClientError.connectionClosed) { try client.receive() }
        harness.server.stop()
        // A reply after the server stopped goes nowhere.
        held.reply(0, with: "late".data)
        #expect(!fileExists(harness.path))
        #expect(throws: IPCClientError.notRunning(path: harness.path)) { try IPCClient(path: harness.path) }
        #expect(descriptorCount(matching: harness.directory.marker) == 0)
    }

    @Test func releasingTheServerCleansUp() throws {
        let directory = try TestDirectory()
        defer { directory.remove() }
        let path = directory.file("s")
        var server: IPCServer? = try IPCServer(path: path)
        server?.start(queue: DispatchQueue(label: "h")) { _, payload, _, reply in reply(payload) }
        let client = try IPCClient(path: path, timeout: patience)
        #expect(try client.request(.runCommand, "x") == "x")
        server = nil
        #expect(!fileExists(path))
        #expect(!fileExists(path + ".lock"))
        #expect(throws: IPCClientError.connectionClosed) { try client.receive() }
        #expect(descriptorCount(matching: directory.marker) == 0)
    }

    @Test func leaksNoDescriptors() throws {
        let harness = try Harness(queue: DispatchQueue(label: "handlers", attributes: .concurrent)) { _, payload, reply in
            if payload == "later".data {
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(1)) { reply(payload) }
            } else {
                reply(payload)
            }
        }
        defer { harness.stop() }
        let marker = harness.directory.marker
        // The listening socket and the lock file.
        #expect(descriptorCount(matching: marker) == 2)

        // The count is exact: one connection adds both of its ends.
        let probe = try harness.client()
        #expect(try probe.request(.runCommand, "x") == "x")
        withExtendedLifetime(probe) {
            #expect(descriptorCount(matching: marker) == 4)
        }
        probe.close()

        for cycle in 0 ..< 300 {
            switch cycle % 6 {
            case 0:
                let client = try harness.client()
                #expect(try client.request(.runCommand, "\(cycle)") == "\(cycle)")
                client.close()
            case 1:
                // Leaves before its reply is ready.
                let client = try harness.client()
                try client.send(type: .runCommand, payload: "later".data)
                client.close()
            case 2:
                let raw = try RawSocket(path: harness.path)
                raw.write(frameHeader(length: 100, type: 0) + [1, 2, 3])
                raw.close()
            case 3:
                let raw = try RawSocket(path: harness.path)
                raw.write(Data("nonsense!!!!!!".utf8))
                _ = raw.readToEnd()
                raw.close()
            case 4:
                let client = try harness.client()
                try client.subscribe(events: [.tick])
                client.close()
            default:
                // Connects and goes without a word.
                let raw = try RawSocket(path: harness.path)
                raw.close()
            }
        }
        // Connections are accepted in order, so once this one is answered every earlier one has been
        // accepted too, and the count below cannot be reached early.
        let last = try harness.client()
        #expect(try last.request(.runCommand, "last") == "last")
        last.close()
        #expect(eventually { harness.server.clientCount == 0 && descriptorCount(matching: marker) == 2 })

        harness.server.stop()
        #expect(descriptorCount(matching: marker) == 0)
        #expect(!fileExists(harness.path))
        #expect(!fileExists(harness.path + ".lock"))
    }
}
