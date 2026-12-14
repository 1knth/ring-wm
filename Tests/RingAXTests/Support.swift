import AppKit
import Foundation
import Testing
@testable import RingAX

struct TestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private final class BundleMarker {}

/// Every host this test process started, so the ones a failed or interrupted test did not get to are killed at
/// exit. Hosts also quit on their own when their stdin closes, which happens when this process dies.
final class HostReaper: @unchecked Sendable {
    static let shared = HostReaper()

    private let lock = NSLock()
    private var pids: Set<pid_t> = []
    private var installed = false

    func add(_ pid: pid_t) {
        lock.withLock {
            pids.insert(pid)
            if !installed {
                installed = true
                atexit { HostReaper.shared.killAll() }
            }
        }
    }

    func remove(_ pid: pid_t) {
        lock.withLock { _ = pids.remove(pid) }
    }

    func killAll() {
        for pid in lock.withLock({ pids }) { Darwin.kill(pid, SIGKILL) }
    }
}

/// Lines a host wrote to stdout, as they arrive.
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var partial = Data()
    private var lines: [String] = []

    func append(_ data: Data) {
        lock.withLock {
            partial.append(data)
            while let newline = partial.firstIndex(of: UInt8(ascii: "\n")) {
                lines.append(String(decoding: partial[partial.startIndex..<newline], as: UTF8.self))
                partial = Data(partial[partial.index(after: newline)...])
            }
        }
    }

    func next() -> String? {
        lock.withLock { lines.isEmpty ? nil : lines.removeFirst() }
    }
}

/// A running AXTestHost, driven over its stdin and stdout.
final class TestHost: @unchecked Sendable {
    let pid: pid_t
    let prefix: String
    /// Window ids by key, as the host reported them.
    private(set) var windows: [String: CGWindowID]

    private let process: Process
    private let input: FileHandle
    private let lines: LineBuffer

    private init(process: Process, input: FileHandle, lines: LineBuffer, prefix: String, ready: String) throws {
        self.process = process
        self.input = input
        self.lines = lines
        self.prefix = prefix
        // ready <pid> w1=<id> w2=<id> ...
        let fields = ready.split(separator: " ")
        guard fields.count >= 2, fields[0] == "ready", let pid = pid_t(fields[1]) else {
            throw TestFailure("unexpected first line from host: \(ready)")
        }
        self.pid = pid
        var windows: [String: CGWindowID] = [:]
        for field in fields.dropFirst(2) {
            let pair = field.split(separator: "=")
            if pair.count == 2, let id = CGWindowID(pair[1]) { windows[String(pair[0])] = id }
        }
        self.windows = windows
    }

    static var executable: URL {
        Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("AXTestHost")
    }

    /// Starts a host and waits until its windows are open. `onSpawn` runs as soon as the process exists, while
    /// it is still launching.
    static func launch(
        windows: Int = 1, prefix: String = "RingAX \(UInt32.random(in: 1000...9999))",
        onSpawn: (@MainActor (pid_t) -> Void)? = nil
    ) async throws -> TestHost {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--windows", String(windows), "--prefix", prefix]
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        let lines = LineBuffer()
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                lines.append(data)
            }
        }
        try process.run()
        HostReaper.shared.add(process.processIdentifier)
        do {
            if let onSpawn { await onSpawn(process.processIdentifier) }
            let ready = try await nextLine(from: lines, timeout: 15)
            return try TestHost(process: process, input: stdin.fileHandleForWriting, lines: lines, prefix: prefix, ready: ready)
        } catch {
            Darwin.kill(process.processIdentifier, SIGKILL)
            HostReaper.shared.remove(process.processIdentifier)
            throw error
        }
    }

    private static func nextLine(from lines: LineBuffer, timeout: TimeInterval) async throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let line = lines.next() { return line }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw TestFailure("host did not answer within \(timeout) s")
    }

    /// The next line the host writes.
    func nextLine(timeout: TimeInterval = 5) async throws -> String {
        try await Self.nextLine(from: lines, timeout: timeout)
    }

    /// Sends a command without waiting for the answer.
    func post(_ command: String) {
        input.write(Data((command + "\n").utf8))
    }

    /// Sends a command and returns the host's answer, failing on an `error` answer.
    @discardableResult
    func send(_ command: String, timeout: TimeInterval = 5) async throws -> String {
        post(command)
        let answer = try await nextLine(timeout: timeout)
        if answer.hasPrefix("error") { throw TestFailure("host refused '\(command)': \(answer)") }
        return answer
    }

    /// Opens a window and returns its id.
    func open(_ key: String, fixed: Bool = false) async throws -> CGWindowID {
        let answer = try await send("\(fixed ? "openfixed" : "open") \(key)")
        guard let id = answer.split(separator: " ").last.flatMap({ CGWindowID($0) }) else {
            throw TestFailure("unexpected answer to open: \(answer)")
        }
        windows[key] = id
        return id
    }

    /// The window's frame as AppKit has it, in global top-left coordinates.
    func frame(_ key: String) async throws -> CGRect {
        let fields = try await send("frame \(key)").split(separator: " ").compactMap { Double($0) }
        guard fields.count == 4 else { throw TestFailure("unexpected frame answer") }
        return CGRect(x: fields[0], y: fields[1], width: fields[2], height: fields[3])
    }

    func isVisible(_ key: String) async throws -> Bool {
        try await send("visible \(key)").hasSuffix("true")
    }

    func id(_ key: String) throws -> CGWindowID {
        guard let id = windows[key] else { throw TestFailure("no window \(key)") }
        return id
    }

    var isRunning: Bool { process.isRunning }

    /// Kills the host. Safe to call more than once.
    func kill() {
        Darwin.kill(pid, SIGKILL)
        HostReaper.shared.remove(pid)
        try? input.close()
    }
}

