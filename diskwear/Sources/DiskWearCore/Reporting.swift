import Foundation

public struct Telemetry: Codable, Equatable, Sendable {
  public let offset: Int
  public let source: String
  public let read, powerOnHours, mediaErrors: String?
  public let spare, temperature: Int?
  public let warning, alerts: Int
  public let passed: Bool

  init(_ r: [String?]) throws {
    guard let seconds = Int(r[5] ?? ""), let kind = r[6], let mask = Int(r[12] ?? ""),
      let status = r[13], let bits = Int(r[14] ?? "")
    else { throw Fault("Invalid telemetry.") }
    offset = seconds
    source = kind
    read = r[7]
    spare = r[8].flatMap(Int.init)
    temperature = r[9].flatMap(Int.init)
    powerOnHours = r[10]
    mediaErrors = r[11]
    warning = mask
    passed = status == "1"
    alerts = bits
  }
}

public enum Resolution: String, Codable, CaseIterable, Sendable {
  case raw, intervals, daily, weekly, monthly, quarterly, yearly

  func bin(_ date: Date, _ calendar: Calendar) -> DateInterval {
    switch self {
    case .weekly: return calendar.dateInterval(of: .weekOfYear, for: date)!
    case .monthly: return calendar.dateInterval(of: .month, for: date)!
    case .quarterly:
      var parts = calendar.dateComponents([.year, .month], from: date)
      parts.month = ((parts.month! - 1) / 3) * 3 + 1
      let start = calendar.date(from: parts)!
      return DateInterval(start: start, end: calendar.date(byAdding: .month, value: 3, to: start)!)
    case .yearly: return calendar.dateInterval(of: .year, for: date)!
    default: return calendar.dateInterval(of: .day, for: date)!
    }
  }
}

public struct ReportQuery: Encodable, Sendable {
  public let mode: Resolution
  public let from, until, series: String?
  public let last: Int?
  public init(
    mode: Resolution = .raw, from: String? = nil, until: String? = nil,
    series: String? = nil, last: Int? = nil
  ) throws {
    guard [from, until].compactMap({ $0 }).allSatisfy(Store.validDateLabel),
      (from ?? "") <= (until ?? "9999-12-31"), (last ?? 1) > 0,
      series == nil || series == "all" || UUID(uuidString: series ?? "") != nil
    else { throw Fault("Invalid history filters.") }
    self.mode = mode
    self.from = from
    self.until = until
    self.series = series
    self.last = last
  }
}

struct Window {
  let calendar: Calendar
  let start, end: Date
  let query: ReportQuery
  static func day(_ label: String, _ calendar: Calendar) -> Date {
    let p = label.split(separator: "-").compactMap { Int($0) }
    return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))!
  }
  init(_ query: ReportQuery, _ zone: TimeZone) {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = zone
    c.firstWeekday = 2
    c.minimumDaysInFirstWeek = 4
    calendar = c
    self.query = query
    start = query.from.map { Self.day($0, c) } ?? Date(timeIntervalSince1970: -62_135_683_200)
    end =
      query.until.map { c.dateInterval(of: .day, for: Self.day($0, c))!.end }
      ?? Date(timeIntervalSince1970: 253_402_387_200)
  }
  func label(_ date: Date) -> String {
    HistoryRow.label(date.timeIntervalSince1970, in: calendar.timeZone)
  }
  func contains(_ date: Date) -> Bool { start <= date && date < end }
  func date(_ row: HistoryRow) -> Date {
    row.instant.map(Date.init(timeIntervalSince1970:)) ?? Self.day(row.endLabel!, calendar)
  }
  func close(_ instant: Date) -> Date {
    calendar.startOfDay(for: instant) == instant ? instant.addingTimeInterval(-1) : instant
  }
}

extension UInt128 {
  package var gb: Double { Double(self) * 512 / 1_000_000 }
}

