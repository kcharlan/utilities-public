import Foundation

public enum EditableField: String, Codable, Sendable {
  case note, instant, startLabel, endLabel, written
}

public struct Revision: Codable, Equatable, Sendable {
  public let id: Int64
  public let target: String
  public let field: EditableField
  public let before, after: String?
  public let reason, actor: String
  public let instant: Double
}

public struct HistoryRow: Codable, Equatable, Sendable {
  public let id, series: String
  public let startBoundary, endBoundary: String?
  public let startLabel, endLabel: String?
  public let low, note: String?
  public let written: String
  public let instant: Double?
  public let wear: WearEvidence?
  public let original: ImportedInterval?
  public internal(set) var telemetry: Telemetry?

  public var delta: UInt128 {
    guard let low, let first = UInt128(low), let last = UInt128(written), first <= last else {
      return 0
    }
    return last - first
  }
  public var inclusiveDays: Int? {
    guard let startLabel, let endLabel else { return nil }
    return Self.days(startLabel, endLabel)
  }

  public static func days(_ start: String, _ end: String) -> Int? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    func date(_ label: String) -> Date? {
      guard Store.validDateLabel(label) else { return nil }
      let parts = label.split(separator: "-").compactMap { Int($0) }
      return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
    guard let a = date(start), let b = date(end), a <= b,
      let days = calendar.dateComponents([.day], from: a, to: b).day
    else { return nil }
    return days + 1
  }

  package static func label(_ time: Double, in zone: TimeZone) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let parts = calendar.dateComponents(
      [.year, .month, .day], from: Date(timeIntervalSince1970: time))
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }
}

public struct HistorySnapshot: Codable, Sendable {
  package var devices = [String: String]()
  public let stamp: [String?]
  public let rows: [HistoryRow]
  public let revisions: [Revision]
}

public struct Correction: Sendable {
  public let before, after: [HistoryRow]
  let stamp: [String?]
  let revision: Revision
}

private struct FieldKey: Hashable {
  let target: String
  let field: EditableField
}

extension Store {
  func revisions() throws -> [Revision] {
    try rows(
      "SELECT id,target,field,beforeValue,afterValue,reason,actor,printf('%!.17g',instant) FROM revisions ORDER BY id"
    ).map {
      guard let id = Int64($0[0] ?? ""), let target = $0[1],
        let field = EditableField(rawValue: $0[2] ?? ""),
        let reason = $0[5], !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        let actor = $0[6], let instant = Double($0[7] ?? ""), instant.isFinite
      else { throw Fault("Invalid revision.") }
      return Revision(
        id: id, target: target, field: field, before: $0[3], after: $0[4],
        reason: reason, actor: actor, instant: instant)
    }
  }

