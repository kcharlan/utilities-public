import Foundation
import Testing
import Darwin
import SQLite3

import PrimeMonitorCore

@testable import PrimeMonitor

private final class HistorySQLTrace {
    var sql: String?
}

@Suite struct HistoryStoreTests {
    @Test func openPortLookupUsesOpenSessionIndex() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        do { _ = try testHistoryStore(at: url) }
        let trace = HistorySQLTrace()
        let store = try HistoryStore.open(at: url, openSQLite: { path in
            let db = try HistorySQLite(path: path, flags: SQLITE_OPEN_READWRITE)
            sqlite3_trace_v2(db.db, UInt32(SQLITE_TRACE_STMT), { _, context, statement, _ in
                guard let context, let statement, let sql = sqlite3_sql(OpaquePointer(statement)) else { return 0 }
                let text = String(cString: sql)
                if text.hasPrefix("SELECT id,port,started_at") { Unmanaged<HistorySQLTrace>.fromOpaque(context).takeUnretainedValue().sql = text }
                return 0
            }, Unmanaged.passUnretained(trace).toOpaque())
            return db
        })
        _ = try store.sessions(charger: "synthetic-charger", port: .c1, before: nil, open: true)
        let sql = try #require(trace.sql)
        let db = try HistorySQLite(path: url.path(percentEncoded: false), flags: SQLITE_OPEN_READONLY)
        var details: [String] = []
        try db.statement("EXPLAIN QUERY PLAN " + sql, [.text("synthetic-charger"), .text("c1"), .integer(10)]) { row in
            if let detail = sqlite3_column_text(row, 3) { details.append(String(cString: detail)) }
        }
        #expect(details.contains { $0.contains("session_closed") })
    }
    @Test func actionlessSnapshotDoesNotAcquireWriteLock() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        let store = try testHistoryStore(at: url)
        let other = try HistorySQLite(path: url.path(percentEncoded: false), flags: SQLITE_OPEN_READWRITE)
        try other.exec("BEGIN IMMEDIATE")
        defer { try? other.exec("ROLLBACK") }
        var segmenter = HistorySegmenter()
        try store.apply(segmenter: &segmenter) { $0.receive(charger: "synthetic-charger", at: Date(timeIntervalSince1970: 1000), gapLimit: 60, ports: []) }
    }
    @Test func refusesSidecarBeforeOpeningDatabaseAndPreservesBytes() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let database = root.appending(path: "history.sqlite")
        let journal = root.appending(path: "history.sqlite-journal")
        let marker = Data("synthetic journal".utf8)
        try marker.write(to: journal)
        var reachedOpen = false
        #expect(throws: HistoryStoreError.ambiguousArtifacts) { try HistoryStore.open(at: database, openSQLite: { _ in reachedOpen = true; throw HistoryStoreError.unavailable }) }
        #expect(!reachedOpen)
        #expect(try Data(contentsOf: journal) == marker)
        #expect(!FileManager.default.fileExists(atPath: database.path(percentEncoded: false)))
    }
}

extension HistoryStoreTests {
    @Test func createsPrivateDatabaseAndReopensIt() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appending(path: "history.sqlite")
        do { _ = try testHistoryStore(at: database) }
        #expect(try FileManager.default.attributesOfItem(atPath: database.path(percentEncoded: false))[.posixPermissions] as? Int == 0o600)
        _ = try testHistoryStore(at: database)
    }
}

extension HistoryStoreTests {
    @Test func unexpectedInitializationArtifactIsPreserved() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let artifact = root.appending(path: ".history-init-surprise.tmp")
        try Data("synthetic".utf8).write(to: artifact)
        #expect(throws: (any Error).self) { try testHistoryStore(at: root.appending(path: "history.sqlite")) }
        #expect(try Data(contentsOf: artifact) == Data("synthetic".utf8))
    }
}

extension HistoryStoreTests {
    @Test func recordsEngineEventAtomically() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try testHistoryStore(at: root.appending(path: "history.sqlite"))
        let id = UUID(), connection = UUID(), now = Date(timeIntervalSince1970: 1000)
        let reading = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(id, "synthetic-charger", .c1, connection, nil, 20, reading, nil, nil, false)])
        #expect(try store.readings(session: id) == [reading])
    }
}

extension HistoryStoreTests {
    @Test func failedEventRollsBackEarlierActions() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try testHistoryStore(at: root.appending(path: "history.sqlite"))
        let id = UUID(), point = HistoryReading(at: Date(timeIntervalSince1970: 1000), powerCenti: 100, gapLimit: 120, afterBreak: false)
        let open = HistoryAction.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)
        #expect(throws: (any Error).self) { try store.apply([open, .append(id, point)]) }
        #expect(try store.readings(session: id).isEmpty)
    }
}

extension HistoryStoreTests {
    @Test func closedSummarySurvivesReopening() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite"), id = UUID()
        let point = HistoryReading(at: Date(timeIntervalSince1970: 1000), powerCenti: 100, gapLimit: 120, afterBreak: false)
        do {
            let store = try testHistoryStore(at: url)
            try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .close(id, .recordingOff)])
        }
        let reopened = try testHistoryStore(at: url)
        #expect(try reopened.closedStats(session: id)?.peakCentiwatts == 100)
    }
}

extension HistoryStoreTests {
    @Test func reopeningClosesInterruptedSessionsWithTrailingGap() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite"), id = UUID()
        let point = HistoryReading(at: Date(timeIntervalSince1970: 1000), powerCenti: 100, gapLimit: 120, afterBreak: false)
        do { let store = try testHistoryStore(at: url); try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let reopened = try testHistoryStore(at: url)
        #expect(try reopened.closedStats(session: id)?.hasGaps == true)
    }
}

extension HistoryStoreTests {
    @Test func rolloverIncludesPredecessorInCurveAndSummary() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try testHistoryStore(at: root.appending(path: "history.sqlite")), id = UUID(), predecessor = UUID()
        let first = HistoryReading(at: Date(timeIntervalSince1970: 1000), powerCenti: 100, gapLimit: 120, afterBreak: false)
        let second = HistoryReading(at: first.at.addingTimeInterval(10), powerCenti: 300, gapLimit: 120, afterBreak: false)
        try store.apply([.open(predecessor, "synthetic-charger", .c1, UUID(), nil, 20, first, nil, nil, false), .close(predecessor, .readingLimit), .open(id, "synthetic-charger", .c1, UUID(), nil, 20, second, predecessor, first, false), .close(id, .recordingOff)])
        #expect(try store.readings(session: id) == [first, second])
        #expect(try store.closedStats(session: id)?.energyCentiwattSeconds == 2000)
        #expect(try store.curvePage(session: id, through: second.at, before: nil, limit: 2) == [second])
        let capture = try #require(try store.capture(session: id, charger: "synthetic-charger"))
        #expect(capture.predecessor == first && capture.firstStored == second.at)
    }
}

extension HistoryStoreTests {
    @Test func namesAreNormalizedAndUniqueAcrossDevices() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try testHistoryStore(at: root.appending(path: "history.sqlite"))
        let device = try store.createDevice(name: "  Synthetic Device  ")
        #expect(device.name == "Synthetic Device")
        #expect(throws: (any Error).self) { try store.createDevice(name: "ＳＹＮＴＨＥＴＩＣ ＤＥＶＩＣＥ") }
        #expect(throws: (any Error).self) { try store.createDevice(name: "bad\0name") }
    }
}

extension HistoryStoreTests {
    @Test func pruningDropsOnlyClosedCurvesAndRetainsSummary() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try testHistoryStore(at: root.appending(path: "history.sqlite"))
        let closed = UUID(), active = UUID(), at = Date(timeIntervalSince1970: 1000)
        let point = HistoryReading(at: at, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(closed, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .close(closed, .unplugged), .open(active, "synthetic-charger", .c2, UUID(), nil, 20, point, nil, nil, false)])
        try store.prune(now: at.addingTimeInterval(31 * 86400))
        #expect(try store.readings(session: closed).isEmpty)
        #expect(try store.closedStats(session: closed)?.peakCentiwatts == 100)
        #expect(try store.readings(session: active) == [point])
    }
}

extension HistoryStoreTests {
    @Test func rejectsDatabaseWithSpecialPermissionBits() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        do { _ = try testHistoryStore(at: url) }
        try FileManager.default.setAttributes([.posixPermissions: 0o4600], ofItemAtPath: url.path(percentEncoded: false))
        #expect(throws: (any Error).self) { try testHistoryStore(at: url) }
    }
}

