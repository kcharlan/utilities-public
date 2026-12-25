import CryptoKit
import Foundation
import SQLite3

struct Summary: Codable, Equatable, Sendable {
  let schema: Int
  let generation: String
  let revision: Int
  let active: String?
  let fingerprint: String?
  let series: [String]
  let counts: [String: Int]
  let lastReading: String?
  let lastInterval: String?
  let content: String?
  let freePages: Int
  var stamp: String { "\(generation)/\(revision)" }
  var description: String {
    "schema \(schema), generation \(generation), revision \(revision), series [\(series.joined(separator:", "))], active \(active ?? "none"), last reading \(lastReading ?? "none"), last interval \(lastInterval ?? "none"), "
      + counts.keys.sorted().map { "\($0) \((counts[$0] ?? 0).groupedNumber)" }.joined(separator: ", ")
  }
  func sameHistory(_ other: Summary) -> Bool {
    revision == other.revision && counts == other.counts && active == other.active
      && series == other.series && content == other.content
  }
}

extension Store {
  static func validDateLabel(_ label: String) -> Bool {
    guard label.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { return false }
    let values = label.split(separator: "-").compactMap { Int($0) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return values[0] > 0
      && DateComponents(year: values[0], month: values[1], day: values[2]).isValidDate(in: calendar)
  }

  // The application id and version alone do not identify the constraints,
  // indexes or even columns that later capture and migration code depends on.
  private func validateSchema(_ version: Int) throws {
    func normalized(_ sql: String) -> String { sql.filter { !$0.isWhitespace }.lowercased() }
    var expected = Self.schema
    if version == 1 {
      expected = expected.replacingOccurrences(of: ", rebind INTEGER NOT NULL DEFAULT 0", with: "")
    }
    let definitions = expected.split(separator: ";").map { normalized(String($0)) }.filter {
      $0.hasPrefix("create")
    }
    let actual = try rows(
      "SELECT sql FROM sqlite_schema WHERE name NOT GLOB 'sqlite_*' AND sql IS NOT NULL"
    )
    .compactMap { $0.first ?? nil }.map(normalized)
    guard actual.sorted() == definitions.sorted() else {
      throw Fault("Unexpected Disk Wear schema.")
    }
  }

  static func standalone(_ url: URL) throws {
    guard try Access.validate(url) else { throw Fault("Missing database \(url.path)") }
    for suffix in ["-journal", "-wal", "-shm"] {
      if try Access.validate(URL(fileURLWithPath: url.path + suffix)) {
        throw Fault("Database requires recovery or has sidecars. Reopen Disk Wear normally.")
      }
    }
  }

  static func inspect(_ url: URL, compare: Bool = true) throws -> Summary {
    try standalone(url)
    let db = try Store(url, write: false, allowPrevious: true)
    return try db.summary(compare: compare)
  }

  func upgrade() throws {
    if try scalar("PRAGMA user_version") == "1" {
      try transaction {
        try execute("ALTER TABLE metadata ADD COLUMN rebind INTEGER NOT NULL DEFAULT 0")
        try execute("PRAGMA user_version=2")
      }
    }
  }

  func summary(compare: Bool = true) throws -> Summary {
    let invalid = Fault("Invalid database integrity, schema or observation sequence.")
    let tables = [
      "devices", "series", "readings", "boundaries", "intervals", "revisions", "events", "receipts",
      "pending",
    ]
    guard let schema = Int(try scalar("PRAGMA user_version") ?? ""),
      try rows("PRAGMA integrity_check") == [["ok"]], try rows("PRAGMA foreign_key_check").isEmpty,
      try scalar("SELECT name FROM sqlite_schema WHERE type IN ('trigger','view') LIMIT 1") == nil,
      try scalar("SELECT count(*) FROM metadata") == "1",
      let generation = try scalar("SELECT generation FROM metadata WHERE id=1"),
      UUID(uuidString: generation) != nil,
      let revision = Int(try scalar("SELECT revision FROM metadata") ?? ""), revision >= 0,
      let free = Int(try scalar("PRAGMA freelist_count") ?? ""),
      try scalar(
        "SELECT id FROM readings WHERE passed NOT IN (0,1) OR warning NOT BETWEEN 0 AND 255 OR percentageUsed NOT BETWEEN 0 AND 255 OR (registration IS NULL) != (slot IS NULL) LIMIT 1"
      ) == nil
    else { throw invalid }
    try validateSchema(schema)
    _ = try recordedEvents()
    _ = try activeDerivedEvents()
    if schema == 2 {
      guard try scalar("SELECT rebind FROM metadata WHERE rebind IN (0,1)") != nil else {
        throw invalid
      }
    }
    let active = try scalar("SELECT active FROM metadata")
    let fingerprint = try scalar(
      "SELECT fingerprint FROM metadata m JOIN series s ON m.active=s.id JOIN devices d ON d.id=s.device"
    )
    guard active == nil || fingerprint != nil else { throw invalid }
    var ids = [String]()
    var order = 0
    for row in try rows("SELECT id,zone,opening,device FROM series ORDER BY opening") {
      guard let id = row[0], !id.isEmpty, TimeZone(identifier: row[1] ?? "") != nil,
        let opening = Int(row[2] ?? ""), opening > order
      else { throw invalid }
      order = opening
      ids.append(id)
      var counter: UInt128 = 0
      var previous: String?
      var label = ""
      for interval in try rows(
        """
        SELECT i.startLabel,i.endLabel,i.startBoundary,i.endBoundary,b.units,e.units,i.precision
        FROM intervals i JOIN boundaries b ON b.id=i.startBoundary AND b.series=i.series
        JOIN boundaries e ON e.id=i.endBoundary AND e.series=i.series
        WHERE i.series=? ORDER BY sourceOrder
        """, [id])
      {
        guard let start = interval[0], let end = interval[1], interval[6] == "date",
          Self.validDateLabel(start), Self.validDateLabel(end), start <= end, label <= end,
          interval[2] != interval[3],
          previous == nil || previous == interval[2],
          let low = UInt128(interval[4] ?? ""), let high = UInt128(interval[5] ?? ""), high >= low,
          previous == nil || low == counter
        else { throw invalid }
        label = end
        previous = interval[3]
        counter = high
      }
      // Appends honor corrected boundaries, so only the effective sequence can
      // establish order between original observations and subsequent captures.
      _ = try timeline(id)
      for reading in try rows(
        "SELECT printf('%!.17g',instant),written,read,mediaErrors,powerOnHours FROM readings WHERE series=? ORDER BY id",
        [id])
      {
        guard row[3] != nil, let time = Double(reading[0] ?? ""), time.isFinite,
          UInt128(reading[1] ?? "") != nil,
          reading.dropFirst(2).compactMap({ $0 }).allSatisfy({ UInt128($0) != nil })
        else { throw invalid }
      }
    }
    guard
      try scalar(
        "SELECT i.id FROM intervals i JOIN boundaries b ON b.id IN (i.startBoundary,i.endBoundary) WHERE b.series != i.series LIMIT 1"
      ) == nil
    else { throw invalid }
    var counts = [String: Int]()
    var hash = SHA256()
    for table in tables {
      guard let count = Int(try scalar("SELECT count(*) FROM \(table)") ?? "") else {
        throw invalid
      }
      counts[table] = count
      if compare {
        // SQLite's quote() loses embedded NULs. Hash each typed column, including its length.
        var stmt: OpaquePointer?
        guard
          sqlite3_prepare_v2(db, "SELECT * FROM \(table) ORDER BY id", -1, &stmt, nil) == SQLITE_OK
        else { throw invalid }
        defer { sqlite3_finalize(stmt) }
        hash.update(data: Data(table.utf8))
        var result = sqlite3_step(stmt)
        while result == SQLITE_ROW {
          for i in 0..<sqlite3_column_count(stmt) {
            let kind = sqlite3_column_type(stmt, i)
            if kind == SQLITE_FLOAT {
              hash.update(data: Data("f\(sqlite3_column_double(stmt,i).bitPattern);".utf8))
            } else {
              let bytes = sqlite3_column_blob(stmt, i)
              let length = Int(sqlite3_column_bytes(stmt, i))
              hash.update(data: Data("\(kind):\(length):".utf8))
              if let bytes { hash.update(data: Data(bytes: bytes, count: length)) }
            }
          }
          result = sqlite3_step(stmt)
        }
        guard result == SQLITE_DONE else { throw invalid }
      }
    }
    return Summary(
      schema: schema, generation: generation, revision: revision, active: active,
      fingerprint: fingerprint,
      series: ids, counts: counts,
      lastReading: try scalar("SELECT datetime(max(instant),'unixepoch') FROM readings"),
      lastInterval: try scalar("SELECT max(endLabel) FROM intervals"),
      content: compare ? hash.finalize().map { String(format: "%02x", $0) }.joined() : nil,
      freePages: free)
  }

  // Adapted from Tripwire Store.backup. The destination was exclusively reserved at 0600.
  @discardableResult static func snapshot(
    _ source: URL, _ destination: URL, reserved: FileID, compare: Bool,
    halfway: () throws -> Void = {}
  ) throws -> Fingerprint {
    let original = try inspect(source, compare: compare)
    // Apple SQLite refuses pre-existing VACUUM targets, even empty reservations.
    // Keep a named in-memory database attached while VACUUM opens its second
    // connection. Only the registered destination ever receives bytes on disk.
    let uri = "file:/diskwear-\(UUID())?vfs=memdb"
    let db = try Store(source, write: false, allowPrevious: true)
    try db.execute("ATTACH ? AS snapshot", [uri])
    let folder = try Folder(destination.deletingLastPathComponent(), privateRoot: false)
    guard try folder.inspect(destination.lastPathComponent).map(FileID.init) == reserved else {
      throw changed
    }
    try db.execute("VACUUM main INTO ?", [uri])
    var size: Int64 = 0
    guard let bytes = sqlite3_serialize(db.db, "snapshot", &size, 0) else {
      throw Fault("Cannot serialize snapshot.")
    }
    defer { sqlite3_free(bytes) }
    let payload = Data(bytesNoCopy: bytes, count: Int(size), deallocator: .none)
    let expected = Fingerprint(id: reserved, hash: digest(payload), size: size)
    try folder.write(payload, destination.lastPathComponent, reserved, halfway: halfway)
    guard try folder.fingerprint(destination.lastPathComponent, sync: true) == expected else {
      throw changed
    }
    let copy = try inspect(destination, compare: compare)
    guard original.sameHistory(copy), original.generation == copy.generation,
      original.schema == copy.schema,
      try folder.fingerprint(destination.lastPathComponent) == expected
    else { throw Fault("Snapshot comparison failed.") }
    return expected
  }
}
