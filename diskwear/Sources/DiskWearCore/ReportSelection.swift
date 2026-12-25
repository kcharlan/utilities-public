import Foundation

public enum HistoryColumn: String, Encodable, CaseIterable, Sendable {
  case date, series, id, written, delta, rate, coverage, note
}

public struct Report: Encodable, Sendable {
  public let version: Int
  public let generated, zone, scope: String
  public let query: ReportQuery
  public let analysisZones: [String: String]
  public private(set) var rows: [ReportRow]
  public private(set) var events: [ReportEvent]
  public private(set) var revisions: [Revision]
  public private(set) var search = ""
  public private(set) var sort = HistoryColumn.date
  public private(set) var descending = false
  package let stamp: [String?]
  let policy: MaintenanceSettings
  let failureID: String?
  enum CodingKeys: String, CodingKey {
    case version, generated, zone, scope, query, analysisZones, rows, events, revisions, search,
      sort, descending
  }
  public var summary: String { summary(scope: scope) }

  package var chartSummary: String {
    summary(scope: scope == "all" ? "All series" : "Series \(scope.prefix(8))")
  }

  private func summary(scope: String) -> String {
    "\(scope) · \(query.from ?? "beginning") through \(query.until ?? "latest") · \(zone) · \(query.mode.rawValue) · \(rows.count.groupedNumber) \(rows.count == 1 ? "row" : "rows")"
      + (search.isEmpty ? "" : " matching “\(search)”")
      + " · \(sort.rawValue) \(descending ? "descending" : "ascending")"
  }

  public func selected(search: String = "", sort: HistoryColumn = .date, descending: Bool = true)
    -> Self
  {
    var result = self
    result.search = search
    result.sort = sort
    result.descending = descending
    func compare<T: Comparable>(_ x: T, _ y: T) -> Bool? {
      x == y ? nil : descending ? x > y : x < y
    }
    result.rows = rows.filter {
      search.isEmpty || $0.text.range(of: search, options: .caseInsensitive) != nil
    }.sorted { a, b in
      let ordered: Bool?
      switch sort {
      case .date: ordered = compare(a.time, b.time)
      case .series: ordered = compare(a.series, b.series)
      case .id:
        switch (Int(a.id), Int(b.id)) {
        case (let x?, let y?): ordered = compare(x, y)
        case (nil, nil): ordered = compare(a.id, b.id)
        case (_?, nil): ordered = !descending
        case (nil, _?): ordered = descending
        }
      case .written: ordered = compare(UInt128(a.written ?? "") ?? 0, UInt128(b.written ?? "") ?? 0)
      case .delta:
        ordered = compare(UInt128(a.displayDelta ?? "") ?? 0, UInt128(b.displayDelta ?? "") ?? 0)
      case .rate: ordered = compare(a.displayRate ?? -1, b.displayRate ?? -1)
      case .coverage: ordered = compare(a.coverage.joined(), b.coverage.joined())
      case .note: ordered = compare(a.note, b.note)
      }
      return ordered ?? ReportRow.tie(a, b)
    }
    result.trim(selected: true)
    return result
  }

  public func page(_ index: Int, size: Int = 100) -> ArraySlice<ReportRow> {
    guard size > 0, index >= 0, index <= rows.count / size else { return [] }
    return rows.dropFirst(index * size).prefix(size)
  }