/// Polls `condition` on the main actor until it holds.
@MainActor
func eventually(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else { throw TestFailure("timed out after \(timeout) s waiting for \(what)") }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// Makes a request and waits for its completion.
@MainActor
func result<Value>(
    timeout: TimeInterval = 10, _ request: (@escaping AXApplication.Completion<Value>) -> Void
) async throws -> Result<Value, AXFailure> {
    var outcome: Result<Value, AXFailure>?
    request { outcome = $0 }
    try await eventually("a completion", timeout: timeout) { outcome != nil }
    return outcome!
}

/// Makes a request and returns its value, failing the test on an error.
@MainActor
func value<Value>(
    timeout: TimeInterval = 10, _ request: (@escaping AXApplication.Completion<Value>) -> Void
) async throws -> Value {
    try await result(timeout: timeout, request).get()
}

/// Events delivered by a registry.
@MainActor
final class EventLog {
    private(set) var events: [AXEvent] = []

    func record(_ event: AXEvent) {
        events.append(event)
    }

    func clear() {
        events = []
    }

    /// The first event of `kind` (for `window`, when given) from `pid`, waiting for it if it has not arrived.
    @discardableResult
    func wait(
        for kind: AXEvent.Kind, pid: pid_t, window: CGWindowID? = nil, timeout: TimeInterval = 5
    ) async throws -> AXEvent {
        var found: AXEvent?
        try await eventually("\(kind) from \(pid)\(window.map { " for window \($0)" } ?? "")", timeout: timeout) {
            found = events.first { $0.kind == kind && $0.pid == pid && (window == nil || $0.windowID == window) }
            return found != nil
        }
        return found!
    }

    func contains(_ kind: AXEvent.Kind, pid: pid_t, window: CGWindowID? = nil) -> Bool {
        events.contains { $0.kind == kind && $0.pid == pid && (window == nil || $0.windowID == window) }
    }
}

/// A host, a registry and the host's `AXApplication`, with notifications registered. Call `tearDown()` in a
/// `defer`.
@MainActor
final class Fixture {
    let host: TestHost
    let registry: AXRegistry
    let app: AXApplication
    let log = EventLog()

    init(windows: Int = 1, configuration: AXConfiguration = AXConfiguration()) async throws {
        host = try await TestHost.launch(windows: windows)
        registry = AXRegistry(configuration: configuration)
        app = registry.application(for: host.pid)
        registry.onEvent = { [log] event in log.record(event) }
        do {
            try await log.wait(for: .observingStarted, pid: host.pid, timeout: 10)
        } catch {
            tearDown()
            throw error
        }
    }

    var pid: pid_t { host.pid }

    /// Starts another host and sets it up in the same registry. The caller kills it.
    func addHost(windows: Int = 1) async throws -> (TestHost, AXApplication) {
        let other = try await TestHost.launch(windows: windows)
        let application = registry.application(for: other.pid)
        do {
            try await log.wait(for: .observingStarted, pid: other.pid, timeout: 10)
        } catch {
            other.kill()
            throw error
        }
        return (other, application)
    }

    func id(_ key: String) throws -> CGWindowID {
        try host.id(key)
    }

    func tearDown() {
        registry.stop()
        host.kill()
    }
}

/// Whether two frames agree to within a point, as frames that went through AppKit's backing scale do.
func nearlyEqual(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 1) -> Bool {
    abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
        && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
}

/// A frame inside the primary screen's visible area, in global top-left coordinates, offset by `step`.
@MainActor
func targetFrame(_ step: Int = 0, size: CGSize = CGSize(width: 480, height: 360)) -> CGRect {
    let screen = NSScreen.screens[0]
    let visible = screen.visibleFrame
    let top = screen.frame.maxY - visible.maxY
    let offset = CGFloat(step % 10) * 7
    return CGRect(x: visible.minX + 120 + offset, y: top + 80 + offset, width: size.width, height: size.height)
}

extension Result {
    /// The error, or nil on success.
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

/// A window id no app has.
let unknownWindow: CGWindowID = 0x7fff_fff0
