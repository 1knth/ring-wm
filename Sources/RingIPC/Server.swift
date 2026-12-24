import Foundation

/// An i3 IPC server on a Unix domain stream socket.
///
/// All socket work happens without blocking on a private serial queue. Requests are handed to the
/// handler on a queue the caller chooses, and the handler answers through a closure it may call
/// later and from any thread. SUBSCRIBE is answered by the server itself, which also remembers what
/// each client subscribed to for `broadcast`.
///
/// Every method may be called from any thread.
public final class IPCServer: @unchecked Sendable {
    /// Sends the reply to one request. The reply carries the type of the request.
    ///
    /// Call it once: later calls are ignored. Replies reach a client in the order of its requests,
    /// whatever order the closures are called in. Releasing the closure without calling it sends no
    /// reply for that request, which is how i3 treats message types it does not know, and lets the
    /// replies queued behind it go out.
    public typealias Reply = @Sendable (Data) -> Void

    /// Receives every request except SUBSCRIBE. `type` is the raw number from the wire, so message
    /// types this package has no name for arrive here too.
    public typealias Handler = (_ type: UInt32, _ payload: Data, _ client: UInt64, _ reply: @escaping Reply) -> Void

    public typealias DisconnectHandler = (_ client: UInt64) -> Void

    public struct Configuration: Equatable, Sendable {
        /// The largest request payload accepted. A client announcing more is disconnected.
        public var maxPayloadSize: Int
        /// How many unsent bytes may be queued for one client. A client that already has unsent
        /// bytes queued and falls further behind than this is disconnected. A single message larger
        /// than the limit is still delivered to a client that has nothing waiting.
        public var maxOutboundBufferSize: Int
        /// Connections beyond this many are closed as soon as they are accepted.
        public var maxClients: Int
        /// How many requests of one client may await their reply. Further requests are left unread
        /// in the socket until replies go out, so a flooding client cannot queue unbounded work.
        public var maxPendingRequests: Int
        /// The backlog passed to `listen`.
        public var backlog: Int32

        public init(
            maxPayloadSize: Int = IPCFraming.defaultMaxPayloadSize,
            maxOutboundBufferSize: Int = 4 * 1024 * 1024,
            maxClients: Int = 256,
            maxPendingRequests: Int = 256,
            backlog: Int32 = 128
        ) {
            self.maxPayloadSize = maxPayloadSize
            self.maxOutboundBufferSize = maxOutboundBufferSize
            self.maxClients = maxClients
            self.maxPendingRequests = maxPendingRequests
            self.backlog = backlog
        }
    }

    public let path: String
    public let configuration: Configuration
    private let core: ServerCore

    /// Binds and listens on `path`. Connections wait in the backlog until `start`.
    ///
    /// Missing parent directories are created with mode 0700 and the socket file gets mode 0600. A
    /// socket file left behind by a server that is gone is replaced. A live server's socket, or any
    /// other kind of file at the path, is left alone and reported as an `IPCServerError`.
    public init(path: String, configuration: Configuration = Configuration()) throws {
        precondition(configuration.maxClients > 0, "maxClients must be positive")
        precondition(configuration.maxPendingRequests > 0, "maxPendingRequests must be positive")
        precondition(configuration.maxPayloadSize >= 0, "maxPayloadSize must not be negative")
        precondition(configuration.maxOutboundBufferSize >= 0, "maxOutboundBufferSize must not be negative")
        self.path = path
        self.configuration = configuration
        self.core = try ServerCore(
            socket: ListeningSocket(path: path, backlog: configuration.backlog),
            configuration: configuration
        )
    }

    deinit {
        core.stop()
    }

    /// Starts accepting clients. `handler` runs on `queue`, in the order the requests arrived when
    /// the queue is serial. No call to it begins after `stop()` has returned.
    ///
    /// The server keeps the handler until `stop()`, so a handler that captures the server strongly
    /// keeps it alive until then.
    public func start(queue: DispatchQueue = .main, onDisconnect: @escaping DisconnectHandler = { _ in },
                      handler: @escaping Handler) {
        core.start(queue: queue, onDisconnect: onDisconnect, handler: handler)
    }

    /// Closes every client and the listening socket and removes the socket file. Everything is
    /// closed by the time this returns. Calling it again does nothing.
    public func stop() {
        core.stop()
    }

    /// Queues an event for every client subscribed to it. Events reach a client in the order they
    /// were broadcast.
    public func broadcast(event: IPCEventType, payload: Data) {
        core.broadcast(event: event, payload: payload)
    }