  mutating func trim(selected: Bool) {
    var sources = Set<String>()
    var targets = Set<String>()
    for row in rows {
      if let reading = row.reading { sources.insert(reading.id) }
      for span in row.spans {
        let r = span.reading
        sources.insert(r.id)
        for id in [r.startBoundary, r.endBoundary, span.baselineID, span.baselineBoundary]
          .compactMap({ $0 })
        {
          targets.insert(id)
        }
      }
    }
    revisions.removeAll { revision in
      if sources.contains(revision.target) { return false }
      // A hidden neighbor contributes only its counter and effective closing time.
      return !targets.contains(revision.target)
        || ![.written, .instant, .endLabel].contains(revision.field)
    }
    guard selected, let reportingZone = TimeZone(identifier: zone) else { return }
    let window = Window(query, reportingZone)
    let narrowed = !search.isEmpty || query.last != nil
    let selectedRows = rows
    events.removeAll { event in
      if sources.contains(event.source) { return false }
      guard event.source == event.id else { return true }
      // An unsearched view covers the full query, including host failures after its last reading.
      guard narrowed else { return false }
      let instant = event.date(window).timeIntervalSince1970
      return !selectedRows.contains { row in
        guard event.series == nil || event.series == row.series else { return false }
        if row.time == instant { return true }
        if row.reading == nil {
          let bin = window.query.mode.bin(Date(timeIntervalSince1970: row.time), window.calendar)
          if instant >= row.time && instant < bin.end.timeIntervalSince1970 { return true }
        }
        return row.spans.contains { span in
          instant >= span.start && (span.kind == .legacy ? instant < span.end : instant <= span.end)
        }
      }
    }
  }
}

public struct ActivityPoint: Sendable {
  public let start, end, rate: Double
  public let legacy, gap: Bool
  public internal(set) var estimated = false
  public let label: String
  let seconds: Double
  let baselineID, closingID: String?

  func continues(_ preceding: Self) -> Bool {
    !legacy && !preceding.legacy && !estimated && !preceding.estimated
      && !gap && !preceding.gap && preceding.end == start
      && baselineID == preceding.closingID
  }
}

extension Report {
  // Combine only consecutive measured points. Never draw across a hidden observation,
  // a gap or a legacy span. The table and exports retain all original rows.
  public func activity(series: String, limit: Int = 800) -> [ActivityPoint] {
    let dates = formatter
    let window = Window(query, dates.timeZone)
    func endpoints(_ start: Double, _ end: Double) -> String {
      dates.string(from: Date(timeIntervalSince1970: start)) + " → "
        + dates.string(from: Date(timeIntervalSince1970: end))
    }
    var points = [ActivityPoint]()
    for row in rows where row.series == series {
      var run = [Span]()
      func flush() {
        guard let first = run.first, let last = run.last else { return }
        let duration = run.reduce(0) { $0 + ($1.seconds ?? 0) }
        let writes = run.reduce(UInt128(0)) { $0 + $1.reading.delta }
        points.append(
          ActivityPoint(
            start: first.start, end: last.end, rate: writes.gb / (duration / 86400),
            legacy: false, gap: first.gap,
            label: endpoints(first.start, last.end), seconds: duration,
            baselineID: first.baselineID, closingID: last.reading.id))
        run.removeAll(keepingCapacity: true)
      }
      for span in row.spans {
        if row.estimatedLive != nil, span.kind == .measured, let rate = span.gbPerDay,
          span.start < window.start.timeIntervalSince1970 || span.end > window.end.timeIntervalSince1970
        {
          // The closing observation can fall beyond the filter. Draw only
          // the visible portion and leave the source interval intact.
          flush()
          let a = max(span.start, window.start.timeIntervalSince1970)
          let b = min(span.end, window.end.timeIntervalSince1970)
          points.append(ActivityPoint(
            start: a, end: b, rate: rate, legacy: false, gap: span.gap,
            estimated: true, label: endpoints(a, b), seconds: 0, baselineID: nil, closingID: nil))
        } else if span.activity, (span.seconds ?? 0) > 0 {
          if span.gap || run.last?.reading.id != span.baselineID { flush() }
          run.append(span)
          if span.gap { flush() }
        } else {
          flush()
          if let value = span.estimatedGBPerDay {
            points.append(
              ActivityPoint(
                start: span.start, end: span.end, rate: value, legacy: false,
                gap: span.gap, estimated: true, label: endpoints(span.start, span.end),
                seconds: 0, baselineID: nil, closingID: nil))
          } else if span.kind == .legacy, let value = span.gbPerDay {
            points.append(
              ActivityPoint(
                start: span.start, end: span.end, rate: value, legacy: true,
                gap: false, label: span.endpoints(dates), seconds: 0, baselineID: nil,
                closingID: nil))
          }
        }
      }
      flush()
    }
    points.sort { $0.start < $1.start }
    guard limit > 0, points.count > limit else { return points }
    let stride = 1 + (points.count - 1) / limit
    var result = [ActivityPoint]()
    var index = 0
    while index < points.count {
      let first = points[index]
      var last = first
      var seconds = first.seconds
      var weighted = seconds * first.rate
      let stop = min(points.count, index + stride)
      index += 1
      while index < stop && !last.legacy && !last.gap {
        let next = points[index]
        guard next.continues(last) else { break }
        last = next
        weighted += next.seconds * next.rate
        seconds += next.seconds
        index += 1
      }
      if first.end == last.end {
        result.append(first)
      } else {
        result.append(
          ActivityPoint(
            start: first.start, end: last.end, rate: weighted / seconds,
            legacy: false, gap: false, label: endpoints(first.start, last.end), seconds: seconds,
            baselineID: first.baselineID, closingID: last.closingID))
      }
    }
    return result
  }
}

