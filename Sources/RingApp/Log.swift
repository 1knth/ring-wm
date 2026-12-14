import Foundation

// One log, line per event, to standard error. Launched from Finder or as a login item there is no terminal, so
// standard error is pointed at ~/Library/Logs/ring.log first (see `Log.redirectToFileIfDetached`).

enum Log {
    private static let lock = NSLock()
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    static var logURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/ring.log")
    }

    /// Whether `debug` lines are written. Set by `--verbose` or `RING_DEBUG=1`.
    static var verbose = ProcessInfo.processInfo.environment["RING_DEBUG"] == "1"

    static func info(_ message: @autoclosure () -> String) { write("", message()) }
    static func warn(_ message: @autoclosure () -> String) { write("warning: ", message()) }
    static func error(_ message: @autoclosure () -> String) { write("error: ", message()) }
    static func debug(_ message: @autoclosure () -> String) {
        if verbose { write("debug: ", message()) }
    }

    private static func write(_ prefix: String, _ message: String) {
        lock.lock()
        defer { lock.unlock() }
        let line = "\(formatter.string(from: Date())) \(prefix)\(message)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    /// When standard error is not a terminal or a pipe someone reads (the app was opened from Finder or at
    /// login), sends it to the log file, keeping one previous log beside it.
    static func redirectToFileIfDetached() {
        guard isatty(STDERR_FILENO) == 0 else { return }
        var info = stat()
        // A pipe or a regular file means a parent process asked for the output: leave it.
        if fstat(STDERR_FILENO, &info) == 0, (info.st_mode & S_IFMT) == S_IFIFO || (info.st_mode & S_IFMT) == S_IFREG { return }
        let url = logURL
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? manager.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 2_000_000 {
            let old = url.deletingPathExtension().appendingPathExtension("old.log")
            try? manager.removeItem(at: old)
            try? manager.moveItem(at: url, to: old)
        }
        guard let file = fopen(url.path, "a") else { return }
        dup2(fileno(file), STDERR_FILENO)
        dup2(fileno(file), STDOUT_FILENO)
        setvbuf(stderr, nil, _IOLBF, 0)
    }
}
