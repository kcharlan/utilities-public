import Foundation
import SQLite3
import Darwin
import Testing
import TripwireTestSupport

@testable import TripwireCore

@Test func scrollingPayloadsReopenWithoutRewritingWatchState() throws {
  try withScratchDirectory { home in
    let db = TripwirePaths(home: home).database
    var store = try Store.open(db, mode: .readWrite)
    let url = try #require(URL(string: "https://example.invalid"))
    let legacy = RegionRules(watch: "main")
    let extended = RegionRules(scope: .selectedRegions, watches: [.init(selector: "main")],
      exclusions: [.init(selector: ".promo")])
    var now = Date(timeIntervalSince1970: 1000)
    func payload(_ id: Int64) throws -> String? {
      try store.query("SELECT payload FROM watch_options WHERE page_id=?", [.int(id)]) { $0.text(0) }.first
    }
    let old: [(RegionRules, Scrolling?)] = [(.init(), nil), (legacy, nil), (extended, nil)]
    let current = Scrolling.allCases.map { (extended, Optional($0)) }
    for (rules, storedMode) in old + current {
      let mode = storedMode ?? .fullPage
      let options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
        requiredText: nil, regions: rules, scrolling: mode))
      var page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil,
        intervalSeconds: nil, options: options, at: now)
      for text in ["Accepted", "Changed", "Changed", "Pending"] {
        now.addTimeInterval(61)
        let load = LoadResult.loaded(.make(status: 200, finalURL: url.absoluteString, rawText: text, rawImages: []))
        let check = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
          first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
        page = try #require(try store.apply(check, to: page.id, expectedRevision: page.revision, at: now))
      }
      #expect(page.baseline != nil && page.pendingSince != nil && page.openChange != nil && page.nextCheckAt != nil)
      if rules == .init() {
        #expect(try payload(page.id) == nil)
      } else if storedMode == nil {
        let json = try StoreJSON.encode(rules)
        try store.run("UPDATE watch_options SET payload=? WHERE page_id=?",
          [.text("{\"regions\":\(json)}"), .int(page.id)])
      } else {
        #expect(try payload(page.id)?.contains("\"scrolling\":\"\(mode.rawValue)\"") == true)
      }
      let before = try payload(page.id)
      store = try Store.open(db, mode: .readWriteExisting)
      #expect(try store.page(page.id) == page)
      #expect(try payload(page.id) == before)
    }
  }
}

@Test func malformedScrollingNeverDefaults() throws {
  #expect(Scrolling.allCases.map(\.rawValue) == ["fullPage", "stayAtTop", "selectedRegion"])
  for value in ["null", "false", "7", "[]", "{}", "\"other\""] {
    let data = Data("{\"scrolling\":\(value)}".utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(WatchOptions.self, from: data) }
  }
  let dormant = RegionRules(scope: .entirePage, watches: [.init(selector: "main")])
  for rules in [RegionRules(), dormant, .init(exclude: [".promo"])] {
    #expect(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [], requiredText: nil,
      regions: rules, scrolling: .selectedRegion) == nil)
    let data = Data("{\"regions\":\(try StoreJSON.encode(rules)),\"scrolling\":\"selectedRegion\"}".utf8)
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(WatchOptions.self, from: data) }
  }
}