public struct Span: Encodable, Sendable {
  public enum Kind: String, Encodable, Sendable { case measured, legacy, bridge }
  public let kind: Kind
  public let baselineID, baselineBoundary: String?
  public let reading: HistoryRow
  public let start, end: Double
  public let startLabel, endLabel: String?
  public let deltaUnits: String
  public let gb: Double
  public let gbPerDay: Double?
  public let allocated, activity, gap: Bool
  public var seconds: Double? { kind == .measured ? end - start : nil }
}

public struct Total: Encodable, Sendable {
  public let units: String
  public let gb, tb, days: Double
  public let gbPerDay: Double?
  init(_ spans: [Span], days: Double) throws {
    try self.init(deltas: spans.map { $0.reading.delta }, days: days)
  }

  init(deltas: [UInt128], days: Double) throws {
    var units: UInt128 = 0
    for delta in deltas {
      let (sum, overflow) = units.addingReportingOverflow(delta)
      guard !overflow else { throw Fault("Write total exceeds supported range.") }
      units = sum
    }
    self.units = String(units)
    gb = units.gb
    tb = gb / 1000
    self.days = days
    gbPerDay = days > 0 ? gb / days : nil
  }
}

public struct ReportRow: Encodable, Sendable, Identifiable {
  public let id, series, label, zone, precision: String
  public let time: Double
  public let reading: HistoryRow?
  public let spans: [Span]
  public let measured, legacy: Total?
  // Includes whole imports in this bin. Never add this to legacy a second time.
  public internal(set) var estimatedImport: Total? = nil
  public var importedTotal: Total? { estimatedImport ?? legacy }
  public var displayRate: Double? { observedGBPerDay ?? importedTotal?.gbPerDay }
  public var displayDelta: String? {
    guard let estimate = estimatedImport else { return deltaUnits }
    return String((UInt128(measured?.units ?? "") ?? 0) + (UInt128(estimate.units) ?? 0))
  }
  public let observedGBPerDay: Double?
  public let coverage: [String]
  public var note: String { reading?.note ?? "" }
  public var written: String? { reading?.written }
  public var lifetimeTB: Double? { written.flatMap(UInt128.init).map { $0.gb / 1000 } }
  public var deltaUnits: String? {
    if reading != nil { return spans.first?.deltaUnits }
    guard measured != nil || legacy != nil else { return nil }
    return String((UInt128(measured?.units ?? "") ?? 0) + (UInt128(legacy?.units ?? "") ?? 0))
  }
  public var display: [String] {
    [
      label, series, id, written ?? "", deltaUnits ?? "unknown",
      observedGBPerDay.map { String(format: "%.3f", $0) } ?? "unknown",
      coverage.joined(separator: ", "), note,
    ]
  }
  public var text: String {
    var fields = display
    fields[4] = displayDelta ?? "unknown"
    fields[5] = displayRate.map { String(format: "%.3f", $0) } ?? "unknown"
    if let importedTotal {
      fields.append(estimatedImport == nil ? "Imported" : "Estimated import")
      fields.append("\(Int(importedTotal.days)) covered days")
      fields.append(importedTotal.units)
      if let rate = importedTotal.gbPerDay { fields.append(String(format: "%.3f", rate)) }
    }
    return fields.joined(separator: " · ")
  }
  static func tie(_ a: Self, _ b: Self) -> Bool {
    if a.series != b.series { return a.series < b.series }
    if let x = Int(a.id), let y = Int(b.id) { return x < y }
    return a.id < b.id
  }
}

// Cumulative rounded shares telescope across adjacent bins, including clipped queries.
// Divide first so the multiplier cannot overflow even for a UInt128.max counter.
private struct ImportShare {
  let start, end: Date
  let units: UInt128

