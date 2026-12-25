import Foundation
import DiskWearCore
import Testing

@testable import DiskWearCLI

@Test func helpFitsTerminalAndKeepsKeysInConfig() {
  for help in [CLI.usage, CLI.reportUsage, CLI.jobUsage, CLI.maintenanceUsage, CLI.configUsage] {
    for line in help.split(separator: "\n") {
      #expect(line.count <= 80, "\(line)")
    }
  }
  for key in Collector.maintenanceKeys {
    #expect(CLI.configUsage.split(separator: "\n").contains("  " + key))
    #expect(!CLI.usage.contains(key))
  }
  #expect(CLI.usage.contains("\n\nHistory and reports\n  history"))
  #expect(CLI.usage.contains("capture --link-import ID  Confirm"))
  #expect(CLI.jobUsage.contains("diskwear schedule install --daily --at 23:55"))
}

@Test func scheduleSummaryUsesScheduleClockAndOmitsMissingValues() {
  var status = ScheduleStatus()
  #expect(CLI.scheduleSummary(status).contains("diskwear schedule install"))
  status.message = "Awaiting first success"
  status.cadence = .daily("23:55")
  status.zone = "America/New_York"
  status.nextDue = Date(timeIntervalSince1970: 0)
  status.operatorResult = "1970-01-01T00:00:00Z Recorded"
  let summary = CLI.scheduleSummary(status)
  #expect(summary.contains("  Operator run    1969-12-31 19:00:00"))
  #expect(status.operatorResult == "1970-01-01T00:00:00Z Recorded")
  #expect(summary.contains("  Schedule        Daily at 23:55"))
  #expect(summary.contains("  Next due        1969-12-31 19:00:00"))
  #expect(!summary.contains("none"))
  #expect(!summary.contains("Last success"))
}

@Test func logBoundsAcrossSkippedMidnight() throws {
  let zone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
  let filter = try #require(
    LogFilter(["--from", "2018-11-04", "--until", "2018-11-04"], zone: zone))
  #expect(filter.start?.ISO8601Format() == "2018-11-04T03:00:00Z")
  #expect(filter.end?.ISO8601Format() == "2018-11-05T02:00:00Z")
}

@Test func usageFailsBeforeAccess() {
  for args in [
    ["status", "--note", "bad"], ["capture", "--json"], ["capture", "--note"],
    ["capture", "--link-import"], ["capture", "--link-import", ""],
    ["capture", "--link-import", "--note", "FAKE"], ["capture", "--note", "--link-import"],
    ["capture", "--link-import", "--link-import"],
    ["capture", "--note", "a", "--note", "b"], ["--json", "--json"], ["unknown"],
  ] {
    #expect(CLI.run(args) == 2)
  }
}

#if DEBUG
  @Test func linkImportRequiresCompatiblePendingCapture() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "diskwear-link-\(UUID())")
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let collector = Collector.harness(root.path)
    let row = ImportedInterval(
      order: 2, start: "1969-12-28", end: "1969-12-29", low: "1", high: "20",
      cells: "FAKE", results: "FAKE", provenance: "FAKE", note: nil, wear: nil)
    _ = try collector.preserve([row], source: "FAKE", hash: String(repeating: "a", count: 64)) {}
    let series = try #require(try collector.history().rows.first?.series)
    func capture(_ units: Int, token: String? = nil) throws -> Output {
      let json = """
        {"smartctl":{"exit_status":0},"device":{"name":"/dev/disk999","protocol":"NVMe"},
        "model_name":"FAKE","serial_number":"SYNTHETIC","smart_status":{"passed":true},
        "nvme_smart_health_information_log":{"data_units_written":\(units),"percentage_used":1,
        "critical_warning":0,"media_errors":0}}
        """
      try Data(json.utf8).write(to: root.appending(path: "synthetic.json"))
      return try Command().run(
        "/usr/bin/env",
        ["DISKWEAR_TEST_ROOT=\(root.path)", "DISKWEAR_TEST_NOW=0", ".build/debug/diskwear", "capture"]
          + (token.map { ["--link-import", $0] } ?? []))
    }
    #expect(try capture(30, token: "FAKE").status == 1)
    #expect(try collector.pending() == nil)
    let pending = try capture(30)
    #expect(pending.status == 1)
    let initial = try #require(try collector.pending())
    #expect(String(decoding: pending.stderr, as: UTF8.self).contains(
      "diskwear capture --link-import \(initial.linkToken)"))
    #expect(try capture(29, token: initial.linkToken).status == 1)
    #expect(try capture(29).status == 1)
    let replacement = try #require(try collector.pending())
    #expect(replacement.event != initial.event)
    #expect(try capture(31, token: initial.linkToken).status == 1)
    #expect(try collector.pending() == replacement)
    #expect(try collector.history().rows.count == 1)
    #expect(try capture(31, token: replacement.linkToken).status == 0)
    #expect(try collector.pending() == nil)
    let rows = try collector.history().rows
    #expect(rows.map(\.series) == [series, series])
    #expect(rows.map(\.written) == ["20", "31"])
    #expect(try capture(30).status == 1)
    let reset = try #require(try collector.pending())
    #expect(reset.linkableSeries == nil)
    #expect(try capture(32, token: reset.linkToken).status == 1)
    #expect(try collector.history().rows == rows)
  }
#endif
