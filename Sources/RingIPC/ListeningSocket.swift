import Foundation

public enum IPCServerError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The path is empty, contains a NUL, or is longer than a socket address allows.
    case invalidPath(path: String, limit: Int)
    /// Another server is listening on the path. Its socket was left alone.
    case addressInUse(path: String)
    /// Something that is not a socket is in the way. It was left alone.
    case notASocket(path: String)
    case system(operation: String, path: String, code: Int32)

    public var description: String {
        switch self {
        case .invalidPath(let path, let limit):
            return "\"\(path)\" is not usable as a socket path (it must be 1 to \(limit) bytes)"
        case .addressInUse(let path):
            return "another server is already listening on \(path)"
        case .notASocket(let path):
            return "\(path) exists and is not a socket"
        case .system(let operation, let path, let code):
            return "\(operation) \(path): \(Posix.describe(code))"
        }
    }
}

/// The bound, listening socket of a server together with the files it owns on disk.
///
/// Two things decide whether a socket file found at the path is stale. A lock file next to it
/// (`<path>.lock`) is held with `flock` for as long as a server lives, which makes two ring servers
/// starting at the same moment safe and still works when a live server is too busy to accept. And a
/// connection attempt finds servers that do not take the lock. The file is only removed when the
/// lock is free and the connection is refused.
struct ListeningSocket {
    let path: String
    let descriptor: Int32
    private let lockPath: String
    /// -1 when the file system cannot lock files.
    private let lockDescriptor: Int32
    private let device: dev_t
    private let inode: ino_t

    init(path: String, backlog: Int32) throws {
        guard Posix.fitsSocketAddress(path) else {
            throw IPCServerError.invalidPath(path: path, limit: Posix.maxSocketPathLength)
        }
        try ListeningSocket.createParentDirectory(of: path)

        let lockPath = path + ".lock"
        let lockDescriptor = try ListeningSocket.acquireLock(at: lockPath, for: path)
        do {
            try ListeningSocket.removeStaleSocket(at: path)
            let bound = try ListeningSocket.bindAndListen(path: path, backlog: backlog)
            self.path = path
            self.descriptor = bound.descriptor
            self.lockPath = lockPath
            self.lockDescriptor = lockDescriptor
            self.device = bound.device
            self.inode = bound.inode
        } catch {
            ListeningSocket.releaseLock(lockDescriptor, at: lockPath)
            throw error
        }
    }

    /// Removes the socket file, unless something else has replaced it since it was bound.
    func unlinkSocketFile() {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_dev == device, info.st_ino == inode else { return }
        unlink(path)
    }

    /// Gives up the claim on the path. Call it last, once the listening descriptor is closed.
    func releaseLock() {
        ListeningSocket.releaseLock(lockDescriptor, at: lockPath)
    }

    // MARK: - Setup

    /// Creates the directories leading to `path` that do not exist yet, each with mode 0700.
    /// Directories that already exist are left as they are.
    private static func createParentDirectory(of path: String) throws {
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty else { return }
        try createDirectory(parent)
    }

    private static func createDirectory(_ directory: String) throws {
        var info = stat()
        if stat(directory, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR else {
                throw IPCServerError.system(operation: "mkdir", path: directory, code: ENOTDIR)
            }
            return
        }
        let parent = (directory as NSString).deletingLastPathComponent
        if !parent.isEmpty, parent != directory { try createDirectory(parent) }
        if mkdir(directory, 0o700) != 0 {
            let code = errno
            // Losing a race to create it is fine.
            guard code == EEXIST else {
                throw IPCServerError.system(operation: "mkdir", path: directory, code: code)
            }
        } else {
            // mkdir applies the umask; make the mode exact.
            chmod(directory, 0o700)
        }
    }

