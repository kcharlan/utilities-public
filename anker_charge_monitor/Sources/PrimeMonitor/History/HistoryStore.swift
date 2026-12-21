import Darwin
import Foundation
import SQLite3
import PrimeMonitorCore

final class HistoryStore {
    private let database: HistorySQLite
    private let readingCap: Int
    private var pendingInterruptions: [HistoryAction] = []
    private let clock: () -> Date
    private var lastPrune: Date
    private init(_ database: HistorySQLite, readingCap: Int = HistoryPolicy.readingCap, clock: @escaping () -> Date = Date.init) { precondition(readingCap >= PortID.allCases.count); self.database = database; self.readingCap = readingCap; self.clock = clock; self.lastPrune = clock() }
    static func memory(readingCap: Int = HistoryPolicy.readingCap, clock: @escaping () -> Date = Date.init) throws -> HistoryStore {
        let database = try HistorySQLite(path: ":memory:", flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        try initialize(database)
        try database.exec("PRAGMA foreign_keys=ON")
        return HistoryStore(database, readingCap: readingCap, clock: clock)
    }
    private static func initialize(_ database: HistorySQLite) throws {
        try database.transaction {
            try database.exec("""
            PRAGMA application_id=1347242057;
            PRAGMA user_version=1;
            CREATE TABLE devices(id TEXT PRIMARY KEY, name TEXT NOT NULL, name_key TEXT NOT NULL UNIQUE);
            CREATE TABLE sessions(id TEXT PRIMARY KEY, charger TEXT NOT NULL, port TEXT NOT NULL, connection_id TEXT NOT NULL, catalog_key TEXT, label_id TEXT REFERENCES devices(id), assignment_source TEXT NOT NULL DEFAULT 'untouched', assignment_time REAL, started_at REAL NOT NULL, last_sample REAL NOT NULL, ended_at REAL, end_reason TEXT, threshold INTEGER NOT NULL, predecessor TEXT, predecessor_at REAL, predecessor_power INTEGER, predecessor_gap REAL, predecessor_break INTEGER, leading_break INTEGER NOT NULL DEFAULT 0, trailing_break INTEGER NOT NULL DEFAULT 0, reading_count INTEGER NOT NULL DEFAULT 0, retained_count INTEGER NOT NULL DEFAULT 0, interval_gap INTEGER NOT NULL DEFAULT 0, energy REAL NOT NULL DEFAULT 0, closed_stats BLOB, CHECK ((assignment_source IN ('untouched','unassigned') AND label_id IS NULL AND assignment_time IS NULL) OR (assignment_source IN ('automatic','guessed') AND label_id IS NOT NULL AND assignment_time IS NULL) OR (assignment_source='manual' AND label_id IS NOT NULL AND assignment_time IS NOT NULL)));
            CREATE TABLE readings(session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE, at REAL NOT NULL, power INTEGER NOT NULL, gap_limit REAL NOT NULL, after_break INTEGER NOT NULL, PRIMARY KEY(session_id, at));
            CREATE INDEX session_port_start ON sessions(charger,port,started_at);
            CREATE INDEX session_start ON sessions(charger,started_at);
            CREATE INDEX session_device_start ON sessions(charger,label_id,started_at);
            CREATE INDEX session_training ON sessions(charger,catalog_key,assignment_time);
            CREATE INDEX session_closed ON sessions(ended_at);
            """)
        }
    }
    private static func cleanStaging(_ directory: Int32, removeVerified: Bool) throws {
        let copy = dup(directory)
        guard copy >= 0, let stream = fdopendir(copy) else { if copy >= 0 { close(copy) }; throw HistoryStoreError.unavailable }
        defer { closedir(stream) }
        var candidates: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw HistoryStoreError.unavailable }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            guard name.hasPrefix(".history-init-") else { continue }
            let value = String(name.dropFirst(".history-init-".count).dropLast(".tmp".count))
            var info = stat()
            guard name.hasSuffix(".tmp"), UUID(uuidString: value)?.uuidString == value,
                  fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1, info.st_mode & 0o7777 == 0o600 else { throw HistoryStoreError.ambiguousArtifacts }
            candidates.append(name)
        }
        if removeVerified { for candidate in candidates { guard unlinkat(directory, candidate, 0) == 0 else { throw HistoryStoreError.unavailable } } }
    }
    static func open(at url: URL, readingCap: Int = HistoryPolicy.readingCap, clock: @escaping () -> Date = Date.init, databaseOwner: (uid_t) -> Bool = { $0 == geteuid() }, openSQLite: (String) throws -> HistorySQLite = { try HistorySQLite(path: $0, flags: SQLITE_OPEN_READWRITE) }, initializeFile: (URL, Data) throws -> Void = { try PrivateFile.replace($0, with: $1, temporaryPrefix: ".history-init-", exclusive: true, durable: true) }) throws -> HistoryStore {
        let directory = try PrivateDirectory.open(url.deletingLastPathComponent())
        defer { close(directory) }
        let name = url.lastPathComponent
        for suffix in ["-journal", "-wal", "-shm"] {
            var info = stat()
            if fstatat(directory, name + suffix, &info, AT_SYMLINK_NOFOLLOW) == 0 { throw HistoryStoreError.ambiguousArtifacts }
            if errno != ENOENT { throw HistoryStoreError.unavailable }
        }
        var info = stat()
        let present = fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0
        if !present && errno != ENOENT { throw HistoryStoreError.unavailable }
        try cleanStaging(directory, removeVerified: !present)
        if !present {
            let memory = try HistorySQLite(path: ":memory:", flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
            try initialize(memory)
            var length: sqlite3_int64 = 0
            guard let bytes = sqlite3_serialize(memory.db, "main", &length, 0) else { throw HistoryStoreError.unavailable }
            defer { sqlite3_free(bytes) }
            try initializeFile(url, Data(bytes: bytes, count: Int(length)))
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw HistoryStoreError.unavailable }
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, databaseOwner(info.st_uid), info.st_nlink == 1, info.st_mode & 0o7777 == 0o600 else { throw HistoryStoreError.invalidDatabase }
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw HistoryStoreError.unavailable }
        defer { close(fd) }
        var openedInfo = stat()
        guard fstat(fd, &openedInfo) == 0, openedInfo.st_dev == info.st_dev, openedInfo.st_ino == info.st_ino,
              (openedInfo.st_mode & S_IFMT) == S_IFREG, databaseOwner(openedInfo.st_uid), openedInfo.st_nlink == 1,
              openedInfo.st_mode & 0o7777 == 0o600 else { throw HistoryStoreError.invalidDatabase }
        var header = [UInt8](repeating: 0, count: 100)
        guard pread(fd, &header, header.count, 0) == header.count, Array(header[0..<16]) == Array("SQLite format 3\0".utf8), header[18] == 1, header[19] == 1 else { throw HistoryStoreError.invalidDatabase }
        func word(_ offset: Int) -> UInt32 { header[offset..<offset + 4].reduce(0) { ($0 << 8) | UInt32($1) } }
        guard word(68) == 0x504D4849 else { throw HistoryStoreError.invalidDatabase }
        if word(60) > 1 { throw HistoryStoreError.newerVersion }
        guard word(60) == 1 else { throw HistoryStoreError.invalidDatabase }
        let rawPageSize = Int(header[16]) * 256 + Int(header[17])
        let pageSize = rawPageSize == 1 ? 65_536 : rawPageSize
        guard pageSize >= 512, pageSize <= 65_536, pageSize.nonzeroBitCount == 1,
              openedInfo.st_size >= off_t(pageSize), openedInfo.st_size % off_t(pageSize) == 0,
              header[21] == 64, header[22] == 32, header[23] == 32,
              (1...4).contains(word(44)), (1...3).contains(word(56)) else { throw HistoryStoreError.invalidDatabase }
        let db = try openSQLite(url.path(percentEncoded: false))
        try db.exec("PRAGMA foreign_keys=ON")
        var journalMode = ""
        try db.statement("PRAGMA journal_mode=DELETE", []) { row in
            guard let text = sqlite3_column_text(row, 0) else { throw HistoryStoreError.invalidDatabase }
            journalMode = String(cString: text)
        }
        guard journalMode == "delete" else { throw HistoryStoreError.invalidDatabase }
        var applicationID = 0, version = 0, foreignKeys = 0
        try db.statement("PRAGMA application_id", []) { applicationID = Int(sqlite3_column_int64($0, 0)) }
        try db.statement("PRAGMA user_version", []) { version = Int(sqlite3_column_int64($0, 0)) }
        try db.statement("PRAGMA foreign_keys", []) { foreignKeys = Int(sqlite3_column_int64($0, 0)) }
        guard applicationID == 0x504D4849, version == 1, foreignKeys == 1 else { throw HistoryStoreError.invalidDatabase }
        let store = HistoryStore(db, readingCap: readingCap, clock: clock)
        var ids: [UUID] = []
        try db.statement("SELECT id FROM sessions WHERE ended_at IS NULL ORDER BY id", []) { row in
            guard let text = sqlite3_column_text(row, 0), let id = UUID(uuidString: String(cString: text)) else { throw HistoryStoreError.invalidDatabase }
            ids.append(id)
        }
        if !ids.isEmpty { try store.apply(ids.flatMap { [.interrupt($0), .close($0, .monitoringReset)] }, recovering: true) }
        try store.prune(now: clock(), readingCap: readingCap)
        return store
    }
}