@Test func storePersistsDefaultsAndRejectsUnsafeFiles() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    do {
      let store = try Store.open(paths.database, mode: .readWrite)
      #expect(try store.value(.defaultIntervalSeconds) == 3600)
      try store.set(.defaultIntervalSeconds, 120)
    }
    let reopened = try Store.open(paths.database, mode: .readOnly)
    #expect(try reopened.value(.defaultIntervalSeconds) == 120)
  }
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try paths.prepareDirectory()
    let other = home.appending(path: "synthetic-other")
    try Data("fixture".utf8).write(to: other)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: other.path)
    try FileManager.default.linkItem(at: other, to: paths.database)
    #expect(throws: (any Error).self) { try Store.open(paths.database, mode: .readWrite) }
    #expect(try Data(contentsOf: other) == Data("fixture".utf8))
    #expect(try Data(contentsOf: paths.database) == Data("fixture".utf8))
  }
}
@Test func unsafeSidecarsAndSchemaAreRejected() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try paths.prepareDirectory()
    let target = home.appending(path: "synthetic-target")
    try Data("synthetic".utf8).write(to: target)
    let sidecar = URL(fileURLWithPath: paths.database.path + "-wal")
    try FileManager.default.createSymbolicLink(at: sidecar, withDestinationURL: target)
    #expect(throws: (any Error).self) { try Store.open(paths.database, mode: .readWrite) }
    #expect(try Data(contentsOf: target) == Data("synthetic".utf8))
    try FileManager.default.removeItem(at: sidecar)
    do {
      let store = try Store.open(paths.database, mode: .readWrite)
      try store.exec("PRAGMA user_version=99")
    }
    #expect(throws: StoreError.unsupportedSchemaVersion(99)) {
      try Store.open(paths.database, mode: .readWrite)
    }
  }
}
@Test func unsafeDirectoryAndLeafModesAreRejectedWithoutModification() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try paths.prepareDirectory()
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: paths.appSupport.path)
    #expect(throws: (any Error).self) { try Store.open(paths.database, mode: .readWrite) }
    let attrs = try FileManager.default.attributesOfItem(atPath: paths.appSupport.path)
    #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o755)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: paths.appSupport.path)
    try Data("synthetic".utf8).write(to: paths.appLock)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o644], ofItemAtPath: paths.appLock.path)
    #expect(throws: (any Error).self) { try TripwirePaths.validate(paths.appLock) }
    #expect(try Data(contentsOf: paths.appLock) == Data("synthetic".utf8))
  }
}
@Test func createdDatabaseAndSidecarsArePrivate() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    let store = try Store.open(paths.database, mode: .readWrite)
    try store.set(.defaultIntervalSeconds, 120)
    for (path, mode) in [
      (paths.appSupport, 0o700), (paths.database, 0o600),
      (URL(fileURLWithPath: paths.database.path + "-wal"), 0o600),
      (URL(fileURLWithPath: paths.database.path + "-shm"), 0o600),
    ] {
      let attrs = try FileManager.default.attributesOfItem(atPath: path.path)
      #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == mode)
    }
  }
}
@Test func rejectingNewerSchemaDoesNotChangeDatabaseOrJournalMode() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    do {
      let store = try Store.open(paths.database, mode: .readWrite)
      try store.exec("PRAGMA journal_mode=DELETE")
      try store.exec("PRAGMA user_version=99")
    }
    let before = try Data(contentsOf: paths.database)
    #expect(before[18] == 1 && before[19] == 1)
    #expect(throws: StoreError.unsupportedSchemaVersion(99)) {
      try Store.open(paths.database, mode: .readWrite)
    }
    #expect(try Data(contentsOf: paths.database) == before)
  }
}
@Test func schemaAndAllSettingsDefaults() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    #expect(store.schemaVersion == 4)
    #expect(try store.value(.defaultIntervalSeconds) == 3600)
    #expect(try store.value(.failuresBeforeAlert) == 3)
    #expect(try store.value(.appearance) == .system)
    let tables = try store.query("SELECT name FROM sqlite_master WHERE type='table'") { $0.text(0) }
    #expect(
      Set(tables).isSuperset(of: ["pages", "baselines", "noise", "changes", "events", "settings", "seen_links"]))
    try store.set(.failuresBeforeAlert, 4)
    try store.set(.appearance, .dark)
    #expect(try store.value(.failuresBeforeAlert) == 4 && store.value(.appearance) == .dark)
    try store.run(
      "INSERT INTO settings(key,value) VALUES(?,?)", [.text("synthetic-empty"), .text("")])
    #expect(
      try store.query("SELECT value FROM settings WHERE key=?", [.text("synthetic-empty")]) {
        $0.text(0)
      }.first == "")
    #expect(
      try store.query("SELECT typeof(value) FROM settings WHERE key=?", [.text("synthetic-empty")])
      { $0.text(0) }.first == "text")
    #expect(
      try store.query(
        "SELECT name FROM sqlite_master WHERE type='index' AND name='idx_changes_open'"
      ) { $0.text(0) }.first == "idx_changes_open")
  }
}

