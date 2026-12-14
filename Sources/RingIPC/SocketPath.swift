import Foundation

/// Where the IPC socket conventionally lives.
public enum IPCSocketPath {
    /// The variables a client honours, in order. `I3SOCK` is what i3 itself exports, so tools written
    /// for i3 can be pointed at ring the way they are pointed at i3.
    public static let environmentVariables = ["RINGSOCK", "I3SOCK"]

    /// The longest socket path the system accepts, in UTF-8 bytes.
    public static var maxLength: Int { Posix.maxSocketPathLength }

    /// The path the server listens on: `<TMPDIR>/ring-<uid>/ipc.sock`.
    ///
    /// `TMPDIR` is taken from the environment. When it is unset, the per-user temporary directory the
    /// system assigns is used, so the app and a command-line client agree in either case.
    /// `IPCServer.init(path:)` creates the `ring-<uid>` directory with mode 0700.
    public static func defaultPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        uid: uid_t = getuid()
    ) -> String {
        var directory = temporaryDirectory(environment: environment)
        while directory.count > 1, directory.hasSuffix("/") { directory.removeLast() }
        let prefix = directory == "/" ? "" : directory
        return "\(prefix)/ring-\(uid)/ipc.sock"
    }

    /// The path a client connects to: `$RINGSOCK`, else `$I3SOCK`, else `defaultPath`.
    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        uid: uid_t = getuid()
    ) -> String {
        for name in environmentVariables {
            if let path = environment[name], !path.isEmpty { return path }
        }
        return defaultPath(environment: environment, uid: uid)
    }

    private static func temporaryDirectory(environment: [String: String]) -> String {
        if let directory = environment["TMPDIR"], !directory.isEmpty { return directory }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        if length > 1, length <= buffer.count { return String(cString: buffer) }
        return "/tmp"
    }
}