extension HistoryStoreTests {
    @Test func explicitAssignmentAndClearSurviveReopen() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite"), id = UUID(), now = Date(timeIntervalSince1970: 1000)
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        let device: HistoryDevice
        do {
            let store = try testHistoryStore(at: url)
            try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)])
            device = try store.createDevice(name: "Synthetic Device")
            try store.assign(session: id, device: device.id, at: now)
            #expect(try store.assignment(session: id) == .manual(device.id, now))
            try store.clearAssignment(session: id)
        }
        let reopened = try testHistoryStore(at: url)
        #expect(try reopened.assignment(session: id) == .unassigned)
    }
}

extension HistoryStoreTests {
    @Test func manualAssignmentsTrainLaterIdentifiedSessions() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try testHistoryStore(at: root.appending(path: "history.sqlite")), old = UUID(), fresh = UUID(), at = Date(timeIntervalSince1970: 1000)
        let key = DeviceKey(vendorID: 0xEEEE, productID: 0xFFFF)
        let point = HistoryReading(at: at, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(old, "synthetic-charger", .c1, UUID(), key, 20, point, nil, nil, false)])
        let device = try store.createDevice(name: "Synthetic Device")
        try store.assign(session: old, device: device.id, at: at)
        try store.apply([.open(fresh, "synthetic-charger", .c2, UUID(), key, 20, point, nil, nil, false)])
        #expect(try store.assignment(session: fresh) == .automatic(device.id))
    }
}

extension HistoryStoreTests {
    @Test func mergeAndDeleteMoveAndClearAssignments() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try testHistoryStore(at: root.appending(path: "history.sqlite")), id = UUID(), at = Date(timeIntervalSince1970: 1000)
        let point = HistoryReading(at: at, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)])
        let source = try store.createDevice(name: "Synthetic One"), target = try store.createDevice(name: "Synthetic Two")
        try store.assign(session: id, device: source.id, at: at)
        try store.mergeDevice(source: source.id, into: target.id)
        #expect(try store.assignment(session: id) == .manual(target.id, at))
        try store.deleteDevice(target.id)
        #expect(try store.assignment(session: id) == .unassigned)
    }
}

extension HistoryStoreTests {
    @Test func memoryStoreSupportsEventsWithoutFilesystem() throws {
        let store = try HistoryStore.memory(), id = UUID()
        let point = HistoryReading(at: Date(timeIntervalSince1970: 1000), powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)])
        #expect(try store.readings(session: id) == [point])
    }
}

extension HistoryStoreTests {
    @Test func sessionPagesSeekStablyAcrossTiedStarts() throws {
        let store = try HistoryStore.memory(), now = Date(timeIntervalSince1970: 1000)
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        let ids = [UUID(), UUID(), UUID()].sorted { $0.uuidString > $1.uuidString }
        for id in ids { try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let first = try store.sessions(charger: "synthetic-charger", port: .c1, before: nil, limit: 2)
        #expect(first.map(\.id) == Array(ids.prefix(2)))
        let last = try store.sessions(charger: "synthetic-charger", port: .c1, before: first.last.map { HistoryCursor(started: $0.started, id: $0.id) }, limit: 2)
        #expect(last.map(\.id) == [ids[2]])
        let previous = try store.sessions(charger: "synthetic-charger", port: .c1, before: nil, after: last.first.map { HistoryCursor(started: $0.started, id: $0.id) }, limit: 2)
        #expect(previous.map(\.id) == Array(ids.prefix(2)))
    }
}

extension HistoryStoreTests {
    @Test func curvePagesSeekBackwardWithBoundedReads() throws {
        let store = try HistoryStore.memory(), id = UUID(), at = Date(timeIntervalSince1970: 1000)
        let points = (0..<5).map { HistoryReading(at: at.addingTimeInterval(Double($0)), powerCenti: $0, gapLimit: 120, afterBreak: false) }
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, points[0], nil, nil, false)] + points.dropFirst().map { .append(id, $0) })
        let first = try store.curvePage(session: id, before: nil, limit: 2)
        #expect(first == [points[4], points[3]])
        let next = try store.curvePage(session: id, before: first.last?.at, limit: 2)
        #expect(next == [points[2], points[1]])
    }
}

extension HistoryStoreTests {
    @Test func scopedAggregateSeparatesPorts() throws {
        let store = try HistoryStore.memory(), now = Date(timeIntervalSince1970: 1000)
        let first = UUID(), second = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(first, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .open(second, "synthetic-charger", .c2, UUID(), nil, 20, point, nil, nil, false)])
        #expect(try store.aggregate(charger: "synthetic-charger", port: .c1).sessionCount == 1)
        #expect(try store.aggregate(charger: "synthetic-charger", port: .c2).sessionCount == 1)
        #expect(try store.readings(session: first) == [point])
        #expect(try store.readings(session: second) == [point])
    }
}

extension HistoryStoreTests {
    @Test func writeEnforcesCapByDroppingOldestWholeClosedCurve() throws {
        let store = try HistoryStore.memory(readingCap: PortID.allCases.count), at = Date(timeIntervalSince1970: 1000)
        let first = UUID(), second = UUID()
        let points = (0..<4).map { HistoryReading(at: at.addingTimeInterval(Double($0)), powerCenti: 100, gapLimit: 120, afterBreak: false) }
        try store.apply([.open(first, "synthetic-charger", .c1, UUID(), nil, 20, points[0], nil, nil, false)] + points.dropFirst().map { .append(first, $0) } + [.close(first, .unplugged)])
        try store.apply([.open(second, "synthetic-charger", .c2, UUID(), nil, 20, points[0], nil, nil, false)] + points.dropFirst().map { .append(second, $0) })
        #expect(try store.readings(session: first).isEmpty)
        #expect(try store.readings(session: second).count == 4)
        #expect(try store.closedStats(session: first) != nil)
    }
}

extension HistoryStoreTests {
    @Test func laterWritePrunesExpiredClosedCurve() throws {
        var clock = Date(timeIntervalSince1970: 1000)
        let store = try HistoryStore.memory(clock: { clock }), id = UUID()
        let point = HistoryReading(at: clock, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .close(id, .unplugged)])
        clock.addTimeInterval(31 * 86400)
        let later = HistoryReading(at: clock, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(UUID(), "synthetic-charger", .c2, UUID(), nil, 20, later, nil, nil, false)])
        #expect(try store.readings(session: id).isEmpty)
        #expect(try store.closedStats(session: id) != nil)
    }
}

private func testHistoryStore(at url: URL) throws -> HistoryStore {
    try HistoryStore.open(at: url, clock: { Date(timeIntervalSince1970: 1000) })
}

extension HistoryStoreTests {
    @Test func newerDatabaseIsPreservedBeforeSQLiteOpen() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        do { _ = try testHistoryStore(at: url) }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seek(toOffset: 60)
        try handle.write(contentsOf: Data([0, 0, 0, 2]))
        try handle.close()
        let bytes = try Data(contentsOf: url)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions] as? Int
        var reached = false
        #expect(throws: HistoryStoreError.newerVersion) { try HistoryStore.open(at: url, openSQLite: { _ in reached = true; throw HistoryStoreError.unavailable }) }
        #expect(!reached)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions] as? Int == mode)
    }
}

extension HistoryStoreTests {
    @Test func failedEventKeepsSegmenterAndBreaksNextReading() throws {
        let store = try HistoryStore.memory(), at = Date(timeIntervalSince1970: 1000), connection = UUID()
        var segmenter = HistorySegmenter()
        let input = HistoryPortInput(port: .c1, connectionID: connection, device: nil, switchedOn: true, powerCenti: 100, threshold: 20)
        try store.apply(segmenter: &segmenter) { $0.receive(charger: "synthetic-charger", at: at, gapLimit: 120, ports: [input]) }
        #expect(throws: (any Error).self) {
            try store.apply(segmenter: &segmenter) { candidate in
                let actions = candidate.receive(charger: "synthetic-charger", at: at.addingTimeInterval(1), gapLimit: 120, ports: [input])
                return actions + actions
            }
        }
        let id = try #require(store.sessions(charger: "synthetic-charger", before: nil).first?.id)
        try store.apply(segmenter: &segmenter) { $0.interrupt() }
        #expect(try store.capture(session: id, charger: "synthetic-charger")?.trailingBreak == true)
        let next = segmenter.receive(charger: "synthetic-charger", at: at.addingTimeInterval(2), gapLimit: 120, ports: [input])
        guard case let .append(_, point) = next.first else { Issue.record("missing append"); return }
        #expect(point.afterBreak)
    }
}