private func makeVersion1(_ url: URL) throws {
  try TripwirePaths.prepareDirectory(url.deletingLastPathComponent())
  var db: OpaquePointer?
  guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else { throw StoreError.invalidData("fixture open") }
  defer { sqlite3_close(db) }
  for sql in Schema.version1 + ["PRAGMA user_version=1", "INSERT INTO pages(id,name,url,mode,created_at) VALUES(3,'Synthetic A','https://example.invalid/a','any',1),(7,'Synthetic B','https://example.invalid/b','any',1)"] {
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw StoreError.invalidData(String(cString: sqlite3_errmsg(db))) }
  }
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

@Test func migrationWritesVerifiedVersion1Backup() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try makeVersion1(paths.database)
    let store = try Store.open(paths.database, mode: .readWrite)
    #expect(store.schemaVersion == 4)
    #expect(try store.query("SELECT position FROM pages ORDER BY id") { $0.int(0) } == [3, 7])
    let backup = paths.appSupport.appending(path: "tripwire-schema1-backup.sqlite")
    let old = try Store.open(backup, mode: .readOnly)
    #expect(old.schemaVersion == 1)
    #expect(try old.query("SELECT name FROM pages ORDER BY id") { $0.text(0) } == ["Synthetic A", "Synthetic B"])
    #expect(try old.pages().map(\.name) == ["Synthetic A", "Synthetic B"])
    #expect((try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
  }
}

@Test func movingPagesPersistsOrderAndAppendsNewPages() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    func add(_ name: String) throws -> Int64 {
      try store.addPage(name: name, url: URL(string: "https://example.invalid")!, mode: .any, phrase: nil, intervalSeconds: nil, at: Date()).id
    }
    let a = try add("A"), b = try add("B"), c = try add("C")
    try store.movePage(pageID: c, toIndex: 0)
    #expect(try store.pages().map(\.id) == [c, a, b])
    try store.movePage(pageID: c, toIndex: 1)
    #expect(try store.pages().map(\.id) == [a, c, b])
    try store.movePage(pageID: b, toIndex: 1)
    #expect(try store.pages().map(\.id) == [a, b, c])
    try store.movePage(pageID: a, toIndex: 999)
    #expect(try store.pages().map(\.id) == [b, c, a])
    try store.movePage(pageID: a, toIndex: -999)
    try store.movePage(pageID: -1, toIndex: 1)
    #expect(try store.pages().map(\.id) == [a, b, c])
    let d = try add("D")
    #expect(try store.pages().map(\.id) == [a, b, c, d])
  }
}

@Test func interruptedBackupIsReplacedAndStagingRemoved() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try makeVersion1(paths.database)
    let backup = paths.appSupport.appending(path: "tripwire-schema1-backup.sqlite")
    try Data().write(to: backup)
    let partial = paths.appSupport.appending(path: "tripwire-schema1-backup.partial-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try Data("synthetic".utf8).write(to: partial.appending(path: "leftover"))
    _ = try Store.open(paths.database, mode: .readWrite)
    #expect(!FileManager.default.fileExists(atPath: partial.path))
    let old = try Store.open(backup, mode: .readOnly)
    #expect(old.schemaVersion == 1)
    #expect(try old.query("SELECT name FROM pages ORDER BY id") { $0.text(0) } == ["Synthetic A", "Synthetic B"])
    #expect((try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.appSupport.path).filter { $0.hasPrefix("tripwire-schema1-backup.partial-") }.isEmpty)
  }
}

@Test func failedBackupPublicationLeavesVersion1() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try makeVersion1(paths.database)
    let backup = paths.appSupport.appending(path: "tripwire-schema1-backup.sqlite")
    try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)
    #expect(throws: POSIXError(.EISDIR)) { try Store.open(paths.database, mode: .readWrite) }
    let old = try Store.open(paths.database, mode: .readOnly)
    #expect(old.schemaVersion == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.appSupport.path).filter { $0.hasPrefix("tripwire-schema1-backup.partial-") }.isEmpty)
  }
}