extension HistoryStore {
    func readings(session: UUID) throws -> [HistoryReading] {
        var result: [HistoryReading] = []
        try database.statement("SELECT predecessor_at,predecessor_power,predecessor_gap,predecessor_break FROM sessions WHERE id=? AND predecessor_at IS NOT NULL", [.text(session.uuidString)]) { row in
            result.append(HistoryReading(at: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 0)), powerCenti: Int(sqlite3_column_int64(row, 1)), gapLimit: sqlite3_column_double(row, 2), afterBreak: sqlite3_column_int(row, 3) != 0))
        }
        try database.statement("SELECT at,power,gap_limit,after_break FROM readings WHERE session_id=? ORDER BY at", [.text(session.uuidString)]) { row in
            result.append(HistoryReading(at: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 0)), powerCenti: Int(sqlite3_column_int64(row, 1)), gapLimit: sqlite3_column_double(row, 2), afterBreak: sqlite3_column_int(row, 3) != 0))
        }
        return result
    }
    func closedStats(session: UUID) throws -> HistoryStats? {
        var result: HistoryStats?
        try database.statement("SELECT closed_stats FROM sessions WHERE id=? AND closed_stats IS NOT NULL", [.text(session.uuidString)]) { row in
            guard let value = sqlite3_column_text(row, 0), let data = String(cString: value).data(using: .utf8) else { throw HistoryStoreError.invalidDatabase }
            result = try JSONDecoder().decode(HistoryStats.self, from: data)
        }
        return result
    }
    func apply(segmenter: inout HistorySegmenter, event: (inout HistorySegmenter) -> [HistoryAction]) throws {
        var candidate = segmenter
        let actions = event(&candidate)
        if actions.isEmpty && pendingInterruptions.isEmpty { segmenter = candidate; return }
        do {
            try apply(pendingInterruptions + actions)
            pendingInterruptions.removeAll()
            segmenter = candidate
        } catch {
            pendingInterruptions += segmenter.interrupt()
            throw error
        }
    }
    func apply(_ actions: [HistoryAction]) throws {
        try apply(actions, recovering: false)
    }
    private func apply(_ actions: [HistoryAction], recovering: Bool) throws {
        try write(pruneAge: !recovering, enforceCap: true) {
            for action in actions {
                switch action {
                case let .open(id, charger, port, connection, device, threshold, point, predecessor, priorPoint, leading):
                    try database.statement("INSERT INTO sessions(id,charger,port,connection_id,catalog_key,threshold,started_at,last_sample,predecessor,predecessor_at,predecessor_power,predecessor_gap,predecessor_break,leading_break) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)", [.text(id.uuidString), .text(charger), .text(port.rawValue), .text(connection.uuidString), device.map { .text($0.catalogKey) } ?? .null, .integer(threshold), .number((priorPoint?.at ?? point.at).timeIntervalSinceReferenceDate), .number(point.at.timeIntervalSinceReferenceDate), predecessor.map { .text($0.uuidString) } ?? .null, priorPoint.map { .number($0.at.timeIntervalSinceReferenceDate) } ?? .null, priorPoint.map { .integer($0.powerCenti) } ?? .null, priorPoint.map { .number($0.gapLimit) } ?? .null, priorPoint.map { .integer($0.afterBreak ? 1 : 0) } ?? .null, .integer(leading ? 1 : 0)])
                    if let predecessor {
                        try database.statement("UPDATE sessions SET label_id=(SELECT label_id FROM sessions WHERE id=?),assignment_source=(SELECT assignment_source FROM sessions WHERE id=?),assignment_time=(SELECT assignment_time FROM sessions WHERE id=?) WHERE id=?", [.text(predecessor.uuidString), .text(predecessor.uuidString), .text(predecessor.uuidString), .text(id.uuidString)])
                    } else if device != nil { try learnAssignment(session: id) }
                    try append(id, point)
                case let .append(id, point): try append(id, point)
                case let .interrupt(id):
                    try database.statement("UPDATE sessions SET trailing_break=1 WHERE id=? AND ended_at IS NULL", [.text(id.uuidString)])
                    guard sqlite3_changes(database.db) == 1 else { throw HistoryStoreError.invalidDatabase }
                case let .identify(id, key):
                    try database.statement("UPDATE sessions SET catalog_key=? WHERE id=? AND ended_at IS NULL", [.text(key.catalogKey), .text(id.uuidString)])
                    guard sqlite3_changes(database.db) == 1 else { throw HistoryStoreError.invalidDatabase }
                    try learnAssignment(session: id)
                case let .close(id, reason):
                    var threshold = 0, leading = false, trailing = false
                    try database.statement("SELECT threshold,leading_break,trailing_break FROM sessions WHERE id=?", [.text(id.uuidString)]) { row in
                        threshold = Int(sqlite3_column_int64(row, 0)); leading = sqlite3_column_int(row, 1) != 0; trailing = sqlite3_column_int(row, 2) != 0
                    }
                    let stats = HistoryStats.compute(readings: try readings(session: id), threshold: threshold, leadingBreak: leading, trailingBreak: trailing)
                    let json = try encodedStats(stats)
                    try database.statement("UPDATE sessions SET ended_at=last_sample,end_reason=?,closed_stats=? WHERE id=? AND ended_at IS NULL", [.text(reason.rawValue), .text(json), .text(id.uuidString)])
                    guard sqlite3_changes(database.db) == 1 else { throw HistoryStoreError.invalidDatabase }
                }
            }
        }
    }
    private func encodedStats(_ stats: HistoryStats) throws -> String {
        String(decoding: try JSONEncoder().encode(stats), as: UTF8.self)
    }
    private func append(_ id: UUID, _ point: HistoryReading) throws {
        var prior: HistoryReading?
        try database.statement("SELECT at,power,gap_limit,after_break FROM readings WHERE session_id=? ORDER BY at DESC LIMIT 1", [.text(id.uuidString)]) { row in
            prior = HistoryReading(at: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 0)), powerCenti: Int(sqlite3_column_int64(row, 1)), gapLimit: sqlite3_column_double(row, 2), afterBreak: sqlite3_column_int(row, 3) != 0)
        }
        if prior == nil { prior = try readings(session: id).last }
        let interval = prior.flatMap { HistoryStats.interval($0, point) }
        try database.statement("INSERT INTO readings(session_id,at,power,gap_limit,after_break) VALUES(?,?,?,?,?)", [.text(id.uuidString), .number(point.at.timeIntervalSinceReferenceDate), .integer(point.powerCenti), .number(point.gapLimit), .integer(point.afterBreak ? 1 : 0)])
        try database.statement("UPDATE sessions SET last_sample=?,reading_count=reading_count+1,retained_count=retained_count+1,energy=energy+?,interval_gap=interval_gap OR ?,trailing_break=0 WHERE id=? AND ended_at IS NULL", [.number(point.at.timeIntervalSinceReferenceDate), .number(interval.map { $0.seconds * $0.mean } ?? 0), .integer(prior != nil && interval == nil ? 1 : 0), .text(id.uuidString)])
        guard sqlite3_changes(database.db) == 1 else { throw HistoryStoreError.invalidDatabase }
    }
}

