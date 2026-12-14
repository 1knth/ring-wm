import Foundation

// `exec`: run a shell command and forget it, as i3 does with /bin/sh -c. The child gets ring's socket in
// I3SOCK and RINGSOCK, so `ring msg` and i3 IPC libraries find it, and a PATH that includes Homebrew and
// ring's own directory even when ring was started by launchd with the bare system PATH.

enum Exec {
    static var socketPath = ""

    static func environment(extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        var path = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        let own = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent().path
        for directory in [own, "/opt/homebrew/bin", "/usr/local/bin"] where !path.contains(directory) {
            path.append(directory)
        }
        env["PATH"] = path.joined(separator: ":")
        if !socketPath.isEmpty {
            env["I3SOCK"] = socketPath
            env["RINGSOCK"] = socketPath
        }
        for (key, value) in extra { env[key] = value }
        return env
    }

    /// Starts `command` with /bin/sh -c and returns at once. Its output goes where ring's log goes.
    static func spawn(_ command: String, extra: [String: String] = [:]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = environment(extra: extra)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.standardError
        process.standardError = FileHandle.standardError
        do {
            try process.run()
            Log.debug("exec: \(command) (pid \(process.processIdentifier))")
        } catch {
            Log.error("exec: could not run '\(command)': \(error.localizedDescription)")
        }
    }
}
