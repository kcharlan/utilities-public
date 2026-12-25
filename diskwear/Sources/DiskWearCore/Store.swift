// Adapted from tripwire/Sources/TripwireCore/Store/Store.swift.
// Each connection lives under Access.state for one operation, with DELETE journals.
import Foundation
import SQLite3

final class Store {
  let db: OpaquePointer
  deinit { sqlite3_close_v2(db) }

  convenience init(_ url: URL, write: Bool, allowPrevious: Bool = false) throws {
    let existed = try Access.validate(url)
    for suffix in ["-journal", "-wal", "-shm"] {
      if try Access.validate(URL(fileURLWithPath: url.path + suffix)), !existed {
        throw Fault("Orphan database sidecar. Inspect history before creating a store.")
      }
    }
    if write && !existed { try Self.initialize(url) }
    try self.init(url, write: write, creating: false, allowPrevious: allowPrevious)
  }

  // Close the private connection before publishing so SQLite always reopens under the final name.
  static func initialize(_ url: URL, beforePublish: () throws -> Void = {}) throws {
    let staging = url.deletingLastPathComponent().appendingPathComponent(
      UUID().uuidString + ".partial")
    let fd = open(staging.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw Fault("Cannot reserve a private database.") }
    defer { close(fd) }
    var published = false
    defer { if !published { try? FileManager.default.removeItem(at: staging) } }
    _ = try Store(staging, write: true, creating: true)
    guard fsync(fd) == 0 else { throw Fault("Cannot sync the initial database.") }
    try beforePublish()
    guard renamex_np(staging.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
      throw Fault("Cannot publish the initial database. Reload and retry.")
    }
    published = true
  }

  init(_ url: URL, write: Bool, creating: Bool, allowPrevious: Bool = false) throws {
    var handle: OpaquePointer?
    let flags =
      (write ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_NOFOLLOW
      | SQLITE_OPEN_URI
    // Darwin's /var is a symlink. Resolve only the parent, retaining NOFOLLOW on the database.
    guard let directory = realpath(url.deletingLastPathComponent().path, nil) else {
      throw Fault("Cannot resolve private directory.")
    }
    defer { free(directory) }
    let path = String(cString: directory) + "/" + url.lastPathComponent
    guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
      sqlite3_close_v2(handle)
      throw Fault("Cannot open DiskWear.sqlite.")
    }
    db = handle
    sqlite3_busy_timeout(db, 10000)
    try execute("PRAGMA trusted_schema=OFF")
    try execute("PRAGMA foreign_keys=ON")
    if creating {
      try transaction {
        guard sqlite3_exec(db, Self.schema, nil, nil, nil) == SQLITE_OK else {
          throw Fault("Cannot initialize schema.")
        }
        try execute("INSERT INTO metadata VALUES(1,?,0,NULL,0)", [UUID().uuidString])
      }
    }
    guard try scalar("PRAGMA application_id") == "1146570066",
      try (allowPrevious ? ["1", "2"] : ["2"]).contains(scalar("PRAGMA user_version") ?? ""),
      try scalar("PRAGMA journal_mode") == "delete"
    else { throw Fault("Unsupported or damaged Disk Wear database.") }
  }