struct HistoryDevice: Equatable, Sendable { let id: UUID; let name: String }
extension HistoryStore {
    private func normalizedDeviceName(_ name: String) throws -> (String, String) {
        guard !name.contains("\0"), let trimmed = DeviceCatalog.normalizedName(name), trimmed.count <= DeviceCatalog.maximumNameLength else { throw HistoryStoreError.invalidDatabase }
        let key = trimmed.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).precomposedStringWithCanonicalMapping
        return (trimmed, key)
    }
    @discardableResult func createDevice(name: String) throws -> HistoryDevice {
        try write { try insertDevice(name: name) }
    }
    private func insertDevice(name: String) throws -> HistoryDevice {
        let (normalized, key) = try normalizedDeviceName(name), id = UUID()
        try database.statement("INSERT INTO devices(id,name,name_key) VALUES(?,?,?)", [.text(id.uuidString), .text(normalized), .text(key)])
        return HistoryDevice(id: id, name: normalized)
    }
}

extension HistoryStore {
    func prune(now: Date, readingCap: Int = HistoryPolicy.readingCap) throws {
        precondition(readingCap >= PortID.allCases.count)
        try database.transaction {
            try pruneAgeWithinTransaction(now: now)
            try enforceCapWithinTransaction(readingCap: readingCap)
        }
        lastPrune = now
    }
    private func write<T>(pruneAge: Bool = true, enforceCap: Bool = false, _ body: () throws -> T) throws -> T {
        try write(pruneAge: pruneAge, enforceCap: enforceCap) { _ in try body() }
    }
    private func write<T>(pruneAge: Bool, enforceCap: Bool, _ body: (Date) throws -> T) throws -> T {
        var prunedAt: Date?
        let result = try database.transaction {
            let now = clock()
            let ageDue = pruneAge && (now.timeIntervalSince(lastPrune) >= 3600 || now < lastPrune)
            if ageDue { prunedAt = now }
            if ageDue { try pruneAgeWithinTransaction(now: now) }
            let value = try body(now)
            // A control event can close a long-idle session at its old last
            // sample time, making it eligible only after the pre-write pass.
            if ageDue && enforceCap { try pruneAgeWithinTransaction(now: now) }
            if enforceCap { try enforceCapWithinTransaction(readingCap: readingCap) }
            return value
        }
        if let prunedAt { lastPrune = prunedAt }
        return result
    }
    private func pruneAgeWithinTransaction(now: Date) throws {
        try database.statement("DELETE FROM sessions WHERE ended_at IS NOT NULL AND ended_at < ?", [.number(now.addingTimeInterval(-HistoryPolicy.sessionRetention).timeIntervalSinceReferenceDate)])
        var old: [String] = []
        try database.statement("SELECT id FROM sessions WHERE ended_at IS NOT NULL AND ended_at < ? ORDER BY ended_at,id", [.number(now.addingTimeInterval(-HistoryPolicy.readingRetention).timeIntervalSinceReferenceDate)]) { row in
            guard let text = sqlite3_column_text(row, 0) else { throw HistoryStoreError.invalidDatabase }; old.append(String(cString: text))
        }
        for id in old { try dropCurve(id) }
    }
    private func enforceCapWithinTransaction(readingCap: Int) throws {
        var count = 0
        try database.statement("SELECT coalesce(sum(retained_count),0) FROM sessions", []) { count = Int(sqlite3_column_int64($0, 0)) }
        var candidates: [(String, Int)] = []
        if count > readingCap {
            try database.statement("SELECT id,retained_count FROM sessions WHERE ended_at IS NOT NULL AND retained_count>0 ORDER BY ended_at,id", []) { row in
                guard let text = sqlite3_column_text(row, 0) else { throw HistoryStoreError.invalidDatabase }; candidates.append((String(cString: text), Int(sqlite3_column_int64(row, 1))))
            }
            for (id, size) in candidates where count > readingCap { try dropCurve(id); count -= size }
        }
    }
    private func dropCurve(_ id: String) throws {
        try database.statement("DELETE FROM readings WHERE session_id=?", [.text(id)])
        try database.statement("UPDATE sessions SET predecessor_at=NULL,predecessor_power=NULL,predecessor_gap=NULL,predecessor_break=NULL,retained_count=0 WHERE id=?", [.text(id)])
    }
}

