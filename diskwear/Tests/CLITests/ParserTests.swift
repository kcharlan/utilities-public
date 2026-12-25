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
  #expect(CLI.jobUsage.contains("diskwear schedule install --daily --at 23:55"))
}

@Test func scheduleSummaryUsesScheduleClockAndOmitsMissingValues() {
  var status = ScheduleStatus()
  #expect(CLI.scheduleSummary(status).contains("diskwear schedule install"))
  status.message = "Awaiting first success"
  status.cadence = .daily("23:55")
  status.zone = "America/New_York"
  status.nextDue = Date(timeIntervalSince1970: 0)
  let summary = CLI.scheduleSummary(status)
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
    ["capture", "--note", "a", "--note", "b"], ["--json", "--json"], ["unknown"],
  ] {
    #expect(CLI.run(args) == 2)
  }
}