@Test func newDatabaseHasNoSchema1Backup() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    _ = try Store.open(paths.database, mode: .readWrite)
    #expect(!FileManager.default.fileExists(atPath: paths.appSupport.appending(path: "tripwire-schema1-backup.sqlite").path))
  }
}

@Test func laterWritableOpenCleansOnlyValidatedStagingDirectories() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    _ = try Store.open(paths.database, mode: .readWrite)
    let partial = paths.appSupport.appending(path: "tripwire-schema1-backup.partial-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let target = home.appending(path: "synthetic-target")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
    let marker = target.appending(path: "marker")
    try Data("synthetic".utf8).write(to: marker)
    let link = paths.appSupport.appending(path: "tripwire-schema1-backup.partial-" + UUID().uuidString)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    _ = try Store.open(paths.database, mode: .readWriteExisting)
    #expect(!FileManager.default.fileExists(atPath: partial.path))
    #expect(try Data(contentsOf: marker) == Data("synthetic".utf8))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
  }
}

@Test func backupFilesRejectWritableOpensAndSiblingBackupsStayDistinct() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    let a = paths.appSupport.appending(path: "synthetic-a.sqlite")
    let b = paths.appSupport.appending(path: "synthetic-b.sqlite")
    try makeVersion1(a)
    try makeVersion1(b)
    var db: OpaquePointer?
    guard sqlite3_open(b.path, &db) == SQLITE_OK, let db else { throw StoreError.invalidData("fixture open") }
    guard sqlite3_exec(db, "UPDATE pages SET name='Synthetic B only' WHERE id=3", nil, nil, nil) == SQLITE_OK else { throw StoreError.invalidData("fixture update") }
    sqlite3_close(db)
    _ = try Store.open(a, mode: .readWrite)
    let before = Set(try FileManager.default.contentsOfDirectory(atPath: paths.appSupport.path))
    _ = try Store.open(b, mode: .readWrite)
    let after = Set(try FileManager.default.contentsOfDirectory(atPath: paths.appSupport.path))
    let backups = after.filter { $0.hasPrefix("tripwire-schema1-backup") && $0.hasSuffix(".sqlite") }
    #expect(backups.count == 2)
    #expect(after.subtracting(before).contains { backups.contains($0) })
    var names: Set<String> = []
    for name in backups {
      let url = paths.appSupport.appending(path: name)
      let bytes = try Data(contentsOf: url)
      #expect(throws: (any Error).self) { try Store.open(url, mode: .readWrite) }
      #expect(throws: (any Error).self) { try Store.open(url, mode: .readWriteExisting) }
      let alternateCase = paths.appSupport.appending(path: name.uppercased())
      if FileManager.default.fileExists(atPath: alternateCase.path) {
        #expect(throws: (any Error).self) { try Store.open(alternateCase, mode: .readWrite) }
      }
      #expect(try Data(contentsOf: url) == bytes)
      let snapshot = try Store.open(url, mode: .readOnly)
      names.insert(try snapshot.pages()[0].name)
    }
    #expect(names == ["Synthetic A", "Synthetic B only"])
    try makeVersion1(paths.database)
    _ = try Store.open(paths.database, mode: .readWrite)
    let canonical = paths.appSupport.appending(path: "tripwire-schema1-backup.sqlite")
    let bytes = try Data(contentsOf: canonical)
    #expect(throws: (any Error).self) { try Store.open(canonical, mode: .readWrite) }
    let alternateCase = paths.appSupport.appending(path: "TRIPWIRE-SCHEMA1-BACKUP.SQLITE")
    if FileManager.default.fileExists(atPath: alternateCase.path) {
      #expect(throws: (any Error).self) { try Store.open(alternateCase, mode: .readWrite) }
    }
    #expect(try Data(contentsOf: canonical) == bytes)
  }
}

