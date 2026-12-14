import Foundation

/// Constants and encoding of the i3 IPC wire format.
///
/// Every message is the magic string `i3-ipc`, a 32-bit payload length, a 32-bit message type, both
/// in the host's native byte order (little-endian on every Mac), and then the payload.
public enum IPCFraming {
    public static let magic: [UInt8] = Array("i3-ipc".utf8)
    /// Magic (6 bytes), payload length (4 bytes), message type (4 bytes).
    public static let headerSize = 14
    /// Set in the type of every event the server sends, so clients can tell events from replies.
    public static let eventBit: UInt32 = 0x8000_0000
    public static let defaultMaxPayloadSize = 16 * 1024 * 1024

    /// One complete message, ready to write to a socket.
    public static func encode(type: UInt32, payload: Data = Data()) -> Data {
        precondition(payload.count <= Int(UInt32.max), "an i3 IPC payload cannot exceed 4 GiB")
        var frame = Data(capacity: headerSize + payload.count)
        frame.append(contentsOf: magic)
        withUnsafeBytes(of: UInt32(payload.count)) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: type) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }
}

/// The requests a client can send. A reply carries the type of the request it answers.
public enum IPCMessageType: UInt32, CaseIterable, Sendable {
    case runCommand = 0
    case getWorkspaces = 1
    case subscribe = 2
    case getOutputs = 3
    case getTree = 4
    case getMarks = 5
    case getBarConfig = 6
    case getVersion = 7
    case getBindingModes = 8
    case getConfig = 9
    case sendTick = 10
    case sync = 11
    case getBindingState = 12

    /// The name `i3-msg -t` uses for this type.
    public var name: String {
        switch self {
        case .runCommand: return "command"
        case .getWorkspaces: return "get_workspaces"
        case .subscribe: return "subscribe"
        case .getOutputs: return "get_outputs"
        case .getTree: return "get_tree"
        case .getMarks: return "get_marks"
        case .getBarConfig: return "get_bar_config"
        case .getVersion: return "get_version"
        case .getBindingModes: return "get_binding_modes"
        case .getConfig: return "get_config"
        case .sendTick: return "send_tick"
        case .sync: return "sync"
        case .getBindingState: return "get_binding_state"
        }
    }

    /// Looks a type up by its `i3-msg -t` name, ignoring case. `run_command` is accepted for
    /// `command`, as i3-msg does.
    public init?(name: String) {
        let lowered = name.lowercased()
        if lowered == "run_command" {
            self = .runCommand
            return
        }
        guard let match = IPCMessageType.allCases.first(where: { $0.name == lowered }) else { return nil }
        self = match
    }
}

/// The events a client can subscribe to.
public enum IPCEventType: UInt32, CaseIterable, Sendable {
    case workspace = 0
    case output = 1
    case mode = 2
    case window = 3
    case barconfigUpdate = 4
    case binding = 5
    case shutdown = 6
    case tick = 7

    /// The name used in a SUBSCRIBE payload.
    public var name: String {
        switch self {
        case .workspace: return "workspace"
        case .output: return "output"
        case .mode: return "mode"
        case .window: return "window"
        case .barconfigUpdate: return "barconfig_update"
        case .binding: return "binding"
        case .shutdown: return "shutdown"
        case .tick: return "tick"
        }
    }

    /// Looks an event up by its subscription name. The match is exact, as in i3.
    public init?(name: String) {
        guard let match = IPCEventType.allCases.first(where: { $0.name == name }) else { return nil }
        self = match
    }

    /// The message type this event has on the wire: the event number with the high bit set.
    public var wireType: UInt32 { rawValue | IPCFraming.eventBit }

    /// The event a wire message type stands for, or nil for replies and unknown events.
    public init?(wireType: UInt32) {
        guard wireType & IPCFraming.eventBit != 0 else { return nil }
        self.init(rawValue: wireType & ~IPCFraming.eventBit)
    }
}

/// One decoded message: a request, a reply, or an event.
public struct IPCMessage: Equatable, Sendable {
    /// The raw type from the wire. Types this package has no name for are kept as they arrived.
    public var type: UInt32
    public var payload: Data

    public init(type: UInt32, payload: Data = Data()) {
        self.type = type
        self.payload = payload
    }

    public init(type: IPCMessageType, payload: Data = Data()) {
        self.init(type: type.rawValue, payload: payload)
    }

    public init(event: IPCEventType, payload: Data = Data()) {
        self.init(type: event.wireType, payload: payload)
    }

