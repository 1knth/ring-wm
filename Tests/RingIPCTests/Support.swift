import Foundation
import Testing
@testable import RingIPC

/// How long a test waits for something that should happen promptly before it gives up. Only a
/// broken implementation ever waits this long, so it is generous.
let patience: TimeInterval = 15

struct TestFailure: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

/// A fresh directory for one test, with a short path so socket addresses fit.
struct TestDirectory {
    let path: String
    /// The directory's own name, unique to this test, for finding what refers to it.
    let marker: String

    init() throws {
        var base = NSTemporaryDirectory()
        // A socket path must fit in 104 bytes; leave room for the names tests put inside.
        if base.utf8.count > 64 { base = "/tmp/" }
        if !base.hasSuffix("/") { base += "/" }
        var template = Array((base + "dipc-XXXXXX").utf8CString)
        guard let created = mkdtemp(&template) else {
            throw TestFailure("mkdtemp failed: \(String(cString: strerror(errno)))")
        }
        path = String(cString: created)
        marker = (path as NSString).lastPathComponent
    }

    func file(_ name: String) -> String { path + "/" + name }

    func remove() {
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// A value shared between threads.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    var current: Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    @discardableResult
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

/// Waits until `condition` holds, checking often. Returns false if it still does not hold after
/// `patience`, which only happens when something is broken.
func eventually(_ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(patience)
    while Date() < deadline {
        if condition() { return true }
        usleep(1_000)
    }
    return condition()
}

/// Runs `body` on a thread of its own and lets the test wait for its result.
final class Background<Result>: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private let result = Locked<Result?>(nil)

    init(_ body: @escaping @Sendable () -> Result) {
        let thread = Thread { [result, done] in
            let value = body()
            result.withLock { $0 = value }
            done.signal()
        }
        thread.start()
    }

    /// The result, or nil if `body` did not finish within `patience`.
    func wait() -> Result? {
        guard done.wait(timeout: .now() + patience) == .success else { return nil }
        return result.current
    }
}

/// A message header written out by hand, little-endian as on the wire.
func frameHeader(length: UInt32, type: UInt32) -> [UInt8] {
    var bytes = Array("i3-ipc".utf8)
    withUnsafeBytes(of: length.littleEndian) { bytes.append(contentsOf: $0) }
    withUnsafeBytes(of: type.littleEndian) { bytes.append(contentsOf: $0) }
    return bytes
}

extension Data {
    var text: String { String(decoding: self, as: UTF8.self) }
}

extension String {
    var data: Data { Data(utf8) }
}

// MARK: - Servers

/// A server listening in a fresh directory, with a handler set by the test.
final class Harness: @unchecked Sendable {
    let directory: TestDirectory
    let path: String
    let server: IPCServer

    init(
        configuration: IPCServer.Configuration = IPCServer.Configuration(),
        queue: DispatchQueue = DispatchQueue(label: "test.handler"),
        handler: @escaping (UInt32, Data, @escaping IPCServer.Reply) -> Void
    ) throws {
        directory = try TestDirectory()
        path = directory.file("s")
        do {
            server = try IPCServer(path: path, configuration: configuration)
        } catch {
            directory.remove()
            throw error
        }
        server.start(queue: queue) { type, payload, _, reply in handler(type, payload, reply) }
    }

    /// A server whose handler answers every request with its own payload.
    convenience init(configuration: IPCServer.Configuration = IPCServer.Configuration()) throws {
        try self.init(configuration: configuration) { _, payload, reply in reply(payload) }
    }

    func client() throws -> IPCClient {
        try IPCClient(path: path, connectTimeout: patience, timeout: patience)
    }

    func stop() {
        server.stop()
        directory.remove()
    }
}

/// Reply closures a handler kept, to be called when the test decides.
final class HeldReplies: @unchecked Sendable {
    private let held = Locked<[(type: UInt32, payload: Data, reply: IPCServer.Reply)]>([])

    func handler(_ type: UInt32, _ payload: Data, _ reply: @escaping IPCServer.Reply) {
        held.withLock { $0.append((type, payload, reply)) }
    }

    var count: Int { held.current.count }

    func payloads() -> [String] { held.current.map { $0.payload.text } }

    /// Waits until at least `count` requests are held.
    func waitFor(_ count: Int) -> Bool { eventually { self.count >= count } }

    func reply(_ index: Int, with payload: Data) {
        let reply = held.current[index].reply
        reply(payload)
    }

    /// Lets go of every kept closure without calling it.
    func dropAll() { held.withLock { $0.removeAll() } }
}

// MARK: - Raw sockets

/// A plain blocking connection, for sending bytes the real client never would.
final class RawSocket {
    private(set) var descriptor: Int32

    init(path: String) throws {
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw TestFailure("socket: \(errno)") }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let code = Posix.withUnixAddress(path) { connect(descriptor, $0, $1) == 0 ? 0 : errno }
        guard code == 0 else {
            Darwin.close(descriptor)
            throw TestFailure("connect \(path): \(String(cString: strerror(code)))")
        }
    }

    deinit { close() }

    /// Writes everything. Returns false if the connection failed first.
    @discardableResult
    func write(_ data: Data) -> Bool {
        var offset = 0
        while offset < data.count {
            let sent = data.withUnsafeBytes { send(descriptor, $0.baseAddress! + offset, $0.count - offset, 0) }
            if sent < 0 {
                if errno == EINTR { continue }
                return false
            }
            offset += sent
        }
        return true
    }

    @discardableResult
    func write(_ bytes: [UInt8]) -> Bool { write(Data(bytes)) }