@Test func canonicalDatabaseCaseAliasKeepsCanonicalBackupName() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try makeVersion1(paths.database)
    let alias = paths.appSupport.appending(path: "TRIPWIRE.SQLITE")
    guard FileManager.default.fileExists(atPath: alias.path) else { return }
    let store = try Store.open(alias, mode: .readWrite)
    #expect(store.schemaVersion == 4)
    let backup = paths.appSupport.appending(path: "tripwire-schema1-backup.sqlite")
    let snapshot = try Store.open(backup, mode: .readOnly)
    #expect(snapshot.schemaVersion == 1)
    #expect(try snapshot.pages().map(\.name) == ["Synthetic A", "Synthetic B"])
  }
}

@Test func unrelatedStagingSymlinkDoesNotBlockWritableOpen() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    let writer = try Store.open(paths.database, mode: .readWrite)
    let target = home.appending(path: "synthetic-target")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
    let link = paths.appSupport.appending(path: "tripwire-schema1-backup.partial-" + UUID().uuidString)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    try writer.exec("BEGIN IMMEDIATE")
    defer { try? writer.exec("ROLLBACK") }
    _ = try Store.open(paths.database, mode: .readWriteExisting, busyTimeout: .milliseconds(0))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
  }
}

@Test func backupFileSyncFailurePreservesPriorBackupAndAllowsRetry() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try makeVersion1(paths.database)
    let backup = paths.appSupport.appending(path: "tripwire-schema1-backup.sqlite")
    try makeVersion1(backup)
    let prior = try Data(contentsOf: backup)
    #expect(throws: (any Error).self) {
      try Store.open(paths.database, mode: .readWrite, sync: { fd, directory in
        if !directory { errno = EIO; return -1 }
        return Darwin.fsync(fd)
      })
    }
    #expect(try Data(contentsOf: backup) == prior)
    #expect(try Store.open(paths.database, mode: .readOnly).schemaVersion == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.appSupport.path).filter { $0.contains(".partial-") }.isEmpty)
    #expect(try Store.open(paths.database, mode: .readWrite).schemaVersion == 4)
  }
}

@Test func backupDirectorySyncFailureKeepsVerifiedReplacementAndAllowsRetry() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try makeVersion1(paths.database)
    let backup = paths.appSupport.appending(path: "tripwire-schema1-backup.sqlite")
    try Data("synthetic prior".utf8).write(to: backup)
    #expect(throws: (any Error).self) {
      try Store.open(paths.database, mode: .readWrite, sync: { fd, directory in
        if directory { errno = EIO; return -1 }
        return Darwin.fsync(fd)
      })
    }
    #expect(try Store.open(paths.database, mode: .readOnly).schemaVersion == 1)
    do {
      let snapshot = try Store.open(backup, mode: .readOnly)
      #expect(snapshot.schemaVersion == 1)
      #expect(try snapshot.pages().map(\.name) == ["Synthetic A", "Synthetic B"])
      #expect(try snapshot.query("PRAGMA quick_check") { $0.text(0) } == ["ok"])
    }
    #expect((try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    #expect(try FileManager.default.contentsOfDirectory(atPath: paths.appSupport.path).filter { $0.contains(".partial-") }.isEmpty)
    #expect(try Store.open(paths.database, mode: .readWrite).schemaVersion == 4)
    #expect(try Store.open(backup, mode: .readOnly).schemaVersion == 1)
  }
}

private final class OpenErrors: @unchecked Sendable {
  let lock = NSLock()
  var errors: [String] = []
  func add(_ error: Error) { lock.lock(); defer { lock.unlock() }; errors.append(String(describing: error)) }
}

@Test func concurrentFirstOpenCreatesASingleCurrentSchema() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try paths.prepareDirectory()
    let errors = OpenErrors()
    DispatchQueue.concurrentPerform(iterations: 4) { _ in
      do { _ = try Store.open(paths.database, mode: .readWrite) } catch { errors.add(error) }
    }
    #expect(errors.errors.isEmpty)
    let db = try Store.open(paths.database, mode: .readOnly)
    #expect(db.schemaVersion == 4)
    #expect(try db.query("SELECT COUNT(*) FROM seen_links") { $0.int(0) } == [0])
  }
}