  init(_ span: Span, interval: DateInterval, window: Window, days: Int) {
    let origin = Date(timeIntervalSince1970: span.start)
    start = max(origin, interval.start, window.start)
    end = min(Date(timeIntervalSince1970: span.end), interval.end, window.end)
    let divisor = UInt128(days)
    let delta = span.reading.delta
    func cumulative(_ date: Date) -> UInt128 {
      let count = window.calendar.dateComponents([.day], from: origin, to: date).day!
      let n = UInt128(min(days, max(0, count)))
      return delta / divisor * n + (delta % divisor * n + divisor / 2) / divisor
    }
    units = cumulative(end) - cumulative(start)
  }
}

private struct Bin {
  let interval: DateInterval
  var spans = [Span]()
  var crossing = false
  var shares = [ImportShare]()
  func row(_ w: Window, _ series: String) throws -> ReportRow {
    let measured = spans.filter { $0.allocated && $0.kind == .measured }
    let legacy = spans.filter { $0.allocated && $0.kind == .legacy }
    let observed = spans.filter { $0.activity && ($0.seconds ?? 0) > 0 }
    func sum(_ rows: [Span]) throws -> Total? {
      try rows.isEmpty ? nil : Total(rows, days: rows.reduce(0) { $0 + ($1.seconds ?? 0) } / 86400)
    }
    var flags = [String]()
    if crossing { flags.append("unallocated") }
    if spans.contains(where: { $0.gap || $0.seconds == 0 || $0.kind == .bridge }) {
      flags.append("gap")
    }
    func coveredDays(_ ranges: [(Date, Date)]) -> Double {
      var last: Date?
      var days = 0
      for (start, end) in ranges.sorted(by: { $0.0 < $1.0 }) {
        let lower = max(last ?? start, start)
        if lower > start && !flags.contains("overlap") { flags.append("overlap") }
        if lower < end {
          days += w.calendar.dateComponents([.day], from: lower, to: end).day!
        }
        last = max(last ?? end, end)
      }
      return Double(days)
    }
    let whole = legacy.map { (Date(timeIntervalSince1970: $0.start), Date(timeIntervalSince1970: $0.end)) }
    let days = coveredDays(whole)
    var estimate: Total?
    if !shares.isEmpty {
      estimate = try Total(
        deltas: legacy.map { $0.reading.delta } + shares.map(\.units),
        days: coveredDays(whole + shares.map { ($0.start, $0.end) }))
      flags.append("estimated import")
    }
    var edge = interval.start.timeIntervalSince1970
    var contained = spans.filter(\.allocated).map { ($0.start, $0.end) }
    contained += shares.map { ($0.start.timeIntervalSince1970, $0.end.timeIntervalSince1970) }
    contained.sort { $0.0 < $1.0 }
    var gap = false
    for (start, end) in contained {
      if start > edge { gap = true }
      edge = max(edge, end)
    }
    if gap || edge < interval.end.timeIntervalSince1970 || interval.start < w.start
      || interval.end > w.end
    {
      flags.append("partial")
      if contained.first?.0 != interval.start.timeIntervalSince1970
        || edge < interval.end.timeIntervalSince1970
      {
        flags.append("unmeasured boundary")
      }
      if !flags.contains("gap") { flags.append("gap") }
    }
    if contained.isEmpty && estimate == nil { flags.append("unknown") }
    let label = w.label(interval.start)
    return try ReportRow(
      id: series + "/" + label, series: series, label: label, zone: w.calendar.timeZone.identifier,
      precision: w.query.mode.rawValue, time: interval.start.timeIntervalSince1970, reading: nil,
      spans: spans,
      measured: sum(measured), legacy: legacy.isEmpty ? nil : Total(legacy, days: days),
      estimatedImport: estimate,
      observedGBPerDay: sum(observed)?.gbPerDay, coverage: flags)
  }
}

struct SeriesReport {
  let rows: [HistoryRow]
  let window: Window
  let breaks: [Date]

