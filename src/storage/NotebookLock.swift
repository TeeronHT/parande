import Foundation

#if canImport(Darwin)
    import Darwin
#else
    import Glibc
#endif

/// One writer for the managed notebook. Keep the lock alive until process exit.
/// This is an advisory process lock, not encryption or a security sandbox.
final class NotebookLock {
    private let descriptor: Int32
    enum Failure: LocalizedError {
        case unsafeLocation, inUse
        case io(Int32)
        var errorDescription: String? {
            switch self {
            case .unsafeLocation:
                return
                    "The notebook location is not a private, user-owned directory or contains an unsafe notebook path."
            case .inUse: return "Another Parande instance is using the notebook. Close that instance before continuing."
            case .io(let code): return String(cString: strerror(code))
            }
        }
    }
    init(directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
            info.st_uid == getuid()
        else { throw Failure.unsafeLocation }
        let path = directory.appendingPathComponent(".writer.lock").path
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK, mode_t(0o600))
        guard fd >= 0 else { throw Failure.io(errno) }
        do {
            var lockInfo = stat()
            guard fstat(fd, &lockInfo) == 0, lockInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                lockInfo.st_uid == getuid(), lockInfo.st_nlink == 1
            else { throw Failure.unsafeLocation }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                if errno == EWOULDBLOCK || errno == EAGAIN { throw Failure.inUse }
                throw Failure.io(errno)
            }
            // This directory is Parande's private app-data directory, not an opened workspace.
            guard chmod(directory.path, mode_t(0o700)) == 0, fchmod(fd, mode_t(0o600)) == 0 else {
                throw Failure.io(errno)
            }
            for (name, expected) in [(NotebookPaths.root, mode_t(S_IFDIR))] {
                var child = stat()
                if lstat(directory.appendingPathComponent(name).path, &child) == 0 {
                    guard child.st_mode & mode_t(S_IFMT) == expected, child.st_uid == getuid(),
                        expected != mode_t(S_IFREG) || child.st_nlink == 1
                    else { throw Failure.unsafeLocation }
                } else if errno != ENOENT {
                    throw Failure.io(errno)
                }
            }
        } catch {
            _ = close(fd)
            throw error
        }
        descriptor = fd
    }
    deinit { _ = close(descriptor) }
}