enum HistoryAssignment: Equatable, Sendable {
    case untouched, unassigned, manual(UUID, Date), automatic(UUID), guessed(UUID)
}
extension HistoryStore {
    func assignment(session: UUID) throws -> HistoryAssignment? {
        var result: HistoryAssignment?
        try database.statement("SELECT assignment_source,label_id,assignment_time FROM sessions WHERE id=?", [.text(session.uuidString)]) { row in
            guard let text = sqlite3_column_text(row, 0) else { throw HistoryStoreError.invalidDatabase }
            let source = String(cString: text)
            let id = sqlite3_column_text(row, 1).flatMap { UUID(uuidString: String(cString: $0)) }
            switch source {
            case "untouched": result = .untouched
            case "unassigned": result = .unassigned
            case "manual": guard let id else { throw HistoryStoreError.invalidDatabase }; result = .manual(id, Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 2)))
            case "automatic": guard let id else { throw HistoryStoreError.invalidDatabase }; result = .automatic(id)
            case "guessed": guard let id else { throw HistoryStoreError.invalidDatabase }; result = .guessed(id)
            default: throw HistoryStoreError.invalidDatabase
            }
        }
        return result
    }
    func assign(session: UUID, device: UUID, at: Date) throws {
        try write { try assignWithinTransaction(session: session, device: device, at: at) }
    }
    private func assignWithinTransaction(session: UUID, device: UUID, at: Date) throws {
        try database.statement("UPDATE sessions SET label_id=?,assignment_source='manual',assignment_time=? WHERE id=?", [.text(device.uuidString), .number(at.timeIntervalSinceReferenceDate), .text(session.uuidString)])
        guard sqlite3_changes(database.db) == 1 else { throw HistoryStoreError.invalidDatabase }
    }
    func clearAssignment(session: UUID) throws {
        try write {
            try database.statement("UPDATE sessions SET label_id=NULL,assignment_source='unassigned',assignment_time=NULL WHERE id=?", [.text(session.uuidString)])
            guard sqlite3_changes(database.db) == 1 else { throw HistoryStoreError.invalidDatabase }
        }
    }
}

extension HistoryStore {
    private func learnAssignment(session: UUID) throws {
        var labels: [UUID] = []
        try database.statement("""
            SELECT label_id FROM sessions WHERE charger=(SELECT charger FROM sessions WHERE id=?)
              AND catalog_key=(SELECT catalog_key FROM sessions WHERE id=?) AND assignment_source='manual'
              AND label_id IS NOT NULL AND (ended_at IS NULL OR ended_at>=?)
            ORDER BY assignment_time DESC,id DESC
            """, [.text(session.uuidString), .text(session.uuidString),
                  .number(clock().addingTimeInterval(-HistoryPolicy.sessionRetention).timeIntervalSinceReferenceDate)]) { row in
            guard let text = sqlite3_column_text(row, 0), let id = UUID(uuidString: String(cString: text)) else { throw HistoryStoreError.invalidDatabase }
            labels.append(id)
        }
        guard let latest = labels.first else { return }
        let source = Set(labels).count == 1 ? "automatic" : "guessed"
        try database.statement("UPDATE sessions SET label_id=?,assignment_source=?,assignment_time=NULL WHERE id=? AND assignment_source='untouched'", [.text(latest.uuidString), .text(source), .text(session.uuidString)])
    }
}