extension Collector {
  public func report(_ query: ReportQuery) throws -> Report {
    try report(query, in: zone)
  }

  package func report(_ query: ReportQuery, in zone: TimeZone) throws -> Report {
    let w = Window(query, zone)
    let (inputs, stamp, revisions, recorded, policy, failure, scope) = try access.state(
      write: false
    ) {
      () throws -> (
        [SeriesInput], [String?], [Revision], [ReportEvent], MaintenanceSettings,
        [Evidence.Failure],
        String
      ) in
      try recovery.checkInspection()
      let policy = try access.settings().policy
      let failure = try Evidence(access: access).failures()
      guard try Access.validate(access.database) else {
        guard query.series == nil || query.series == "all" else { throw Fault("Unknown series.") }
        return ([], [], [], [], policy, failure, "all")
      }
      try Store.standalone(access.database)
      let store = try Store(access.database, write: false, allowPrevious: true)
      let stamp = try store.stamp()
      let scope = query.series ?? stamp[2] ?? "all"
      let recorded = try store.recordedEvents()
      return try (
        store.inputs(series: scope, events: recorded), stamp, store.revisions(), recorded, policy,
        failure, scope
      )
    }
    var events = recorded.filter { event in
      if let series = event.series { return scope == "all" || scope == series }
      return query.series == nil || query.series == "all"
    }
    for failure in failure
    where (query.series == nil || query.series == "all")
      && !events.contains(where: { $0.id == failure.id })
    {
      events.append(
        ReportEvent(
          id: failure.id, source: failure.id, series: nil, category: .failure,
          evidence: String(decoding: try JSONEncoder().encode(failure), as: UTF8.self),
          instant: failure.instant,
          dateLabel: nil, ruleVersion: 1))
    }
    var rows = [ReportRow]()
    for series in inputs {
      events += try series.derived(policy)
      rows += try SeriesReport(rows: series.rows, window: w, breaks: series.breaks(w)).build()
    }
    rows.sort { $0.time == $1.time ? ReportRow.tie($0, $1) : $0.time < $1.time }
    if let last = query.last { rows = Array(rows.suffix(last)) }
    events = events.filter { w.contains($0.date(w)) }.sorted {
      let a = $0.date(w)
      let b = $1.date(w)
      if a != b { return a < b }
      return ($0.series ?? "", $0.id) < ($1.series ?? "", $1.id)
    }
    for i in events.indices { events[i].zone = zone.identifier }
    var report = Report(
      version: 1, generated: now().ISO8601Format(), zone: zone.identifier, scope: scope,
      query: query,
      analysisZones: Dictionary(uniqueKeysWithValues: inputs.map { ($0.id, $0.zone.identifier) }),
      rows: rows, events: events, revisions: revisions, stamp: stamp, policy: policy,
      failureID: failure.map(\.id).joined(separator: ","))
    report.trim(selected: query.last != nil)
    return report
  }
}
