import Foundation
import Testing

@testable import DiskWearCLI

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
