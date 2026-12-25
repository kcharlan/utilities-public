import Foundation
import Testing

@testable import DiskWearCore

@Suite(.serialized) struct ReportingTests {
  @Test func dayAfterSkippedMidnight() throws {
    let zone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
    let query = try ReportQuery(mode: .daily, from: "2018-11-04", until: "2018-11-04")
    let w = Window(query, zone)
    #expect(w.start.ISO8601Format() == "2018-11-04T03:00:00Z")
    #expect(w.end.ISO8601Format() == "2018-11-05T02:00:00Z")
    let late = try Date("2018-11-05T01:59:59Z", strategy: .iso8601)
    #expect(Cadence.every(1).next(after: late, zone: zone) == w.end)
    #expect(Cadence.daily("00:15").next(after: late, zone: zone) == w.end.addingTimeInterval(900))
    let row = HistoryRow(
      id: "FAKE", series: "FAKE", startBoundary: "A", endBoundary: "B",
      startLabel: query.from, endLabel: query.until, low: "0", note: nil,
      written: "100", instant: nil, wear: nil, original: nil)
    let span = try #require(try build([row], query, zone).first?.spans.first)
    #expect(span.allocated && span.end == w.end.timeIntervalSince1970)
    #expect(try build([row], query, zone).first?.legacy?.days == 1)
    let preceding = HistoryRow(
      id: "FAKE", series: "FAKE", startBoundary: "A", endBoundary: "B",
      startLabel: "2018-11-03", endLabel: "2018-11-03", low: "0", note: nil,
      written: "100", instant: nil, wear: nil, original: nil)
    let next = reading(1, w.end.timeIntervalSince1970 + 12 * 3600, 100, 250)
    let linked = try build([preceding, next], query, zone)
    #expect(linked.first?.displayDelta == "100")
    #expect(linked.first?.estimatedBridge?.days == 1)
    #expect(linked.first?.displayRate == UInt128(100).gb)
  }