extension HistoryStoreTests {
    @Test func initializationFailuresRespectRenameBoundary() throws {
        enum Injected: Error { case failure }
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        for phase in [PrivateFile.DurablePhase.fileSynced, .renamed] {
            #expect(throws: Injected.failure) {
                try HistoryStore.open(at: url, initializeFile: { target, bytes in
                    try PrivateFile.replace(target, with: bytes, temporaryPrefix: ".history-init-", exclusive: true, durable: true) { if $0 == phase { throw Injected.failure } }
                })
            }
            #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) == (phase == .renamed))
        }
        _ = try testHistoryStore(at: url)
    }
}

extension HistoryStoreTests {
    @Test func genuineHotJournalIsPreservedEvenBesideDifferentDatabase() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let original = root.appending(path: "fixture.sqlite"), journal = root.appending(path: "fixture.sqlite-journal")
        let setup = Process()
        setup.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        setup.arguments = [original.path(percentEncoded: false), "CREATE TABLE fixture(v BLOB); WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<1000) INSERT INTO fixture SELECT zeroblob(3000) FROM n;"]
        try setup.run(); setup.waitUntilExit()
        #expect(setup.terminationStatus == 0)
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["file:\(original.path(percentEncoded: false))?psow=0"]
        process.standardInput = input
        process.standardOutput = Pipe(); process.standardError = Pipe()
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() } }
        let sql = "PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA cache_size=10; PRAGMA cache_spill=1; BEGIN IMMEDIATE; UPDATE fixture SET v=randomblob(3000);\n"
        try input.fileHandleForWriting.write(contentsOf: Data(sql.utf8))
        let magic = Data([0xd9, 0xd5, 0x05, 0xf9, 0x20, 0xa1, 0x63, 0xd7])
        let deadline = Date().addingTimeInterval(5)
        var hot = false
        while Date() < deadline {
            if let bytes = try? Data(contentsOf: journal), bytes.prefix(8) == magic { hot = true; break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(hot)
        guard hot else { return }
        kill(process.processIdentifier, SIGKILL); process.waitUntilExit()
        let preserved = try Data(contentsOf: journal)
        let replay = root.appending(path: "replay.sqlite")
        try FileManager.default.copyItem(at: original, to: replay)
        try preserved.write(to: root.appending(path: "replay.sqlite-journal"))
        let verify = Process(), output = Pipe()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        verify.arguments = [replay.path(percentEncoded: false), "SELECT count(*) FROM fixture WHERE v=zeroblob(3000);"]
        verify.standardOutput = output
        try verify.run(); verify.waitUntilExit()
        let result = try output.fileHandleForReading.readToEnd()
        #expect(verify.terminationStatus == 0)
        #expect(result == Data("1000\n".utf8))
        let other = root.appending(path: "history.sqlite")
        do { _ = try testHistoryStore(at: other) }
        let otherBytes = try Data(contentsOf: other)
        let copiedJournal = root.appending(path: "history.sqlite-journal")
        try preserved.write(to: copiedJournal)
        var reached = false
        #expect(throws: HistoryStoreError.ambiguousArtifacts) { try HistoryStore.open(at: other, openSQLite: { _ in reached = true; throw HistoryStoreError.unavailable }) }
        #expect(!reached)
        #expect(try Data(contentsOf: copiedJournal) == preserved)
        #expect(try Data(contentsOf: other) == otherBytes)
        // The genuine journal also blocks its original database before SQLite opens it.
        #expect(throws: HistoryStoreError.ambiguousArtifacts) { try HistoryStore.open(at: original, openSQLite: { _ in reached = true; throw HistoryStoreError.unavailable }) }
        #expect(!reached)
        #expect(try Data(contentsOf: journal) == preserved)
    }
}

extension HistoryStoreTests {
    @Test(arguments: ["-journal", "-wal", "-shm"]) func sidecarShapesNeverReachSQLite(suffix: String) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = root.appending(path: "history.sqlite"), artifact = root.appending(path: "history.sqlite" + suffix)
        for shape in 0..<4 {
            switch shape {
            case 0: try Data("synthetic".utf8).write(to: artifact)
            case 1: try FileManager.default.createDirectory(at: artifact, withIntermediateDirectories: false)
            case 2: try FileManager.default.createSymbolicLink(atPath: artifact.path(percentEncoded: false), withDestinationPath: "missing-synthetic-target")
            default: #expect(mkfifo(artifact.path(percentEncoded: false), 0o600) == 0)
            }
            var reached = false
            #expect(throws: HistoryStoreError.ambiguousArtifacts) { try HistoryStore.open(at: db, openSQLite: { _ in reached = true; throw HistoryStoreError.unavailable }) }
            #expect(!reached)
            var info = stat()
            #expect(lstat(artifact.path(percentEncoded: false), &info) == 0)
            try FileManager.default.removeItem(at: artifact)
        }
    }
    @Test func heldWriteUsesPrivateJournalMode() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        var opened: HistorySQLite?
        let store = try HistoryStore.open(at: url, clock: { Date(timeIntervalSince1970: 1000) }, openSQLite: { path in
            let db = try HistorySQLite(path: path, flags: SQLITE_OPEN_READWRITE); opened = db; return db
        })
        let db = try #require(opened)
        try db.exec("BEGIN IMMEDIATE; INSERT INTO devices(id,name,name_key) VALUES('synthetic-id','Synthetic','synthetic');")
        defer { try? db.exec("ROLLBACK"); withExtendedLifetime(store) {} }
        let journal = root.appending(path: "history.sqlite-journal")
        var info = stat()
        #expect(lstat(journal.path(percentEncoded: false), &info) == 0)
        #expect(info.st_mode & 0o7777 == 0o600)
        #expect(info.st_uid == geteuid() && info.st_nlink == 1)
    }
}

extension HistoryStoreTests {
    @Test(arguments: [0, 16, 21, 44, 56, 68]) func malformedHeaderIsPreservedBeforeSQLiteOpen(offset: UInt64) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        do { _ = try testHistoryStore(at: url) }
        let file = try FileHandle(forWritingTo: url)
        try file.seek(toOffset: offset)
        try file.write(contentsOf: Data(offset == 16 ? [0, 3] : [0xff]))
        try file.close()
        let before = try Data(contentsOf: url)
        var reached = false
        #expect(throws: (any Error).self) { try HistoryStore.open(at: url, openSQLite: { _ in reached = true; throw HistoryStoreError.unavailable }) }
        #expect(!reached)
        #expect(try Data(contentsOf: url) == before)
    }
}

extension HistoryStoreTests {
    @Test(arguments: [0, 1, 2, 3, 4]) func unsafeDatabaseShapesArePreserved(shape: Int) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = root.appending(path: "history.sqlite"), target = root.appending(path: "synthetic-target")
        try Data("synthetic".utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path(percentEncoded: false))
        switch shape {
        case 0: try FileManager.default.createDirectory(at: db, withIntermediateDirectories: false)
        case 1: try FileManager.default.createSymbolicLink(at: db, withDestinationURL: target)
        case 2: try FileManager.default.linkItem(at: target, to: db)
        case 3: #expect(mkfifo(db.path(percentEncoded: false), 0o600) == 0)
        default:
            try Data("synthetic".utf8).write(to: db)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: db.path(percentEncoded: false))
        }
        var before = stat(), after = stat(), reached = false
        #expect(lstat(db.path(percentEncoded: false), &before) == 0)
        #expect(throws: (any Error).self) { try HistoryStore.open(at: db, openSQLite: { _ in reached = true; throw HistoryStoreError.unavailable }) }
        #expect(!reached)
        #expect(lstat(db.path(percentEncoded: false), &after) == 0)
        #expect(before.st_mode == after.st_mode && before.st_ino == after.st_ino && before.st_nlink == after.st_nlink)
        #expect(try Data(contentsOf: target) == Data("synthetic".utf8))
    }
}

