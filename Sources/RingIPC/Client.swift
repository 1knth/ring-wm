import Foundation

public enum IPCClientError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Nothing is listening: the socket does not exist, or it is a leftover that refuses connections.
    case notRunning(path: String)
    /// The connection could not be made for another reason, such as missing permission.
    case connectFailed(path: String, code: Int32)
    /// The server did not connect, take the request, or answer in time.
    case timeout
    /// The server sent something that is not a well-formed message, or a message of the wrong kind.
    case protocolError(String)
    /// The server closed the connection.
    case connectionClosed
    /// The server answered a SUBSCRIBE with `{"success": false}`.
    case subscriptionRejected
    case system(operation: String, code: Int32)

    public var description: String {
        switch self {
        case .notRunning(let path):
            return "ring is not running (nothing is listening on \(path))"
        case .connectFailed(let path, let code):
            return "could not connect to \(path): \(Posix.describe(code))"
        case .timeout:
            return "timed out waiting for ring"
        case .protocolError(let detail):
            return "protocol error: \(detail)"
        case .connectionClosed:
            return "the connection was closed by ring"
        case .subscriptionRejected:
            return "the subscription was rejected"
        case .system(let operation, let code):
            return "\(operation): \(Posix.describe(code))"
        }
    }
}

/// A blocking i3 IPC client, meant for command-line tools.
///
/// One instance is one connection and must be used from one thread at a time. A `timeout` or a
/// `subscriptionRejected` leaves the connection usable, except a timeout halfway through writing a
/// message; every other error closes it.
public final class IPCClient {
    public let path: String
    /// How long `send`, `receive`, `request` and `subscribe` may take. Nil waits forever.
    public var timeout: TimeInterval?

    private var descriptor: Int32
    private var decoder: IPCDecoder
    private let readBuffer: UnsafeMutableRawBufferPointer
    /// Events that arrived while `request` was waiting for its reply, oldest first.
    private var heldEvents: [IPCMessage] = []
    /// Replies still on their way for requests that timed out. They are skipped when they arrive.
    private var abandonedReplies = 0