extension HistoryStore {
    private func requireDevice(_ id: UUID) throws {
        var exists = false
        try database.statement("SELECT 1 FROM devices WHERE id=?", [.text(id.uuidString)]) { _ in exists = true }
        guard exists else { throw HistoryStoreError.invalidDatabase }
    }
    func renameDevice(_ id: UUID, name: String) throws {
        let (normalized, key) = try normalizedDeviceName(name)
        try write {
            try database.statement("UPDATE devices SET name=?,name_key=? WHERE id=?", [.text(normalized), .text(key), .text(id.uuidString)])
            guard sqlite3_changes(database.db) == 1 else { throw HistoryStoreError.invalidDatabase }
        }
    }
    func mergeDevice(source: UUID, into destination: UUID) throws {
        guard source != destination else { throw HistoryStoreError.invalidDatabase }
        try write {
            try requireDevice(source); try requireDevice(destination)
            try database.statement("UPDATE sessions SET label_id=? WHERE label_id=?", [.text(destination.uuidString), .text(source.uuidString)])
            try database.statement("DELETE FROM devices WHERE id=?", [.text(source.uuidString)])
        }
    }
    func deleteDevice(_ id: UUID) throws {
        try write {
            try requireDevice(id)
            try database.statement("UPDATE sessions SET label_id=NULL,assignment_source='unassigned',assignment_time=NULL WHERE label_id=?", [.text(id.uuidString)])
            try database.statement("DELETE FROM devices WHERE id=?", [.text(id.uuidString)])
        }
    }
    func createAndAssign(name: String, session: UUID, at: Date) throws -> HistoryDevice {
        try write {
            let device = try insertDevice(name: name)
            try assignWithinTransaction(session: session, device: device.id, at: at)
            return device
        }
    }
}

struct HistoryCursor: Equatable, Sendable { let started: Date; let id: UUID }
struct HistorySummary: Equatable, Sendable {
    let id: UUID; let port: PortID; let started: Date; let lastSample: Date; let ended: Date?
    let readingCount: Int; let energyCentiwattSeconds: Double; let hasGaps: Bool
    let curveRetained: Bool; let device: HistoryDevice?
}
extension HistoryStore {
    func sessions(charger: String, port: PortID? = nil, device: UUID? = nil, unassigned: Bool = false, window: HistoryWindow? = nil, before: HistoryCursor?, after: HistoryCursor? = nil, limit: Int = HistoryPolicy.windowPageSize, open: Bool? = nil) throws -> [HistorySummary] {
        guard limit > 0 && limit <= HistoryPolicy.windowPageSize, before == nil || after == nil else { throw HistoryStoreError.invalidDatabase }
        let source = open == true ? "sessions INDEXED BY session_closed" : "sessions"
        var sql = "SELECT id,port,started_at,last_sample,ended_at,reading_count,energy,leading_break OR trailing_break OR interval_gap,retained_count,label_id,(SELECT name FROM devices WHERE devices.id=sessions.label_id) FROM \(source) WHERE charger=?"
        var values: [HistorySQLite.Value] = [.text(charger)]
        if let open { sql += open ? " AND ended_at IS NULL" : " AND ended_at IS NOT NULL" }
        if let port { sql += " AND port=?"; values.append(.text(port.rawValue)) }
        if let device { sql += " AND label_id=?"; values.append(.text(device.uuidString)) }
        if unassigned { guard device == nil else { throw HistoryStoreError.invalidDatabase }; sql += " AND label_id IS NULL" }
        if let window { let clause = Self.windowClause(window); sql += clause.0; values += clause.1 }
        if let before { sql += " AND (started_at<? OR (started_at=? AND id<?))"; values += [.number(before.started.timeIntervalSinceReferenceDate), .number(before.started.timeIntervalSinceReferenceDate), .text(before.id.uuidString)] }
        if let after { sql += " AND (started_at>? OR (started_at=? AND id>?))"; values += [.number(after.started.timeIntervalSinceReferenceDate), .number(after.started.timeIntervalSinceReferenceDate), .text(after.id.uuidString)] }
        sql += after == nil ? " ORDER BY started_at DESC,id DESC LIMIT ?" : " ORDER BY started_at ASC,id ASC LIMIT ?"; values.append(.integer(limit))
        var result: [HistorySummary] = []
        try database.statement(sql, values) { row in
            guard let rawID = sqlite3_column_text(row, 0), let id = UUID(uuidString: String(cString: rawID)), let rawPort = sqlite3_column_text(row, 1), let port = PortID(rawValue: String(cString: rawPort)) else { throw HistoryStoreError.invalidDatabase }
            let deviceID = sqlite3_column_text(row, 9).flatMap { UUID(uuidString: String(cString: $0)) }
            let deviceName = sqlite3_column_text(row, 10).map { String(cString: $0) }
            let device = deviceID.flatMap { id in deviceName.map { HistoryDevice(id: id, name: $0) } }
            result.append(HistorySummary(id: id, port: port, started: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 2)), lastSample: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 3)), ended: sqlite3_column_type(row, 4) == SQLITE_NULL ? nil : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 4)), readingCount: Int(sqlite3_column_int64(row, 5)), energyCentiwattSeconds: sqlite3_column_double(row, 6), hasGaps: sqlite3_column_int(row, 7) != 0, curveRetained: sqlite3_column_int(row, 8) > 0, device: device))
        }
        return after == nil ? result : result.reversed()
    }
}

extension HistoryStore {
    static func curvePageSQL(through: Bool, before: Bool) -> String {
        "SELECT at,power,gap_limit,after_break FROM readings WHERE session_id=?" + (through ? " AND at<=?" : "") + (before ? " AND at<?" : "") + " ORDER BY at DESC LIMIT ?"
    }
    func curvePage(session: UUID, through: Date? = nil, before: Date?, limit: Int = HistoryPolicy.curveReadBatchLimit) throws -> [HistoryReading] {
        guard limit > 0 && limit <= HistoryPolicy.curveReadBatchLimit + 1 else { throw HistoryStoreError.invalidDatabase }
        let sql = Self.curvePageSQL(through: through != nil, before: before != nil)
        var values: [HistorySQLite.Value] = [.text(session.uuidString)]
        if let through { values.append(.number(through.timeIntervalSinceReferenceDate)) }
        if let before { values.append(.number(before.timeIntervalSinceReferenceDate)) }
        values.append(.integer(limit))
        return try curveRows(sql, values)
    }
    private func curveRows(_ sql: String, _ values: [HistorySQLite.Value]) throws -> [HistoryReading] {
        var result: [HistoryReading] = []
        try database.statement(sql, values) { row in
            result.append(HistoryReading(at: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 0)), powerCenti: Int(sqlite3_column_int64(row, 1)), gapLimit: sqlite3_column_double(row, 2), afterBreak: sqlite3_column_int(row, 3) != 0))
        }
        return result
    }
}

enum SplitSide: String, CaseIterable, Sendable { case earlier = "Earlier", later = "Later" }