  @Test func anomalyBoundsIdentifyBothSettings() throws {
    try syntheticHome { _, c in
      for (key, value) in [("anomaly.minimumDays", "31"), ("anomaly.windowDays", "13")] {
        #expect(throws: Fault("anomaly.windowDays must be at least anomaly.minimumDays.")) {
          try c.configure(key, value)
        }
      }
    }
  }

  func reading(
    _ i: Int, _ time: Double, _ low: Int?, _ units: Int, _ note: String? = nil, wear: UInt8 = 1
  ) -> HistoryRow {
    HistoryRow(
      id: String(i), series: "FAKE", startBoundary: nil, endBoundary: nil, startLabel: nil,
      endLabel: nil,
      low: low.map(String.init), note: note, written: String(units), instant: time,
      wear: WearEvidence(percent: wear, bound: false, qualifierTB: nil), original: nil)
  }

  func build(_ rows: [HistoryRow], _ query: ReportQuery, _ zone: TimeZone = .gmt) throws
    -> [ReportRow]
  {
    try SeriesReport(rows: rows, window: Window(query, zone), breaks: []).build()
  }

  @Test func strictRangesMidnightAndTies() throws {
    for label in ["1900-02-29", "2024-2-03", "2024-02-30", "2024-01-01 ", "0000-01-01"] {
      #expect(throws: Fault.self) { try ReportQuery(from: label) }
      #expect(throws: Fault.self) { try ReportQuery(until: label) }
    }
    #expect(throws: Fault.self) { try ReportQuery(from: "2000-02-29", until: "2000-02-28") }
    _ = try ReportQuery(until: "2000-02-29")
    let rows = [
      reading(1, 0, nil, 0), reading(2, 86400, 0, 100), reading(3, 86400, 100, 120),
      reading(4, 90000, 120, 200),
    ]
    let first = try build(rows, ReportQuery(mode: .daily, until: "1970-01-01"))
    #expect(first.count == 1 && first.first?.measured?.units == "100")
    #expect(first.first?.observedGBPerDay == 0.0512)
    let tied = try build(rows, ReportQuery(mode: .intervals, from: "1970-01-02"))
    #expect(tied.map(\.id) == ["3", "4"])
    #expect(tied.first?.observedGBPerDay == nil)
    let raw = try build(rows, ReportQuery(until: "1970-01-01"))
    #expect(raw.map(\.id) == ["1"])
  }

  @Test func localDaysAndReconciliation() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    for (label, hours) in [("2024-03-10", 23), ("2024-11-03", 25)] {
      let query = try ReportQuery(mode: .daily, from: label, until: label)
      let w = Window(query, zone)
      #expect(w.end.timeIntervalSince(w.start) == Double(hours * 3600))
      let a = w.start.timeIntervalSince1970
      let b = w.end.timeIntervalSince1970
      let rows = [
        reading(1, a - 3600, nil, 1), reading(2, a + 3600, 1, 10), reading(3, b, 10, 100),
        reading(4, b + 60, 100, 120),
      ]
      let groups = try build(rows, query, zone)
      let group = try #require(groups.first)
      // The first hour used to be discarded. The crossing span now covers it
      // with the remaining four units after five were assigned before midnight.
      #expect(group.coverage == ["estimated live"])
      #expect(group.estimatedLive?.units == "4" && group.displayDelta == "94")
      #expect(group.estimatedLive?.days == 1.0 / 24)
      let partial = try build([reading(2, a + 3600, nil, 10), rows[2]], query, zone)
      #expect(partial.first?.coverage.contains("partial") == true)
      #expect(partial.first?.estimatedLive == nil && partial.first?.displayDelta == "90")
      #expect(group.measured?.units == "90")
      #expect(group.observedGBPerDay == UInt128(99).gb / (Double(hours + 1) / 24))
      #expect(group.spans.map(\.deltaUnits) == ["9", "90"])
      #expect(group.spans.first?.allocated == false)
      #expect(group.spans.last?.allocated == true)
      for mode in [Resolution.daily, .weekly, .monthly, .quarterly, .yearly] {
        let report = try build(rows, ReportQuery(mode: mode), zone)
        let attributed = report.compactMap { $0.measured?.units }.compactMap(Int.init).reduce(0, +)
        let crossing = report.flatMap(\.spans).filter { !$0.allocated }.compactMap {
          Int($0.deltaUnits)
        }.reduce(0, +)
        #expect(attributed + crossing == 119)
      }
    }
  }

  @Test func nightlyCapturesReconcileAtEveryCalendarBoundary() throws {
    // A Sunday night followed by Monday, New Year's Day. Rates vary each night.
    let start = try Date("2000-12-30T23:55:00Z", strategy: .iso8601).timeIntervalSince1970
    let rows = [
      reading(1, start, nil, 0), reading(2, start + 86400, 0, 86400),
      reading(3, start + 172800, 86400, 259200), reading(4, start + 259200, 259200, 302400),
    ]
    for mode in [Resolution.daily, .weekly, .monthly, .quarterly, .yearly] {
      let result = try build(rows, ReportQuery(mode: mode))
      let expected = mode == .daily ? ["300", "86700", "172350", "43050"] : ["87000", "215400"]
      #expect(result.map(\.displayDelta) == expected)
      #expect(result.allSatisfy { $0.displayRate != nil && !$0.coverage.contains("unknown") })
      #expect(result.flatMap(\.spans).map(\.deltaUnits) == ["86400", "172800", "43200"])
      let clipped = try build(rows, ReportQuery(mode: mode, from: "2001-01-01", until: "2001-01-01"))
      #expect(clipped.map(\.displayDelta) == ["172350"])
      #expect(clipped.first?.displayRate == UInt128(172350).gb)
    }
    let days = try build(rows, ReportQuery(mode: .daily))
    #expect(days[1].observedGBPerDay == UInt128(86400).gb)
    #expect(days[1].measured == nil && !days[1].coverage.contains("gap"))
    #expect(days[1].description.contains("86,700"))
  }

  @Test func nightlySharesUseElapsedTimeAndRoundOnlyOnce() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    for (label, hours) in [("2024-03-10", 23), ("2024-11-03", 25)] {
      let filter = try ReportQuery(mode: .daily, from: label, until: label)
      let w = Window(filter, zone)
      let seconds = 3600 * hours
      let rows = [
        reading(1, w.start.timeIntervalSince1970 - 300, nil, 0),
        reading(2, w.end.timeIntervalSince1970 - 300, 0, seconds),
        reading(3, w.end.timeIntervalSince1970 + 86100, seconds, seconds + 86400),
      ]
      let day = try #require(try build(rows, filter, zone).first)
      #expect(day.displayDelta == String(seconds))
      #expect(abs((day.displayRate ?? 0) - UInt128(86400).gb) < 1e-10)
    }
    let start = reading(1, 0.25, nil, 0)
    let last = reading(2, 86400 * 9 + 0.25, 0, 5)
    let days = try build([start, last], ReportQuery(mode: .daily))
    #expect(days.count == 10 && days.allSatisfy { $0.displayRate != nil })
    #expect(days.compactMap { Int($0.displayDelta ?? "") }.reduce(0, +) == 5)
    let huge = HistoryRow(id: "2", series: "FAKE", startBoundary: nil, endBoundary: nil,
      startLabel: nil, endLabel: nil, low: "0", note: nil, written: String(UInt128.max),
      instant: last.instant, wear: nil, original: nil)
    let wide = try build([start, huge], ReportQuery(mode: .daily))
    #expect(wide.compactMap { UInt128($0.displayDelta ?? "") }.reduce(0, +) == UInt128.max)
  }

  @Test func storageAndHistoryGroupNumbersForDisplayOnly() throws {
    var storage = StorageReport()
    storage.categories = ["FAKE": 12345678]
    storage.reclaimable = 1234
    storage.classify(0)
    #expect(storage.text.contains("FAKE 12,345,678 bytes"))
    #expect(storage.text.contains("Total 12,345,678 bytes, reclaimable 1,234 bytes"))
    #expect(String(decoding: try JSONEncoder().encode(storage), as: UTF8.self).contains("12345678"))
    let rows = [reading(1, 0, nil, 0), reading(2, 86400, 0, 12345678, "FAKE 12345678")]
    let row = try #require(try build(rows, ReportQuery(mode: .intervals)).first)
    #expect(row.description.contains("12,345,678 units"))
    #expect(row.description.contains("6,320.987 GB"))
    #expect(row.description.contains("FAKE 12345678"))
    #expect(row.displayDelta == "12345678")
    #expect(UInt128.max.groupedNumber == "340,282,366,920,938,463,463,374,607,431,768,211,455")
    let wear = ReportEvent(id: "FAKE", source: "FAKE", series: nil, category: .wear,
      evidence: "1% rise at 12345678 units (+5678 units)", instant: 0, dateLabel: nil, ruleVersion: 1)
    #expect(wear.explanation == "1% rise at 12,345,678 units (+5,678 units)")
    #expect(wear.evidence.contains("12345678"))
    let anomaly = ReportEvent(id: "FAKE", source: "FAKE", series: nil, category: .anomaly,
      evidence: "12345.67891 GB/day vs median 12.34567", instant: 0, dateLabel: nil, ruleVersion: 1)
    #expect(anomaly.explanation == "12,345.67891 GB/day vs median 12.34567")
  }

  @Test func filteredLiveShareKeepsSourceAndChart() throws {
    try syntheticHome { a, c in
      _ = try CaptureTests().collector(a, "FAKE-A", "0", 0).capture()
      _ = try CaptureTests().collector(a, "FAKE-A", "3000000", 3 * 86400).capture()
      let query = try ReportQuery(mode: .daily, from: "1970-01-02", until: "1970-01-02")
      let report = try c.report(query, in: .gmt)
      let row = try #require(report.rows.first)
      #expect(row.estimatedLive?.units == "1000000" && row.displayRate == 512)
      #expect(row.spans.first?.deltaUnits == "3000000" && row.observedGBPerDay == nil)
      let point = try #require(report.activity(series: row.series).first)
      #expect(point.estimated && point.start == 86400 && point.end == 172800)
      let west = try c.report(query, in: #require(TimeZone(secondsFromGMT: -28800)))
      let shifted = try #require(west.activity(series: row.series).first)
      #expect(shifted.estimated && shifted.start == 115200 && shifted.end == 201600)
      #expect(report.csv().contains("\"1000000\",\"512.000\""))
      #expect(report.html().contains("Estimated delta 1,000,000"))
      #expect(report.selected(search: "1,000,000").rows.count == 1)
    }
  }

  @Test func importEstimatesReconcileAcrossCalendarBoundaries() throws {
    try syntheticHome { _, c in
      let records = [
        ImportedInterval(
          order: 1, start: "2024-02-28", end: "2024-03-11", low: "0", high: "1300001",
          cells: "FAKE", results: "FAKE", provenance: "FAKE", note: nil, wear: nil),
        ImportedInterval(
          order: 2, start: "2024-03-11", end: "2024-03-12", low: "1300001", high: "1500001",
          cells: "FAKE", results: "FAKE", provenance: "FAKE", note: nil, wear: nil)
      ]
      _ = try c.preserve(records, source: "FAKE", hash: String(repeating: "b", count: 64)) {}
      let report = try c.report(ReportQuery(mode: .monthly))
      #expect(report.rows.map(\.displayDelta) == ["200000", "1300001"])
      #expect(report.rows.map(\.deltaUnits) == [nil, "200000"])
      #expect(report.rows.map { $0.estimatedImport?.days } == [2, 12])
      #expect(report.rows.first?.displayRate == 51.2)
      #expect(report.rows.last?.coverage.contains("overlap") == true)
      #expect(report.rows.allSatisfy { $0.observedGBPerDay == nil })
      #expect(report.rows.flatMap(\.spans).count == 2)
      #expect(report.selected(search: "estimated").rows.count == 2)
      #expect(report.selected(sort: .rate).rows.first?.label == "2024-03-01")
      #expect(report.csv().contains("Estimated import units"))
      #expect(report.html().contains("Estimated import"))
      let zone = try #require(TimeZone(identifier: "America/New_York"))
      let subset = try c.report(
        ReportQuery(mode: .daily, from: "2024-03-09", until: "2024-03-10"), in: zone)
      #expect(subset.rows.map(\.displayDelta) == ["100000", "100000"])
      for mode in [Resolution.daily, .weekly, .monthly, .quarterly, .yearly] {
        let rows = try c.report(ReportQuery(mode: mode), in: zone).rows
        #expect(rows.compactMap { Int($0.displayDelta ?? "") }.reduce(0, +) == 1500001)
      }
      let whole = try #require(try c.report(ReportQuery(mode: .yearly)).rows.first)
      #expect(whole.estimatedImport == nil)
      #expect(whole.displayRate == whole.legacy?.gbPerDay && whole.displayRate != nil)
    }
  }

  @Test func importEstimatesPreserveWideCountersAndMissingDays() throws {
    try syntheticHome { _, c in
      let row = ImportedInterval(
        order: 1, start: "2000-01-31", end: "2000-03-01", low: "0",
        high: String(UInt128.max), cells: "FAKE", results: "FAKE",
        provenance: "FAKE", note: nil, wear: nil)
      _ = try c.preserve([row], source: "FAKE", hash: String(repeating: "c", count: 64)) {}
      let months = try c.report(ReportQuery(mode: .monthly))
      #expect(months.rows.map { $0.estimatedImport?.days } == [1, 29, 1])
      #expect(months.rows.compactMap { UInt128($0.displayDelta ?? "") }.reduce(0, +) == UInt128.max)
      let clipped = try c.report(ReportQuery(mode: .monthly, from: "2000-02-01", until: "2000-02-29"))
      #expect(clipped.rows.first?.displayDelta == months.rows[1].displayDelta)
    }
  }

  @Test func linkedImportFillsWeeksThroughFirstReadingOnly() throws {
    let imported = HistoryRow(
      id: "FAKE", series: "FAKE", startBoundary: "A", endBoundary: "B",
      startLabel: "1999-12-27", endLabel: "2000-01-02", low: "0", note: nil,
      written: "7", instant: nil, wear: nil, original: nil)
    let first = try Date("2000-01-19T12:00:00Z", strategy: .iso8601).timeIntervalSince1970
    let rows = [imported, reading(1, first, 7, 16508), reading(2, first + 3600, 16508, 16608)]
    let weeks = try build(rows, ReportQuery(mode: .weekly))
    #expect(weeks.map(\.displayDelta) == ["7", "7000", "7001", "2600"])
    #expect(weeks.allSatisfy { $0.displayRate != nil && !$0.coverage.contains("unknown") })
    #expect(weeks[1].observedGBPerDay == nil && weeks[1].displayRate == 0.512)
    #expect(weeks[2].measured == nil && weeks[2].legacy == nil)
    #expect(weeks.last?.measured?.units == "100")
    #expect(weeks.last?.observedGBPerDay == UInt128(100).gb * 24)
    #expect(weeks.last?.displayRate == UInt128(2600).gb / (2.5 + 1.0 / 24))
    #expect(weeks.flatMap(\.spans).filter { $0.kind == .bridge }.count == 1)
    let middle = try build(rows, ReportQuery(mode: .weekly, from: "2000-01-10", until: "2000-01-16"))
    #expect(middle.map(\.displayDelta) == [weeks[2].displayDelta])
    for mode in [Resolution.daily, .weekly, .monthly, .quarterly, .yearly] {
      let result = try build(rows, ReportQuery(mode: mode))
      #expect(result.compactMap { Int($0.displayDelta ?? "") }.reduce(0, +) == 16608)
    }
    let firstOnly = try build([imported, reading(1, first, 7, 16508)], ReportQuery(mode: .intervals))
    #expect(firstOnly.last?.displayRate == UInt128(16501).gb / 16.5)
    #expect(firstOnly.last?.observedGBPerDay == nil)
    #expect(firstOnly.last?.displayDelta == "16501")
  }

  @Test func linkedImportUsesLocalDaysAndPreservesWideCounters() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    let imported = HistoryRow(
      id: "FAKE", series: "FAKE", startBoundary: "A", endBoundary: "B",
      startLabel: "2024-03-09", endLabel: "2024-03-09", low: "0", note: nil,
      written: "0", instant: nil, wear: nil, original: nil)
    let first = try Date("2024-03-11T16:00:00Z", strategy: .iso8601).timeIntervalSince1970
    let live = HistoryRow(id: "1", series: "FAKE", startBoundary: nil, endBoundary: nil,
      startLabel: nil, endLabel: nil, low: "0", note: nil, written: String(UInt128.max),
      instant: first, wear: nil, original: nil)
    let result = try build([imported, live], ReportQuery(mode: .daily), zone)
    #expect(result.compactMap { $0.estimatedBridge?.days } == [1, 0.5])
    #expect(result.compactMap { $0.estimatedBridge?.units } ==
      [String(UInt128.max / 3 * 2), String(UInt128.max / 3)])
    let midnight = try Date("2024-03-10T05:00:00Z", strategy: .iso8601).timeIntervalSince1970
    let tied = try build([imported, reading(1, midnight, 0, 20)], ReportQuery(mode: .intervals), zone)
    #expect(tied.last?.displayDelta == "20" && tied.last?.displayRate == nil)
    let noLink = try build([reading(1, first, nil, 20)], ReportQuery(mode: .daily), zone)
    #expect(noLink.first?.displayDelta == nil && noLink.first?.displayRate == nil)
  }

  @Test func quarterLegacyUnionAndBridge() throws {
    try syntheticHome { a, _ in
      let c = Collector(
        access: a, probe: { _ in try decode(smart("FAKE", written: "90")) },
        now: { Date(timeIntervalSince1970: 86400) }, zone: .gmt)
      let records = [
        ImportedInterval(
          order: 1, start: "1969-12-25", end: "1969-12-28", low: "0", high: "10", cells: "FAKE",
          results: "FAKE-OLD", provenance: "FAKE", note: nil, wear: nil),
        ImportedInterval(
          order: 2, start: "1969-12-28", end: "1969-12-30", low: "10", high: "30", cells: "FAKE",
          results: "FAKE-OLD", provenance: "FAKE", note: nil, wear: nil),
      ]
      _ = try c.preserve(records, source: "FAKE", hash: String(repeating: "b", count: 64)) {}
      _ = try c.capture()
      _ = try c.capture(confirming: c.pending(), linkImport: true)
      let report = try c.report(ReportQuery(mode: .quarterly, from: "1969-12-24"))
      let q = try #require(report.rows.first)
      #expect(q.label == "1969-10-01")
      #expect(q.legacy?.days == 6 && q.legacy?.units == "30")
      #expect(q.coverage.contains("overlap") && q.coverage.contains("partial"))
      let bridge = try #require(report.rows.flatMap(\.spans).last)
      #expect(bridge.kind == .bridge && !bridge.allocated && bridge.gbPerDay == nil)
      #expect(bridge.deltaUnits == "60")
      #expect(bridge.estimatedGBPerDay == UInt128(60).gb / 2)
      #expect(report.rows.map(\.displayDelta) == ["60", "30"])
      #expect(report.rows.map { $0.estimatedBridge?.units } == ["30", "30"])
      let points = report.activity(series: q.series, limit: 1)
      try #require(points.count == 3)
      #expect(points[1].end == points[2].start && points[2].estimated)
      #expect(points[2].end == 86400 && points[2].rate == UInt128(60).gb / 2)
      #expect(report.html().contains("class=\"estimated\""))
      #expect(report.csv().contains("Estimated bridge units"))
      #expect(report.html().contains("FAKE-OLD"))
      let boundary = try #require(bridge.baselineBoundary)
      try c.apply(
        c.preview(c.history(), target: boundary, field: .written, value: "32", reason: "FAKE"))
      let linked = try c.report(ReportQuery(mode: .intervals)).selected(search: "bridge")
      #expect(linked.revisions.map(\.target) == [boundary])
      #expect(linked.rows.first?.deltaUnits == "58")
      #expect(linked.rows.first?.estimatedBridge?.units == "58")
      #expect(linked.rows.first?.description.contains("Estimated bridge") == true)
    }
  }

  @Test func strictMedianMissesAndZone() throws {
    var policy = MaintenanceSettings()
    policy.values = [
      "anomaly.minimumDays": "2", "anomaly.windowDays": "2", "anomaly.minimumGB": "0",
    ]
    func events(_ deltas: [Int], gap: Double? = nil) throws -> [ReportEvent] {
      var rows = [reading(1, 0, nil, 0)]
      var units = 0
      for (index, delta) in deltas.enumerated() {
        rows.append(reading(index + 2, Double((index + 1) * 86400), units, units + delta, wear: 3))
        units += delta
      }
      let stops =
        gap.map {
          [
            ReportEvent(
              id: "FAKE-GAP", source: "FAKE", series: nil, category: .gap, evidence: "FAKE",
              instant: $0, dateLabel: nil, ruleVersion: 1)
          ]
        } ?? []
      return try SeriesInput(id: "FAKE", zone: .gmt, rows: rows, interruptions: stops).derived(
        policy)
    }
    #expect(try events([10, 10, 20]).filter { $0.category == .anomaly }.isEmpty)
    #expect(try events([10, 10, 5]).filter { $0.category == .anomaly }.isEmpty)
    let observed = try events([10, 10, 21])
    #expect(observed.last?.category == .anomaly && observed.last?.dateLabel == "1970-01-03")
    #expect(observed[1].evidence.contains("skipped levels") && observed[1].deltaUnits == "10")
    #expect(try events([10, 10, 4]).last?.category == .anomaly)
    #expect(try events([0, 0, 1]).last?.category == .anomaly)
    #expect(try events([0, 0, 0]).last?.category != .anomaly)
    #expect(try events([10, 10, 21], gap: 90000).last?.category != .anomaly)
    #expect(try events([10, 10, 21], gap: 172800).last?.category != .anomaly)
    policy.values["anomaly.minimumGB"] = "20"
    #expect(try events([10, 10, 21]).last?.category != .anomaly)
    policy.values["anomaly.minimumDays"] = "3"
    #expect(throws: Fault.self) { try policy.validate() }
    for v in ["nan", "inf", "1", "0"] {
      #expect(!Collector.validSetting("anomaly.high", v, hours: nil))
    }
  }

  @Test func selectedRowsAndAtomicPublication() throws {
    try syntheticHome { a, c in
      let empty = try c.report(ReportQuery())
      #expect(empty.rows.isEmpty && !FileManager.default.fileExists(atPath: a.root.path))
      let notes = [
        "  =FAKE", " +FAKE", "-FAKE", "@FAKE", " \t=FAKE", "FAKE \"\r\n<script>", "HIDDEN",
        "FAKE last",
      ]
      for (i, note) in notes.enumerated() {
        _ = try CaptureTests().collector(a, "FAKE-A", String(i * 10), Double(100 + i)).capture(
          note: note)
      }
      let report = try c.report(ReportQuery(mode: .intervals))
      let chosen = report.selected(search: "fake", sort: .written)
      #expect(chosen.page(0, size: 2).map(\.id) == ["8", "6"])
      #expect(chosen.page(2, size: 2).map(\.id) == ["3", "2"])
      #expect(chosen.rows.first?.spans.first?.baselineID == "7")
      #expect(chosen.rows.first?.spans.first?.deltaUnits == "10")
      let series = try #require(chosen.rows.first?.series)
      let chart = chosen.activity(series: series, limit: 1)
      #expect(chart.count == 2 && chart.first?.end == 105 && chart.last?.start == 106)
      #expect(!chosen.html().contains("HIDDEN") && !chosen.html().contains("<script>"))
      let csv = try c.report(ReportQuery()).csv()
      for note in notes.prefix(5) { #expect(csv.contains("\"'" + note + "\"")) }
      #expect(csv.contains("FAKE \"\"\r\n<script>"))
      let file = try c.export(chosen, format: .json)
      let copy = try c.export(chosen, format: .json)
      #expect(copy != file)
      #expect(try Data(contentsOf: copy) == Data(contentsOf: file))
      let object = try #require(
        try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
      let list = try #require(object["rows"] as? [[String: Any]])
      #expect(list.compactMap { $0["id"] as? String } == chosen.rows.map(\.id))
      #expect(throws: Fault.self) { try c.export(chosen, format: .csv, output: file) }
      let snapshot = try c.history()
      try c.apply(c.preview(snapshot, target: "7", field: .written, value: "61", reason: "FAKE"))
      #expect(throws: Fault.self) { try c.export(chosen, format: .csv) }
      let next = try c.report(ReportQuery(mode: .intervals, last: 1))
      #expect(next.rows.first?.spans.first?.deltaUnits == "9" && next.revisions.count == 1)
      try c.apply(c.preview(c.history(), target: "7", field: .note, value: nil, reason: "FAKE"))
      try c.apply(
        c.preview(
          c.history(), target: "7", field: .note, value: "HIDDEN-NEW", reason: "HIDDEN-REASON"))
      try c.apply(
        c.preview(c.history(), target: "7", field: .instant, value: "106.5", reason: "FAKE time"))
      let only = try c.report(ReportQuery(mode: .intervals)).selected(search: "last")
      let contents = try String(contentsOf: c.export(only, format: .json), encoding: .utf8)
      #expect(!contents.contains("HIDDEN"))
      #expect(only.revisions.map(\.field) == [.written, .instant])
      let revised = try c.report(ReportQuery())
      #expect(!revised.events.contains { $0.evidence == "HIDDEN" })
      try a.state(write: false) {
        let store = try Store(a.database, write: false)
        #expect(
          try store.scalar("SELECT count(*) FROM events WHERE supersededBy IS NOT NULL") != "0")
      }
    }
  }

  @Test func interleavedSeriesTiesAndHostEvidence() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      let other = CaptureTests().collector(a, "FAKE-B", "10", 1000)
      _ = try other.capture()
      _ = try other.capture(confirming: other.pending())
      let again = CaptureTests().collector(a, "FAKE-A", "210", 1010)
      _ = try again.capture()
      _ = try again.capture(confirming: again.pending())
      let later = CaptureTests().collector(a, "FAKE-B", "70", 1020)
      _ = try later.capture()
      _ = try later.capture(confirming: later.pending())
      try Evidence(access: a).failure(
        at: Date(timeIntervalSince1970: 1021), database: a.database, cause: .invalidSMART)
      let report = try c.report(ReportQuery(series: "all"))
      let ids = report.rows.map(\.series)
      #expect(ids.count == 4 && ids[0] < ids[1])
      #expect(report.events.filter { $0.category == .failure }.count == 1)
      #expect(report.selected().events.filter { $0.category == .failure }.count == 1)
      #expect(report.selected().events.filter { $0.category == .device }.count == 3)
      let single = try c.report(ReportQuery(series: ids[0]))
      #expect(!single.events.contains { $0.category == .failure })
      let limited = try c.report(ReportQuery(series: "all", last: 2))
      #expect(limited.rows.map(\.id) == ["3", "4"])
      #expect(limited.rows.map(\.deltaUnits) == ["110", "60"])
      let grouped = try c.report(ReportQuery(mode: .yearly, series: "all")).selected()
      #expect(grouped.rows.count == 2 && grouped.rows.allSatisfy { $0.spans.count == 1 })
      #expect(grouped.rows.map(\.series) == Array(ids.prefix(2)))
      #expect(grouped.rows.compactMap(\.deltaUnits).sorted() == ["110", "60"])
      #expect(grouped.page(0, size: 1)[0].spans.count == 1)
      #expect(grouped.selected(search: "partial").rows.count == 2)
    }
  }

  @Test func selectionRetainsBreaksAndCoveredEvents() throws {
    try syntheticHome { a, c in
      for (i, t) in [100, 200, 200, 300, 400, 500].enumerated() {
        _ = try CaptureTests().collector(a, "FAKE-A", String(100 + i), Double(t)).capture(
          note: "FAKE row \(i)")
      }
      let series = try #require(try c.history().rows.first?.series)
      for mode in [Resolution.intervals, .daily] {
        let report = try c.report(ReportQuery(mode: mode)).selected()
        let points = report.activity(series: series, limit: 1)
        #expect(points.count == 2)
        #expect(points.first?.end == 200 && points.last?.start == 200)
        #expect(points.allSatisfy { $0.label.components(separatedBy: " → ").count == 2 })
      }
      try a.state(write: true) {
        let db = try Store(a.database, write: true)
        try db.execute(
          "INSERT INTO events(id,series,instant,category,evidence) VALUES('FAKE-GAP',?,350,'gap','FAKE')",
          [series])
        try db.advance()
      }
      let report = try c.report(ReportQuery(mode: .intervals))
      #expect(report.selected().events.contains { $0.id == "FAKE-GAP" })
      #expect(report.selected(search: "row 4").events.contains { $0.id == "FAKE-GAP" })
      #expect(!report.selected(search: "row 5").events.contains { $0.id == "FAKE-GAP" })
      let grouped = try c.report(ReportQuery(mode: .daily))
      let points = grouped.activity(series: series, limit: 1)
      #expect(points.count == 4)
      #expect(points.filter(\.gap).map(\.start) == [300])
    }
  }

  @Test func analysisZoneAndCorrections() throws {
    try syntheticHome { a, _ in
      func source(_ time: Double, _ value: String, _ zone: TimeZone = .gmt) -> Collector {
        Collector(
          access: a, probe: { _ in try decode(smart("FAKE", written: value)) },
          now: { Date(timeIntervalSince1970: time) }, zone: zone)
      }
      let c = source(0, "0")
      _ = try c.configure("anomaly.minimumDays", "2")
      _ = try c.configure("anomaly.minimumGB", "0")
      for (i, n) in ["0", "10", "20", "70"].enumerated() {
        _ = try source(Double(i) * 86400, n).capture()
      }
      let travel = source(0, "0", TimeZone(secondsFromGMT: 36000)!)
      let query = try ReportQuery(from: "1970-01-03", until: "1970-01-03")
      let event = try #require(try travel.report(query).events.first { $0.category == .anomaly })
      #expect(event.dateLabel == "1970-01-03" && event.evidence.contains("GMT"))
      _ = try c.configure("anomaly.high", "5")
      #expect(try travel.report(query).events.allSatisfy { $0.category != .anomaly })
      _ = try c.configure("anomaly.high", "2")
      try c.apply(c.preview(c.history(), target: "4", field: .written, value: "32", reason: "FAKE"))
      #expect(try travel.report(query).events.allSatisfy { $0.category != .anomaly })
      try c.apply(c.revert(c.history(), revision: 1, reason: "FAKE"))
      #expect(try travel.report(query).events.contains { $0.category == .anomaly })
      try a.state(write: true) {
        let db = try Store(a.database, write: true)
        try db.transaction {
          try db.execute(
            "INSERT INTO events(id,instant,category,evidence) VALUES('FAKE',170000,'gap','FAKE')")
          try db.refreshEvents(policy: a.settings().policy)
          try db.advance()
        }
      }
      #expect(try travel.report(query).events.allSatisfy { $0.category != .anomaly })
    }
  }

  @Test func decadeOfHourlyObservations() throws {
    let hours = 3652 * 24
    let rows = (0...hours).map { reading($0, Double($0) * 3600, $0 == 0 ? nil : $0 - 1, $0) }
    let groups = try build(rows, ReportQuery(mode: .yearly))
    #expect(groups.count == 10)
    #expect(groups.flatMap(\.spans).count == hours)
    #expect(groups.compactMap { $0.measured?.units }.compactMap(Int.init).reduce(0, +) == hours)
    #expect(groups.allSatisfy { $0.coverage.isEmpty })
  }
}