  func transaction<T>(_ body: () throws -> T) throws -> T {
    try execute("BEGIN IMMEDIATE")
    do {
      let value = try body()
      try execute("COMMIT")
      return value
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  func execute(_ sql: String, _ args: [String?] = []) throws { _ = try rows(sql, args) }
  func scalar(_ sql: String, _ args: [String?] = []) throws -> String? {
    try rows(sql, args).first?.first ?? nil
  }

  func rows(_ sql: String, _ args: [String?] = []) throws -> [[String?]] {
    var statement: OpaquePointer?
    let failure = Fault("SQLite operation failed.")
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_bind_parameter_count(statement) == args.count else { throw failure }
    for (i, value) in args.enumerated() {
      let index = Int32(i + 1)
      if let value {
        guard value.utf8.count <= Int32.max,
          sqlite3_bind_text(
            statement, index, value, Int32(value.utf8.count),
            unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
        else { throw failure }
      } else if sqlite3_bind_null(statement, index) != SQLITE_OK {
        throw failure
      }
    }
    var result = [[String?]]()
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_DONE: return result
      case SQLITE_ROW:
        result.append(
          (0..<sqlite3_column_count(statement)).map { i in
            guard let bytes = sqlite3_column_text(statement, i) else { return nil }
            return String(
              decoding: UnsafeBufferPointer(
                start: bytes, count: Int(sqlite3_column_bytes(statement, i))), as: UTF8.self)
          })
      default: throw failure
      }
    }
  }

  static let schema = """
    PRAGMA application_id=1146570066;
    PRAGMA user_version=2;
    CREATE TABLE devices(id TEXT PRIMARY KEY, fingerprint TEXT UNIQUE NOT NULL, model TEXT NOT NULL, capacity TEXT NOT NULL) STRICT;
    CREATE TABLE series(id TEXT PRIMARY KEY, device TEXT REFERENCES devices, opening INTEGER UNIQUE NOT NULL,
        zone TEXT NOT NULL, reason TEXT NOT NULL) STRICT;
    CREATE TABLE metadata(id INTEGER PRIMARY KEY CHECK(id=1),generation TEXT NOT NULL,revision INTEGER NOT NULL,
        active TEXT REFERENCES series, rebind INTEGER NOT NULL DEFAULT 0) STRICT;
    CREATE TABLE readings(id INTEGER PRIMARY KEY AUTOINCREMENT,series TEXT NOT NULL REFERENCES series,
        instant REAL NOT NULL, offset INTEGER NOT NULL, source TEXT NOT NULL, written TEXT NOT NULL, read TEXT,
        percentageUsed INTEGER NOT NULL, spare INTEGER, temperature INTEGER, powerOnHours TEXT, mediaErrors TEXT NOT NULL,
        warning INTEGER NOT NULL, passed INTEGER NOT NULL, alerts INTEGER NOT NULL, note TEXT,
        registration TEXT, slot REAL, UNIQUE(registration,slot)) STRICT;
    CREATE INDEX reading_order ON readings(series,id);
    CREATE TABLE boundaries(id TEXT PRIMARY KEY,series TEXT NOT NULL REFERENCES series,units TEXT NOT NULL) STRICT;
    CREATE TABLE intervals(id TEXT PRIMARY KEY,series TEXT NOT NULL REFERENCES series,sourceOrder INTEGER NOT NULL,
        cells TEXT NOT NULL,precision TEXT NOT NULL,startLabel TEXT NOT NULL,endLabel TEXT NOT NULL,
        startBoundary TEXT NOT NULL REFERENCES boundaries,endBoundary TEXT NOT NULL REFERENCES boundaries,
        results TEXT NOT NULL,note TEXT,wearEvidence TEXT,provenance TEXT NOT NULL, UNIQUE(series,sourceOrder)) STRICT;
    CREATE TABLE revisions(id INTEGER PRIMARY KEY,target TEXT NOT NULL,field TEXT NOT NULL,beforeValue TEXT,
        afterValue TEXT,reason TEXT NOT NULL,actor TEXT NOT NULL,instant REAL NOT NULL) STRICT;
    CREATE TABLE events(id TEXT PRIMARY KEY,series TEXT REFERENCES series,instant REAL,dateLabel TEXT,
        category TEXT NOT NULL,evidence TEXT NOT NULL,ruleVersion INTEGER NOT NULL DEFAULT 1,
        supersededBy TEXT REFERENCES events,disposition TEXT) STRICT;
    CREATE TABLE receipts(id TEXT PRIMARY KEY,source TEXT NOT NULL,digest TEXT NOT NULL,mapping TEXT NOT NULL) STRICT;
    CREATE TABLE pending(id INTEGER PRIMARY KEY CHECK(id=1),event TEXT NOT NULL REFERENCES events,
        cause TEXT NOT NULL,fingerprint TEXT NOT NULL,instant REAL NOT NULL,written TEXT NOT NULL) STRICT;
    """
}
