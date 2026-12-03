import Foundation
import Testing
import TripwireTestSupport

@testable import TripwireCore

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
    #expect(store.schemaVersion == 1)
    #expect(try store.value(.defaultIntervalSeconds) == 3600)
    #expect(try store.value(.failuresBeforeAlert) == 3)
    #expect(try store.value(.appearance) == .system)
    let tables = try store.query("SELECT name FROM sqlite_master WHERE type='table'") { $0.text(0) }
    #expect(
      Set(tables).isSuperset(of: ["pages", "baselines", "noise", "changes", "events", "settings"]))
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