  func build() throws -> [ReportRow] {
    guard let series = rows.first?.series else { return [] }
    let w = window
    let c = w.calendar
    let mode = w.query.mode
    let grouped = mode != .raw && mode != .intervals
    var result = [ReportRow]()
    var bins = [Date: Bin]()
    var prior: HistoryRow?
    var previous: Date?
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = c.timeZone
    for r in rows {
      let date = w.date(r)
      defer {
        prior = r
        previous = date
      }
      let legacy = r.instant == nil
      let close = legacy ? date : w.close(date)
      let end = legacy ? c.dateInterval(of: .day, for: date)!.end : date
      let start = r.startLabel.map { Window.day($0, c) } ?? previous ?? date
      let kind: Span.Kind = legacy ? .legacy : prior?.endLabel != nil ? .bridge : .measured
      let duration = end.timeIntervalSince(start)
      let overlaps = duration > 0 ? start < w.end && end > w.start : w.contains(date)
      if mode == .raw ? !w.contains(date) : !overlaps { continue }
      if mode == .intervals && r.low == nil { continue }
      let endpoint = duration == 0 ? date : close
      let bin = mode.bin(min(max(endpoint, w.start), w.end.addingTimeInterval(-1)), c)
      if grouped && r.low == nil && w.contains(date) {
        bins[bin.start] = bins[bin.start] ?? Bin(interval: bin)
      }
      var spans = [Span]()
      if r.low != nil {
        let days = legacy ? Double(r.inclusiveDays!) : duration / 86400
        let allocated =
          kind != .bridge && start >= w.start && end <= w.end
          && (!grouped || (start >= bin.start && end <= bin.end))
        let i = breaks.partitioningAfter(start)
        let gap = kind == .bridge || (i < breaks.count && breaks[i] <= end)
        let span = Span(
          kind: kind, baselineID: legacy ? r.startBoundary : prior?.id,
          baselineBoundary: kind == .bridge ? prior?.endBoundary : nil, reading: r,
          start: start.timeIntervalSince1970, end: end.timeIntervalSince1970,
          startLabel: r.startLabel ?? prior?.endLabel, endLabel: r.endLabel,
          deltaUnits: String(r.delta), gb: r.delta.gb,
          gbPerDay: kind != .bridge && days > 0 ? r.delta.gb / days : nil,
          allocated: allocated, activity: kind == .measured && date > w.start && date <= w.end,
          gap: gap)
        spans.append(span)
        if grouped {
          bins[bin.start, default: Bin(interval: bin)].spans.append(span)
          if !allocated {
            var cursor = mode.bin(max(start, w.start), c)
            while cursor.start <= bin.start {
              bins[cursor.start, default: Bin(interval: cursor)].crossing = true
              if legacy {
                bins[cursor.start]?.shares.append(
                  ImportShare(span, interval: cursor, window: w, days: Int(days)))
              }
              cursor = mode.bin(cursor.end, c)
            }
          }
        }
      }
      if grouped { continue }
      let span = spans.first
      let label = r.endLabel ?? formatter.string(from: date)
      var flags = [span?.kind.rawValue ?? "baseline"]
      if span?.allocated == false { flags.append("unallocated") }
      if span?.gap == true || span?.seconds == 0 { flags.append("gap") }
      result.append(
        ReportRow(
          id: r.id, series: series, label: label, zone: c.timeZone.identifier,
          precision: legacy ? "date" : "instant", time: date.timeIntervalSince1970, reading: r,
          spans: spans,
          measured: nil, legacy: nil, observedGBPerDay: span?.gbPerDay, coverage: flags))
    }
    if let first = bins.keys.min(), let last = bins.keys.max() {
      var at = first
      while at <= last {
        let bin = bins[at] ?? Bin(interval: mode.bin(at, c))
        result.append(try bin.row(w, series))
        at = bin.interval.end
      }
    }
    return result
  }
}

extension Array where Element == Date {
  func partitioningAfter(_ date: Date) -> Int {
    var i = 0
    var j = count
    while i < j {
      let middle = (i + j) / 2
      if self[middle] <= date { i = middle + 1 } else { j = middle }
    }
    return i
  }
}