extension HistoryStoreTests {
    @Test func aggregateIncludesSessionsOverlappingRangeAndClearAllRemovesDevices() throws {
        let store = try HistoryStore.memory(), id = UUID(), at = Date(timeIntervalSince1970: 1000)
        let first = HistoryReading(at: at, powerCenti: 100, gapLimit: 120, afterBreak: false)
        let second = HistoryReading(at: at.addingTimeInterval(100), powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, first, nil, nil, false), .append(id, second)])
        let device = try store.createDevice(name: "Synthetic Device")
        try store.assign(session: id, device: device.id, at: at)
        let range = DateInterval(start: at.addingTimeInterval(50), end: at.addingTimeInterval(200))
        #expect(try store.aggregate(charger: "synthetic-charger", window: .overlapping(range)).sessionCount == 1)
        #expect(try store.sessions(charger: "synthetic-charger", window: .overlapping(range), before: nil).map(\.id) == [id])
        var segmenter = HistorySegmenter()
        try store.clearAll(segmenter: &segmenter)
        #expect(try store.assignment(session: id) == nil)
        #expect(throws: (any Error).self) { try store.renameDevice(device.id, name: "Synthetic Renamed") }
    }
}

extension HistoryStoreTests {
    @Test func clearResetsStaleOpenSessionBeforeNextSnapshot() throws {
        let store = try HistoryStore.memory(), now = Date(timeIntervalSince1970: 1000)
        var segmenter = HistorySegmenter()
        let input = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 100, threshold: 20)
        try store.apply(segmenter: &segmenter) { $0.receive(charger: "synthetic-charger", at: now, gapLimit: 120, ports: [input]) }
        let old = try #require(store.sessions(charger: "synthetic-charger", before: nil).first?.id)
        try store.clearAll(segmenter: &segmenter)
        try store.apply(segmenter: &segmenter) { $0.receive(charger: "synthetic-charger", at: now.addingTimeInterval(1), gapLimit: 120, ports: [input]) }
        let fresh = try #require(store.sessions(charger: "synthetic-charger", before: nil).first?.id)
        #expect(fresh != old)
        #expect(try store.readings(session: fresh).count == 1)
    }
}

extension HistoryStoreTests {
    @Test func capturedSummaryIsScopedAndFreezesLatestReading() throws {
        let store = try HistoryStore.memory(), id = UUID(), at = Date(timeIntervalSince1970: 1000)
        let first = HistoryReading(at: at, powerCenti: 100, gapLimit: 120, afterBreak: false)
        let second = HistoryReading(at: at.addingTimeInterval(1), powerCenti: 200, gapLimit: 120, afterBreak: false)
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, first, nil, nil, false)])
        let capture = try #require(try store.capture(session: id, charger: "synthetic-charger"))
        try store.apply([.append(id, second)])
        #expect(capture.lastSample == at && capture.readingCount == 1 && capture.threshold == 20)
        #expect(try store.capture(session: id, charger: "another-synthetic-charger") == nil)
        #expect(try store.curvePage(session: id, through: capture.lastSample, before: nil, limit: 10) == [first])
    }
}

extension HistoryStoreTests {
    @Test func deviceLookupAndUnassignedFilterAreExplicit() throws {
        let store = try HistoryStore.memory(), at = Date(timeIntervalSince1970: 1000), assigned = UUID(), empty = UUID()
        let point = HistoryReading(at: at, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(assigned, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .open(empty, "synthetic-charger", .c2, UUID(), nil, 20, point, nil, nil, false)])
        let device = try store.createDevice(name: "Synthetic Device")
        try store.assign(session: assigned, device: device.id, at: at)
        #expect(try store.devices() == [device])
        #expect(try store.device(id: device.id) == device)
        #expect(try store.sessions(charger: "synthetic-charger", unassigned: true, before: nil).map(\.id) == [empty])
        #expect(try store.aggregate(charger: "synthetic-charger", unassigned: true).sessionCount == 1)
    }
}

extension HistoryStoreTests {
    @Test func rolloverPreservesManualAssignmentTime() throws {
        let store = try HistoryStore.memory(), at = Date(timeIntervalSince1970: 1000), old = UUID(), next = UUID()
        let first = HistoryReading(at: at, powerCenti: 100, gapLimit: 120, afterBreak: false)
        let second = HistoryReading(at: at.addingTimeInterval(1), powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(old, "synthetic-charger", .c1, UUID(), nil, 20, first, nil, nil, false)])
        let device = try store.createDevice(name: "Synthetic Device")
        try store.assign(session: old, device: device.id, at: at)
        try store.apply([.close(old, .readingLimit), .open(next, "synthetic-charger", .c1, UUID(), nil, 20, second, old, first, false)])
        #expect(try store.assignment(session: next) == .manual(device.id, at))
    }
    @Test func conflictingManualAssignmentsUseLatestAndRespectExplicitClear() throws {
        let store = try HistoryStore.memory(), at = Date(timeIntervalSince1970: 1000)
        let first = UUID(), second = UUID(), guessed = UUID(), cleared = UUID()
        let key = DeviceKey(vendorID: 0xEEEE, productID: 0xFFFF)
        let point = HistoryReading(at: at, powerCenti: 100, gapLimit: 120, afterBreak: false)
        for id in [first, second, cleared] { try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let a = try store.createDevice(name: "Synthetic A"), b = try store.createDevice(name: "Synthetic B")
        try store.apply([.identify(first, key), .identify(second, key)])
        try store.assign(session: first, device: a.id, at: at)
        try store.assign(session: second, device: b.id, at: at.addingTimeInterval(1))
        try store.clearAssignment(session: cleared)
        try store.apply([.open(guessed, "synthetic-charger", .c2, UUID(), key, 20, point, nil, nil, false), .identify(cleared, key)])
        #expect(try store.assignment(session: guessed) == .guessed(b.id))
        #expect(try store.assignment(session: cleared) == .unassigned)
    }
}

extension HistoryStoreTests {
    @Test func initializationRemovesOnlyVerifiedPrivateStages() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stage = root.appending(path: ".history-init-\(UUID().uuidString).tmp")
        let unexpected = root.appending(path: ".history-init-not-a-uuid.tmp")
        try Data("synthetic".utf8).write(to: stage)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stage.path(percentEncoded: false))
        try Data("synthetic".utf8).write(to: unexpected)
        let url = root.appending(path: "history.sqlite")
        #expect(throws: HistoryStoreError.ambiguousArtifacts) { try testHistoryStore(at: url) }
        #expect(FileManager.default.fileExists(atPath: stage.path(percentEncoded: false)))
        try FileManager.default.removeItem(at: unexpected)
        _ = try testHistoryStore(at: url)
        #expect(!FileManager.default.fileExists(atPath: stage.path(percentEncoded: false)))
    }
}

extension HistoryStoreTests {
    @Test func staleSessionActionsFailRatherThanSucceedSilently() throws {
        let store = try HistoryStore.memory(), missing = UUID()
        #expect(throws: (any Error).self) { try store.apply([.interrupt(missing)]) }
        #expect(throws: (any Error).self) { try store.apply([.close(missing, .monitoringReset)]) }
        #expect(throws: (any Error).self) { try store.apply([.identify(missing, DeviceKey(vendorID: 0xEEEE, productID: 0xFFFF))]) }
    }
}

extension HistoryStoreTests {
    @Test func unexpectedStageBesideDatabaseIsPreservedAndRefused() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        do { _ = try testHistoryStore(at: url) }
        let stage = root.appending(path: ".history-init-unexpected.tmp")
        try Data("synthetic".utf8).write(to: stage)
        let before = try Data(contentsOf: url)
        var reached = false
        #expect(throws: HistoryStoreError.ambiguousArtifacts) { try HistoryStore.open(at: url, openSQLite: { _ in reached = true; throw HistoryStoreError.unavailable }) }
        #expect(!reached)
        #expect(try Data(contentsOf: url) == before)
        #expect(try Data(contentsOf: stage) == Data("synthetic".utf8))
    }
}