    /// Reads exactly `count` bytes, or returns nil on end of input, an error or `patience` passing.
    func read(count: Int) -> Data? {
        var data = Data()
        while data.count < count {
            guard let chunk = readChunk(max: count - data.count), !chunk.isEmpty else { return nil }
            data.append(chunk)
        }
        return data
    }

    /// Reads one framed message, or nil if the connection ends or fails first.
    func readMessage() -> IPCMessage? {
        var decoder = IPCDecoder()
        guard let header = read(count: IPCFraming.headerSize) else { return nil }
        decoder.append(header)
        let length = header.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 6, as: UInt32.self)) }
        if length > 0 {
            guard let payload = read(count: length) else { return nil }
            decoder.append(payload)
        }
        return try? decoder.next()
    }

    /// Reads until the server closes the connection and returns everything read, or nil if the
    /// connection is still open after `patience`.
    func readToEnd() -> Data? {
        var data = Data()
        while true {
            guard let chunk = readChunk(max: 64 * 1024) else { return nil }
            if chunk.isEmpty { return data }
            data.append(chunk)
        }
    }

    /// One read: empty at end of input or when the peer reset the connection, nil on timeout.
    private func readChunk(max: Int) -> Data? {
        var entry = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        let ready = poll(&entry, 1, Int32(patience * 1000))
        guard ready > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: max)
        let count = Darwin.read(descriptor, &buffer, max)
        if count < 0 { return errno == ECONNRESET ? Data() : nil }
        return Data(buffer[..<count])
    }

    func shutdownWrite() {
        shutdown(descriptor, SHUT_WR)
    }

    func close() {
        guard descriptor >= 0 else { return }
        Darwin.close(descriptor)
        descriptor = -1
    }
}

/// A listening socket that is not an `IPCServer`: it serves each connection with `serve` on a
/// thread of its own, or never accepts at all when `serve` is nil.
final class FakeServer: @unchecked Sendable {
    let descriptor: Int32
    private let stopping = Locked(false)
    private let acceptorDone = DispatchSemaphore(value: 0)
    private let serving: Bool

    init(path: String, serve: (@Sendable (Int32) -> Void)? = nil) throws {
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw TestFailure("socket: \(errno)") }
        let fd = descriptor
        let bound = Posix.withUnixAddress(path) { bind(fd, $0, $1) == 0 ? 0 : errno }
        guard bound == 0, listen(fd, 16) == 0 else {
            Darwin.close(fd)
            throw TestFailure("bind/listen \(path): \(String(cString: strerror(bound == 0 ? errno : bound)))")
        }
        serving = serve != nil
        guard let serve else { return }
        Thread { [stopping, acceptorDone] in
            defer { acceptorDone.signal() }
            while !stopping.current {
                var entry = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                guard poll(&entry, 1, 20) > 0 else { continue }
                let client = accept(fd, nil, nil)
                guard client >= 0 else { continue }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                Thread {
                    serve(client)
                    Darwin.close(client)
                }.start()
            }
        }.start()
    }

    /// Stops listening. The socket file stays, as a crashed server's would.
    func close() {
        if serving {
            stopping.withLock { $0 = true }
            acceptorDone.wait()
        }
        Darwin.close(descriptor)
    }

    /// Reads one request from a client of a fake server.
    static func readRequest(_ descriptor: Int32) -> IPCMessage? {
        var decoder = IPCDecoder()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            if let message = try? decoder.next() { return message }
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            guard count > 0 else { return nil }
            decoder.append(Array(buffer[..<count]))
        }
    }

    static func write(_ data: Data, to descriptor: Int32) {
        var offset = 0
        while offset < data.count {
            let sent = data.withUnsafeBytes { send(descriptor, $0.baseAddress! + offset, $0.count - offset, 0) }
            guard sent > 0 else { return }
            offset += sent
        }
    }
}

/// Leaves a socket file at `path` with nothing listening on it, as a crashed server does.
func makeStaleSocket(at path: String) throws {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    defer { close(descriptor) }
    let code = Posix.withUnixAddress(path) { bind(descriptor, $0, $1) == 0 ? 0 : errno }
    guard code == 0 else { throw TestFailure("bind \(path): \(code)") }
}

// MARK: - Descriptors

/// How many of this process's descriptors refer to something whose path contains `marker`: Unix
/// sockets bound or connected to such a path, and files open there.
///
/// Counting by path rather than counting every descriptor keeps the answer exact while other tests
/// open and close descriptors in parallel.
func descriptorCount(matching marker: String) -> Int {
    let pid = getpid()
    let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard needed > 0 else { return -1 }
    let stride = MemoryLayout<proc_fdinfo>.stride
    // Room for descriptors other tests open between the two calls.
    var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 256)
    let filled = list.withUnsafeMutableBytes {
        proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
    }
    guard filled > 0 else { return -1 }

    func string<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { bytes in
            let characters = bytes.prefix { $0 != 0 }
            return String(decoding: characters, as: UTF8.self)
        }
    }

    var matches = 0
    for entry in list.prefix(Int(filled) / stride) {
        switch Int32(entry.proc_fdtype) {
        case PROX_FDTYPE_SOCKET:
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, entry.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
                  info.psi.soi_kind == SOCKINFO_UN
            else { continue }
            let local = string(info.psi.soi_proto.pri_un.unsi_addr.ua_sun.sun_path)
            let peer = string(info.psi.soi_proto.pri_un.unsi_caddr.ua_sun.sun_path)
            if local.contains(marker) || peer.contains(marker) { matches += 1 }
        case PROX_FDTYPE_VNODE:
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, entry.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
            if string(info.pvip.vip_path).contains(marker) { matches += 1 }
        default:
            continue
        }
    }
    return matches
}

func fileExists(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0
}

func mode(of path: String) -> mode_t? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return nil }
    return info.st_mode & 0o7777
}
