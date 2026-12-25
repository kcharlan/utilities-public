import Foundation

public struct WearEvidence: Codable, Equatable, Sendable {
  public let percent: UInt8
  public let bound: Bool
  public let qualifierTB: String?
  public init(percent: UInt8, bound: Bool, qualifierTB: String?) {
    self.percent = percent
    self.bound = bound
    self.qualifierTB = qualifierTB
  }
}

public struct ImportedInterval: Codable, Equatable, Sendable {
  public let order: Int
  public let start, end, low, high, cells, results, provenance: String
  public let note: String?
  public let wear: WearEvidence?
  public init(
    order: Int, start: String, end: String, low: String, high: String, cells: String,
    results: String, provenance: String, note: String?, wear: WearEvidence?
  ) {
    self.order = order
    self.start = start
    self.end = end
    self.low = low
    self.high = high
    self.cells = cells
    self.results = results
    self.provenance = provenance
    self.note = note
    self.wear = wear
  }
}

extension Store {
  func transferNeeded(_ hash: String) throws -> Bool {
    let receipts = try rows("SELECT digest FROM receipts")
    if receipts == [[hash]] { return false }
    guard receipts.isEmpty, try scalar("SELECT active FROM metadata") == nil,
      try scalar("SELECT id FROM series LIMIT 1") == nil,
      try scalar("SELECT id FROM devices LIMIT 1") == nil,
      try scalar("SELECT id FROM events LIMIT 1") == nil,
      try scalar("SELECT id FROM revisions LIMIT 1") == nil
    else { throw Fault("Transfer requires empty history without a prior transfer.") }
    return true
  }
}

extension Collector {
  // The caller owns source decoding. Only evidence and a revalidation callback cross this boundary.
  public func preserve(
    _ records: [ImportedInterval], source: String, hash: String,
    checkSource: () throws -> Void
  ) throws -> String {
    let invalid = Fault("Transferred records did not reconcile.")
    guard !records.isEmpty, !source.isEmpty, hash.wholeMatch(of: /[0-9a-f]{64}/) != nil else {
      throw invalid
    }
    return try access.capture {
      try access.state(write: true) {
        let service = recovery
        let zone = service.zone
        try service.checkInspection()
        if try Access.validate(access.database) {
          try Store.standalone(access.database)
          let db = try Store(access.database, write: false, allowPrevious: true)
          if try !db.transferNeeded(hash) {
            try checkSource()
            return "Identical content already preserved."
          }
        }
        try checkSource()
        _ = try access.settings(create: true)
        let series = UUID().uuidString
        let boundaries = (0...records.count).map { _ in UUID().uuidString }
        let ids = records.map { _ in UUID().uuidString }
        var mapping = [Int: String]()
        var expected = [[String?]]()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for (index, row) in records.enumerated() {
          guard
            index == 0
              || (records[index - 1].order < row.order && records[index - 1].high == row.low)
          else { throw invalid }
          mapping[row.order] = ids[index]
          let wear = try row.wear.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
          expected.append([
            ids[index], series, String(row.order), row.cells, "date", row.start,
            row.end, boundaries[index], boundaries[index + 1], row.results, row.note, wear,
            row.provenance,
          ])
        }
        let receipt = [
          UUID().uuidString, source, hash,
          String(decoding: try encoder.encode(mapping), as: UTF8.self),
        ]
        let units = [records[0].low] + records.map(\.high)
        return try service.replace(.transfer) { db in
          guard try db.transferNeeded(hash) else { throw invalid }
          try db.execute(
            "INSERT INTO series VALUES(?,NULL,1,?,'import')", [series, zone.identifier])
          for (id, value) in zip(boundaries, units) {
            try db.execute("INSERT INTO boundaries VALUES(?,?,?)", [id, series, value])
          }
          for row in expected {
            try db.execute("INSERT INTO intervals VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)", row)
          }
          try db.execute("INSERT INTO receipts VALUES(?,?,?,?)", receipt)
          try db.refreshEvents(policy: access.settings().policy)
          try db.advance()
        } validate: { db in
          let actual = try db.rows("SELECT * FROM intervals ORDER BY sourceOrder")
          let timeline = try db.timeline(series)
          guard actual == expected, try db.rows("SELECT * FROM receipts") == [receipt],
            try db.rows("SELECT id,device,zone FROM series") == [[series, nil, zone.identifier]],
            try db.scalar("SELECT active FROM metadata") == nil,
            timeline.count == records.count, timeline.first?.low == units.first,
            timeline.map(\.written) == Array(units.dropFirst()),
            let first = UInt128(units[0]), let last = UInt128(units.last ?? ""), last >= first,
            timeline.reduce(UInt128(0), { $0 + $1.delta }) == last - first
          else { throw invalid }
          try checkSource()
        }
      }
    }
  }
}