extension HistoryStoreTests {
    @Test func validStageBesideExistingDatabaseRemainsInPlace() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        do { _ = try testHistoryStore(at: url) }
        let stage = root.appending(path: ".history-init-\(UUID().uuidString).tmp")
        try Data("synthetic".utf8).write(to: stage)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stage.path(percentEncoded: false))
        _ = try testHistoryStore(at: url)
        #expect(try Data(contentsOf: stage) == Data("synthetic".utf8))
    }
    @Test func conflictingAssignmentsBreakTimestampTiesBySessionID() throws {
        let store = try HistoryStore.memory(), at = Date(timeIntervalSince1970: 1000), ids = [UUID(), UUID()].sorted { $0.uuidString < $1.uuidString }, fresh = UUID()
        let key = DeviceKey(vendorID: 0xEEEE, productID: 0xFFFF), point = HistoryReading(at: at, powerCenti: 100, gapLimit: 120, afterBreak: false)
        for id in ids { try store.apply([.open(id, "synthetic-charger", .c1, UUID(), key, 20, point, nil, nil, false)]) }
        let a = try store.createDevice(name: "Synthetic A"), b = try store.createDevice(name: "Synthetic B")
        try store.assign(session: ids[0], device: a.id, at: at); try store.assign(session: ids[1], device: b.id, at: at)
        try store.apply([.open(fresh, "synthetic-charger", .c2, UUID(), key, 20, point, nil, nil, false)])
        #expect(try store.assignment(session: fresh) == .guessed(b.id))
    }
}

extension HistoryStoreTests {
    @Test(arguments: [0, 1, 2, 3, 4]) func unsafeStageShapesRemainUntouched(shape: Int) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let stage = root.appending(path: ".history-init-\(UUID().uuidString).tmp"), target = root.appending(path: "synthetic-target")
        try Data("synthetic".utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path(percentEncoded: false))
        switch shape {
        case 0: try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        case 1: try FileManager.default.createSymbolicLink(at: stage, withDestinationURL: target)
        case 2: try FileManager.default.linkItem(at: target, to: stage)
        case 3: #expect(mkfifo(stage.path(percentEncoded: false), 0o600) == 0)
        default:
            try Data("synthetic".utf8).write(to: stage)
            try FileManager.default.setAttributes([.posixPermissions: 0o4600], ofItemAtPath: stage.path(percentEncoded: false))
        }
        var before = stat(), after = stat()
        #expect(lstat(stage.path(percentEncoded: false), &before) == 0)
        #expect(throws: HistoryStoreError.ambiguousArtifacts) { try testHistoryStore(at: root.appending(path: "history.sqlite")) }
        #expect(lstat(stage.path(percentEncoded: false), &after) == 0)
        #expect(before.st_ino == after.st_ino && before.st_mode == after.st_mode && before.st_nlink == after.st_nlink)
        #expect(try Data(contentsOf: target) == Data("synthetic".utf8))
    }
}

extension HistoryStoreTests {
    @Test func statsCanBeConstructedAcrossTargets() {
        let stats = HistoryStats(energyCentiwattSeconds: 0, observedSeconds: 0, elapsedSeconds: 0, hasGaps: false, peakCentiwatts: nil, p25: nil, p50: nil, p75: nil, holdingSeconds: 0, fullSpeedSeconds: 0, taperingSeconds: 0, meetsMinimums: false)
        #expect(stats.energyCentiwattSeconds == 0 && !stats.meetsMinimums)
    }
}

extension HistoryStoreTests {
    @Test func truncatedDatabaseIsPreservedBeforeSQLiteOpen() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        do { _ = try testHistoryStore(at: url) }
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 100)
        try file.close()
        let before = try Data(contentsOf: url)
        var reached = false
        #expect(throws: HistoryStoreError.invalidDatabase) { try HistoryStore.open(at: url, openSQLite: { _ in reached = true; throw HistoryStoreError.unavailable }) }
        #expect(!reached)
        #expect(try Data(contentsOf: url) == before)
    }
}

extension HistoryStoreTests {
    @Test func wrongDatabaseOwnerIsRejectedBeforeSQLiteOpen() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        do { _ = try testHistoryStore(at: url) }
        let before = try Data(contentsOf: url)
        var reached = false
        #expect(throws: HistoryStoreError.invalidDatabase) {
            try HistoryStore.open(at: url, databaseOwner: { _ in false }, openSQLite: { _ in reached = true; throw HistoryStoreError.unavailable })
        }
        #expect(!reached)
        #expect(try Data(contentsOf: url) == before)
    }
}

extension HistoryStoreTests {
    @Test func referenceDateBoundaryKeepsIncrementalAndClosedStatisticsConsistent() throws {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000.0000001)
        let gap = PollPolicy.maxReadingGap(closed: .m5)
        let first = HistoryReading(at: start, powerCenti: 100, gapLimit: gap, afterBreak: false)
        let second = HistoryReading(at: start.addingTimeInterval(gap), powerCenti: 100, gapLimit: gap, afterBreak: false)
        let store = try HistoryStore.memory(clock: { start }), id = UUID()
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, first, nil, nil, false), .append(id, second), .close(id, .unplugged)])
        let capture = try #require(try store.capture(session: id, charger: "synthetic-charger"))
        let aggregate = try store.aggregate(charger: "synthetic-charger")
        let stats = try #require(capture.closedStats)
        #expect(stats.observedSeconds == gap && stats.energyCentiwattSeconds == 100 * gap)
        #expect(capture.energyCentiwattSeconds == stats.energyCentiwattSeconds && aggregate.energyCentiwattSeconds == stats.energyCentiwattSeconds)
        #expect(!capture.intervalGap && !aggregate.hasGaps && !stats.hasGaps)
        let range = DateInterval(start: second.at, end: second.at)
        let listed = try #require(store.sessions(charger: "synthetic-charger", window: .overlapping(range), before: nil).first)
        #expect(listed.started == first.at && listed.lastSample == second.at && listed.ended == second.at)
        #expect(try store.curvePage(session: id, through: second.at, before: nil) == [second, first])
        let device = try store.createDevice(name: "Synthetic Device")
        try store.assign(session: id, device: device.id, at: start)
        #expect(try store.assignment(session: id) == .manual(device.id, start))
    }
    @Test func renamingDevicePrunesExpiredSummariesWithoutRecording() throws {
        var now = Date(timeIntervalSinceReferenceDate: 1000)
        let store = try HistoryStore.memory(clock: { now }), id = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .close(id, .unplugged)])
        let device = try store.createDevice(name: "Synthetic Device")
        now.addTimeInterval(HistoryPolicy.sessionRetention + 86_400)
        try store.renameDevice(device.id, name: "Synthetic Renamed")
        #expect(try store.capture(session: id, charger: "synthetic-charger") == nil)
    }
    @Test func expiredManualTrainerCannotLabelNewSession() throws {
        var now = Date(timeIntervalSinceReferenceDate: 1000)
        let store = try HistoryStore.memory(clock: { now }), old = UUID(), fresh = UUID()
        let key = DeviceKey(vendorID: 0xEEEE, productID: 0xFFFF)
        let first = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(old, "synthetic-charger", .c1, UUID(), key, 20, first, nil, nil, false), .close(old, .unplugged)])
        let device = try store.createDevice(name: "Synthetic Device")
        try store.assign(session: old, device: device.id, at: now)
        now.addTimeInterval(HistoryPolicy.sessionRetention + 86_400)
        let next = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(fresh, "synthetic-charger", .c1, UUID(), key, 20, next, nil, nil, false)])
        #expect(try store.assignment(session: fresh) == .untouched)
        #expect(try store.capture(session: old, charger: "synthetic-charger") == nil)
    }
}

extension HistoryStoreTests {
    @Test func failedLabelMutationRollsBackPruningAndDoesNotAdvanceSchedule() throws {
        var now = Date(timeIntervalSinceReferenceDate: 1000)
        let store = try HistoryStore.memory(clock: { now }), id = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .close(id, .unplugged)])
        let a = try store.createDevice(name: "Synthetic A"), b = try store.createDevice(name: "Synthetic B")
        now.addTimeInterval(HistoryPolicy.sessionRetention + 86_400)
        #expect(throws: (any Error).self) { try store.renameDevice(a.id, name: b.name) }
        #expect(try store.capture(session: id, charger: "synthetic-charger") != nil)
        try store.renameDevice(a.id, name: "Synthetic Renamed")
        #expect(try store.capture(session: id, charger: "synthetic-charger") == nil)
    }
    @Test func expiredManualTrainerCannotLabelLateIdentification() throws {
        var now = Date(timeIntervalSinceReferenceDate: 1000)
        let store = try HistoryStore.memory(clock: { now }), old = UUID(), active = UUID()
        let key = DeviceKey(vendorID: 0xEEEE, productID: 0xFFFF)
        let first = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(old, "synthetic-charger", .c1, UUID(), key, 20, first, nil, nil, false), .close(old, .unplugged), .open(active, "synthetic-charger", .c2, UUID(), nil, 20, first, nil, nil, false)])
        let device = try store.createDevice(name: "Synthetic Device")
        try store.assign(session: old, device: device.id, at: now)
        now.addTimeInterval(HistoryPolicy.sessionRetention + 86_400)
        try store.apply([.identify(active, key)])
        #expect(try store.assignment(session: active) == .untouched)
        #expect(try store.capture(session: old, charger: "synthetic-charger") == nil)
    }
}

