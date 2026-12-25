import Foundation

public enum EventType: String, Codable, CaseIterable, Sendable {
  case wear, warning, media, spare, gap, device, counter, note, anomaly, failure
}

public struct ReportEvent: Codable, Sendable, Identifiable, Equatable {
  public let id, source: String
  public let series: String?
  public let category: EventType
  public let evidence: String
  public let instant: Double?
  public let dateLabel: String?
  public let ruleVersion: Int
  public var written, deltaUnits: String?
  public var liveChange = false
  public var zone: String?
  public var wear: WearEvidence?

  package var explanation: String {
    // Keep raw evidence and notes untouched. Only these generated descriptions
    // contain counters or decimal rates in their prose.
    if category == .wear || category == .media || category == .anomaly {
      return evidence.replacing(/\b[0-9]+(?:\.[0-9]+)?\b/) { String($0.output).groupedNumber }
    }
    guard category == .failure,
      let failure = try? JSONDecoder().decode(Evidence.Failure.self, from: Data(evidence.utf8))
    else { return evidence }
    return
      "\(failure.mode?.rawValue.capitalized ?? "Collection") · \(failure.summary.explanation) · Attempts \(failure.count.groupedNumber)"
  }

  package var position: Date? {
    if let instant { return Date(timeIntervalSince1970: instant) }
    guard let dateLabel else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone.flatMap(TimeZone.init(identifier:)) ?? .current
    return Window.day(dateLabel, calendar)
  }

  func date(_ window: Window) -> Date {
    instant.map(Date.init(timeIntervalSince1970:)) ?? Window.day(dateLabel!, window.calendar)
  }
}

struct SeriesInput {
  let id: String
  let zone: TimeZone
  let rows: [HistoryRow]
  let interruptions: [ReportEvent]

  func breaks(_ window: Window) -> [Date] {
    interruptions.map { $0.date(window) }.sorted()
  }

  func derived(_ policy: MaintenanceSettings) throws -> [ReportEvent] {
    var results = [ReportEvent]()
    var percent: Int?
    var milestone: UInt128?
    var previous: Telemetry?
    var spare: Int?
    var media: UInt128?
    for r in rows {
      func record(_ key: EventType, _ text: String, _ notify: Bool = true, delta: String? = nil) {
        results.append(
          ReportEvent(
            id: "derived/\(id)/\(key.rawValue)/\(r.id)", source: r.id,
            series: id, category: key, evidence: text, instant: r.instant, dateLabel: r.endLabel,
            ruleVersion: 1, written: r.written, deltaUnits: delta, liveChange: notify))
      }
      if let note = r.note, !note.isEmpty { record(.note, note) }
      if let wear = r.wear, Int(wear.percent) != percent,
        let units = UInt128(r.written)
      {
        let value = Int(wear.percent)
        let change = value - (percent ?? value)
        let flag =
          percent == nil
          ? "baseline" : change < 0 ? "decrease" : change > 1 ? "skipped levels" : "rise"
        let delta = change > 0 ? milestone.map { String(units - $0) } : nil
        var text = "\(value)% \(flag)"
        if wear.bound || wear.qualifierTB != nil {
          if wear.bound { text += " · crossed \(value)%" }
          if let qualifier = wear.qualifierTB { text += " · \(qualifier) TB" }
          text += " · row-end counter \(r.written) units"
        } else {
          text += " at \(r.written) units"
        }
        record(.wear, text + (delta.map { " (+\($0) units)" } ?? ""), percent != nil, delta: delta)
        if wear.bound || wear.qualifierTB != nil { results[results.count - 1].wear = wear }
        if percent == nil || change > 0 { milestone = units }
        percent = value
      }
      guard let data = r.telemetry else { continue }
      let mask = previous?.warning ?? 0
      let passed = previous?.passed ?? true
      if data.warning != mask || data.passed != passed {
        record(
          .warning, "Warning \(mask) → \(data.warning), SMART \(data.passed ? "passed" : "failed")",
          data.warning & ~mask != 0 || (passed && !data.passed))
      }
      if let count = data.mediaErrors.flatMap(UInt128.init) {
        if let media, count > media { record(.media, "Errors \(media) → \(count)") }
        media = count
      }
      if let new = data.spare {
        if let spare, new < spare { record(.spare, "Spare \(spare)% → \(new)%") }
        spare = new
      }
      previous = data
    }
    results += try anomalies(policy)
    return results
  }

  private struct Day {
    var units: UInt128 = 0
    var seconds: Double = 0
    var source = ""
  }