    /// Takes the exclusive lock that marks a live server.
    ///
    /// A server that stops removes its lock file while it still holds the lock, so a lock can be
    /// granted on a file that is no longer at the path. That is detected by comparing the open file
    /// with the one at the path, and the attempt is repeated on the new file.
    private static func acquireLock(at lockPath: String, for path: String) throws -> Int32 {
        for _ in 0 ..< 64 {
            let descriptor = open(lockPath, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else {
                throw IPCServerError.system(operation: "open", path: lockPath, code: errno)
            }
            if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                let code = errno
                close(descriptor)
                if code == EINTR { continue }
                if Posix.isWouldBlock(code) { throw IPCServerError.addressInUse(path: path) }
                if code == ENOTSUP || code == EOPNOTSUPP || code == ENOLCK {
                    // No locking on this file system. The connection attempt still protects live servers.
                    return -1
                }
                throw IPCServerError.system(operation: "flock", path: lockPath, code: code)
            }
            var opened = stat()
            var current = stat()
            if fstat(descriptor, &opened) == 0, lstat(lockPath, &current) == 0,
               opened.st_dev == current.st_dev, opened.st_ino == current.st_ino {
                return descriptor
            }
            close(descriptor)
        }
        throw IPCServerError.system(operation: "flock", path: lockPath, code: EAGAIN)
    }

    private static func releaseLock(_ descriptor: Int32, at lockPath: String) {
        guard descriptor >= 0 else { return }
        var opened = stat()
        var current = stat()
        // Unlink while the lock is still held, so nobody can be granted a lock on the removed file
        // without noticing.
        if fstat(descriptor, &opened) == 0, lstat(lockPath, &current) == 0,
           opened.st_dev == current.st_dev, opened.st_ino == current.st_ino {
            unlink(lockPath)
        }
        close(descriptor)
    }

    /// Clears the path for binding. Throws when a live server or a file that is not a socket is there.
    private static func removeStaleSocket(at path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return }
            throw IPCServerError.system(operation: "lstat", path: path, code: code)
        }
        guard info.st_mode & S_IFMT == S_IFSOCK else {
            throw IPCServerError.notASocket(path: path)
        }

        let descriptor: Int32
        switch Posix.makeStreamSocket() {
        case .success(let made): descriptor = made
        case .failure(let failure):
            throw IPCServerError.system(operation: failure.operation, path: path, code: failure.code)
        }
        defer { close(descriptor) }

        let code = Posix.withUnixAddress(path) { connect(descriptor, $0, $1) == 0 ? 0 : errno }
        switch code {
        case 0, EINPROGRESS, EINTR:
            throw IPCServerError.addressInUse(path: path)
        case ECONNREFUSED:
            if unlink(path) != 0 {
                let code = errno
                guard code == ENOENT else {
                    throw IPCServerError.system(operation: "unlink", path: path, code: code)
                }
            }
        case ENOENT:
            return
        default:
            throw IPCServerError.system(operation: "connect", path: path, code: code)
        }
    }

    private static func bindAndListen(
        path: String,
        backlog: Int32
    ) throws -> (descriptor: Int32, device: dev_t, inode: ino_t) {
        let descriptor: Int32
        switch Posix.makeStreamSocket() {
        case .success(let made): descriptor = made
        case .failure(let failure):
            throw IPCServerError.system(operation: failure.operation, path: path, code: failure.code)
        }

        let bindCode = Posix.withUnixAddress(path) { bind(descriptor, $0, $1) == 0 ? 0 : errno }
        guard bindCode == 0 else {
            close(descriptor)
            if bindCode == EADDRINUSE { throw IPCServerError.addressInUse(path: path) }
            throw IPCServerError.system(operation: "bind", path: path, code: bindCode)
        }

        // The socket refuses connections until `listen`, so the mode is in place before anyone can
        // connect. Remove the file again if any later step fails.
        func fail(_ operation: String) -> IPCServerError {
            let code = errno
            close(descriptor)
            unlink(path)
            return IPCServerError.system(operation: operation, path: path, code: code)
        }
        guard chmod(path, 0o600) == 0 else { throw fail("chmod") }
        var info = stat()
        guard lstat(path, &info) == 0 else { throw fail("lstat") }
        guard listen(descriptor, backlog) == 0 else { throw fail("listen") }
        return (descriptor, info.st_dev, info.st_ino)
    }
}