extension HistoryStoreTests {
    @Test func duePruningRemovesNewlyClosedExpiredSession() throws {
        var now = Date(timeIntervalSinceReferenceDate: 1000)
        let store = try HistoryStore.memory(clock: { now }), id = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)])
        now.addTimeInterval(HistoryPolicy.sessionRetention + 86_400)
        try store.apply([.close(id, .monitoringReset)])
        #expect(try store.capture(session: id, charger: "synthetic-charger") == nil)
    }
}

extension HistoryStoreTests {
    @Test func expiredTrainerIsExcludedBetweenHourlyPruneCycles() throws {
        var now = Date(timeIntervalSinceReferenceDate: 1000)
        let store = try HistoryStore.memory(clock: { now }), old = UUID(), fresh = UUID()
        let key = DeviceKey(vendorID: 0xEEEE, productID: 0xFFFF)
        let first = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(old, "synthetic-charger", .c1, UUID(), key, 20, first, nil, nil, false), .close(old, .unplugged)])
        let device = try store.createDevice(name: "Synthetic Device")
        try store.assign(session: old, device: device.id, at: now)
        now.addTimeInterval(HistoryPolicy.sessionRetention - 1)
        try store.renameDevice(device.id, name: "Synthetic Renamed")
        now.addTimeInterval(2)
        let next = HistoryReading(at: now, powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(fresh, "synthetic-charger", .c2, UUID(), key, 20, next, nil, nil, false)])
        #expect(try store.assignment(session: fresh) == .untouched)
    }
}

extension HistoryStoreTests {
    @Test func sessionOverviewIncludesRetainedCurveAndDeviceWithoutDetailQueries() throws {
        let store = try HistoryStore.memory(), id = UUID(), now = Date()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)])
        let device = try store.createAndAssign(name: "Synthetic Device", session: id, at: now)
        let summary = try #require(try store.sessions(charger: "synthetic-charger", before: nil).first)
        #expect(summary.curveRetained)
        #expect(summary.device == device)
    }
}

extension HistoryStoreTests {
    @Test func digestGroupsWholeOverlappingSessionsAcrossPorts() throws {
        let store = try HistoryStore.memory(), now = Date(), a = UUID(), b = UUID(), c = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try store.apply([.open(a, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .open(b, "synthetic-charger", .c2, UUID(), nil, 20, point, nil, nil, false), .open(c, "synthetic-other", .c1, UUID(), nil, 20, point, nil, nil, false)])
        let device = try store.createAndAssign(name: "Synthetic Device", session: a, at: now)
        try store.assign(session: b, device: device.id, at: now)
        try store.assign(session: c, device: device.id, at: now)
        let digest = try store.deviceDigest(charger: "synthetic-charger", window: .overlapping(DateInterval(start: now.addingTimeInterval(-1), end: now)))
        #expect(digest.count == 1)
        #expect(digest.first?.device == device)
        #expect(digest.first?.aggregate.sessionCount == 2)
    }
}

extension HistoryStoreTests {
    @Test func actualCurvePageSQLUsesPrimaryKeySeekWithoutTemporarySort() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "history.sqlite")
        let store = try testHistoryStore(at: path)
        _ = store
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(path.path(percentEncoded: false), &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        let handle = try #require(db); defer { sqlite3_close(handle) }
        for before in [false, true] {
            let sql = "EXPLAIN QUERY PLAN " + HistoryStore.curvePageSQL(through: true, before: before)
            var statement: OpaquePointer?
            #expect(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK)
            let query = try #require(statement); defer { sqlite3_finalize(query) }
            var details: [String] = []
            while sqlite3_step(query) == SQLITE_ROW { if let text = sqlite3_column_text(query, 3) { details.append(String(cString: text)) } }
            #expect(details.contains { $0.contains("SEARCH readings USING INDEX") && $0.contains("session_id=?") && $0.contains("at<?") })
            #expect(!details.contains { $0.contains("TEMP B-TREE") })
        }
    }
}

extension HistoryStoreTests {
    @Test func panelFindsOpenSessionAfterClockMovesBackwards() throws {
        let store = try HistoryStore.memory(), open = UUID(), closed = UUID()
        let later = HistoryReading(at: Date(timeIntervalSince1970: 2000), powerCenti: 100, gapLimit: 120, afterBreak: false)
        let earlier = HistoryReading(at: Date(timeIntervalSince1970: 1000), powerCenti: 100, gapLimit: 120, afterBreak: false)
        try store.apply([.open(closed, "synthetic-charger", .c1, UUID(), nil, 20, later, nil, nil, false), .close(closed, .gap), .open(open, "synthetic-charger", .c1, UUID(), nil, 20, earlier, nil, nil, false)])
        let rows = try store.sessions(charger: "synthetic-charger", port: .c1, before: nil, limit: 1, open: true)
        #expect(rows.first?.id == open)
    }
}

extension HistoryStoreTests {
    @Test func monthWindowsDoNotCountASessionTwice() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let boundary = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1))!
        let now = boundary.addingTimeInterval(3 * 86_400), a = UUID(), b = UUID()
        let store = try HistoryStore.memory(clock: { now })
        let first = HistoryReading(at: boundary.addingTimeInterval(-60), powerCenti: 100, gapLimit: 3600, afterBreak: false)
        let next = HistoryReading(at: boundary.addingTimeInterval(60), powerCenti: 100, gapLimit: 3600, afterBreak: false)
        try store.apply([.open(a, "synthetic-charger", .c1, UUID(), nil, 20, first, nil, nil, false), .append(a, next), .close(a, .unplugged), .open(b, "synthetic-charger", .c2, UUID(), nil, 20, next, nil, nil, false), .close(b, .unplugged)])
        let device = try store.createAndAssign(name: "Synthetic Device", session: a, at: now)
        try store.assign(session: b, device: device.id, at: now)
        let previous = HistoryRange.month(HistoryMonth(year: 2026, month: 11)).window(now: now, earliest: nil, calendar: calendar)
        let current = HistoryRange.thisMonth.window(now: now, earliest: nil, calendar: calendar)
        let all = HistoryWindow.overlapping(DateInterval(start: first.at, end: now))
        #expect(try store.sessions(charger: "synthetic-charger", window: previous, before: nil).map(\.id) == [a])
        #expect(try store.sessions(charger: "synthetic-charger", window: current, before: nil).map(\.id) == [b])
        let earlier = try store.aggregate(charger: "synthetic-charger", window: previous), later = try store.aggregate(charger: "synthetic-charger", window: current), combined = try store.aggregate(charger: "synthetic-charger", window: all)
        #expect(earlier.sessionCount == 1 && later.sessionCount == 1 && combined.sessionCount == 2)
        let oldDigest = try #require(store.deviceDigest(charger: "synthetic-charger", window: previous).first?.aggregate)
        let newDigest = try #require(store.deviceDigest(charger: "synthetic-charger", window: current).first?.aggregate)
        let totalDigest = try #require(store.deviceDigest(charger: "synthetic-charger", window: all).first?.aggregate)
        #expect(oldDigest.sessionCount == 1 && newDigest.sessionCount == 1)
        #expect(oldDigest.energyCentiwattSeconds == 12_000 && newDigest.energyCentiwattSeconds == 0)
        #expect(oldDigest.sessionCount + newDigest.sessionCount == totalDigest.sessionCount)
        #expect(oldDigest.energyCentiwattSeconds + newDigest.energyCentiwattSeconds == totalDigest.energyCentiwattSeconds)
    }
    @Test func earliestSessionStartIsPerCharger() throws {
        let store = try HistoryStore.memory(), now = Date(timeIntervalSinceReferenceDate: 900_000)
        #expect(try store.earliestSessionStart(charger: "synthetic-charger") == nil)
        let a = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        let b = HistoryReading(at: now.addingTimeInterval(-100), powerCenti: 100, gapLimit: 60, afterBreak: false)
        let c = HistoryReading(at: now.addingTimeInterval(-200), powerCenti: 100, gapLimit: 60, afterBreak: false)
        try store.apply([.open(UUID(), "synthetic-charger", .c1, UUID(), nil, 20, a, nil, nil, false), .open(UUID(), "synthetic-charger", .c2, UUID(), nil, 20, b, nil, nil, false), .open(UUID(), "synthetic-other", .c1, UUID(), nil, 20, c, nil, nil, false)])
        #expect(try store.earliestSessionStart(charger: "synthetic-charger") == b.at)
    }
    @Test func closedSummaryIsKeptUntilRetentionEnds() throws {
        let start = Date(timeIntervalSinceReferenceDate: 900_000), id = UUID()
        let store = try HistoryStore.memory(clock: { start })
        let point = HistoryReading(at: start, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .close(id, .unplugged)])
        try store.prune(now: start.addingTimeInterval(HistoryPolicy.sessionRetention - 1))
        #expect(try store.capture(session: id, charger: "synthetic-charger") != nil)
        try store.prune(now: start.addingTimeInterval(HistoryPolicy.sessionRetention + 1))
        #expect(try store.capture(session: id, charger: "synthetic-charger") == nil)
    }
}

