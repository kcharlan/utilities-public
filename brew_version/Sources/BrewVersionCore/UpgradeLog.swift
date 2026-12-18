import Darwin
import Foundation

/// Private per-run output. Callers keep active URLs protected while pruning.
public struct UpgradeLogStore: Sendable {
    public static let retained = 5
    public let directory: URL
    private let limit: Int
    private let anchor: URL
    private let components: [String]

    /// The directory's parent must already exist and be a trusted anchor.
    public init(directory: URL) {
        self.directory = directory; limit = Self.retained
        anchor = directory.deletingLastPathComponent().resolvingSymlinksInPath(); components = [directory.lastPathComponent]
    }
    public init(home: URL) {
        directory = home.appendingPathComponent("Library/Logs/Brew Version/upgrades"); limit = Self.retained
        anchor = home.resolvingSymlinksInPath(); components = ["Library", "Logs", "Brew Version", "upgrades"]
    }
    init(directory: URL, retained: Int) {
        self.directory = directory; limit = max(0, retained)
        anchor = directory.deletingLastPathComponent().resolvingSymlinksInPath(); components = [directory.lastPathComponent]
    }

    func openDirectory(create: Bool, repairPermissions: Bool = true) throws -> Int32? {
        var fd = open(anchor.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        for component in components {
            var next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 && errno == ENOENT && create {
                if mkdirat(fd, component, 0o700) == 0 || errno == EEXIST {
                    next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
            }
            if next < 0 {
                let failure = errno
                var entry = stat()
                let missing = fstatat(fd, component, &entry, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
                close(fd)
                if missing && !create { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
            }
            close(fd)
            fd = next
        }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(), !repairPermissions || fchmod(fd, 0o700) == 0 else {
            close(fd); throw POSIXError(.EACCES)
        }
        return fd
    }

    private func openLog(_ url: URL, flags: Int32) throws -> Int32 {
        guard let dirfd = try openDirectory(create: false) else { throw POSIXError(.ENOENT) }
        defer { close(dirfd) }
        guard url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == directory.resolvingSymlinksInPath().standardizedFileURL,
              !url.lastPathComponent.isEmpty, url.lastPathComponent != ".", url.lastPathComponent != ".." else { throw POSIXError(.EINVAL) }
        let fd = openat(dirfd, url.lastPathComponent, flags | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return fd
    }

    public func reserve(at date: Date = Date(), protecting: Set<URL> = []) throws -> URL {
        guard let dirfd = try openDirectory(create: true) else { throw POSIXError(.ENOENT) }
        defer { close(dirfd) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stem = "upgrade-" + formatter.string(from: date)
        var suffix = 0
        while true {
            let url = directory.appendingPathComponent(stem + (suffix == 0 ? "" : "-\(suffix)") + ".log")
            let fd = openat(dirfd, url.lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            if fd >= 0 {
                if fchmod(fd, 0o600) != 0 {
                    let error = errno; close(fd)
                    throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
                }
                close(fd)
                try prune(protecting: protecting.union([url]))
                return url
            }
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            suffix += 1
        }
    }

    public func prune(protecting: Set<URL> = []) throws {
        guard let dirfd = try openDirectory(create: false) else { return }
        defer { close(dirfd) }
        let logs = try logEntries(dirfd: dirfd)
        let protectedNames = Set(protecting.filter { $0.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == directory.resolvingSymlinksInPath().standardizedFileURL }.map(\.lastPathComponent))
        for name in logs.dropFirst(limit) where !protectedNames.contains(name) {
            if unlinkat(dirfd, name, 0) != 0 && errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }

    /// Returns newest first without following log symlinks or changing the store.
    public func inventory() throws -> [URL] {
        guard let dirfd = try openDirectory(create: false, repairPermissions: false) else { return [] }
        defer { close(dirfd) }
        return try logEntries(dirfd: dirfd).map { directory.appendingPathComponent($0) }
    }

    private func logEntries(dirfd: Int32) throws -> [String] {
        let regex = try NSRegularExpression(pattern: "^upgrade-([0-9]{8}T[0-9]{6}Z)(?:-([1-9][0-9]*))?\\.log$")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        formatter.isLenient = false
        let copy = dup(dirfd)
        guard copy >= 0, let stream = fdopendir(copy) else { if copy >= 0 { close(copy) }; throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { closedir(stream) }
        var entries: [String] = []
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { entries.append(name) }
            errno = 0
        }
        guard errno == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let logs: [(String, String, Int)] = entries.compactMap { entry in
            let name = entry as NSString
            guard let match = regex.firstMatch(in: name as String, range: NSRange(location: 0, length: name.length)),
                  match.range == NSRange(location: 0, length: name.length) else { return nil }
            var info = stat()
            guard fstatat(dirfd, entry, &info, AT_SYMLINK_NOFOLLOW) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid() else { return nil }
            let number = match.range(at: 2).location == NSNotFound ? 0 : Int(name.substring(with: match.range(at: 2)))
            let timestamp = name.substring(with: match.range(at: 1))
            guard let number, let date = formatter.date(from: timestamp), formatter.string(from: date) == timestamp else { return nil }
            return (entry, timestamp, number)
        }.sorted { $0.1 == $1.1 ? $0.2 > $1.2 : $0.1 > $1.1 }
        return logs.map(\.0)
    }

    public func displayText(at url: URL, limit: Int = 200 * 1024) throws -> String {
        let fd = try openLog(url, flags: O_RDONLY)
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw POSIXError(.EINVAL) }
        let count = max(0, limit)
        let offset = max(0, info.st_size - off_t(count))
        try file.seek(toOffset: UInt64(offset))
        let data = try file.read(upToCount: count) ?? Data()
        return (offset > 0 ? "Earlier output is in the file.\n" : "") + Self.clean(String(decoding: data, as: UTF8.self))
    }

    public func diagnostic(at url: URL, range: Range<Int>) throws -> String {
        guard range.lowerBound >= 0 else { throw POSIXError(.EINVAL) }
        let fd = try openLog(url, flags: O_RDONLY)
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              range.upperBound <= info.st_size else { throw POSIXError(.EINVAL) }
        let start = max(range.lowerBound, range.upperBound - 65_536)
        try file.seek(toOffset: UInt64(start))
        let data = try file.read(upToCount: range.upperBound - start) ?? Data()
        return Self.clean(String(decoding: data, as: UTF8.self))
    }

    public func append(_ data: Data, to url: URL) throws -> Range<Int> {
        let fd = try openLog(url, flags: O_WRONLY | O_APPEND)
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { flock(fd, LOCK_UN) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw POSIXError(.EINVAL) }
        let start = Int(info.st_size)
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                offset += count
            }
        }
        return start..<(start + data.count)
    }

    var synchronize: @Sendable (Int32) throws -> Void = { fd in
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    public func sync(_ url: URL) throws {
        let fd = try openLog(url, flags: O_WRONLY)
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw POSIXError(.EINVAL) }
        try synchronize(fd)
    }

    private static func clean(_ input: String) -> String {
        let scalars = Array(input.unicodeScalars)
        var output = "", line = "", index = 0
        while index < scalars.count {
            let character = scalars[index]
            if character == "\u{1b}" || (0x90...0x9f).contains(character.value) {
                var sequence = character.value
                index += 1
                if character == "\u{1b}", index < scalars.count {
                    sequence = scalars[index].value
                    index += 1
                }
                if sequence == 0x5b || sequence == 0x9b {
                    while index < scalars.count {
                        let value = scalars[index].value; index += 1
                        if (0x40...0x7e).contains(value) { break }
                    }
                } else if [0x5d, 0x50, 0x58, 0x5e, 0x5f, 0x9d, 0x90, 0x98, 0x9e, 0x9f].contains(sequence) {
                    while index < scalars.count {
                        if scalars[index] == "\u{9c}" || ((sequence == 0x5d || sequence == 0x9d) && scalars[index] == "\u{7}") { index += 1; break }
                        if scalars[index] == "\u{1b}", index + 1 < scalars.count, scalars[index + 1] == "\\" { index += 2; break }
                        index += 1
                    }
                } else if character == "\u{1b}" {
                    while (0x20...0x2f).contains(sequence), index < scalars.count { sequence = scalars[index].value; index += 1 }
                }
                continue
            }
            if character == "\r" {
                if index + 1 < scalars.count, scalars[index + 1] == "\n" { output += line + "\n"; line = ""; index += 1 }
                else { line = "" }
            } else if character == "\n" { output += line + "\n"; line = "" }
            else if character == "\u{8}" { if !line.isEmpty { line.removeLast() } }
            else if (character.value >= 0x20 && !(0x7f...0x9f).contains(character.value)) || character == "\t" { line.unicodeScalars.append(character) }
            index += 1
        }
        return output + line
    }
}