    /// Connects to the server at `path`.
    ///
    /// - Parameters:
    ///   - connectTimeout: How long connecting may take. Nil waits forever.
    ///   - timeout: The initial value of `timeout`.
    ///   - maxPayloadSize: The largest message accepted from the server.
    public init(
        path: String,
        connectTimeout: TimeInterval? = 5,
        timeout: TimeInterval? = nil,
        maxPayloadSize: Int = IPCFraming.defaultMaxPayloadSize
    ) throws {
        self.descriptor = try IPCClient.open(path: path, deadline: Deadline(timeout: connectTimeout))
        self.path = path
        self.timeout = timeout
        self.decoder = IPCDecoder(maxPayloadSize: maxPayloadSize)
        self.readBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * 1024, alignment: 16)
    }

    deinit {
        close()
        readBuffer.deallocate()
    }

    public var isConnected: Bool { descriptor >= 0 }

    /// The process that serves this connection, nil when the connection is closed or the system will not say.
    public var serverPID: pid_t? {
        guard descriptor >= 0 else { return nil }
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return nil }
        return pid
    }

    /// Closes the connection. Later calls throw `connectionClosed`.
    public func close() {
        guard descriptor >= 0 else { return }
        Darwin.close(descriptor)
        descriptor = -1
    }

    // MARK: - Messages

    /// Writes one message.
    public func send(type: UInt32, payload: Data = Data()) throws {
        guard descriptor >= 0 else { throw IPCClientError.connectionClosed }
        let frame = IPCFraming.encode(type: type, payload: payload)
        let deadline = Deadline(timeout: timeout)
        var offset = 0
        while offset < frame.count {
            let start = offset
            let (sent, code) = frame.withUnsafeBytes { bytes -> (Int, Int32) in
                let sent = Darwin.send(descriptor, bytes.baseAddress! + start, bytes.count - start, 0)
                return (sent, sent < 0 ? errno : 0)
            }
            if sent > 0 {
                offset += sent
            } else if sent < 0, code == EINTR {
                continue
            } else if sent == 0 || Posix.isWouldBlock(code) {
                do {
                    try IPCClient.wait(descriptor, for: POLLOUT, until: deadline)
                } catch {
                    // Half a message is on the wire. Nothing sensible can follow it.
                    if offset > 0 { close() }
                    throw error
                }
            } else {
                close()
                throw IPCClient.isDisconnect(code)
                    ? IPCClientError.connectionClosed
                    : IPCClientError.system(operation: "send", code: code)
            }
        }
    }

    /// Reads the next message, whether it is a reply or an event, within `timeout`.
    public func receive() throws -> IPCMessage {
        try receive(timeout: timeout)
    }

    /// Reads the next message, whether it is a reply or an event. Events that an earlier `request`
    /// put aside are returned first, since they arrived first. Late replies to requests that timed
    /// out are skipped. Nil waits forever.
    public func receive(timeout: TimeInterval?) throws -> IPCMessage {
        if !heldEvents.isEmpty { return heldEvents.removeFirst() }
        let deadline = Deadline(timeout: timeout)
        while true {
            let message = try readMessage(until: deadline)
            if !message.isEvent, abandonedReplies > 0 {
                abandonedReplies -= 1
                continue
            }
            return message
        }
    }

    /// Sends a request and returns the payload of its reply.
    ///
    /// Events that arrive before the reply are kept for `nextEvent`. If the request times out, its
    /// reply is discarded when it does arrive, so the connection stays usable.
    public func request(type: UInt32, payload: Data = Data()) throws -> Data {
        try send(type: type, payload: payload)
        let deadline = Deadline(timeout: timeout)
        do {
            while true {
                let message = try readMessage(until: deadline)
                if message.isEvent {
                    heldEvents.append(message)
                } else if abandonedReplies > 0 {
                    abandonedReplies -= 1
                } else if message.type == type {
                    return message.payload
                } else {
                    close()
                    throw IPCClientError.protocolError(
                        "received a reply of type \(message.type) but expected \(type)")
                }
            }
        } catch IPCClientError.timeout {
            abandonedReplies += 1
            throw IPCClientError.timeout
        }
    }

    public func send(type: IPCMessageType, payload: Data = Data()) throws {
        try send(type: type.rawValue, payload: payload)
    }

    public func request(type: IPCMessageType, payload: Data = Data()) throws -> Data {
        try request(type: type.rawValue, payload: payload)
    }

    /// Sends a message with a text payload, such as a command.
    public func send(_ type: IPCMessageType, _ payload: String = "") throws {
        try send(type: type.rawValue, payload: Data(payload.utf8))
    }

    /// Sends a request with a text payload, such as a command, and returns the reply as text.
    public func request(_ type: IPCMessageType, _ payload: String = "") throws -> String {
        String(decoding: try request(type: type.rawValue, payload: Data(payload.utf8)), as: UTF8.self)
    }

    // MARK: - Events

    /// Subscribes this connection to events. Throws `subscriptionRejected` if the server says no.
    public func subscribe(events: [IPCEventType]) throws {
        let names = events.map { IPCJSON.quoted($0.name) }.joined(separator: ",")
        let reply = try request(type: IPCMessageType.subscribe.rawValue, payload: Data("[\(names)]".utf8))
        guard IPCJSON.successFlag(reply) == true else { throw IPCClientError.subscriptionRejected }
    }

    /// Waits for the next event, for as long as it takes.
    public func nextEvent() throws -> IPCMessage {
        try nextEvent(timeout: nil)
    }

    /// Waits for the next event. Nil waits forever.
    public func nextEvent(timeout: TimeInterval?) throws -> IPCMessage {
        if !heldEvents.isEmpty { return heldEvents.removeFirst() }
        let deadline = Deadline(timeout: timeout)
        while true {
            let message = try readMessage(until: deadline)
            if message.isEvent { return message }
            if abandonedReplies > 0 {
                abandonedReplies -= 1
                continue
            }
            close()
            throw IPCClientError.protocolError(
                "received a reply of type \(message.type) but expected an event")
        }
    }

    // MARK: - Socket

    private func readMessage(until deadline: Deadline) throws -> IPCMessage {
        while true {
            guard descriptor >= 0 else { throw IPCClientError.connectionClosed }
            do {
                if let message = try decoder.next() { return message }
            } catch {
                close()
                throw IPCClientError.protocolError(String(describing: error))
            }
            let count = Darwin.read(descriptor, readBuffer.baseAddress, readBuffer.count)
            if count > 0 {
                decoder.append(UnsafeRawBufferPointer(rebasing: readBuffer[..<count]))
            } else if count == 0 {
                close()
                throw IPCClientError.connectionClosed
            } else {
                let code = errno
                if code == EINTR { continue }
                if Posix.isWouldBlock(code) {
                    try IPCClient.wait(descriptor, for: POLLIN, until: deadline)
                    continue
                }
                close()
                throw IPCClient.isDisconnect(code)
                    ? IPCClientError.connectionClosed
                    : IPCClientError.system(operation: "read", code: code)
            }
        }
    }

    private static func open(path: String, deadline: Deadline) throws -> Int32 {
        let descriptor: Int32
        switch Posix.makeStreamSocket() {
        case .success(let made): descriptor = made
        case .failure(let failure):
            throw IPCClientError.system(operation: failure.operation, code: failure.code)
        }

        var code = Posix.withUnixAddress(path) { Darwin.connect(descriptor, $0, $1) == 0 ? 0 : errno }
        // A full listen queue makes some systems answer EAGAIN instead of waiting. Try again until
        // the deadline; macOS reports a full queue as ECONNREFUSED, which is final.
        var pause: useconds_t = 1_000
        while code == EAGAIN {
            let remaining = deadline.pollTimeout
            guard remaining != 0 else {
                Darwin.close(descriptor)
                throw IPCClientError.timeout
            }
            usleep(remaining < 0 ? pause : min(pause, useconds_t(min(remaining, 1_000)) * 1_000))
            pause = min(pause * 2, 50_000)
            code = Posix.withUnixAddress(path) { Darwin.connect(descriptor, $0, $1) == 0 ? 0 : errno }
        }
        if code == EINPROGRESS || code == EINTR {
            // The connection is being made in the background. It is done once the socket is
            // writable, and SO_ERROR then says how it went.
            do {
                try wait(descriptor, for: POLLOUT, until: deadline)
            } catch {
                Darwin.close(descriptor)
                throw error
            }
            var pending: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            code = getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &pending, &size) == 0 ? pending : errno
        }
        guard code == 0 else {
            Darwin.close(descriptor)
            if code == ENOENT || code == ECONNREFUSED { throw IPCClientError.notRunning(path: path) }
            throw IPCClientError.connectFailed(path: path, code: code)
        }
        return descriptor
    }

    /// Blocks until the descriptor is ready for `events`, has failed, or the deadline passes. A
    /// failed descriptor counts as ready: the read or write that follows reports what happened.
    private static func wait(_ descriptor: Int32, for events: Int32, until deadline: Deadline) throws {
        while true {
            var entry = pollfd(fd: descriptor, events: Int16(events), revents: 0)
            let ready = poll(&entry, 1, deadline.pollTimeout)
            if ready > 0 { return }
            if ready == 0 { throw IPCClientError.timeout }
            let code = errno
            if code != EINTR { throw IPCClientError.system(operation: "poll", code: code) }
        }
    }

    private static func isDisconnect(_ code: Int32) -> Bool {
        code == EPIPE || code == ECONNRESET || code == ENOTCONN
    }
}