private let splitCharger = "synthetic-charger"
private let splitKey = DeviceKey(vendorID: 0xFFFF, productID: 0xFFFF)

@discardableResult
func syntheticSplitSession(_ store: HistoryStore, end: Date, count: Int = 5, key: DeviceKey? = nil,
                           interruption: Int? = nil, reason: HistoryCloseReason? = .unplugged) throws -> HistoryCapture {
    let id = UUID()
    var actions: [HistoryAction] = []
    for i in 0..<count {
        let reading = HistoryReading(at: end.addingTimeInterval(Double(i - count + 1) * 10),
                                     powerCenti: 100 * (i % 10 + 1), gapLimit: 10, afterBreak: i == interruption)
        actions.append(i == 0 ? .open(id, splitCharger, .c1, UUID(), key, 70, reading, nil, nil, true) : .append(id, reading))
    }
    if let reason { actions += [.interrupt(id), .close(id, reason)] }
    try store.apply(actions)
    return try #require(try store.capture(session: id, charger: splitCharger))
}

extension HistoryStoreTests {
    @Test(arguments: [1, 2, 3, 4], [true, false])
    func splitPreservesIntervalsAndOuterEdges(_ cut: Int, _ interrupted: Bool) throws {
        let end = Date(timeIntervalSinceReferenceDate: 900_000.1234567)
        let store = try HistoryStore.memory(clock: { end })
        let original = try syntheticSplitSession(store, end: end, interruption: interrupted ? 2 : nil)
        let rows = try store.readings(session: original.id)
        let id = try store.split(charger: splitCharger, expected: original, boundary: rows[cut].at, placement: nil)
        let gap = interrupted && cut == 2
        var total = 0.0
        for (session, range, leading, trailing) in [(original.id, 0..<cut, true, gap), (id, cut..<5, gap, true)] {
            let part = try #require(try store.capture(session: session, charger: splitCharger))
            let points = range.map { i in
                HistoryReading(at: rows[i].at, powerCenti: rows[i].powerCenti, gapLimit: 10, afterBreak: interrupted && i == 2 && i != cut)
            }
            #expect(try store.readings(session: session) == points)
            #expect(part.started == points.first?.at && part.lastSample == points.last?.at && part.ended == part.lastSample)
            #expect(part.reason == (session == id ? .unplugged : .manualSplit))
            #expect(part.leadingBreak == leading && part.trailingBreak == trailing && part.readingCount == points.count)
            #expect(part.predecessor == nil && part.threshold == 70 && part.port == .c1)
            #expect(part.intervalGap == (interrupted && range.contains(1) && range.contains(2)))
            #expect(part.closedStats == HistoryStats.compute(readings: points, threshold: 70, leadingBreak: leading, trailingBreak: trailing))
            var energy = 0.0
            for i in range.dropFirst() where !interrupted || i != 2 { energy += Double(i * 100 + 50) * 10 }
            #expect(part.energyCentiwattSeconds == energy)
            total += energy
        }
        #expect(original.energyCentiwattSeconds - total == (gap ? 0 : Double(cut * 100 + 50) * 10))
        #expect(throws: SplitProblem.self) { try store.split(charger: splitCharger, expected: original, boundary: rows[cut].at, placement: nil) }
        let repeatID = cut == 1 ? id : original.id
        let again = try #require(try store.capture(session: repeatID, charger: splitCharger))
        _ = try store.split(charger: splitCharger, expected: again, boundary: again.lastSample, placement: nil)
        #expect(try store.aggregate(charger: splitCharger).sessionCount == 3)
    }

    @Test(arguments: SplitSide.allCases, ["manual", "guessed", "automatic", "untouched", "unassigned"])
    func splitAttributionAndFutureLearning(_ placement: SplitSide, _ source: String) throws {
        let now = Date(timeIntervalSinceReferenceDate: 900_000.25)
        let store = try HistoryStore.memory(clock: { now })
        let name = try store.createDevice(name: "Synthetic Device")
        if source == "guessed" {
            let seed = try syntheticSplitSession(store, end: now.addingTimeInterval(-200), key: splitKey)
            _ = try store.createAndAssign(name: "Synthetic Other", session: seed.id, at: seed.lastSample)
        }
        if source == "guessed" || source == "automatic" {
            let seed = try syntheticSplitSession(store, end: now.addingTimeInterval(-100), key: splitKey)
            try store.assign(session: seed.id, device: name.id, at: seed.lastSample)
        }
        let session = try syntheticSplitSession(store, end: now, key: splitKey)
        if source == "manual" { try store.assign(session: session.id, device: name.id, at: now) }
        if source == "unassigned" { try store.clearAssignment(session: session.id) }
        let original = try #require(try store.capture(session: session.id, charger: splitCharger))
        let assignments: [String: HistoryAssignment] = ["manual": .manual(name.id, now), "guessed": .guessed(name.id),
            "automatic": .automatic(name.id), "unassigned": .unassigned, "untouched": .untouched]
        #expect(original.assignment == assignments[source])
        #expect(throws: SplitProblem.placement) { try store.split(charger: splitCharger, expected: original, boundary: now, placement: nil) }
        let id = try store.split(charger: splitCharger, expected: original, boundary: now, placement: placement)
        let moved = placement == .later && (source == "automatic" || source == "guessed")
        for (side, sessionID) in [(SplitSide.earlier, session.id), (.later, id)] {
            let part = try #require(try store.capture(session: sessionID, charger: splitCharger))
            #expect(part.key == (placement == side ? splitKey : nil))
            #expect(part.assignment == ((side == .later) == moved ? original.assignment : .untouched))
        }
        let next = try syntheticSplitSession(store, end: now.addingTimeInterval(100), key: splitKey)
        let trained = source == "manual" && placement == .earlier || source == "automatic"
        #expect(next.assignment == (source == "guessed" ? .guessed(name.id) : trained ? .automatic(name.id) : .untouched))
    }

    @Test func splitRefusesExpiredAndInvalidBoundariesWithoutPruning() throws {
        let end = Date(timeIntervalSinceReferenceDate: 900_000.5)
        var clock = end.addingTimeInterval(HistoryPolicy.readingRetention - 40)
        let store = try HistoryStore.memory(clock: { clock })
        let source = try syntheticSplitSession(store, end: end)
        func split(_ boundary: Date, charger: String = splitCharger, placement: SplitSide? = nil) throws -> UUID {
            try store.split(charger: charger, expected: source, boundary: boundary, placement: placement)
        }
        #expect(throws: SplitProblem.changed) { try split(end, charger: "synthetic-other") }
        #expect(throws: SplitProblem.placement) { try split(end, placement: .earlier) }
        for date in [source.started, end.addingTimeInterval(-0.01), end.addingTimeInterval(1)] {
            #expect(throws: SplitProblem.boundary) { try split(date) }
        }
        clock = end.addingTimeInterval(HistoryPolicy.readingRetention + 0.01)
        #expect(throws: SplitProblem.expired) { try split(end) }
        clock = end.addingTimeInterval(HistoryPolicy.readingRetention)
        #expect(throws: SplitProblem.earlierExpired) { try split(end) }
        #expect(try store.capture(session: source.id, charger: splitCharger) == source)
        clock = clock.addingTimeInterval(-10)
        _ = try split(end)
        var segmenter = HistorySegmenter()
        try store.clearAll(segmenter: &segmenter)
        #expect(throws: SplitProblem.changed) { try split(end) }
    }

