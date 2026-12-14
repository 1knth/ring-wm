import Darwin
import RingIPC
import Foundation

// Taking over from a ring that is running, for `ring --replace`: a new build, or the app in place of a copy
// started from a shell. The running ring is asked to step aside. It saves its tree and lets go of the desktop
// without moving a window, as for `restart`; the new one then opens the socket, reads the tree and carries on.

enum Handover {
    /// The signal that asks a running ring to step aside.
    static let signal = SIGUSR1

    /// How long the running ring gets to let go of the socket.
    static let patience: TimeInterval = 5

    /// Asks the ring that serves the socket at `path` to step aside. False when nothing answers there or it
    /// cannot be signalled.
    static func ask(path: String, send: (pid_t, Int32) -> Int32 = { kill($0, $1) }) -> Bool {
        guard let client = try? IPCClient(path: path, connectTimeout: 2, timeout: 2) else { return false }
        defer { client.close() }
        guard let pid = client.serverPID else { return false }
        return send(pid, signal) == 0
    }

    /// Runs `open` until it stops failing because the socket is taken, for at most `patience`. Any other
    /// error, and the last "taken" one, is thrown.
    static func retry(patience: TimeInterval = patience, pause: () -> Void = { usleep(50_000) },
                      now: () -> Date = Date.init, open: () throws -> Void) throws {
        let deadline = now().addingTimeInterval(patience)
        while true {
            do {
                try open()
                return
            } catch IPCServerError.addressInUse where now() < deadline {
                pause()
            }
        }
    }
}