  // Original evidence stays untouched. Resolve each boundary once for both neighboring intervals.
  func timeline(_ series: String, applying proposed: Revision? = nil) throws -> [HistoryRow] {
    let invalid = Fault(
      "Invalid history order, revision or imported join. Reload and check neighboring observations."
    )
    guard
      let zone = TimeZone(
        identifier: try scalar("SELECT zone FROM series WHERE id=?", [series]) ?? "")
    else { throw invalid }
    var edits = [FieldKey: [Revision]]()
    for revision in try revisions() + (proposed.map { [$0] } ?? []) {
      edits[FieldKey(target: revision.target, field: revision.field), default: []].append(revision)
    }
    func effective(_ target: String, _ field: EditableField, _ original: String?) throws -> String?
    {
      var value = original
      for edit in edits[FieldKey(target: target, field: field)] ?? [] {
        guard edit.before == value else { throw invalid }
        value = edit.after
      }
      return value
    }
    func counter(_ target: String, _ original: String) throws -> String {
      guard let value = try effective(target, .written, original),
        value.wholeMatch(of: /[0-9]+/) != nil, UInt128(value) != nil
      else { throw invalid }
      return value
    }
    var result = [HistoryRow]()
    for row in try rows(
      """
      SELECT i.id,i.sourceOrder,i.cells,i.startLabel,i.endLabel,i.startBoundary,i.endBoundary,
        i.results,i.note,i.wearEvidence,i.provenance,b.units,e.units
      FROM intervals i JOIN boundaries b ON b.id=i.startBoundary JOIN boundaries e ON e.id=i.endBoundary
      WHERE i.series=? ORDER BY i.sourceOrder
      """, [series])
    {
      guard let id = row[0], let order = Int(row[1] ?? ""), let cells = row[2],
        let start = row[3], let end = row[4], let a = row[5], let b = row[6],
        let saved = row[7], let provenance = row[10], let low = row[11], let high = row[12],
        let from = try effective(id, .startLabel, start),
        let to = try effective(id, .endLabel, end),
        HistoryRow.days(from, to) != nil, (result.last?.endLabel ?? "") <= to
      else { throw invalid }
      let first = try counter(a, low)
      let last = try counter(b, high)
      guard let x = UInt128(first), let y = UInt128(last), x <= y,
        result.last == nil || (result.last?.written == first && result.last?.endBoundary == a)
      else { throw invalid }
      let wear = try row[9].map { try JSONDecoder().decode(WearEvidence.self, from: Data($0.utf8)) }
      let original = ImportedInterval(
        order: order, start: start, end: end, low: low, high: high, cells: cells,
        results: saved, provenance: provenance, note: row[8], wear: wear)
      result.append(
        HistoryRow(
          id: id, series: series, startBoundary: a, endBoundary: b, startLabel: from,
          endLabel: to, low: first, note: try effective(id, .note, row[8]), written: last,
          instant: nil,
          wear: wear, original: original))
    }
    for row in try rows(
      """
      SELECT id,printf('%!.17g',instant),written,note,percentageUsed,offset,source,read,spare,
        temperature,powerOnHours,mediaErrors,warning,passed,alerts FROM readings WHERE series=? ORDER BY id
      """,
      [series])
    {
      guard let id = row[0], let text = try effective(id, .instant, row[1]),
        let time = Double(text), time.isFinite, time >= -62_135_596_800, time < 253_402_300_800,
        let raw = row[2], let percent = UInt8(row[4] ?? "")
      else { throw invalid }
      let written = try counter(id, raw)
      if let prev = result.last {
        guard let x = UInt128(prev.written), let y = UInt128(written), x <= y,
          (prev.instant ?? -.infinity) <= time,
          (prev.endLabel ?? "") < HistoryRow.label(time, in: zone)
        else { throw invalid }
      }
      result.append(
        HistoryRow(
          id: id, series: series, startBoundary: nil, endBoundary: nil, startLabel: nil,
          endLabel: nil, low: result.last?.written, note: try effective(id, .note, row[3]),
          written: written,
          instant: time, wear: WearEvidence(percent: percent, bound: false, qualifierTB: nil),
          original: nil, telemetry: try Telemetry(row)))
    }
    return result
  }

  func correction(target: String, field: EditableField, value: String?, reason: String, date: Date)
    throws -> Correction
  {
    let invalid = Fault("Choose an editable field, a changed value and a reason.")
    guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid }
    let table: String
    switch field {
    case .instant: table = "readings"
    case .startLabel, .endLabel: table = "intervals"
    case .note: table = Int(target) == nil ? "intervals" : "readings"
    case .written: table = Int(target) == nil ? "boundaries" : "readings"
    }
    guard let series = try scalar("SELECT series FROM \(table) WHERE CAST(id AS TEXT)=?", [target])
    else { throw invalid }
    let column =
      table == "boundaries"
      ? "units" : field == .instant ? "printf('%!.17g',instant)" : field.rawValue
    var before = try scalar("SELECT \(column) FROM \(table) WHERE CAST(id AS TEXT)=?", [target])
    let changes = try revisions()
    if let latest = changes.last(where: { $0.target == target && $0.field == field }) {
      before = latest.after
    }
    guard before != value, let next = Int64(exactly: changes.count) else { throw invalid }
    let revision = Revision(
      id: next + 1, target: target, field: field, before: before, after: value,
      reason: reason, actor: "local", instant: date.timeIntervalSince1970)
    let rows = try timeline(series)
    let updated = try timeline(series, applying: revision)
    let affected = rows.indices.filter { rows[$0] != updated[$0] }
    guard let first = affected.first, let last = affected.last else { throw invalid }
    let range = max(0, first - 1)..<min(rows.count, last + 2)
    return Correction(
      before: Array(rows[range]), after: Array(updated[range]), stamp: try stamp(),
      revision: revision)
  }
}