enum SplitProblem: String, Error, Sendable {
    case changed = "Session changed. Select it again."
    case active = "Wait until this session ends."
    case short = "At least two readings are needed."
    case missing = "The complete curve is no longer available."
    case predecessor = "This session continues an earlier recording."
    case successor = "This session has a continuation."
    case limit = "Sessions closed at the reading limit cannot be split."
    case reason = "The session end reason is unknown."
    case stats = "The closed summary is missing."
    case key = "The stored USB ID is invalid."
    case inferred = "The inferred name has no USB ID."
    case placement = "Choose which session keeps the USB ID."
    case expired = "This session is outside the retention period."
    case earlierExpired = "The earlier part would already have expired. Choose a later reading."
    case endpoints = "The curve endpoints disagree with the session."
    case boundary = "Choose a stored reading after the first."
}

extension HistoryCapture {
    func splitProblem(now: Date, earlierEnd: Date? = nil) -> SplitProblem? {
        guard let ended else { return .active }
        guard let reason else { return .reason }
        guard reason != .readingLimit else { return .limit }
        guard predecessor == nil else { return .predecessor }
        guard closedStats != nil else { return .stats }
        guard readingCount >= 2 else { return .short }
        guard curveRetained else { return .missing }
        guard firstStored == started, lastSample == ended, started < ended else { return .endpoints }
        switch assignment {
        case .automatic, .guessed: if key == nil { return .inferred }
        default: break
        }
        let cutoff = max(now.addingTimeInterval(-HistoryPolicy.readingRetention),
                         now.addingTimeInterval(-HistoryPolicy.sessionRetention))
        if ended < cutoff { return .expired }
        if let earlierEnd, earlierEnd < cutoff { return .earlierExpired }
        return nil
    }

    func splitAssignment(for side: SplitSide, placement: SplitSide?) -> HistoryAssignment {
        switch assignment {
        case .automatic, .guessed: side == placement ? assignment : .untouched
        default: side == .earlier ? assignment : .untouched
        }
    }
}

extension HistoryStore {
    // Capture normally tolerates an unrecognized key. An edit must never silently erase one.
    private func checkSplitRows(charger: String, expected: HistoryCapture) throws {
        var found = false
        try database.statement("""
            SELECT catalog_key, predecessor IS NOT NULL OR predecessor_at IS NOT NULL OR
                predecessor_power IS NOT NULL OR predecessor_gap IS NOT NULL OR predecessor_break IS NOT NULL,
                EXISTS(SELECT 1 FROM sessions s WHERE s.predecessor=sessions.id),
                retained_count=reading_count AND retained_count=(SELECT count(*) FROM readings WHERE session_id=sessions.id),
                last_sample=(SELECT max(at) FROM readings WHERE session_id=sessions.id), end_reason
            FROM sessions WHERE charger=? AND id=?
            """, [.text(charger), .text(expected.id.uuidString)]) { row in
            found = true
            func fullText(_ column: Int32) -> String? {
                guard sqlite3_column_type(row, column) == SQLITE_TEXT,
                      let text = sqlite3_column_text(row, column) else { return nil }
                return String(bytes: UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(row, column))), encoding: .utf8)
            }
            if sqlite3_column_type(row, 0) != SQLITE_NULL {
                guard let raw = fullText(0), DeviceKey(catalogKey: raw) != nil else { throw SplitProblem.key }
            }
            guard sqlite3_column_int(row, 1) == 0 else { throw SplitProblem.predecessor }
            guard sqlite3_column_int(row, 2) == 0 else { throw SplitProblem.successor }
            guard sqlite3_column_int(row, 3) != 0 else { throw SplitProblem.missing }
            guard sqlite3_column_int(row, 4) != 0 else { throw SplitProblem.endpoints }
            guard let raw = fullText(5), HistoryCloseReason(rawValue: raw) != nil else { throw SplitProblem.reason }
        }
        guard found else { throw SplitProblem.changed }
    }

    func splitEligibility(charger: String, expected: HistoryCapture, now: Date) throws -> SplitProblem? {
        if let problem = expected.splitProblem(now: now) { return problem }
        do { try checkSplitRows(charger: charger, expected: expected) }
        catch let problem as SplitProblem { return problem }
        return nil
    }

    func splitPage(charger: String, expected: HistoryCapture, cursor: SplitCursor) throws -> SplitPage {
        if let problem = try splitEligibility(charger: charger, expected: expected, now: clock()) { throw problem }
        guard try capture(session: expected.id, charger: charger) == expected else { throw SplitProblem.changed }
        let limit = HistoryPolicy.curveReadBatchLimit
        let points: [HistoryReading]
        switch cursor {
        case .older(let before):
            points = try curvePage(session: expected.id, before: before, limit: limit + 1).reversed()
        case .newer(let after):
            // The last body point of the older page is context, never a new candidate.
            points = try curveRows("""
                SELECT at,power,gap_limit,after_break FROM readings
                WHERE session_id=? AND at>=? AND at<=? ORDER BY at LIMIT ?
                """, [.text(expected.id.uuidString), .number(after.timeIntervalSinceReferenceDate),
                      .number(expected.lastSample.timeIntervalSinceReferenceDate), .integer(limit + 1)])
            guard points.count == limit + 1, points.first?.at == after else { throw SplitProblem.changed }
        }
        guard points.count >= 2 else { throw SplitProblem.changed }
        return SplitPage(points: points, capture: expected)
    }

    private func checkedUpdate(_ sql: String, _ values: [HistorySQLite.Value], count: Int = 1) throws {
        try database.statement(sql, values)
        guard sqlite3_changes(database.db) == count else { throw HistoryStoreError.invalidDatabase }
    }

    func split(charger: String, expected: HistoryCapture, boundary: Date, placement: SplitSide?) throws -> UUID {
        try write(pruneAge: false, enforceCap: false) { now in
            if let problem = try splitEligibility(charger: charger, expected: expected, now: now) { throw problem }
            guard try capture(session: expected.id, charger: charger) == expected,
                  let reason = expected.reason else { throw SplitProblem.changed }
            guard (expected.key == nil) == (placement == nil) else { throw SplitProblem.placement }
            let rows = try readings(session: expected.id)
            guard rows.count == expected.readingCount, rows.first?.at == expected.started,
                  rows.last?.at == expected.ended else { throw SplitProblem.endpoints }
            guard let index = rows.firstIndex(where: { $0.at == boundary }), index > 0 else { throw SplitProblem.boundary }
            let prior = rows[index - 1], first = rows[index]
            if let problem = expected.splitProblem(now: now, earlierEnd: prior.at) { throw problem }
            let gap = HistoryStats.interval(prior, first) == nil
            let later = UUID()
            let source = HistorySQLite.Value.text(expected.id.uuidString), destination = HistorySQLite.Value.text(later.uuidString)
            let cut = HistorySQLite.Value.number(boundary.timeIntervalSinceReferenceDate)
            try checkedUpdate("""
                INSERT INTO sessions(id,charger,port,connection_id,threshold,started_at,last_sample)
                SELECT ?,charger,port,?,threshold,?,last_sample FROM sessions WHERE id=?
                """, [destination, .text(UUID().uuidString), cut, source])
            try checkedUpdate("UPDATE readings SET session_id=? WHERE session_id=? AND at>=?",
                              [destination, source, cut], count: rows.count - index)
            try checkedUpdate("UPDATE readings SET after_break=0 WHERE session_id=? AND at=?", [destination, cut])
            var suffix = Array(rows[index...])
            suffix[0] = HistoryReading(at: boundary, powerCenti: first.powerCenti, gapLimit: first.gapLimit, afterBreak: false)
            try summarizeSplit(expected, .earlier, source, Array(rows[..<index]), expected.leadingBreak, gap, .manualSplit, placement)
            try summarizeSplit(expected, .later, destination, suffix, gap, expected.trailingBreak, reason, placement)
            return later
        }
    }

    private func summarizeSplit(_ original: HistoryCapture, _ side: SplitSide, _ id: HistorySQLite.Value,
                                _ rows: [HistoryReading], _ leading: Bool, _ trailing: Bool,
                                _ reason: HistoryCloseReason, _ placement: SplitSide?) throws {
        guard let first = rows.first, let last = rows.last else { throw SplitProblem.boundary }
        let stats = HistoryStats.compute(readings: rows, threshold: original.threshold, leadingBreak: leading, trailingBreak: trailing)
        let gap = zip(rows, rows.dropFirst()).contains { HistoryStats.interval($0, $1) == nil }
        let label: HistorySQLite.Value, time: HistorySQLite.Value, source: String
        switch original.splitAssignment(for: side, placement: placement) {
        case .untouched: (label, time, source) = (.null, .null, "untouched")
        case .unassigned: (label, time, source) = (.null, .null, "unassigned")
        case .manual(let device, let date): (label, time, source) = (.text(device.uuidString), .number(date.timeIntervalSinceReferenceDate), "manual")
        case .automatic(let device): (label, time, source) = (.text(device.uuidString), .null, "automatic")
        case .guessed(let device): (label, time, source) = (.text(device.uuidString), .null, "guessed")
        }
        let end = HistorySQLite.Value.number(last.at.timeIntervalSinceReferenceDate)
        try checkedUpdate("""
            UPDATE sessions SET started_at=?,last_sample=?,ended_at=?,end_reason=?,leading_break=?,trailing_break=?,
                reading_count=?,retained_count=?,interval_gap=?,energy=?,closed_stats=?,catalog_key=?,
                label_id=?,assignment_time=?,assignment_source=? WHERE id=?
            """, [.number(first.at.timeIntervalSinceReferenceDate), end, end, .text(reason.rawValue),
                  .integer(leading ? 1 : 0), .integer(trailing ? 1 : 0), .integer(rows.count), .integer(rows.count),
                  .integer(gap ? 1 : 0), .number(stats.energyCentiwattSeconds), .text(try encodedStats(stats)),
                  placement == side ? original.key.map { .text($0.catalogKey) } ?? .null : .null,
                  label, time, .text(source), id])
    }
}

