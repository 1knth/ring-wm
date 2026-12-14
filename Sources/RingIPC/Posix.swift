import Foundation

/// Thin wrappers over the POSIX calls the server and the client share.
enum Posix {
    /// The longest path `sockaddr_un` can hold, leaving room for the terminating NUL.
    static let maxSocketPathLength = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    static func describe(_ code: Int32) -> String {
        String(cString: strerror(code))
    }

    static func fitsSocketAddress(_ path: String) -> Bool {
        let bytes = path.utf8
        return !bytes.isEmpty && bytes.count <= maxSocketPathLength && !bytes.contains(0)
    }

    /// Runs `body` with the socket address of `path` and returns the error number it reports, where
    /// zero means success. A path that does not fit a socket address is `ENAMETOOLONG`.
    static func withUnixAddress(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        guard fitsSocketAddress(path) else { return ENAMETOOLONG }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    /// Makes a descriptor non-blocking, closes it in child processes, and stops writes to a closed
    /// peer from raising SIGPIPE. Returns the error number of the first step that failed, or zero.
    static func prepareSocket(_ descriptor: Int32) -> Int32 {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags != -1, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != -1 else { return errno }
        guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) != -1 else { return errno }
        var enabled: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, size) == 0 else { return errno }
        return 0
    }

    /// A prepared stream socket, or the error number that stopped it from being made.
    static func makeStreamSocket() -> Result<Int32, PosixFailure> {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return .failure(PosixFailure(operation: "socket", code: errno)) }
        let code = prepareSocket(descriptor)
        guard code == 0 else {
            close(descriptor)
            return .failure(PosixFailure(operation: "fcntl", code: code))
        }
        return .success(descriptor)
    }

    static func isWouldBlock(_ code: Int32) -> Bool {
        code == EAGAIN || code == EWOULDBLOCK
    }
}

struct PosixFailure: Error {
    var operation: String
    var code: Int32
}

/// A point in time an operation must finish by, on a clock that never jumps and keeps counting
/// while the machine sleeps.
struct Deadline {
    /// Nil waits forever.
    private let expiry: UInt64?

    /// A nil timeout never expires. A negative or non-numeric one has already expired.
    init(timeout: TimeInterval?) {
        guard let timeout else {
            expiry = nil
            return
        }
        let now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        guard timeout > 0 else {
            expiry = now
            return
        }
        // Beyond about thirty years the sum would not fit; that is as good as forever.
        expiry = timeout < 1e9 ? now + UInt64(timeout * 1e9) : nil
    }

    /// The timeout argument for `poll`: -1 to wait forever, 0 once the deadline has passed.
    var pollTimeout: Int32 {
        guard let expiry else { return -1 }
        let now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        guard expiry > now else { return 0 }
        let milliseconds = (expiry - now + 999_999) / 1_000_000
        return Int32(min(milliseconds, UInt64(Int32.max)))
    }
}