    /// Broadcasts the tick event a SEND_TICK request asks for: `{"first":false,"payload":…}`.
    public func broadcastTick(payload: String) {
        let json = "{\"first\":false,\"payload\":" + IPCJSON.quoted(payload) + "}"
        broadcast(event: .tick, payload: Data(json.utf8))
    }

    /// How many clients are connected right now.
    public var clientCount: Int {
        core.clientCount()
    }

    /// How many clients are subscribed to `event` right now.
    public func subscriberCount(for event: IPCEventType) -> Int {
        core.subscriberCount(for: event)
    }
}

// MARK: - Core

/// The state of a server. Everything not marked otherwise is touched on `queue` only.
///
/// It is separate from `IPCServer` so that dispatch sources can keep it alive while they exist
/// without ever holding the last reference to the public object, whose `deinit` has to wait for
/// this queue.
private final class ServerCore: @unchecked Sendable {
    private static let readBufferSize = 64 * 1024
    private static let subscribeSucceeded = IPCFraming.encode(
        type: IPCMessageType.subscribe.rawValue, payload: Data(#"{"success":true}"#.utf8))
    private static let subscribeFailed = IPCFraming.encode(
        type: IPCMessageType.subscribe.rawValue, payload: Data(#"{"success":false}"#.utf8))
    private static let firstTick = IPCFraming.encode(
        type: IPCEventType.tick.wireType, payload: Data(#"{"first":true,"payload":""}"#.utf8))

    private let socket: ListeningSocket
    private let configuration: IPCServer.Configuration
    private let queue = DispatchQueue(label: "ring.ipc.server", qos: .userInteractive)
    /// Entered once for every descriptor a dispatch source watches and left when it is closed.
    private let teardown = DispatchGroup()
    private let stopFlag = StopFlag()
    private let stopLock = NSLock()
    /// Guarded by `stopLock`.
    private var finished = false

    private var started = false
    private var stopped = false
    private var handler: IPCServer.Handler?
    private var onDisconnect: IPCServer.DisconnectHandler?
    private var handlerQueue: DispatchQueue?
    private var listenSource: DispatchSourceRead?
    private var listenPaused = false
    private var connections: [UInt64: Connection] = [:]
    private var lastConnectionID: UInt64 = 0
    /// How many clients listen for each event, kept beside `connections` so that asking does not wait for
    /// this queue: the window manager asks before it builds every event. Guarded by `countsLock`.
    private var subscriberCounts: [IPCEventType: Int] = [:]
    private let countsLock = NSLock()
    private let readBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: ServerCore.readBufferSize, alignment: 16)

    init(socket: ListeningSocket, configuration: IPCServer.Configuration) {
        self.socket = socket
        self.configuration = configuration
    }

    deinit {
        readBuffer.deallocate()
    }

    // MARK: Entry points, callable from any thread

    func start(queue handlerQueue: DispatchQueue, onDisconnect: @escaping IPCServer.DisconnectHandler,
               handler: @escaping IPCServer.Handler) {
        queue.sync {
            precondition(!started, "IPCServer.start(queue:handler:) was called more than once")
            started = true
            guard !stopped else { return }
            self.handler = handler
            self.onDisconnect = onDisconnect
            self.handlerQueue = handlerQueue

            let source = DispatchSource.makeReadSource(fileDescriptor: socket.descriptor, queue: queue)
            let descriptor = socket.descriptor
            teardown.enter()
            source.setEventHandler { self.acceptPending() }
            source.setCancelHandler { [teardown] in
                Darwin.close(descriptor)
                teardown.leave()
            }
            listenSource = source
            source.resume()
        }
    }

    func stop() {
        var retired: (IPCServer.Handler?, IPCServer.DisconnectHandler?)
        stopLock.lock()
        if !finished {
            stopFlag.set()
            retired = queue.sync {
                let handlers = (handler, onDisconnect)
                shutDown()
                return handlers
            }
            // Descriptors are closed by the cancel handlers of their sources.
            teardown.wait()
            socket.releaseLock()
            finished = true
        }
        stopLock.unlock()
        // The handler may own objects whose deinit calls back into the server, so the last
        // reference to it goes away here: off the server queue and after the lock is released.
        withExtendedLifetime(retired) {}
    }

    func broadcast(event: IPCEventType, payload: Data) {
        let frame = IPCFraming.encode(type: event.wireType, payload: payload)
        queue.async {
            // Iterating a copy: a client that cannot take the frame is removed from `connections`.
            for connection in self.connections.values
            where connection.subscriptions.contains(event) && !connection.inputEnded {
                self.enqueue(frame, to: connection)
            }
        }
    }

    func clientCount() -> Int {
        queue.sync { connections.count }
    }

    func subscriberCount(for event: IPCEventType) -> Int {
        countsLock.withLock { subscriberCounts[event] ?? 0 }
    }

    /// Counts the subscribers again. On `queue`, after any change to who listens for what.
    private func recountSubscribers() {
        var counts: [IPCEventType: Int] = [:]
        for connection in connections.values {
            for event in connection.subscriptions { counts[event, default: 0] += 1 }
        }
        countsLock.withLock { subscriberCounts = counts }
    }

    // MARK: Listening

    private func shutDown() {
        stopped = true
        handler = nil
        onDisconnect = nil
        handlerQueue = nil
        socket.unlinkSocketFile()
        if let source = listenSource {
            listenSource = nil
            source.cancel()
            if listenPaused {
                listenPaused = false
                source.resume()
            }
        } else {
            // Never started: no source owns the descriptor.
            Darwin.close(socket.descriptor)
        }
        for connection in connections.values { disconnect(connection) }
    }

    private func acceptPending() {
        guard !stopped else { return }
        // A bounded batch, so a storm of connections cannot starve the clients already here. The
        // source fires again while the backlog is not empty.
        for _ in 0 ..< 64 {
            let descriptor = accept(socket.descriptor, nil, nil)
            guard descriptor >= 0 else {
                let code = errno
                if code == EINTR || code == ECONNABORTED { continue }
                if Posix.isWouldBlock(code) { return }
                // Out of descriptors or memory, most likely. The backlog stays readable, so without
                // a pause the source would spin.
                pauseAccepting()
                return
            }
            guard connections.count < configuration.maxClients, Posix.prepareSocket(descriptor) == 0 else {
                Darwin.close(descriptor)
                continue
            }
            adopt(descriptor)
        }
    }

    private func pauseAccepting() {
        guard !listenPaused, let source = listenSource else { return }
        listenPaused = true
        source.suspend()
        queue.asyncAfter(deadline: .now() + .milliseconds(100)) {
            guard self.listenPaused, let source = self.listenSource else { return }
            self.listenPaused = false
            source.resume()
        }
    }

    private func adopt(_ descriptor: Int32) {
        lastConnectionID += 1
        let connection = Connection(
            id: lastConnectionID, descriptor: descriptor, maxPayloadSize: configuration.maxPayloadSize)
        let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        let writer = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)

        // The descriptor may only be closed once neither source watches it any more.
        teardown.enter()
        connection.watchers = 2
        let released = { [teardown] in
            connection.watchers -= 1
            if connection.watchers == 0 {
                Darwin.close(descriptor)
                teardown.leave()
            }
        }
        reader.setEventHandler { self.readable(connection) }
        reader.setCancelHandler(handler: released)
        writer.setEventHandler { self.writable(connection) }
        writer.setCancelHandler(handler: released)

        connection.reader = reader
        connection.writer = writer
        connections[connection.id] = connection
        // The writer stays inactive until a write would block.
        reader.resume()
    }

    // MARK: Reading

    private func readable(_ connection: Connection) {
        guard !connection.closed, !connection.readPaused else { return }
        // Bounded, so one busy client cannot starve the others. The source fires again while bytes
        // remain.
        for _ in 0 ..< 16 {
            let count = read(connection.descriptor, readBuffer.baseAddress, readBuffer.count)
            if count > 0 {
                connection.decoder.append(UnsafeRawBufferPointer(rebasing: readBuffer[..<count]))
                dispatchRequests(of: connection)
                if connection.closed || connection.readPaused || count < readBuffer.count { return }
            } else if count == 0 {
                endInput(of: connection)
                return
            } else {
                let code = errno
                if code == EINTR { continue }
                if !Posix.isWouldBlock(code) { disconnect(connection) }
                return
            }
        }
    }

    /// Hands every complete request in the decoder on, until the client has as many requests
    /// awaiting replies as it is allowed.
    private func dispatchRequests(of connection: Connection) {
        while !connection.closed {
            guard connection.pending.count < configuration.maxPendingRequests else {
                pauseReading(connection)
                return
            }
            let message: IPCMessage
            do {
                guard let next = try connection.decoder.next() else { return }
                message = next
            } catch {
                // Bad magic or an oversized payload: the stream has lost its framing.
                disconnect(connection)
                return
            }
            dispatch(message, from: connection)
        }
    }

    private func dispatch(_ message: IPCMessage, from connection: Connection) {
        if message.type == IPCMessageType.subscribe.rawValue {
            let events = IPCJSON.subscription(message.payload)
            let slot = connection.pending.open()
            connection.pending.fill(slot, with: events.map(Outcome.subscribed) ?? .subscriptionRejected)
            sendCompletedReplies(to: connection)
            return
        }
        guard let handler, let handlerQueue else { return }

        let slot = connection.pending.open()
        let connectionID = connection.id
        let type = message.type
        let payload = message.payload
        let token = ReplyToken { [queue] reply in
            let outcome = reply.map { Outcome.reply(IPCFraming.encode(type: type, payload: $0)) } ?? .nothing
            queue.async { self.complete(slot, of: connectionID, with: outcome) }
        }
        handlerQueue.async { [stopFlag] in
            guard !stopFlag.isSet else { return }
            handler(type, payload, connectionID) { token.reply($0) }
        }
    }

    private func complete(_ slot: UInt64, of connectionID: UInt64, with outcome: Outcome) {
        guard let connection = connections[connectionID] else { return }
        connection.pending.fill(slot, with: outcome)
        sendCompletedReplies(to: connection)
    }

    /// Sends the replies at the head of the client's request order that are ready.
    private func sendCompletedReplies(to connection: Connection) {
        while !connection.closed, let outcome = connection.pending.popCompleted() {
            switch outcome {
            case .reply(let frame):
                enqueue(frame, to: connection)
            case .nothing:
                break
            case .subscribed(let events):
                // The subscription starts with its reply, so no event can arrive ahead of it.
                connection.subscriptions.formUnion(events)
                recountSubscribers()
                enqueue(ServerCore.subscribeSucceeded, to: connection)
                if events.contains(.tick), !connection.firstTickSent {
                    connection.firstTickSent = true
                    enqueue(ServerCore.firstTick, to: connection)
                }
            case .subscriptionRejected:
                enqueue(ServerCore.subscribeFailed, to: connection)
            }
        }
        guard !connection.closed else { return }
        if connection.readPaused, connection.pending.count < configuration.maxPendingRequests {
            resumeReading(connection)
        }
        closeIfFinished(connection)
    }

    private func pauseReading(_ connection: Connection) {
        guard !connection.readPaused, let reader = connection.reader else { return }
        connection.readPaused = true
        reader.suspend()
    }

    private func resumeReading(_ connection: Connection) {
        guard connection.readPaused, let reader = connection.reader else { return }
        connection.readPaused = false
        reader.resume()
        // Requests may already be buffered. Hand them on before the source can report the end of
        // the input, so none are lost.
        dispatchRequests(of: connection)
    }

    /// The client closed its side or shut down writing. It may still be reading, so the replies it
    /// is owed are delivered before the connection is closed.
    private func endInput(of connection: Connection) {
        connection.inputEnded = true
        if let reader = connection.reader {
            connection.reader = nil
            reader.cancel()
        }
        closeIfFinished(connection)
    }

    private func closeIfFinished(_ connection: Connection) {
        if connection.inputEnded, connection.pending.count == 0, connection.outbound.isEmpty {
            disconnect(connection)
        }
    }

    // MARK: Writing

    private func enqueue(_ frame: Data, to connection: Connection) {
        guard !connection.closed else { return }
        let wasBehind = !connection.outbound.isEmpty
        connection.outbound.append(frame)
        if wasBehind, connection.outbound.byteCount > configuration.maxOutboundBufferSize {
            disconnect(connection)
            return
        }
        // While the writer is armed the socket is full, and the source will continue the write.
        if !connection.writeArmed { flush(connection) }
    }

    private func writable(_ connection: Connection) {
        guard !connection.closed else { return }
        flush(connection)
    }

    private func flush(_ connection: Connection) {
        switch connection.outbound.flush(to: connection.descriptor) {
        case .drained:
            if connection.writeArmed, let writer = connection.writer {
                connection.writeArmed = false
                writer.suspend()
            }
            closeIfFinished(connection)
        case .wouldBlock:
            if !connection.writeArmed, let writer = connection.writer {
                connection.writeArmed = true
                writer.resume()
            }
        case .failed:
            disconnect(connection)
        }
    }

    // MARK: Closing

    private func disconnect(_ connection: Connection) {
        guard !connection.closed else { return }
        connection.closed = true
        connections.removeValue(forKey: connection.id)
        if !connection.subscriptions.isEmpty { recountSubscribers() }
        connection.outbound.removeAll()
        connection.pending.removeAll()
        // A source that is suspended, or was never activated, has to be resumed for its cancel
        // handler to run.
        if let reader = connection.reader {
            connection.reader = nil
            reader.cancel()
            if connection.readPaused { reader.resume() }
        }
        if let writer = connection.writer {
            connection.writer = nil
            writer.cancel()
            if !connection.writeArmed { writer.resume() }
        }
        guard let onDisconnect, let handlerQueue else { return }
        let connectionID = connection.id
        handlerQueue.async { [stopFlag] in
            guard !stopFlag.isSet else { return }
            onDisconnect(connectionID)
        }
    }
}

// MARK: - Per-client state

/// What a request turned into.
private enum Outcome {
    /// A complete frame to send.
    case reply(Data)
    /// The handler let go of the request without answering.
    case nothing
    case subscribed(Set<IPCEventType>)
    case subscriptionRejected
}

private final class Connection {
    let id: UInt64
    let descriptor: Int32
    var decoder: IPCDecoder
    var reader: DispatchSourceRead?
    var writer: DispatchSourceWrite?
    /// How many of the two sources have not finished cancelling yet.
    var watchers = 0
    /// The reader is suspended because the client has too many unanswered requests.
    var readPaused = false
    /// The writer is active because the socket would not take everything.
    var writeArmed = false
    var inputEnded = false
    var closed = false
    var subscriptions: Set<IPCEventType> = []
    var firstTickSent = false
    var pending = PendingReplies()
    var outbound = OutboundQueue()

    init(id: UInt64, descriptor: Int32, maxPayloadSize: Int) {
        self.id = id
        self.descriptor = descriptor
        self.decoder = IPCDecoder(maxPayloadSize: maxPayloadSize)
    }
}

/// The requests of one client that have not been answered on the wire yet, oldest first.
private struct PendingReplies {
    /// Nil while the request is still being handled.
    private var slots: [Outcome?] = []
    /// The number of the request at the head.
    private var head: UInt64 = 0

    var count: Int { slots.count }

    /// Adds a request and returns its number.
    mutating func open() -> UInt64 {
        slots.append(nil)
        return head + UInt64(slots.count - 1)
    }

    mutating func fill(_ slot: UInt64, with outcome: Outcome) {
        guard slot >= head, slot - head < UInt64(slots.count) else { return }
        let index = Int(slot - head)
        if slots[index] == nil { slots[index] = outcome }
    }

    /// Removes and returns the oldest request's outcome, if it has one.
    mutating func popCompleted() -> Outcome? {
        guard let first = slots.first, let outcome = first else { return nil }
        slots.removeFirst()
        head += 1
        return outcome
    }

    mutating func removeAll() {
        head += UInt64(slots.count)
        slots.removeAll()
    }
}

/// Bytes waiting to be written to one client.
private struct OutboundQueue {
    enum WriteResult {
        case drained
        case wouldBlock
        case failed
    }

    private var frames: [Data] = []
    /// The first frame not fully written, and how much of it has been.
    private var index = 0
    private var offset = 0
    private(set) var byteCount = 0

    var isEmpty: Bool { byteCount == 0 }

    mutating func append(_ frame: Data) {
        guard !frame.isEmpty else { return }
        frames.append(frame)
        byteCount += frame.count
    }

    mutating func removeAll() {
        frames.removeAll()
        index = 0
        offset = 0
        byteCount = 0
    }

    /// Writes until everything is sent or the socket stops accepting bytes.
    mutating func flush(to descriptor: Int32) -> WriteResult {
        while index < frames.count {
            let start = offset
            let sent = frames[index].withUnsafeBytes { bytes in
                send(descriptor, bytes.baseAddress! + start, bytes.count - start, 0)
            }
            if sent < 0 {
                let code = errno
                if code == EINTR { continue }
                return Posix.isWouldBlock(code) ? .wouldBlock : .failed
            }
            if sent == 0 { return .wouldBlock }
            offset += sent
            byteCount -= sent
            if offset == frames[index].count {
                // Let go of the bytes now. A client that never quite catches up must not keep
                // everything it was ever sent alive.
                frames[index] = Data()
                index += 1
                offset = 0
                if index >= 64, index * 2 >= frames.count {
                    frames.removeFirst(index)
                    index = 0
                }
            }
        }
        frames.removeAll(keepingCapacity: frames.capacity <= 64)
        index = 0
        return .drained
    }
}

// MARK: - Replies

/// Carries one request's reply back to the server queue: the first call wins, and a token that is
/// released unused reports that there is no reply.
private final class ReplyToken: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    private let completion: (Data?) -> Void

    init(completion: @escaping (Data?) -> Void) {
        self.completion = completion
    }

    deinit {
        finish(nil)
    }

    func reply(_ payload: Data) {
        finish(payload)
    }

    private func finish(_ payload: Data?) {
        lock.lock()
        let first = !used
        used = true
        lock.unlock()
        if first { completion(payload) }
    }
}

/// Lets the handler queue see that the server stopped without waiting for the server queue.
private final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}
