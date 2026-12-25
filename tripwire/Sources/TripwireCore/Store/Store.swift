import Foundation
import SQLite3
import Darwin
import CryptoKit

public enum StoreError: Error, Equatable, Sendable, LocalizedError {
    /// A read-only open found no database, or one that was never migrated.
    case notInitialized
    /// The database was written by a newer Tripwire.
    case unsupportedSchemaVersion(Int)
    case sqlite(code: Int32, message: String, context: String)
    case invalidData(String)

    public var errorDescription: String? {
        switch self {
        case .notInitialized: "The Tripwire database hasn't been created yet."
        case .unsupportedSchemaVersion(let version): "The Tripwire database uses schema version \(version), which this copy doesn't understand."
        case .sqlite(let code, let message, let context): "SQLite error \(code) (\(message)) while \(context)"
        case .invalidData(let message): message
        }
    }

    /// True for SQLITE_BUSY and SQLITE_LOCKED: another connection holds the database.
    public var isBusy: Bool {
        if case .sqlite(let code, _, _) = self { return code == SQLITE_BUSY || code == SQLITE_LOCKED }
        return false
    }
}

/// Tripwire's SQLite database (spec section 4), through the system `SQLite3` module.
///
/// One store per thread; the app instance gate provides a single writer.
public final class Store {
    public static var currentSchemaVersion: Int { Schema.currentVersion }
    public enum Mode: Sendable { case readOnly, readWrite, readWriteExisting }
    var writes: Bool { mode != .readOnly }

    // Stage cache replacements alongside nested writes. Only the outer COMMIT publishes them.
    public private(set) var cookieCandidates: [Int64: Set<CookieIdentity>] = [:]
    var pendingCookies: [Int64: Set<CookieIdentity>] = [:]
    public func forgetCookies() { cookieCandidates.removeAll() }

    public let mode: Mode
    public var schemaVersion: Int { (try? userVersion()) ?? 0 }
    let db: OpaquePointer
    private let url: URL
    private let backupStem: String
    private let sync: @Sendable (Int32, Bool) -> Int32
    private var inTransaction = false

    private init(db: OpaquePointer, mode: Mode, url: URL, backupStem: String, sync: @escaping @Sendable (Int32, Bool) -> Int32 = { fd, _ in Darwin.fsync(fd) }) {
        self.db = db
        self.mode = mode
        self.url = url
        self.backupStem = backupStem
        self.sync = sync
    }

    deinit { sqlite3_close_v2(db) }

    /// Opens the database. `.readWrite` creates the directory and file, turns on WAL and foreign
    /// keys, and migrates to the current `user_version` inside `BEGIN IMMEDIATE`, so concurrent first
    /// opens are safe. `.readOnly` never migrates and throws `notInitialized` when
    /// `user_version` is 0.
    public static func open(_ url: URL, mode: Mode, busyTimeout: Duration = .seconds(5)) throws -> Store {
        try open(url, mode: mode, busyTimeout: busyTimeout, sync: { fd, _ in Darwin.fsync(fd) })
    }

    // Inject only the two durability operations for deterministic failure tests.
    static func open(_ url: URL, mode: Mode, busyTimeout: Duration = .seconds(5), sync: @escaping @Sendable (Int32, Bool) -> Int32) throws -> Store {
        let name = url.lastPathComponent.lowercased()
        if mode != .readOnly && (1..<Schema.currentVersion).contains(where: { version in
            let prefix = "tripwire-schema\(version)-backup"
            return name == prefix + ".sqlite" || (name.hasPrefix(prefix + "-db-") && name.hasSuffix(".sqlite"))
        }) {
            throw StoreError.invalidData("Schema backup files cannot be opened for writing")
        }
        let timeoutMilliseconds = Int32(clamping: max(0, busyTimeout.components.seconds) * 1_000
            + busyTimeout.components.attoseconds / 1_000_000_000_000_000)
        for suffix in ["", "-wal", "-shm", "-journal"] { try TripwirePaths.validate(URL(fileURLWithPath: url.path + suffix)) }
        let flags: Int32
        switch mode {
        case .readOnly:
            guard FileManager.default.fileExists(atPath: url.path) else { throw StoreError.notInitialized }
            flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        case .readWriteExisting:
            guard FileManager.default.fileExists(atPath: url.path) else { throw StoreError.notInitialized }
            flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        case .readWrite:
            try TripwirePaths.prepareDirectory(url.deletingLastPathComponent())
            flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        }
        try TripwirePaths.validate(url.deletingLastPathComponent(), directory: true, required: true)
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close_v2(handle)
            throw StoreError.sqlite(code: code, message: message, context: "opening \(url.lastPathComponent)")
        }
        let stem: String
        do {
            let basename = mode == .readOnly ? url.lastPathComponent : try actualBasename(url)
            stem = backupStem(for: basename)
        } catch {
            sqlite3_close_v2(handle)
            throw error
        }
        let store = Store(db: handle, mode: mode, url: url, backupStem: stem, sync: sync)
        sqlite3_busy_timeout(handle, timeoutMilliseconds)