struct HistoryAggregate: Equatable, Sendable {
    let sessionCount: Int; let readingCount: Int; let energyCentiwattSeconds: Double; let hasGaps: Bool; let lastSeen: Date?
}
extension HistoryStore {
    func aggregate(charger: String, port: PortID? = nil, device: UUID? = nil, unassigned: Bool = false, window: HistoryWindow? = nil) throws -> HistoryAggregate {
        var sql = "SELECT count(*),coalesce(sum(reading_count),0),coalesce(sum(energy),0),coalesce(max(leading_break OR trailing_break OR interval_gap),0),max(last_sample) FROM sessions WHERE charger=?"
        var values: [HistorySQLite.Value] = [.text(charger)]
        if let port { sql += " AND port=?"; values.append(.text(port.rawValue)) }
        if let device { sql += " AND label_id=?"; values.append(.text(device.uuidString)) }
        if unassigned { guard device == nil else { throw HistoryStoreError.invalidDatabase }; sql += " AND label_id IS NULL" }
        if let window { let clause = Self.windowClause(window); sql += clause.0; values += clause.1 }
        var result = HistoryAggregate(sessionCount: 0, readingCount: 0, energyCentiwattSeconds: 0, hasGaps: false, lastSeen: nil)
        try database.statement(sql, values) { row in
            result = HistoryAggregate(sessionCount: Int(sqlite3_column_int64(row, 0)), readingCount: Int(sqlite3_column_int64(row, 1)), energyCentiwattSeconds: sqlite3_column_double(row, 2), hasGaps: sqlite3_column_int(row, 3) != 0, lastSeen: sqlite3_column_type(row, 4) == SQLITE_NULL ? nil : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 4)))
        }
        return result
    }
}

extension HistoryStore {
    func clearAll(segmenter: inout HistorySegmenter) throws {
        try database.transaction {
            try database.exec("DELETE FROM sessions; DELETE FROM devices;")
        }
        pendingInterruptions.removeAll()
        _ = segmenter.reset()
    }
    func compact() throws { try database.exec("VACUUM") }
}