    public var isEvent: Bool { type & IPCFraming.eventBit != 0 }
    public var messageType: IPCMessageType? { isEvent ? nil : IPCMessageType(rawValue: type) }
    public var eventType: IPCEventType? { IPCEventType(wireType: type) }
    /// The payload as text. Invalid UTF-8 is replaced, never dropped.
    public var text: String { String(decoding: payload, as: UTF8.self) }

    public func encoded() -> Data { IPCFraming.encode(type: type, payload: payload) }
}

public enum IPCFramingError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The stream does not start a message with `i3-ipc`.
    case badMagic
    /// A header announced a payload larger than the decoder accepts.
    case payloadTooLarge(length: Int, limit: Int)

    public var description: String {
        switch self {
        case .badMagic:
            return "message does not start with the i3-ipc magic string"
        case .payloadTooLarge(let length, let limit):
            return "payload of \(length) bytes exceeds the limit of \(limit) bytes"
        }
    }
}

/// Turns a byte stream that arrives in arbitrary chunks into complete messages.
///
/// Feed it whatever a read returned with `append`, then call `next()` until it returns nil. A bad
/// magic string is reported as soon as the first wrong byte arrives, and an oversized payload as
/// soon as its header does, so neither is buffered. After an error the stream has lost its framing
/// and every later call throws the same error.
public struct IPCDecoder: Sendable {
    public let maxPayloadSize: Int

    private var buffer: [UInt8] = []
    private var consumed = 0
    private var failure: IPCFramingError?

    public init(maxPayloadSize: Int = IPCFraming.defaultMaxPayloadSize) {
        precondition(maxPayloadSize >= 0, "maxPayloadSize must not be negative")
        self.maxPayloadSize = min(maxPayloadSize, Int(UInt32.max))
    }

    /// Bytes received that are not yet part of a returned message.
    public var bufferedByteCount: Int { buffer.count - consumed }

    public mutating func append(_ bytes: UnsafeRawBufferPointer) {
        guard failure == nil, !bytes.isEmpty else { return }
        buffer.append(contentsOf: bytes)
    }

    public mutating func append(_ data: Data) {
        data.withUnsafeBytes { append($0) }
    }

    public mutating func append(_ bytes: [UInt8]) {
        bytes.withUnsafeBytes { append($0) }
    }

    /// The next complete message, or nil when more bytes are needed.
    public mutating func next() throws -> IPCMessage? {
        if let failure { throw failure }
        let available = buffer.count - consumed
        let magic = IPCFraming.magic
        for index in 0 ..< min(available, magic.count) where buffer[consumed + index] != magic[index] {
            throw fail(.badMagic)
        }
        guard available >= IPCFraming.headerSize else { return nil }

        let (length, type) = buffer.withUnsafeBytes { bytes in
            (
                bytes.loadUnaligned(fromByteOffset: consumed + magic.count, as: UInt32.self),
                bytes.loadUnaligned(fromByteOffset: consumed + magic.count + 4, as: UInt32.self)
            )
        }
        guard Int(length) <= maxPayloadSize else {
            throw fail(.payloadTooLarge(length: Int(length), limit: maxPayloadSize))
        }
        let total = IPCFraming.headerSize + Int(length)
        guard available >= total else { return nil }

        let start = consumed + IPCFraming.headerSize
        let payload = buffer.withUnsafeBytes { bytes -> Data in
            guard length > 0, let base = bytes.baseAddress else { return Data() }
            return Data(bytes: base + start, count: Int(length))
        }
        consumed += total
        compact()
        return IPCMessage(type: type, payload: payload)
    }

    /// Appends a chunk and returns every message it completes.
    public mutating func decode(_ chunk: Data) throws -> [IPCMessage] {
        append(chunk)
        var messages: [IPCMessage] = []
        while let message = try next() { messages.append(message) }
        return messages
    }

    private mutating func fail(_ error: IPCFramingError) -> IPCFramingError {
        failure = error
        buffer = []
        consumed = 0
        return error
    }

    /// Drops consumed bytes. A partly consumed buffer is only shifted once the consumed part is at
    /// least as large as the rest, so the copying stays linear in the bytes received.
    private mutating func compact() {
        if consumed == buffer.count {
            // Keep a modest allocation for the next message, but give back what one large payload needed.
            buffer.removeAll(keepingCapacity: buffer.capacity <= 256 * 1024)
            consumed = 0
        } else if consumed >= 64 * 1024, consumed >= buffer.count - consumed {
            buffer.removeFirst(consumed)
            consumed = 0
        }
    }
}
