import Darwin
import Foundation

// Which WindowServer is this? Window numbers and Space ids mean something only to the WindowServer that
// handed them out, and a new one starts at every login. State saved under one session must not be applied in
// another, so saved state carries the session's identity: the WindowServer process and when it started.

enum Session {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var cachedIdentity: String?

    static func identity() -> String? {
        if let cached = lock.withLock({ cachedIdentity }) { return cached }
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&name, UInt32(name.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        size += 16 * MemoryLayout<kinfo_proc>.stride
        var table = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&name, UInt32(name.count), &table, &size, nil, 0) == 0 else { return nil }
        for entry in table.prefix(size / MemoryLayout<kinfo_proc>.stride) {
            let command = withUnsafeBytes(of: entry.kp_proc.p_comm) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            guard command == "WindowServer" else { continue }
            let started = entry.kp_proc.p_starttime
            let found = "\(entry.kp_proc.p_pid)-\(started.tv_sec).\(started.tv_usec)"
            lock.withLock { cachedIdentity = found }
            return found
        }
        return nil
    }

    static func processStart(_ pid: Int32) -> TimeInterval? {
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var process = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, UInt32(name.count), &process, &size, nil, 0) == 0, size > 0 else { return nil }
        let started = process.kp_proc.p_starttime
        return TimeInterval(started.tv_sec) + TimeInterval(started.tv_usec) / 1_000_000
    }

    static func otherRingPID() -> pid_t? {
        let selfPID = getpid()
        let parentPID = getppid()
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var name = [CChar](repeating: 0, count: 64)
        for pid in pids.prefix(Int(max(count, 0))) where pid > 0 && pid != selfPID && pid != parentPID {
            if proc_name(pid, &name, UInt32(name.count)) > 0, String(cString: name) == "ring" {
                return pid
            }
        }
        return nil
    }
}

/// A Codable value kept in a file under Application Support, written atomically.
struct StateFile<Value: Codable> {
    let url: URL

    /// `~/Library/Application Support/ring/<name>`.
    init(name: String, directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ring", isDirectory: true)
        url = base.appendingPathComponent(name)
    }

    func load() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(Value.self, from: data)
        } catch {
            Log.warn("\(url.lastPathComponent) is unreadable and was ignored: \(error.localizedDescription)")
            return nil
        }
    }

    @discardableResult func save(_ value: Value) -> Bool {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
            return true
        } catch {
            Log.warn("could not save \(url.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