@Test(arguments: [1, 2, 3]) func concurrentMigrationBacksUpCommittedWALAndCanRestore(version: Int) throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try makeVersion1(paths.database)
    var writer: OpaquePointer?
    guard sqlite3_open(paths.database.path, &writer) == SQLITE_OK, let writer else { throw StoreError.invalidData("fixture writer") }
    var upgrade = version >= 2 ? Schema.version2 + [
      "PRAGMA user_version=2", "UPDATE pages SET position=-id",
      "INSERT INTO cadences VALUES(3600,123)"
    ] : []
    if version == 3 {
      var state = Store.Observation()
      state.confirmation.landing = "web://example.invalid/a"
      state.confirmation.candidates = [.init(unit: .text("Synthetic", 1, adding: true), since: Date(timeIntervalSince1970: 1))]
      upgrade += Schema.version3 + ["PRAGMA user_version=3",
        "INSERT INTO observations VALUES(3,'\(try StoreJSON.encode(state))')"]
    }
    for sql in upgrade + ["UPDATE pages SET pending_since=1,pending_location_key='web://example.invalid/a',next_check_at=9999999999 WHERE id=3", "PRAGMA journal_mode=WAL", "PRAGMA wal_autocheckpoint=0", "INSERT INTO settings VALUES('synthetic-setting','42')", "INSERT INTO events(page_id,at,text) VALUES(3,1,'synthetic event')", "INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(3,'text','synthetic noise','user',1)"] {
      guard sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else { throw StoreError.invalidData(String(cString: sqlite3_errmsg(writer))) }
    }
    let base = Capture.make(status: 200, finalURL: "https://example.invalid/a", rawText: "base", rawImages: [])
    let card = Capture.make(status: 200, finalURL: base.finalURL, rawText: "changed", rawImages: [])
    let difference = Comparison.difference(from: base, to: card, noise: Noise())
    let episode = UUID()
    for statement in [
      "INSERT INTO baselines VALUES(3,1,'\(try StoreJSON.encode(base))')",
      "INSERT INTO changes(page_id,detected_at,updated_at,capture,captured_at,difference) VALUES(3,2,2,'\(try StoreJSON.encode(card))',2,'\(try StoreJSON.encode(difference))')",
      "UPDATE pages SET consecutive_failures=3,failure_kind='timeout',failure_episode_id='\(episode.uuidString)' WHERE id=7"
    ] {
      try #require(sqlite3_exec(writer, statement, nil, nil, nil) == SQLITE_OK)
    }
    let errors = OpenErrors()
    DispatchQueue.concurrentPerform(iterations: 4) { _ in
      do { _ = try Store.open(paths.database, mode: .readWrite) } catch { errors.add(error) }
    }
    #expect(errors.errors.isEmpty)
    let backup = paths.appSupport.appending(path: "tripwire-schema\(version)-backup.sqlite")
    do {
      let snapshot = try Store.open(backup, mode: .readOnly)
      #expect(snapshot.schemaVersion == version)
      #expect(try snapshot.page(3)?.openChange?.capture == card)
      #expect(try snapshot.query("SELECT value FROM settings WHERE key='synthetic-setting'") { $0.text(0) } == ["42"])
      #expect(try snapshot.query("SELECT text FROM events") { $0.text(0) } == ["synthetic event"])
      #expect(try snapshot.query("SELECT value FROM noise") { $0.text(0) } == ["synthetic noise"])
      #expect(try snapshot.query("SELECT name FROM pages ORDER BY id") { $0.text(0) } == ["Synthetic A", "Synthetic B"])
    }
    sqlite3_close(writer)
    let recovery = home.appending(path: "recovery")
    try FileManager.default.createDirectory(at: recovery, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    for suffix in ["", "-wal", "-shm", "-journal"] {
      let source = URL(fileURLWithPath: paths.database.path + suffix)
      if FileManager.default.fileExists(atPath: source.path) {
        try FileManager.default.moveItem(at: source, to: recovery.appending(path: "tripwire.sqlite" + suffix))
      }
    }
    try FileManager.default.copyItem(at: backup, to: paths.database)
    let current = try Store.open(recovery.appending(path: "tripwire.sqlite"), mode: .readOnly)
    #expect(current.schemaVersion == 4)
    // Console history survives upgrade without inventing delivery intent for old alerts.
    #expect(try current.noticeHeads().isEmpty)
    #expect(try current.pages().map(\.id) == (version >= 2 ? [7, 3] : [3, 7]))
    if version == 3 {
      #expect(try current.page(3)?.pendingSince == Date(timeIntervalSince1970: 1))
      #expect(try current.page(3)?.confirmation.candidates.first?.unit == .text("Synthetic", 1, adding: true))
    } else {
      #expect(try current.page(3)?.pendingSince == nil)
    }
    #expect(try current.page(3)?.baseline == base)
    #expect(try current.page(3)?.openChange?.capture == card)
    #expect(try current.page(3)?.openChange?.difference == difference)
    #expect(try current.page(3)?.openChange?.revision == 0)
    #expect(try current.page(7)?.failureEpisodeID == episode)
    #expect(try current.noise(pageID: 3).first?.source == .user)
    #expect(try current.dueOrder(at: Date(timeIntervalSince1970: 1)) == (version == 3 ? [] : [3]))
    #expect(throws: (any Error).self) { try Store.open(backup, mode: .readWrite) }
    if version >= 2 {
      #expect(try current.query("SELECT anchor_at FROM cadences") { $0.int(0) } == [123])
    }
    let restored = try Store.open(paths.database, mode: .readOnly)
    #expect(restored.schemaVersion == version)
    #expect(try restored.query("SELECT text FROM events") { $0.text(0) } == ["synthetic event"])
    #expect(FileManager.default.fileExists(atPath: recovery.appending(path: "tripwire.sqlite").path))
    #expect(FileManager.default.fileExists(atPath: backup.path))
  }
}
@Test func rejectedHardLinkedSidecarPreservesBothNames() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try paths.prepareDirectory()
    let original = home.appending(path: "synthetic-file")
    let link = URL(fileURLWithPath: paths.database.path + "-wal")
    try Data("synthetic".utf8).write(to: original)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: original.path)
    try FileManager.default.linkItem(at: original, to: link)
    #expect(throws: (any Error).self) { try Store.open(paths.database, mode: .readWrite) }
    #expect(try Data(contentsOf: original) == Data("synthetic".utf8))
    #expect(try Data(contentsOf: link) == Data("synthetic".utf8))
    let attrs = try FileManager.default.attributesOfItem(atPath: original.path)
    #expect((attrs[.referenceCount] as? NSNumber)?.intValue == 2)
  }
}

@Test func schemaOneScheduleQueriesRetainTimeThenIDOrder() throws {
  try withScratchDirectory { home in
    let paths = TripwirePaths(home: home)
    try makeVersion1(paths.database)
    var db: OpaquePointer?
    guard sqlite3_open(paths.database.path, &db) == SQLITE_OK, let db else { throw StoreError.invalidData("fixture open") }
    let result = sqlite3_exec(db, "UPDATE pages SET next_check_at=CASE id WHEN 3 THEN 100 ELSE 90 END", nil, nil, nil)
    sqlite3_close(db)
    #expect(result == SQLITE_OK)
    let old = try Store.open(paths.database, mode: .readOnly)
    let now = Date(timeIntervalSince1970: 100)
    #expect(try old.dueOrder(at: now) == [7, 3])
    #expect(try old.nextDuePage(at: now)?.id == 7)
    #expect(try old.dueCount(at: now) == 2)
    #expect(try old.nextScheduledPageID(at: now) == 7)
    #expect(try old.nextCheckDate(excluding: [7]) == now)
    #expect(try old.nextScheduledPageID(at: Date(timeIntervalSince1970: 0)) == 7)
  }
}
