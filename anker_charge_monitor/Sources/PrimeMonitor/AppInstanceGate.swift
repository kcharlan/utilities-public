import Foundation
import Darwin

enum AppInstanceGateError: Error, Equatable { case alreadyRunning }

/// Opens the immediate runtime directory without following a final symlink.
enum PrivateDirectory {
    static func open(_ url: URL, owner: (uid_t) -> Bool = { $0 == geteuid() }) throws -> Int32 {
        // Foundation directory URLs carry a trailing slash, which would make
        // O_NOFOLLOW apply after the kernel has already traversed a symlink.
        let path = url.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let absolute = "/" + path
        var fd = Darwin.open(absolute, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT {
            let parentURL = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
            let parentPath = parentURL.path(percentEncoded: false).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let parent = Darwin.open("/" + parentPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard parent >= 0 else { throw posixFailure() }
            defer { close(parent) }
            if mkdirat(parent, url.lastPathComponent, 0o700) != 0 && errno != EEXIST { throw posixFailure() }
            fd = Darwin.open(absolute, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { throw posixFailure() }
        var info = stat()
        guard fstat(fd, &info) == 0 else { let error = posixFailure(); close(fd); throw error }
        guard owner(info.st_uid), (info.st_mode & S_IFMT) == S_IFDIR else { close(fd); throw POSIXError(.EPERM) }
        guard fchmod(fd, 0o700) == 0 else { let error = posixFailure(); close(fd); throw error }
        return fd
    }
}
func posixFailure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

@MainActor final class AppInstanceLease {
    private var relinquish: (@MainActor () -> Void)?
    init(release: @escaping @MainActor () -> Void) { relinquish = release }
    func release() { let action = relinquish; relinquish = nil; action?() }
}
@MainActor enum AppInstanceGate {
    static func acquire(at path: URL, owner: (uid_t) -> Bool = { $0 == geteuid() }) throws -> AppInstanceLease {
        let dir = try PrivateDirectory.open(path.deletingLastPathComponent(), owner: owner)
        defer { close(dir) }
        let fd = openat(dir, path.lastPathComponent, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw posixFailure() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else { close(fd); throw POSIXError(.EPERM) }
        guard fchmod(fd, 0o600) == 0 else { let error = posixFailure(); close(fd); throw error }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno; close(fd)
            if code == EWOULDBLOCK { throw AppInstanceGateError.alreadyRunning }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return AppInstanceLease { _ = flock(fd, LOCK_UN); close(fd) }
    }
}