        switch mode {
        case .readOnly:
            let version = try store.userVersion()
            if version == 0 { throw StoreError.notInitialized }
            if version > Schema.currentVersion { throw StoreError.unsupportedSchemaVersion(version) }
        case .readWriteExisting:
            let version = try store.userVersion()
            if version == 0 { throw StoreError.notInitialized }
            if version != Schema.currentVersion { throw StoreError.unsupportedSchemaVersion(version) }
            try store.exec("PRAGMA foreign_keys = ON")
            if try store.hasBackupStaging() { try store.transaction { try store.clearBackupStaging() } }
        case .readWrite:
            let version = try store.userVersion()
            if version > Schema.currentVersion { throw StoreError.unsupportedSchemaVersion(version) }
            try store.exec("PRAGMA foreign_keys = ON")
            // Switching a fresh file to WAL can report busy without consulting the busy handler
            // while another first open does the same, so retry within the timeout.
            let deadline = ContinuousClock.now.advanced(by: busyTimeout)
            try store.retryingWhileBusy(until: deadline) { try store.exec("PRAGMA journal_mode = WAL") }
            try store.migrateIfNeeded()
        }
        return store
    }

    // MARK: Transactions

    /// Runs `body` in one transaction: `BEGIN IMMEDIATE … COMMIT` for a writer, a plain `BEGIN`
    /// (one consistent snapshot) for a read-only connection. A throw rolls back. A nested call
    /// joins the outer transaction.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        if inTransaction { return try body() }
        try exec(writes ? "BEGIN IMMEDIATE" : "BEGIN")
        inTransaction = true
        defer { inTransaction = false; pendingCookies.removeAll() }
        do {
            let result = try body()
            try exec("COMMIT")
            for (id, identities) in pendingCookies {
                cookieCandidates[id] = identities.isEmpty ? nil : identities
            }
            return result
        } catch {
            _ = try? exec("ROLLBACK")
            throw error
        }
    }

    // MARK: Settings

    /// The stored value, or the key's default when it is absent or no longer decodes.
    public func value<V>(_ key: SettingKey<V>) throws -> V {
        guard let stored = try storedJSON(key), let decoded = try? StoreJSON.decode(V.self, from: stored) else { return key.defaultValue }
        return decoded
    }

    /// False when a value is stored for `key` but no longer decodes, so `value` returns the default
    /// in its place. True when it decodes or nothing is stored.
    func storedSettingDecodes<V>(_ key: SettingKey<V>) throws -> Bool {
        guard let stored = try storedJSON(key) else { return true }
        return (try? StoreJSON.decode(V.self, from: stored)) != nil
    }

    private func storedJSON<V>(_ key: SettingKey<V>) throws -> String? {
        try query("SELECT value FROM settings WHERE key = ?", [.text(key.name)]) { $0.text(0) }.first
    }

    public func set<V>(_ key: SettingKey<V>, _ value: V) throws {
        try run(
            "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value",
            [.text(key.name), .text(try StoreJSON.encode(value))])
    }

    // MARK: Migration

    func userVersion() throws -> Int {
        try query("PRAGMA user_version") { $0.int(0) }.first ?? 0
    }

    private func migrateIfNeeded() throws {
        // Fast path: an already-migrated database needs no write lock.
        let observed = try userVersion()
        if observed == Schema.currentVersion {
            if try !hasBackupStaging() { return }
        }
        if observed > Schema.currentVersion { throw StoreError.unsupportedSchemaVersion(observed) }
        try transaction {
            // Re-check under the write lock: another first open may have migrated meanwhile.
            let version = try userVersion()
            if version > Schema.currentVersion { throw StoreError.unsupportedSchemaVersion(version) }
            try clearBackupStaging()
            if version == Schema.currentVersion { return }
            if version > 0 { try backup(version) }
            if version < 1 { for statement in Schema.version1 { try exec(statement) } }
            if version < 2 { for statement in Schema.version2 { try exec(statement) } }
            if version < 3 { for statement in Schema.version3 { try exec(statement) } }
            if version < 4 { for statement in Schema.version4 { try exec(statement) } }
            try exec("PRAGMA user_version = \(Schema.currentVersion)")
        }
    }

    private static func backupStem(for basename: String) -> String {
        if basename == "tripwire.sqlite" { return "" }
        let digest = SHA256.hash(data: Data(basename.utf8))
        return "-db-" + digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func actualBasename(_ url: URL) throws -> String {
        // Avoid opening and closing another database descriptor: closing one can release
        // process-wide SQLite locks held by a different Store on this inode.
        try TripwirePaths.validate(url, required: true)
        guard let name = try url.resourceValues(forKeys: [.nameKey]).name, !name.isEmpty else {
            throw StoreError.invalidData("Couldn't resolve the database filename")
        }
        return name
    }
    private func stem(_ version: Int) -> String { "tripwire-schema\(version)-backup" + backupStem }

    private func backupStaging() throws -> [URL] {
        let prefixes = (1..<Schema.currentVersion).map { stem($0) + ".partial-" }
        return try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { path in
                let name = path.lastPathComponent
                guard let prefix = prefixes.first(where: { name.hasPrefix($0) }) else { return false }
                return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil &&
                    (try? TripwirePaths.validate(path, directory: true, required: true)) != nil
            }
    }

    private func hasBackupStaging() throws -> Bool { try !backupStaging().isEmpty }

    private func clearBackupStaging() throws {
        for path in try backupStaging() {
            // Only remove owner-only real directories; leave all other paths untouched.
            guard (try? TripwirePaths.validate(path, directory: true, required: true)) != nil else { continue }
            try FileManager.default.removeItem(at: path)
        }
    }

    private func backup(_ version: Int) throws {
        let directory = url.deletingLastPathComponent()
        let staging = directory.appending(path: stem(version) + ".partial-" + UUID().uuidString)
        guard mkdir(staging.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { try? FileManager.default.removeItem(at: staging) }
        let copy = staging.appending(path: "copy.sqlite")
        let final = directory.appending(path: stem(version) + ".sqlite")
        let count = try query("SELECT COUNT(*) FROM pages") { $0.int(0) }.first
        do {
            let source = try Self.helperStore(url)
            try source.run("VACUUM INTO ?", [.text(copy.path)])
        }
        guard chmod(copy.path, 0o600) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try TripwirePaths.validate(copy, required: true)
        do {
            let snapshot = try Self.helperStore(copy)
            guard try snapshot.userVersion() == version,
                  try snapshot.query("PRAGMA quick_check", [], { $0.text(0) }) == ["ok"],
                  try snapshot.query("SELECT COUNT(*) FROM pages", [], { $0.int(0) }).first == count
            else { throw StoreError.invalidData("Schema backup verification failed") }
        }
        let fd = Darwin.open(copy.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            try TripwirePaths.validateDescriptor(fd, path: copy)
            guard sync(fd, false) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch { close(fd); throw error }
        close(fd)
        guard rename(copy.path, final.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let dirFD = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(dirFD) }
        guard sync(dirFD, true) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func helperStore(_ url: URL) throws -> Store {
        var handle: OpaquePointer?
        let code = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close_v2(handle)
            throw StoreError.sqlite(code: code, message: message, context: "opening backup helper")
        }
        return Store(db: handle, mode: .readOnly, url: url, backupStem: backupStem(for: url.lastPathComponent))
    }

    private func retryingWhileBusy(until deadline: ContinuousClock.Instant, _ body: () throws -> Void) throws {
        while true {
            do {
                try body()
                return
            } catch let error as StoreError where error.isBusy && ContinuousClock.now < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    // MARK: SQL helpers (module-internal; the Store+ extensions build on these)

    func error(_ context: String) -> StoreError {
        .sqlite(code: sqlite3_errcode(db), message: String(cString: sqlite3_errmsg(db)), context: context)
    }

    /// Runs one or more statements that return no data.
    func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error(Self.summary(of: sql)) }
    }

    /// Prepares `sql` for repeated use inside a loop or batch.
    func prepare(_ sql: String) throws -> Statement {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let handle else {
            sqlite3_finalize(handle)
            throw error(Self.summary(of: sql))
        }
        return Statement(store: self, handle: handle, sql: sql)
    }

    /// Runs one statement and returns the number of rows it changed.
    @discardableResult
    func run(_ sql: String, _ parameters: [SQLValue] = []) throws -> Int {
        try prepare(sql).run(parameters)
    }

    func query<T>(_ sql: String, _ parameters: [SQLValue] = [], _ map: (Row) throws -> T) throws -> [T] {
        try prepare(sql).rows(parameters, map)
    }

    var lastInsertedRowID: Int64 { sqlite3_last_insert_rowid(db) }

    private static func summary(of sql: String) -> String {
        let flat = sql.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > 80 ? String(flat.prefix(80)) + "…" : flat
    }
}

// MARK: - Statements and rows

enum SQLValue {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    static func integer(_ value: Int) -> SQLValue { .int(Int64(value)) }
    static func integer(_ value: Int?) -> SQLValue { value.map { .int(Int64($0)) } ?? .null }
    static func string(_ value: String?) -> SQLValue { value.map { .text($0) } ?? .null }
    static func bool(_ value: Bool) -> SQLValue { .int(value ? 1 : 0) }
    /// Dates are stored as REAL Unix seconds.
    static func date(_ value: Date) -> SQLValue { .double(value.timeIntervalSince1970) }
    static func date(_ value: Date?) -> SQLValue { value.map { .double($0.timeIntervalSince1970) } ?? .null }
}

/// A prepared statement, finalized when released. Used on the thread that owns its `Store`.
final class Statement {
    private let store: Store
    private let handle: OpaquePointer
    private let sql: String

    fileprivate init(store: Store, handle: OpaquePointer, sql: String) {
        self.store = store
        self.handle = handle
        self.sql = sql
    }

    deinit { sqlite3_finalize(handle) }

    /// Binds `parameters`, steps to completion, resets, and returns the rows changed.
    @discardableResult
    func run(_ parameters: [SQLValue] = []) throws -> Int {
        defer { sqlite3_reset(handle) }
        try bind(parameters)
        while true {
            switch sqlite3_step(handle) {
            case SQLITE_ROW: continue
            case SQLITE_DONE: return Int(sqlite3_changes(store.db))
            default: throw store.error(sql)
            }
        }
    }

    func rows<T>(_ parameters: [SQLValue] = [], _ map: (Row) throws -> T) throws -> [T] {
        defer { sqlite3_reset(handle) }
        try bind(parameters)
        var result: [T] = []
        while true {
            switch sqlite3_step(handle) {
            case SQLITE_ROW: result.append(try map(Row(handle: handle)))
            case SQLITE_DONE: return result
            default: throw store.error(sql)
            }
        }
    }

    private func bind(_ parameters: [SQLValue]) throws {
        sqlite3_reset(handle)
        sqlite3_clear_bindings(handle)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in parameters.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch value {
            case .null: code = sqlite3_bind_null(handle, index)
            case .int(let number): code = sqlite3_bind_int64(handle, index, number)
            case .double(let number): code = sqlite3_bind_double(handle, index, number)
            case .text(let string):
                if let length = Int32(exactly: string.utf8.count) {
                    code = string.withCString { sqlite3_bind_text(handle, index, $0, length, transient) }
                } else { code = SQLITE_TOOBIG }
            case .blob(let data):
                // An empty Data has a nil base address, which SQLite would bind as NULL.
                code = data.isEmpty
                    ? sqlite3_bind_zeroblob(handle, index, 0)
                    : data.withUnsafeBytes { sqlite3_bind_blob(handle, index, $0.baseAddress, Int32($0.count), transient) }
            }
            guard code == SQLITE_OK else { throw store.error("binding parameter \(index) of \(sql)") }
        }
    }
}

/// The current row of a statement, read by zero-based column index.
struct Row {
    fileprivate let handle: OpaquePointer

    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(handle, column) == SQLITE_NULL }

    func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(handle, column)) }
    func optionalInt(_ column: Int32) -> Int? { isNull(column) ? nil : int(column) }
    func bool(_ column: Int32) -> Bool { sqlite3_column_int64(handle, column) != 0 }
    func double(_ column: Int32) -> Double { sqlite3_column_double(handle, column) }
    func optionalDouble(_ column: Int32) -> Double? { isNull(column) ? nil : double(column) }
    func date(_ column: Int32) -> Date { Date(timeIntervalSince1970: double(column)) }
    func optionalDate(_ column: Int32) -> Date? { optionalDouble(column).map { Date(timeIntervalSince1970: $0) } }

    func text(_ column: Int32) -> String {
        guard let bytes = sqlite3_column_text(handle, column) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(handle, column))), as: UTF8.self)
    }

    func optionalText(_ column: Int32) -> String? { isNull(column) ? nil : text(column) }

    func blob(_ column: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(handle, column) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(handle, column)))
    }
}

/// JSON for the `*_json` columns and settings: dates as Unix seconds, keys sorted.
enum StoreJSON {
    static func encode<V: Encodable>(_ value: V) throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        do {
            return String(decoding: try encoder.encode(value), as: UTF8.self)
        } catch {
            throw StoreError.invalidData("Couldn't encode \(V.self): \(error.localizedDescription)")
        }
    }

    static func decode<V: Decodable>(_ type: V.Type, from json: String) throws -> V {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(type, from: Data(json.utf8))
    }
}