  private func anomalies(_ policy: MaintenanceSettings) throws -> [ReportEvent] {
    let w = Window(try ReportQuery(), zone)
    let c = w.calendar
    let stops = breaks(w)
    let missed = Set(
      interruptions.filter { $0.category == .gap }.map { c.startOfDay(for: $0.date(w)) })
    var days = [Date: Day]()
    var previous: Date?
    for r in rows {
      guard let time = r.instant else { continue }
      let end = Date(timeIntervalSince1970: time)
      defer { previous = end }
      guard let start = previous, start < end else { continue }
      let day = c.startOfDay(for: w.close(end))
      let index = stops.partitioningAfter(start)
      guard !missed.contains(day), index == stops.count || stops[index] > end else { continue }
      days[day, default: Day()].units += r.delta
      days[day]!.seconds += end.timeIntervalSince(start)
      days[day]!.source = r.id
    }
    var valid = [(Date, Double)]()
    var events = [ReportEvent]()
    let minimum = policy.number("anomaly.minimumDays")
    let window = policy.number("anomaly.windowDays")
    let high = Double(policy["anomaly.high"])!
    let low = Double(policy["anomaly.low"])!
    let difference = Double(policy["anomaly.minimumGB"])!
    for key in days.keys.sorted() {
      guard let day = days[key], (64800...108000).contains(day.seconds) else { continue }
      let rate = day.units.gb / (day.seconds / 86400)
      let cutoff = c.startOfDay(for: c.date(byAdding: .day, value: -window, to: key)!)
      valid.removeAll { $0.0 < cutoff }
      defer { valid.append((key, rate)) }
      guard valid.count >= minimum else { continue }
      let rates = valid.map(\.1).sorted()
      let median = (rates[(rates.count - 1) / 2] + rates[rates.count / 2]) / 2
      guard abs(rate - median) >= difference,
        rate > median * high || (median > 0 && rate < median * low)
      else { continue }
      let label = w.label(key)
      events.append(
        ReportEvent(
          id: "derived/\(id)/anomaly/\(label)", source: day.source,
          series: id, category: .anomaly,
          evidence:
            "\(rate) GB/day vs median \(median) over \(rates.count) days in \(zone.identifier)",
          instant: nil, dateLabel: label, ruleVersion: 1, liveChange: true))
    }
    return events
  }
}

extension Store {
  func recordedEvents() throws -> [ReportEvent] {
    try rows(
      """
      SELECT id,series,CASE WHEN instant IS NOT NULL THEN printf('%!.17g',instant) END,
        dateLabel,category,evidence,ruleVersion FROM events
      WHERE supersededBy IS NULL AND id NOT LIKE 'derived/%'
      """
    ).map { row in
      guard let id = row[0], let type = EventType(rawValue: row[4] ?? ""),
        let evidence = row[5], let version = Int(row[6] ?? ""),
        row[2].flatMap(Double.init)?.isFinite == true || Store.validDateLabel(row[3] ?? "")
      else { throw Fault("Invalid event evidence.") }
      return ReportEvent(
        id: id, source: id, series: row[1], category: type, evidence: evidence,
        instant: row[2].flatMap(Double.init), dateLabel: row[3], ruleVersion: version)
    }
  }

  func inputs(series: String, events: [ReportEvent]) throws -> [SeriesInput] {
    let records = try rows("SELECT id,zone FROM series ORDER BY opening")
    guard series == "all" || records.contains(where: { $0[0] == series }) else {
      throw Fault("Unknown series.")
    }
    return try records.compactMap { row in
      guard let id = row[0], let zone = TimeZone(identifier: row[1] ?? "") else {
        throw Fault("Invalid series.")
      }
      guard series == "all" || id == series else { return nil }
      let stops = events.filter {
        ($0.series == nil || $0.series == id)
          && ($0.category == .gap || $0.category == .counter || $0.category == .device
            || ($0.category == .failure && $0.evidence.contains("backwardClock")))
      }
      return SeriesInput(id: id, zone: zone, rows: try timeline(id), interruptions: stops)
    }
  }

  func activeDerivedEvents() throws -> [String: (String, ReportEvent)] {
    var prior = [String: (String, ReportEvent)]()
    for r in try rows(
      "SELECT id,evidence,series,category FROM events WHERE id LIKE 'derived/%' AND supersededBy IS NULL"
    ) {
      guard let key = r[0], let raw = r[1],
        let e = try? JSONDecoder().decode(ReportEvent.self, from: Data(raw.utf8)),
        key.hasPrefix(e.id + "/"), e.series == r[2], e.category.rawValue == r[3],
        prior[e.id] == nil
      else { throw Fault("Invalid derived event evidence.") }
      prior[e.id] = (key, e)
    }
    return prior
  }

  // Keep immutable old evidence when a recalculation changes or removes a finding.
  // Logical IDs remain stable across recalculations. Physical versions never reuse a claim.
  @discardableResult func refreshEvents(policy: MaintenanceSettings) throws -> [ReportEvent] {
    let events = try recordedEvents()
    let current = try inputs(series: "all", events: events).flatMap { try $0.derived(policy) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    var prior = try activeDerivedEvents()
    var inserted = [ReportEvent]()
    for event in current {
      let old = prior.removeValue(forKey: event.id)
      if old?.1 == event { continue }
      let physical = event.id + "/" + UUID().uuidString
      try execute(
        "INSERT INTO events(id,series,instant,dateLabel,category,evidence) VALUES(?,?,?,?,?,?)",
        [
          physical, event.series, event.instant.map { String($0) }, event.dateLabel,
          event.category.rawValue,
          String(decoding: try encoder.encode(event), as: UTF8.self),
        ])
      if let old { try execute("UPDATE events SET supersededBy=? WHERE id=?", [physical, old.0]) }
      inserted.append(event)
    }
    // Self-reference represents withdrawal without a successor.
    for (physical, _) in prior.values {
      try execute("UPDATE events SET supersededBy=id WHERE id=?", [physical])
    }
    return inserted
  }
}