struct HistoryCapture: Equatable, Sendable {
    let id: UUID; let port: PortID; let started: Date; let lastSample: Date; let ended: Date?
    let reason: HistoryCloseReason?; let key: DeviceKey?; let assignment: HistoryAssignment
    let threshold: Int; let leadingBreak: Bool; let trailingBreak: Bool; let intervalGap: Bool
    let readingCount: Int; let curveRetained: Bool; let predecessor: HistoryReading?; let firstStored: Date?
    let energyCentiwattSeconds: Double; let closedStats: HistoryStats?
}
extension HistoryStore {
    func capture(session: UUID, charger: String) throws -> HistoryCapture? {
        var data: (PortID, Date, Date, Date?, HistoryCloseReason?, DeviceKey?, Int, Bool, Bool, Bool, Int, Bool, HistoryReading?, Double)?
        try database.statement("""
            SELECT port,started_at,last_sample,ended_at,end_reason,catalog_key,threshold,leading_break,trailing_break,interval_gap,reading_count,
              EXISTS(SELECT 1 FROM readings WHERE session_id=sessions.id),predecessor_at,predecessor_power,predecessor_gap,predecessor_break,energy
            FROM sessions WHERE id=? AND charger=?
            """, [.text(session.uuidString), .text(charger)]) { row in
            guard let portText = sqlite3_column_text(row, 0), let port = PortID(rawValue: String(cString: portText)) else { throw HistoryStoreError.invalidDatabase }
            let ended = sqlite3_column_type(row, 3) == SQLITE_NULL ? nil : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 3))
            let reason = sqlite3_column_text(row, 4).flatMap { HistoryCloseReason(rawValue: String(cString: $0)) }
            let key = sqlite3_column_text(row, 5).flatMap { DeviceKey(catalogKey: String(cString: $0)) }
            let predecessor: HistoryReading? = sqlite3_column_type(row, 12) == SQLITE_NULL ? nil : HistoryReading(at: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 12)), powerCenti: Int(sqlite3_column_int64(row, 13)), gapLimit: sqlite3_column_double(row, 14), afterBreak: sqlite3_column_int(row, 15) != 0)
            data = (port, Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 1)), Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 2)), ended, reason, key, Int(sqlite3_column_int64(row, 6)), sqlite3_column_int(row, 7) != 0, sqlite3_column_int(row, 8) != 0, sqlite3_column_int(row, 9) != 0, Int(sqlite3_column_int64(row, 10)), sqlite3_column_int(row, 11) != 0, predecessor, sqlite3_column_double(row, 16))
        }
        guard let d = data, let assignment = try assignment(session: session) else { return nil }
        var firstStored: Date?
        try database.statement("SELECT at FROM readings WHERE session_id=? ORDER BY at LIMIT 1", [.text(session.uuidString)]) { firstStored = Date(timeIntervalSinceReferenceDate: sqlite3_column_double($0, 0)) }
        return HistoryCapture(id: session, port: d.0, started: d.1, lastSample: d.2, ended: d.3, reason: d.4, key: d.5, assignment: assignment, threshold: d.6, leadingBreak: d.7, trailingBreak: d.8, intervalGap: d.9, readingCount: d.10, curveRetained: d.11, predecessor: d.12, firstStored: firstStored, energyCentiwattSeconds: d.13, closedStats: try closedStats(session: session))
    }
}

extension HistoryStore {
    func devices() throws -> [HistoryDevice] {
        var result: [HistoryDevice] = []
        try database.statement("SELECT id,name FROM devices ORDER BY name_key,id", []) { row in
            guard let idText = sqlite3_column_text(row, 0), let id = UUID(uuidString: String(cString: idText)), let name = sqlite3_column_text(row, 1) else { throw HistoryStoreError.invalidDatabase }
            result.append(HistoryDevice(id: id, name: String(cString: name)))
        }
        return result
    }
    func device(id: UUID) throws -> HistoryDevice? {
        var result: HistoryDevice?
        try database.statement("SELECT name FROM devices WHERE id=?", [.text(id.uuidString)]) { row in
            guard let name = sqlite3_column_text(row, 0) else { throw HistoryStoreError.invalidDatabase }
            result = HistoryDevice(id: id, name: String(cString: name))
        }
        return result
    }
}

struct HistoryDeviceDigest: Equatable, Sendable { let device: HistoryDevice?; let aggregate: HistoryAggregate }
extension HistoryStore {
    func deviceDigest(charger: String, window: HistoryWindow) throws -> [HistoryDeviceDigest] {
        let clause = Self.windowClause(window, prefix: "s.")
        var result: [HistoryDeviceDigest] = []
        try database.statement("""
            SELECT s.label_id,d.name,count(*),sum(s.reading_count),sum(s.energy),
                   max(s.leading_break OR s.trailing_break OR s.interval_gap),max(s.last_sample)
            FROM sessions s LEFT JOIN devices d ON d.id=s.label_id
            WHERE s.charger=? \(clause.0)
            GROUP BY s.label_id,d.name,d.name_key ORDER BY d.name_key,s.label_id
            """, [.text(charger)] + clause.1) { row in
            let id = sqlite3_column_text(row, 0).flatMap { UUID(uuidString: String(cString: $0)) }
            let name = sqlite3_column_text(row, 1).map { String(cString: $0) }
            let device = id.flatMap { id in name.map { HistoryDevice(id: id, name: $0) } }
            let aggregate = HistoryAggregate(sessionCount: Int(sqlite3_column_int64(row, 2)), readingCount: Int(sqlite3_column_int64(row, 3)), energyCentiwattSeconds: sqlite3_column_double(row, 4), hasGaps: sqlite3_column_int(row, 5) != 0, lastSeen: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 6)))
            result.append(HistoryDeviceDigest(device: device, aggregate: aggregate))
        }
        return result
    }
}

extension HistoryStore {
    private static func windowClause(_ window: HistoryWindow, prefix: String = "") -> (String, [HistorySQLite.Value]) {
        switch window.membership {
        case .overlapping:
            return (" AND \(prefix)started_at<=? AND \(prefix)last_sample>=?", [.number(window.span.end.timeIntervalSinceReferenceDate), .number(window.span.start.timeIntervalSinceReferenceDate)])
        case .startedWithin(let end):
            return (" AND \(prefix)started_at>=? AND \(prefix)started_at<?", [.number(window.span.start.timeIntervalSinceReferenceDate), .number(end.timeIntervalSinceReferenceDate)])
        }
    }
    func earliestSessionStart(charger: String) throws -> Date? {
        var result: Date?
        try database.statement("SELECT min(started_at) FROM sessions WHERE charger=?", [.text(charger)]) { row in
            if sqlite3_column_type(row, 0) != SQLITE_NULL { result = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 0)) }
        }
        return result
    }
}
