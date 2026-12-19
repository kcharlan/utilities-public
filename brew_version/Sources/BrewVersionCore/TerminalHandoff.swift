import Darwin
import Foundation

public struct TerminalHandoffPending: Codable, Sendable {
    public let createdAt: Date
    public let boot: String
    public init(createdAt: Date, boot: String) { self.createdAt = createdAt; self.boot = boot }
}
public enum TerminalHandoffResolution: Codable, Equatable, Sendable {
    case helper(pid: Int32, seconds: UInt64, micros: UInt64)
    case cancelled
}
private struct TerminalResolutionRecord: Codable {
    let candidate: TerminalHandoffResolution
    let date: Date
    let boot: String
}
/// Hard-link resolution ensures that a helper and the app cannot both win.
public struct TerminalHandoffStore: Sendable {
    private static let byteLimit = 1_048_576
    public let directory: URL
    private let logStore: UpgradeLogStore?
    private let name: String
    // Internal initializer for tests using an already trusted directory.
    init(directory: URL) { self.directory = directory; logStore = nil; name = directory.lastPathComponent }
    public init(logStore: UpgradeLogStore, name: String) {
        self.logStore = logStore; self.name = name; directory = logStore.directory.appendingPathComponent(name)
    }
    private func openDirectory() throws -> Int32 {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { throw POSIXError(.EINVAL) }
        let fd: Int32
        if let logStore {
            guard let parent = try logStore.openDirectory(create: false) else { throw POSIXError(.ENOENT) }
            defer { close(parent) }
            fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        } else { fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), (info.st_mode & 0o777) == 0o700 else { close(fd); throw POSIXError(.EACCES) }
        return fd
    }
    private func write(_ data: Data, name: String, dir: Int32, sync: ((Int32) throws -> Void)? = nil, writeBytes: ((Int32, UnsafeRawPointer, Int) -> Int)? = nil) throws {
        let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard fchmod(fd, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let pointer = bytes.baseAddress!.advanced(by: offset)
                let n = writeBytes?(fd, pointer, bytes.count - offset) ?? Darwin.write(fd, pointer, bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                offset += n
            }
        }
        if let sync { try sync(fd) }
        else if fsync(fd) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    private func read<T: Decodable>(_ type: T.Type, name: String, dir: Int32) throws -> T? {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(), (info.st_mode & 0o777) == 0o600, info.st_size > 0, info.st_size <= Self.byteLimit else { throw POSIXError(.EINVAL) }
        var data = Data(count: Int(info.st_size)), offset = 0
        try data.withUnsafeMutableBytes { bytes in
            while offset < bytes.count {
                let n = Darwin.read(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(.EIO) }
                offset += n
            }
        }
        return try JSONDecoder().decode(type, from: data)
    }
    public func publish(_ pending: TerminalHandoffPending) throws {
        try publish(pending, syncPending: nil)
    }
    func publish(_ pending: TerminalHandoffPending, syncPending: ((Int32) throws -> Void)?, writePending: ((Int32, UnsafeRawPointer, Int) -> Int)? = nil) throws {
        guard !pending.boot.isEmpty, pending.createdAt.timeIntervalSince1970.isFinite else { throw POSIXError(.EINVAL) }
        let fd = try openDirectory(); defer { close(fd) }
        let temporary = ".pending-\(UUID().uuidString)"
        defer { unlinkat(fd, temporary, 0) }
        try write(JSONEncoder().encode(pending), name: temporary, dir: fd, sync: syncPending, writeBytes: writePending)
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard linkat(fd, temporary, fd, "pending.json", 0) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    /// Only a validated regular pending file with invalid contents and no claim
    /// can be retired. A helper revalidates the canonical directory before use.
    func hasUnclaimedMalformedPending() throws -> Bool {
        let fd = try openDirectory(); defer { close(fd) }
        let pendingFD = openat(fd, "pending.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if pendingFD < 0 && errno == ENOENT { return false }
        guard pendingFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(pendingFD) }
        var info = stat()
        guard fstat(pendingFD, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(), (info.st_mode & 0o777) == 0o600,
              info.st_size >= 0, info.st_size <= Self.byteLimit else { throw POSIXError(.EINVAL) }
        let malformed: Bool
        if info.st_size == 0 { malformed = true }
        else {
            do {
                guard let pending = try read(TerminalHandoffPending.self, name: "pending.json", dir: fd) else { return false }
                malformed = pending.boot.isEmpty || !pending.createdAt.timeIntervalSince1970.isFinite
            } catch is DecodingError { malformed = true }
        }
        guard malformed else { return false }
        var claim = stat()
        if fstatat(fd, "resolution.json", &claim, AT_SYMLINK_NOFOLLOW) == 0 {
            return try resolution() == .cancelled
        }
        guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return true
    }
    func cancelMalformedPending() throws -> Bool {
        let fd = try openDirectory(); defer { close(fd) }
        let temporary = ".resolution-\(UUID().uuidString)"
        defer { unlinkat(fd, temporary, 0) }
        let record = TerminalResolutionRecord(candidate: .cancelled, date: Date(), boot: "")
        try write(JSONEncoder().encode(record), name: temporary, dir: fd)
        if linkat(fd, temporary, fd, "resolution.json", 0) == 0 { return true }
        if errno == EEXIST { return try resolution() == .cancelled }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    public func isCurrent(at date: Date = Date(), boot: String) throws -> Bool {
        let fd = try openDirectory(); defer { close(fd) }
        guard let pending = try read(TerminalHandoffPending.self, name: "pending.json", dir: fd),
              !pending.boot.isEmpty, pending.createdAt.timeIntervalSince1970.isFinite else { throw POSIXError(.EINVAL) }
        return date.timeIntervalSince1970.isFinite && boot == pending.boot && date >= pending.createdAt && date.timeIntervalSince(pending.createdAt) <= 60
    }
    public func resolution() throws -> TerminalHandoffResolution? {
        let fd = try openDirectory(); defer { close(fd) }
        guard let record = try read(TerminalResolutionRecord.self, name: "resolution.json", dir: fd) else { return nil }
        guard record.date.timeIntervalSince1970.isFinite else { throw POSIXError(.EINVAL) }
        let value = record.candidate
        if case .helper(let pid, let seconds, let micros) = value {
            guard let pending = try read(TerminalHandoffPending.self, name: "pending.json", dir: fd),
                  pid > 0, seconds != 0 || micros != 0, micros < 1_000_000,
                  record.boot == pending.boot, record.date >= pending.createdAt,
                  record.date.timeIntervalSince(pending.createdAt) <= 60 else { throw POSIXError(.EINVAL) }
        }
        return value
    }
    public func hasPending() throws -> Bool {
        let fd = try openDirectory(); defer { close(fd) }
        var info = stat()
        if fstatat(fd, "pending.json", &info, AT_SYMLINK_NOFOLLOW) == 0 { return true }
        if errno == ENOENT { return false }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    public func pendingBoot() throws -> String {
        let fd = try openDirectory(); defer { close(fd) }
        guard let pending = try read(TerminalHandoffPending.self, name: "pending.json", dir: fd), !pending.boot.isEmpty,
              pending.createdAt.timeIntervalSince1970.isFinite else { throw POSIXError(.EINVAL) }
        return pending.boot
    }
    public func resolve(_ candidate: TerminalHandoffResolution, at date: Date, boot: String) throws -> Bool {
        try resolve(candidate, at: date, boot: boot, beforeLink: {})
    }
    func resolve(_ candidate: TerminalHandoffResolution, at date: Date, boot: String, beforeLink: () -> Void) throws -> Bool {
        let fd = try openDirectory(); defer { close(fd) }
        guard let pending = try read(TerminalHandoffPending.self, name: "pending.json", dir: fd), !pending.boot.isEmpty,
              pending.createdAt.timeIntervalSince1970.isFinite, date.timeIntervalSince1970.isFinite else { throw POSIXError(.EINVAL) }
        if case .helper(let pid, let seconds, let micros) = candidate {
            guard pid > 0, (seconds != 0 || micros != 0), micros < 1_000_000, boot == pending.boot,
                  date >= pending.createdAt, date.timeIntervalSince(pending.createdAt) <= 60 else { return false }
        }
        let temporary = ".resolution-\(UUID().uuidString)"
        defer { unlinkat(fd, temporary, 0) }
        try write(JSONEncoder().encode(TerminalResolutionRecord(candidate: candidate, date: date, boot: boot)), name: temporary, dir: fd)
        beforeLink()
        if linkat(fd, temporary, fd, "resolution.json", 0) != 0 {
            if errno == EEXIST { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard let current = try? openDirectory() else { return false }
        defer { close(current) }
        var linked = stat(), active = stat()
        guard fstat(fd, &linked) == 0, fstat(current, &active) == 0,
              linked.st_dev == active.st_dev, linked.st_ino == active.st_ino else { return false }
        guard fsync(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return true
    }
    public func validateActivation(_ candidate: TerminalHandoffResolution, at date: Date = Date(), boot: String) throws -> Bool {
        guard case .helper = candidate else { return false }
        return try isCurrent(at: date, boot: boot) && resolution() == candidate
    }
}

public enum TerminalStatusRecord: Codable, Equatable, Sendable {
    case skipped(index: Int)
    case started(index: Int, pid: Int32, seconds: UInt64, micros: UInt64)
    case exited(index: Int, code: Int32, from: Int, to: Int)
    case launchFailed(index: Int, reason: String, from: Int, to: Int)
    case notReleased(index: Int)
    case interrupted(index: Int, code: Int32, from: Int, to: Int)
    case notice(String)
    case completed
    case stopped
    case problem(String)
}

private struct TerminalStatusEnvelope: Codable {
    let record: TerminalStatusRecord
    let session: Int32?
    let group: Int32?
    let evidence: CaskStep?
    init(_ record: TerminalStatusRecord, evidence: CaskStep?) {
        self.evidence = evidence
        self.record = record
        if case .started(_, let pid, _, _) = record { session = pid; group = pid }
        else { session = nil; group = nil }
    }
    var valid: Bool {
        if case .started(_, let pid, _, _) = record { return session == pid && group == pid }
        return session == nil && group == nil
    }
}

extension TerminalHandoffStore {
    private func statusRecords(_ fd: Int32) throws -> (records: [TerminalStatusRecord], evidence: [Int: CaskStep], partial: Bool) {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              (info.st_mode & 0o777) == 0o600, info.st_size >= 0, info.st_size <= Self.byteLimit else { throw POSIXError(.EINVAL) }
        guard lseek(fd, 0, SEEK_SET) >= 0 else { throw POSIXError(.EIO) }
        var bytes = Data(count: Int(info.st_size)), offset = 0
        try bytes.withUnsafeMutableBytes { buffer in
            while offset < buffer.count {
                let n = Darwin.read(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(.EIO) }
                offset += n
            }
        }
        let partial = !bytes.isEmpty && bytes.last != 10
        let lines = bytes.split(separator: 10, omittingEmptySubsequences: false)
        var records: [TerminalStatusRecord] = [], next = 0, active = false, terminal = false
        var evidence: [Int: CaskStep] = [:]
        var manifest: TerminalManifest?
        for line in lines.dropLast() {
            guard !line.isEmpty, !terminal else { throw POSIXError(.EINVAL) }
            let envelope = try JSONDecoder().decode(TerminalStatusEnvelope.self, from: Data(line))
            guard envelope.valid else { throw POSIXError(.EINVAL) }
            let record = envelope.record
            if let step = envelope.evidence {
                if manifest == nil { manifest = try readManifest() }
                guard let contexts = manifest?.contexts, contexts.indices.contains(next), let context = contexts[next],
                      context.accepts(step, skipped: record == .skipped(index: next)) else { throw POSIXError(.EINVAL) }
                switch record {
                case .skipped, .exited, .interrupted: evidence[next] = step
                default: throw POSIXError(.EINVAL)
                }
            }
            switch record {
            case .skipped(let index):
                guard !active, index == next, envelope.evidence != nil else { throw POSIXError(.EINVAL) }
                next += 1
            case .started(let index, let pid, let seconds, let micros):
                guard !active, index == next, pid > 0, (seconds != 0 || micros != 0), micros < 1_000_000 else { throw POSIXError(.EINVAL) }
                active = true
            case .exited(let index, _, let from, let to):
                guard active, index == next, from >= 0, to >= from else { throw POSIXError(.EINVAL) }
                active = false; next += 1
            case .launchFailed(let index, let reason, let from, let to):
                guard active, index == next, !reason.isEmpty, from >= 0, to >= from else { throw POSIXError(.EINVAL) }
                active = false; next += 1
            case .notReleased(let index):
                guard active, index == next else { throw POSIXError(.EINVAL) }
                active = false
            case .interrupted(let index, _, let from, let to):
                guard active, index == next, from >= 0, to >= from else { throw POSIXError(.EINVAL) }
                active = false; next += 1
            case .notice(let message): guard !message.isEmpty else { throw POSIXError(.EINVAL) }
            case .completed:
                guard !active else { throw POSIXError(.EINVAL) }; terminal = true
            case .stopped, .problem:
                terminal = true
            }
            records.append(record)
        }
        return (records, evidence, partial)
    }
    public func status() throws -> [TerminalStatusRecord] { try parsedStatus().records }

    private func parsedStatus() throws -> (records: [TerminalStatusRecord], evidence: [Int: CaskStep], partial: Bool) {
        let dir = try openDirectory(); defer { close(dir) }
        let fd = openat(dir, "status.jsonl", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return ([], [:], false) }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        return try statusRecords(fd)
    }
    public func appendStatus(_ record: TerminalStatusRecord) throws {
        try appendStatus(record, syncSnapshot: nil)
    }
    package func appendStatus(_ record: TerminalStatusRecord, evidence: CaskStep?) throws {
        try appendStatus(record, evidence: evidence, syncSnapshot: nil)
    }
    func appendStatus(_ record: TerminalStatusRecord, evidence: CaskStep? = nil, syncSnapshot: ((Int32) throws -> Void)?) throws {
        let dir = try openDirectory(); defer { close(dir) }
        let fd = openat(dir, "status.jsonl", O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(fd, LOCK_UN) }
        let previous = try statusRecords(fd)
        guard !previous.partial else { throw POSIXError(.EINVAL) }
        // Validate the prospective record with the same parser before committing it.
        let data = try JSONEncoder().encode(TerminalStatusEnvelope(record, evidence: evidence)) + Data([10])
        let scratch = ".status-\(UUID().uuidString)"
        var existing = Data()
        guard lseek(fd, 0, SEEK_SET) >= 0 else { throw POSIXError(.EIO) }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            guard n >= 0 else { throw POSIXError(.EIO) }
            if n == 0 { break }; existing.append(contentsOf: buffer.prefix(n))
        }
        defer { unlinkat(dir, scratch, 0) }
        try write(existing + data, name: scratch, dir: dir, sync: syncSnapshot)
        let check = openat(dir, scratch, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard check >= 0 else { throw POSIXError(.EIO) }
        defer { close(check) }
        _ = try statusRecords(check)
        // Publish only the validated and fully synced snapshot, so a reader never
        // observes a complete record that is still being written or flushed.
        guard renameat(dir, scratch, dir, "status.jsonl") == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // The synced file's rename is the publication point. Recovery is
        // same-boot; old-boot handoffs are expired rather than resumed.
    }
}

extension UpgradeLogStore {
    public func terminalHandoffs() throws -> [TerminalHandoffStore] {
        guard let parent = try openDirectory(create: false) else { return [] }
        defer { close(parent) }
        let copy = dup(parent)
        guard copy >= 0, let stream = fdopendir(copy) else { if copy >= 0 { close(copy) }; throw POSIXError(.EIO) }
        defer { closedir(stream) }
        var result: [TerminalHandoffStore] = [], retired: [TerminalHandoffStore] = []
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) } }
            if name.hasPrefix("handoff-"), UUID(uuidString: String(name.dropFirst(8))) != nil {
                var info = stat()
                guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw POSIXError(.EIO) }
                result.append(TerminalHandoffStore(logStore: self, name: name))
            } else if name.hasPrefix(".retired-"), UUID(uuidString: String(name.dropFirst(9))) != nil {
                retired.append(TerminalHandoffStore(logStore: self, name: name))
            }
            errno = 0
        }
        guard errno == 0 else { throw POSIXError(.EIO) }
        for store in retired { try? store.remove() }
        return result.sorted { $0.directory.lastPathComponent < $1.directory.lastPathComponent }
    }
    public func createTerminalHandoff() throws -> TerminalHandoffStore {
        try createTerminalHandoff(openNew: { parent, name in openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) }, setMode: { fchmod($0, 0o700) })
    }
    func createTerminalHandoff(openNew: (Int32, String) -> Int32, setMode: (Int32) -> Int32) throws -> TerminalHandoffStore {
        guard let parent = try openDirectory(create: true) else { throw POSIXError(.ENOENT) }
        defer { close(parent) }
        let name = "handoff-" + UUID().uuidString
        guard mkdirat(parent, name, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var created = true
        defer { if created { unlinkat(parent, name, AT_REMOVEDIR) } }
        let fd = openNew(parent, name)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard setMode(fd) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard fsync(parent) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        created = false
        return TerminalHandoffStore(logStore: self, name: name)
    }
}

extension TerminalHandoffStore {
    public func remove() throws {
        try remove(beforeRetire: {})
    }
    func remove(beforeRetire: () -> Void) throws {
        let isRetired = name.hasPrefix(".retired-")
        let prefix = isRetired ? ".retired-" : "handoff-"
        guard let logStore, name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
              let parent = try logStore.openDirectory(create: false) else { throw POSIXError(.EINVAL) }
        defer { close(parent) }
        let fd = try openDirectory(); defer { close(fd) }
        let duplicate = dup(fd)
        guard duplicate >= 0, let stream = fdopendir(duplicate) else { if duplicate >= 0 { close(duplicate) }; throw POSIXError(.EIO) }
        var names: [String] = []
        errno = 0
        while let entry = readdir(stream) {
            let value = withUnsafePointer(to: &entry.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) } }
            if value != "." && value != ".." { names.append(value) }
            errno = 0
        }
        let failure = errno; closedir(stream)
        guard failure == 0 else { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
        let known = Set(["pending.json", "resolution.json", "status.jsonl", "manifest.json", "run.command", "window-result"])
        func knownScratch(_ name: String) -> Bool {
            for prefix in [".pending-", ".resolution-", ".status-"] where name.hasPrefix(prefix) {
                return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
            }
            return false
        }
        guard names.allSatisfy({ known.contains($0) || knownScratch($0) }) else { throw POSIXError(.ENOTEMPTY) }
        beforeRetire()
        var opened = stat(), current = stat()
        guard fstat(fd, &opened) == 0, fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              opened.st_dev == current.st_dev, opened.st_ino == current.st_ino else { throw POSIXError(.ESTALE) }
        let retired = isRetired ? name : ".retired-" + UUID().uuidString
        if !isRetired {
            guard renameatx_np(parent, name, parent, retired, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        do {
            for file in names {
                if unlinkat(fd, file, 0) != 0 && errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            guard unlinkat(parent, retired, AT_REMOVEDIR) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard fsync(parent) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            // Once renamed, this is cleanup of retired scratch, not active work.
            if isRetired { throw error }
        }
    }
}

/// Only the version, timestamp and filename identify the admitted caskfile.
/// Compare them to the reader's verified result. Never open a supplied path.
package struct TerminalCaskContext: Codable, Equatable, Sendable {
    let name: PackageName
    let managed: String
    let timestamp: String
    let filename: String
    let app: String
    let targetVersion: String

    init?(binding: CaskBinding, target: UpgradeTarget) {
        guard let version = target.baseline.managedVersion, let file = target.caskfile else { return nil }
        name = target.id.name
        managed = version
        timestamp = file.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        filename = file.lastPathComponent
        app = binding.app
        targetVersion = binding.listing.version
        guard valid, file.path.hasSuffix("/" + relativeIdentity) else { return nil }
    }

    var valid: Bool {
        CaskBinding.concrete(targetVersion) && CaskBinding.validApp(app) &&
            [managed, timestamp, targetVersion].allSatisfy {
                SudoClassifier.plainFileName($0) && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                    $0.rangeOfCharacter(from: .controlCharacters) == nil
            } && ["json", "internal.json", "rb"].contains { filename == "\(name.shortName).\($0)" }
    }

    private var listing: Listing {
        Listing(name: name, kind: .cask, version: targetVersion, autoUpdates: true, appNames: [app])
    }

    private var relativeIdentity: String {
        "Caskroom/\(name.shortName)/.metadata/\(managed)/\(timestamp)/Casks/\(filename)"
    }

    package func sample(root: URL, applications: URL, options: String?, launching: Bool) -> CaskSample {
        guard let prefix = HomebrewPrefix.detectAll(candidates: [root]).first else {
            return CaskSample(managed: .identityUnverified, app: nil, valid: false)
        }
        let reader = InstalledReader(prefixes: [prefix], applicationDirectories: [applications]) {
            TapIndex.scan(prefixes: [prefix]).taps
        }
        let binding = CaskBinding(listing: listing, app: app)
        let sample = binding.sample(prefix: prefix, applications: applications, options: options ?? "",
                                    admission: nil, matchesAdmission: { evidence in
            !launching || (evidence.observation.managedVersion == managed && evidence.caskfile?.path.hasSuffix("/" + relativeIdentity) == true)
        }) { id in
            reader.upgradeObservation(id.name, kind: id.kind, prefix: prefix)
        }
        return options == "" ? sample : CaskSample(managed: sample.managed, app: nil, valid: false)
    }

    var reinstallArguments: [String] { ["reinstall", "--cask", name.rawValue] }

    package func permitsReinstall(_ before: CaskSample) -> Bool {
        guard before.valid, before.managed.managedVersion == managed, let app = before.app else { return false }
        return AppVersion.needsReinstall(short: app.short, managed: managed, listing: listing)
    }

    package func skip(_ before: CaskSample) -> CaskStep? {
        guard before.current(for: listing) else { return nil }
        return CaskStep(listing: listing, before: before, after: nil, skipped: true)
    }

    package func command(_ before: CaskSample, _ after: CaskSample) -> CaskStep {
        CaskStep(listing: listing, before: before, after: after, skipped: false)
    }

    func accepts(_ step: CaskStep, skipped: Bool) -> Bool {
        guard step.listing == listing, step.skipped == skipped,
              !step.before.valid || step.before.managed.managedVersion == managed else { return false }
        for sample in [step.before, step.after].compactMap({ $0 }) {
            guard sample.valid ? sample.managed.managedVersion != nil : sample.app == nil else { return false }
            if sample.app?.validFields == false { return false }
            if let id = sample.identifierOnly {
                guard sample.valid, sample.app == nil, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            }
        }
        return skipped ? step == skip(step.before) : step.after != nil
    }
}

public struct TerminalManifest: Codable, Equatable, Sendable {
    public let executable: String
    public let prefix: String
    public let systemConfig: String
    public let log: String
    public let arguments: [[String]]
    package let contexts: [TerminalCaskContext?]?
    public init(executable: String, prefix: String, systemConfig: String, log: String, arguments: [[String]]) {
        self.init(executable: executable, prefix: prefix, systemConfig: systemConfig, log: log, arguments: arguments, contexts: nil)
    }
    package init(executable: String, prefix: String, systemConfig: String, log: String, arguments: [[String]], contexts: [TerminalCaskContext?]?) {
        self.contexts = contexts
        self.executable = executable; self.prefix = prefix; self.systemConfig = systemConfig; self.log = log; self.arguments = arguments
    }
    fileprivate var valid: Bool {
        guard [executable, prefix, systemConfig, log].allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }) else { return false }
        if arguments.first?.first == "reinstall" {
            guard let contexts, contexts.count == 1, let context = contexts[0], context.valid,
                  context.managed == context.targetVersion else { return false }
            return arguments == [context.reinstallArguments]
        }
        if let contexts {
            guard contexts.count == arguments.count else { return false }
            for (args, context) in zip(arguments, contexts) {
                guard let context else { continue }
                guard context.valid, args == BrewCommandPolicy.upgradeArguments(kind: .cask, name: context.name) else { return false }
            }
        }
        return !arguments.isEmpty && arguments.allSatisfy {
            $0.count == 4 && $0[0] == "upgrade" && $0[1] == "--yes" && ["--formula", "--cask"].contains($0[2]) && !$0[3].isEmpty && !$0[3].utf8.contains(0)
        }
    }
}
extension TerminalHandoffStore {
    public func writeManifest(_ manifest: TerminalManifest) throws {
        guard manifest.valid else { throw POSIXError(.EINVAL) }
        let fd = try openDirectory(); defer { close(fd) }
        var data = try JSONEncoder().encode(manifest)
        if data.count > Self.byteLimit, manifest.contexts != nil {
            data = try JSONEncoder().encode(TerminalManifest(executable: manifest.executable, prefix: manifest.prefix,
                systemConfig: manifest.systemConfig, log: manifest.log, arguments: manifest.arguments))
        }
        guard data.count <= Self.byteLimit else { throw POSIXError(.EFBIG) }
        try write(data, name: "manifest.json", dir: fd)
    }
    public func readManifest() throws -> TerminalManifest {
        let fd = try openDirectory(); defer { close(fd) }
        guard let manifest = try read(TerminalManifest.self, name: "manifest.json", dir: fd), manifest.valid else { throw POSIXError(.EINVAL) }
        return manifest
    }
    // The launcher holds the read end across retirement. Only the app has the final
    // installation results. Recovery, timeout and failed retirement never authorize a close.
    func retireCommand(closeWindow: Bool) throws {
        let dir = try openDirectory()
        defer { close(dir) }
        let fd = openat(dir, "window-result", O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        defer { if fd >= 0 { close(fd) } }
        try remove()
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 0, info.st_size == 0 else { return }
        let result = closeWindow ? "close\n" : "keep\n"
        _ = result.withCString { Darwin.write(fd, $0, result.utf8.count) }
    }

    public func writeCommand(helper: URL) throws -> URL {
        guard helper.path.hasPrefix("/"), !helper.path.utf8.contains(0), !directory.path.utf8.contains(0) else { throw POSIXError(.EINVAL) }
        func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let script = """
        #!/bin/sh
        umask 077
        run=\(quote(directory.path))
        result=keep
        trap 'result=keep; interrupted=1' INT
        interrupted=0
        exec 3< "$run/window-result"
        if \(quote(helper.path)) "$run" 3<&-; then
            tries=0
            while [ "$tries" -lt 150 ]; do
                if IFS= read -r result <&3; then break; fi
                tries=$((tries + 1))
                /bin/sleep 0.1
            done
            if [ "$interrupted" = 0 ] && [ "$result" = close ] && device=$(/usr/bin/tty); then
                marker='Brew Version \(UUID().uuidString)'
                window=$(/usr/bin/osascript - "$device" "$marker" <<'BIND'
        on run argv
            set deviceName to item 1 of argv
            set runTitle to item 2 of argv
            tell application id "com.apple.Terminal"
                repeat with w in windows
                    if (count of tabs of w) is 1 and tty of tab 1 of w is deviceName then
                        set custom title of tab 1 of w to runTitle
                        return id of w
                    end if
                end repeat
            end tell
        end run
        BIND
                ) || exit 0
                [ -n "$window" ] || exit 0
                [ "$interrupted" = 0 ] || exit 1
                # Wait outside the session so Terminal has no live shell to terminate.
                trap '' HUP
                /usr/bin/osascript - "$window" "$marker" 3<&- >/dev/null 2>&1 <<'CLOSE' &
        on run argv
            set windowID to (item 1 of argv) as integer
            set runTitle to item 2 of argv
            repeat 50 times
                delay 0.1
                if application id "com.apple.Terminal" is not running then return
                tell application id "com.apple.Terminal"
                    set w to window id windowID
                    if (count of tabs of w) is not 1 then return
                    if custom title of tab 1 of w is not runTitle then return
                    if (count of processes of tab 1 of w) is 0 then
                        close w
                        return
                    end if
                end tell
            end repeat
        end run
        CLOSE
                exit 0
            fi
        fi
        echo 'Press Return to end this session.'
        IFS= read -r answer
        exit 1

        """
        let dir = try openDirectory(); defer { close(dir) }
        try write(Data(), name: "window-result", dir: dir)
        try write(Data(script.utf8), name: "run.command", dir: dir)
        let fd = openat(dir, "run.command", O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard fchmod(fd, 0o700) == 0, fsync(fd) == 0, fsync(dir) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return directory.appendingPathComponent("run.command")
    }
}

public enum TerminalProcessProbe {
    public static func bootSession() throws -> String {
        var size: size_t = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1, size <= 256 else { throw POSIXError(.EIO) }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { throw POSIXError(.EIO) }
        let value = String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard !value.isEmpty else { throw POSIXError(.EIO) }
        return value
    }
    public static func current() throws -> OwnedBrewRunner.OwnedProcessIdentity {
        let pid = getpid()
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) == MemoryLayout<proc_bsdinfo>.size,
              info.pbi_start_tvsec != 0 || info.pbi_start_tvusec != 0 else { throw POSIXError(.EIO) }
        return .init(pid: pid, seconds: info.pbi_start_tvsec, micros: info.pbi_start_tvusec)
    }
    public static func observe(_ identity: OwnedBrewRunner.OwnedProcessIdentity) -> OwnedBrewRunner.RecordedGroupStatus {
        guard identity.pid > 0, identity.seconds != 0 || identity.micros != 0, identity.micros < 1_000_000 else { return .unresolved }
        var info = proc_bsdinfo()
        let size = proc_pidinfo(identity.pid, PROC_PIDTBSDINFO, 1, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        if size != MemoryLayout<proc_bsdinfo>.size { return errno == ESRCH ? .settled : .unresolved }
        if info.pbi_start_tvsec != identity.seconds || info.pbi_start_tvusec != identity.micros || info.pbi_status == UInt32(SZOMB) { return .settled }
        return .live
    }
}

public enum TerminalHandoffState: Equatable, Sendable { case pending, busy, completed, stopped, cancelled, incomplete, unresolved }
public struct TerminalHandoffSnapshot: Sendable {
    public let state: TerminalHandoffState
    public let records: [TerminalStatusRecord]
    var evidence: [Int: CaskStep] = [:]
}

public struct TerminalRecovery: Sendable {
    public let name: String
    public let logURL: URL?
    public let state: TerminalHandoffState
    public let problem: String?
    public init(name: String, logURL: URL?, state: TerminalHandoffState, problem: String? = nil) {
        self.name = name; self.logURL = logURL; self.state = state; self.problem = problem
    }
}
extension TerminalHandoffStore {
    /// Recovery is observational: it never signals a recorded process.
    public func observe(at date: Date = Date(), boot: String) throws -> TerminalHandoffState {
        try snapshot(at: date, boot: boot).state
    }
    public func snapshot(at date: Date = Date(), boot: String) throws -> TerminalHandoffSnapshot {
        try snapshot(at: date, boot: boot, helperProbe: { TerminalProcessProbe.observe($0) }, groupProbe: { OwnedBrewRunner.observeRecordedGroup(leader: $0) })
    }
    func snapshot(at date: Date, boot: String, helperProbe: (OwnedBrewRunner.OwnedProcessIdentity) throws -> OwnedBrewRunner.RecordedGroupStatus, groupProbe: (OwnedBrewRunner.OwnedProcessIdentity) -> OwnedBrewRunner.RecordedGroupStatus) throws -> TerminalHandoffSnapshot {
        let dir = try openDirectory(); defer { close(dir) }
        guard let pending = try read(TerminalHandoffPending.self, name: "pending.json", dir: dir),
              !pending.boot.isEmpty, pending.createdAt.timeIntervalSince1970.isFinite else { throw POSIXError(.EINVAL) }
        if boot != pending.boot { return TerminalHandoffSnapshot(state: .incomplete, records: []) }
        var winner = try resolution()
        if winner == nil && (date < pending.createdAt || date.timeIntervalSince(pending.createdAt) > 60) {
            _ = try resolve(.cancelled, at: date, boot: boot)
            winner = try resolution()
        }
        guard let winner else { return TerminalHandoffSnapshot(state: .pending, records: []) }
        if case .cancelled = winner { return TerminalHandoffSnapshot(state: .cancelled, records: []) }
        guard case .helper(let pid, let seconds, let micros) = winner else { throw POSIXError(.EINVAL) }
        let helper = OwnedBrewRunner.OwnedProcessIdentity(pid: pid, seconds: seconds, micros: micros)
        let helperState = try helperProbe(helper)
        let parsed = try parsedStatus()
        let records = parsed.records
        func result(_ state: TerminalHandoffState) -> TerminalHandoffSnapshot {
            TerminalHandoffSnapshot(state: state, records: records, evidence: parsed.evidence)
        }
        if !records.isEmpty {
            let count = try readManifest().arguments.count
            var closed = 0
            for record in records {
                switch record {
                case .started(let index, _, _, _): guard index < count else { throw POSIXError(.EINVAL) }
                case .skipped, .exited, .launchFailed, .interrupted: closed += 1
                case .completed: guard closed == count else { throw POSIXError(.EINVAL) }
                default: break
                }
            }
        }
        do {
            switch helperState {
            case .live, .unresolved: return result(.busy)
            case .settled: break
            }
            var active: OwnedBrewRunner.OwnedProcessIdentity?
            for record in records {
                switch record {
                case .started(_, let child, let start, let fraction): active = .init(pid: child, seconds: start, micros: fraction)
                case .exited, .launchFailed, .interrupted, .notReleased: active = nil
                default: break
                }
            }
            if let active {
                switch groupProbe(active) {
                case .live, .unresolved: return result(.busy)
                case .settled: break
                }
            }
        }
        if parsed.partial { return result(.incomplete) }
        switch records.last {
        case .completed: return result(.completed)
        case .stopped: return result(.stopped)
        default: return result(.incomplete)
        }
    }
}