extension Collector {
  public func history(series: String? = nil) throws -> HistorySnapshot {
    try access.state(write: false) {
      try recovery.checkInspection()
      let invalid = Fault("Unknown series.")
      guard try Access.validate(access.database) else {
        guard series == nil || series == "all" else { throw invalid }
        return HistorySnapshot(stamp: [], rows: [], revisions: [])
      }
      try Store.standalone(access.database)
      let db = try Store(access.database, write: false, allowPrevious: true)
      let stamp = try db.stamp()
      let requested = series ?? stamp[2] ?? "all"
      let ids = try db.rows("SELECT id FROM series ORDER BY opening").compactMap { $0[0] }
      guard requested == "all" || ids.contains(requested) else { throw invalid }
      let rows = try ids.filter { requested == "all" || $0 == requested }.flatMap {
        try db.timeline($0)
      }
      let targets = Set(
        rows.flatMap { [$0.id, $0.startBoundary, $0.endBoundary].compactMap { $0 } })
      var result = HistorySnapshot(
        stamp: stamp, rows: rows,
        revisions: try db.revisions().filter { targets.contains($0.target) })
      for row in try db.rows(
        "SELECT s.id,d.model,d.capacity FROM series s LEFT JOIN devices d ON d.id=s.device")
      {
        if let id = row[0], requested == "all" || requested == id {
          if let name = row[1], let size = row[2].flatMap(UInt64.init) {
            result.devices[id] =
              "\(name) · \((Double(size)/1e9).formatted(.number.precision(.fractionLength(0...2)))) GB"
          } else {
            result.devices[id] = "Unbound import"
          }
        }
      }
      return result
    }
  }

  public func preview(
    _ snapshot: HistorySnapshot, target: String, field: EditableField,
    value: String?, reason: String
  ) throws -> Correction {
    try access.state(write: false) {
      try recovery.checkInspection()
      try Store.standalone(access.database)
      let db = try Store(access.database, write: false)
      guard try db.stamp() == snapshot.stamp,
        snapshot.rows.contains(where: {
          $0.id == target || $0.startBoundary == target || $0.endBoundary == target
        })
      else { throw changed }
      return try db.correction(
        target: target, field: field, value: value, reason: reason, date: now())
    }
  }

  public func revert(_ snapshot: HistorySnapshot, revision: Int64, reason: String) throws
    -> Correction
  {
    guard let prior = snapshot.revisions.first(where: { $0.id == revision }) else { throw changed }
    return try preview(
      snapshot, target: prior.target, field: prior.field, value: prior.before, reason: reason)
  }

  public func apply(_ correction: Correction) throws {
    try access.capture {
      try access.state(write: true) {
        let service = recovery
        try service.checkInspection()
        try Store.standalone(access.database)
        do {
          let db = try Store(access.database, write: true)
          try db.transaction {
            guard try db.stamp() == correction.stamp else { throw changed }
            let r = correction.revision
            try db.execute(
              "INSERT INTO revisions VALUES(?,?,?,?,?,?,?,?)",
              [
                String(r.id), r.target, r.field.rawValue, r.before, r.after, r.reason, r.actor,
                String(now().timeIntervalSince1970),
              ])
            guard !correction.after.isEmpty else { throw changed }
            try db.refreshEvents(policy: access.settings().policy)
            try db.advance()
          }
        }
        service.evidence.record(.database, result: "success")
        service.afterChange()
      }
    }
  }
}