    @Test func splitValidatesRawColumnsRollsBackAndReopensAcrossMonths() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        let calendar = Calendar(identifier: .gregorian)
        let month = HistoryMonth(year: 2026, month: 2)
        let cut = month.start(calendar: calendar), end = cut.addingTimeInterval(20)
        let original: HistoryCapture, later: UUID
        do {
            let store = try HistoryStore.open(at: url, clock: { end })
            let source = try syntheticSplitSession(store, end: end)
            let device = try store.createAndAssign(name: "Synthetic Device", session: source.id, at: cut)
            original = try #require(try store.capture(session: source.id, charger: splitCharger))
            let rows = try store.readings(session: original.id)
            let db = try HistorySQLite(path: url.path(percentEncoded: false), flags: SQLITE_OPEN_READWRITE)
            for (set, expected) in [("catalog_key='bad'", SplitProblem.key), ("catalog_key=x'464646463A46464646'", .key),
                ("catalog_key=CAST(x'464646463A4646464600FF' AS TEXT)", .key), ("catalog_key='FFFF:FFFF'||char(0)||'bad'", .key),
                ("retained_count=1", .missing), ("predecessor_gap=1", .predecessor), ("end_reason='unexpected'", .reason),
                ("last_sample=0", .endpoints), ("closed_stats=NULL", .stats), ("assignment_source='automatic',assignment_time=NULL", .inferred)] {
                try db.exec("CREATE TEMP TABLE backup AS SELECT * FROM sessions; UPDATE sessions SET " + set)
                let current = try #require(try store.capture(session: source.id, charger: splitCharger))
                #expect(throws: expected) { try store.split(charger: splitCharger, expected: current, boundary: cut, placement: nil) }
                try db.exec("DELETE FROM sessions; INSERT INTO sessions SELECT * FROM backup; DROP TABLE backup")
            }
            try db.exec("CREATE TEMP TABLE saved AS SELECT * FROM readings; DELETE FROM readings WHERE at=(SELECT min(at) FROM readings)")
            #expect(throws: SplitProblem.missing) { try store.split(charger: splitCharger, expected: original, boundary: cut, placement: nil) }
            try db.exec("DELETE FROM readings; INSERT INTO readings SELECT * FROM saved; DROP TABLE saved")
            try db.exec("CREATE TRIGGER fail_split BEFORE UPDATE OF closed_stats ON sessions BEGIN SELECT RAISE(ABORT,'synthetic'); END")
            #expect(throws: HistoryStoreError.self) { try store.split(charger: splitCharger, expected: original, boundary: cut, placement: nil) }
            #expect(try store.capture(session: source.id, charger: splitCharger) == original)
            #expect(try store.readings(session: source.id) == rows)
            #expect(try store.aggregate(charger: splitCharger).sessionCount == 1)
            try db.exec("DROP TRIGGER fail_split")
            later = try store.split(charger: splitCharger, expected: original, boundary: cut, placement: nil)
            let earlierWindow = HistoryRange.month(month.previous).window(now: end, earliest: nil, calendar: calendar)
            let laterWindow = HistoryRange.thisMonth.window(now: end, earliest: nil, calendar: calendar)
            #expect(try store.aggregate(charger: splitCharger, device: device.id, window: earlierWindow).energyCentiwattSeconds == 1500)
            #expect(try store.aggregate(charger: splitCharger, unassigned: true, window: laterWindow).energyCentiwattSeconds == 8000)
        }
        let reopened = try HistoryStore.open(at: url, clock: { end })
        #expect(try reopened.readings(session: original.id).count == 2)
        #expect(try reopened.readings(session: later).count == 3)
        #expect(try reopened.closedStats(session: later)?.energyCentiwattSeconds == 8000)
    }
}

extension HistoryStoreTests {
    @Test func splitRequiresCompleteClosedStandaloneSession() throws {
        let end = Date(timeIntervalSinceReferenceDate: 900_000)
        let store = try HistoryStore.memory(clock: { end })
        let active = try syntheticSplitSession(store, end: end, reason: nil)
        let short = try syntheticSplitSession(store, end: end, count: 1)
        let limit = try syntheticSplitSession(store, end: end, reason: .readingLimit)
        let source = try syntheticSplitSession(store, end: end)
        let last = try #require(try store.readings(session: source.id).last)
        let child = UUID(), next = HistoryReading(at: end.addingTimeInterval(1), powerCenti: 100, gapLimit: 10, afterBreak: false)
        try store.apply([.open(child, splitCharger, .c1, UUID(), nil, 70, next, source.id, last, false), .close(child, .gap)])
        let successor = try #require(try store.capture(session: child, charger: splitCharger))
        for (capture, problem) in [(active, SplitProblem.active), (short, .short), (limit, .limit), (source, .successor), (successor, .predecessor)] {
            #expect(try store.splitEligibility(charger: splitCharger, expected: capture, now: end) == problem)
            #expect(throws: problem) { try store.split(charger: splitCharger, expected: capture, boundary: end, placement: nil) }
        }
        let expiry = end.addingTimeInterval(HistoryPolicy.sessionRetention)
        try store.prune(now: expiry)
        let summary = try #require(try store.capture(session: source.id, charger: splitCharger))
        #expect(summary.splitProblem(now: expiry) == .missing)
        try store.prune(now: expiry.addingTimeInterval(0.125))
        #expect(try store.capture(session: source.id, charger: splitCharger) == nil)
    }
}

extension HistoryStoreTests {
    @Test(arguments: [true, false])
    func swapTransactionRecoveryAndManualCorrection(_ fail: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        let base = Date(timeIntervalSinceReferenceDate: 900_000), connection = UUID()
        do {
            let store = try HistoryStore.open(at: url, clock: { base })
            var engine = HistorySegmenter()
            func apply(_ second: Double, identified: Bool = false, injectFailure: Bool = false) throws {
                let input = HistoryPortInput(port: .c1, connectionID: connection, device: identified ? splitKey : nil,
                                             switchedOn: true, powerCenti: identified ? 1000 : 50, threshold: 20)
                try store.apply(segmenter: &engine) { candidate in
                    let actions = candidate.receive(charger: splitCharger, at: base.addingTimeInterval(second), gapLimit: 300, ports: [input])
                    if injectFailure {
                        guard case .close(_, .suspectedSwap) = actions.first else { Issue.record(); return actions }
                        return actions + actions
                    }
                    return actions
                }
            }
            try apply(0)
            try apply(300)
            if fail {
                #expect(throws: HistoryStoreError.self) { try apply(305, identified: true, injectFailure: true) }
                let rows = try store.sessions(charger: splitCharger, before: nil)
                try #require(rows.count == 1)
                let original = try #require(try store.capture(session: rows[0].id, charger: splitCharger))
                #expect(original.reason == nil && original.key == nil && original.readingCount == 2)
            }
            try apply(310, identified: true)
            try apply(315, identified: true)
        }
        let store = try HistoryStore.open(at: url, clock: { base })
        let rows = try store.sessions(charger: splitCharger, before: nil)
        try #require(rows.count == (fail ? 1 : 2))
        let recovered = try #require(try store.capture(session: rows[0].id, charger: splitCharger))
        #expect(recovered.reason == .monitoringReset && recovered.key == splitKey)
        let readings = try store.readings(session: recovered.id)
        #expect(readings.map { $0.at.timeIntervalSince(base) } == (fail ? [0, 300, 310, 315] : [310, 315]))
        if fail {
            #expect(readings[2].afterBreak && recovered.energyCentiwattSeconds == 20000)
        } else {
            let earlier = try #require(try store.capture(session: rows[1].id, charger: splitCharger))
            #expect(earlier.reason == .suspectedSwap && earlier.key == nil)
            let later = try store.split(charger: splitCharger, expected: earlier, boundary: earlier.lastSample, placement: nil)
            #expect(try store.capture(session: later, charger: splitCharger)?.reason == .suspectedSwap)
            #expect(try store.capture(session: earlier.id, charger: splitCharger)?.reason == .manualSplit)
            #expect(try store.capture(session: recovered.id, charger: splitCharger) == recovered)
        }
    }
}
