import Foundation
import Synchronization
import Testing

@testable import DiskWearCore

private final class JobFixture: Sendable {
  let root = FileManager.default.temporaryDirectory.appending(path: "diskwear-\(UUID())")
  let time = Mutex(0.0)
  let notices = Mutex([Notice]())
  let output = Mutex<Output?>(smart())
  init() throws { try Access.ensureDirectory(root) }
  deinit { try? FileManager.default.removeItem(at: root) }
  var access: Access { Access(root: root.appending(path: "state")) }
  var events: [EventType] { notices.withLock { $0.map(\.category) } }
  func set(_ seconds: Double) { time.withLock { $0 = seconds } }
  func collector(zone: TimeZone = .gmt) -> Collector {
    let fixture = Collector.harness(root.path)
    return Collector(
      access: access,
      probe: { [self] _ in
        guard let data = output.withLock({ $0 }) else { throw Fault("Synthetic probe failure.") }
        return try decode(data)
      }, now: { [self] in Date(timeIntervalSince1970: time.withLock { $0 }) }, zone: zone,
      agent: fixture.agent,
      notify: { [self] event in notices.withLock { $0.append(event) } })
  }
  func job() throws -> Schedule { try #require(try access.schedule()) }
  func count(_ category: String) throws -> Int {
    try Store(access.database, write: false).rows(
      "SELECT id FROM events WHERE category=?", [category]
    ).count
  }
}

struct ScheduleTests {
  @Test func nightlyCollectionNeedsConfirmationAfterImport() throws {
    let f = try JobFixture()
    let c = f.collector()
    let row = ImportedInterval(
      order: 2, start: "1969-12-26", end: "1969-12-28", low: "1", high: "10",
      cells: "FAKE", results: "FAKE", provenance: "FAKE", note: nil, wear: nil)
    _ = try c.preserve([row], source: "FAKE", hash: String(repeating: "a", count: 64)) {}
    try c.changeSchedule(.install)
    let job = try f.job()
    #expect(c.scheduleStatus().message == "Capture and confirm the drive in Disk Wear")
    #expect(c.scheduleStatus().color == .red)
    #expect(try c.pending() == nil)
    f.set(job.next.timeIntervalSince1970)
    #expect(throws: Fault("Continuity decision pending.")) { try c.wake(job.generation) }
    #expect(c.scheduleStatus().message == "Confirm the drive in Disk Wear")
    #expect(c.scheduleStatus().result == "Pending")
    let decision = try #require(try c.pending())
    _ = try c.capture(confirming: decision, linkImport: true)
    #expect(c.scheduleStatus().message == "Last automatic collection needed confirmation")
    #expect(c.scheduleStatus().color == .red)
    try c.wake(job.generation)
    #expect(c.scheduleStatus().message == "Waiting")
    #expect(c.scheduleStatus().color == .green)
  }

  @Test func driveDecisionAndSchedulePriority() throws {
    let f = try JobFixture()
    let c = f.collector()
    try c.changeSchedule(.install, cadence: .every(1))
    #expect(c.scheduleStatus().message == "Awaiting first success")
    _ = try c.capture()
    f.output.withLock { $0 = smart("FAKE-B") }
    _ = try c.runNow()
    #expect(c.scheduleStatus().message == "Confirm the drive in Disk Wear")
    f.set(4501)
    #expect(c.scheduleStatus().message == "Overdue")
    f.output.withLock { $0 = nil }
    #expect(throws: Fault.self) { try c.wake(f.job().generation) }
    #expect(c.scheduleStatus().message == "Automatic collection failed")
    try c.changeSchedule(.disable)
    #expect(c.scheduleStatus().message == "Disabled")
  }

  @Test func oneCollectorTracksTravelAcrossOperations() throws {
    let f = try JobFixture()
    let zone = Mutex(TimeZone.gmt)
    let west = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let c = Collector(
      access: f.access, probe: f.collector().probe, now: f.collector().now,
      currentZone: { zone.withLock { $0 } }, agent: f.collector().agent)
    _ = try c.capture()
    let initial = try c.report(ReportQuery())
    #expect(initial.zone == TimeZone.gmt.identifier)
    zone.withLock { $0 = west }
    f.set(60)
    _ = try c.capture(note: "FAKE travel")
    let report = try c.report(ReportQuery(until: "1969-12-31"))
    #expect(report.zone == west.identifier)
    #expect(report.rows.count == 2)
    #expect(report.rows.last?.reading?.telemetry?.offset == -28800)
    #expect(report.events.allSatisfy { $0.zone == west.identifier })
    #expect(report.analysisZones == initial.analysisZones)
    // Both early samples share a local day in the new zone. Advance to a
    // fresh bucket that differs from both the initial key and the UTC day.
    f.set(172860)
    _ = try c.capture()
    #expect(try c.recovery.manifest().lastBucket == "1970-1-2")
    try c.changeSchedule(.install)
    #expect(try f.job().zone == west.identifier)
    zone.withLock { $0 = .gmt }
    try c.changeSchedule(.update, cadence: .every(1))
    #expect(try f.job().zone == west.identifier)
    #expect(try c.report(ReportQuery()).zone == TimeZone.gmt.identifier)
  }

  @Test func calendar() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    func next(_ cadence: Cadence, _ date: String) throws -> String {
      cadence.next(after: try Date(date, strategy: .iso8601), zone: zone).ISO8601Format()
    }
    #expect(try next(.daily("02:25"), "2024-03-10T06:00:00Z") == "2024-03-10T07:00:00Z")
    #expect(try next(.every(1), "2024-03-10T06:00:00Z") == "2024-03-10T07:00:00Z")
    #expect(try next(.every(1), "2024-03-10T07:00:00Z") == "2024-03-10T08:00:00Z")
    #expect(try next(.daily("01:20"), "2024-11-03T04:00:00Z") == "2024-11-03T05:20:00Z")
    #expect(try next(.daily("01:20"), "2024-11-03T05:20:00Z") == "2024-11-04T06:20:00Z")
    #expect(Cadence.daily("01:30").minutes == [0, 15, 30, 45])
    #expect(Cadence.every(3).minutes == [0, 15, 30, 45])
    #expect(Cadence.daily("23:55").minutes == [0, 10, 15, 25, 30, 40, 45, 55])
  }

  @Test func travelAndGrace() throws {
    let f = try JobFixture()
    let c = f.collector()
    try c.changeSchedule(.install, cadence: .every(1))
    let gen = try f.job().generation
    #expect(c.scheduleStatus().color == .yellow)
    _ = try c.configure("notifications.gap", "true")
    _ = try c.configure("collection.catchUp", "false")
    let abroad = f.collector(zone: try #require(TimeZone(identifier: "Asia/Kathmandu")))
    f.set(4500)
    try abroad.wake(gen)
    try abroad.wake(gen)
    #expect(try f.job().lastSuccess?.timeIntervalSince1970 == 4500)
    f.set(8101)
    #expect(abroad.scheduleStatus().message == "Overdue")
    try abroad.wake(gen)
    #expect(try f.job().missed)
    #expect(f.events == [.gap])
    _ = try abroad.runNow()
    #expect(abroad.scheduleStatus().color == .red)
    _ = try c.configure("collection.catchUp", "true")
    f.set(6 * 3600 + 1200)
    try abroad.wake(gen)
    #expect(f.events == [.gap, .gap])
    #expect(f.notices.withLock { $0.last?.count } == 3)
    #expect(try f.count("gap") == 4)
    #expect(try f.job().next.timeIntervalSince1970 == 7 * 3600)
    #expect(abroad.scheduleStatus().color == .green)
    #expect(try abroad.history().rows.count == 3)
  }

  @Test func retriesAndEpisodes() throws {
    let f = try JobFixture()
    let c = f.collector()
    try c.changeSchedule(.install, cadence: .every(1))
    let gen = try f.job().generation
    f.output.withLock { $0 = nil }
    f.set(3600)
    #expect(throws: Fault.self) { try c.wake(gen) }
    #expect(throws: Fault.self) { try c.runNow() }
    #expect(throws: Fault.self) { try c.capture() }
    #expect(c.scheduleStatus().failures.count == 3)
    #expect(throws: Fault.self) { try f.collector().wake(gen) }
    try c.wake(gen)
    #expect(f.events == [.failure, .failure, .failure])
    #expect(try f.count("gap") == 1)
    f.set(7200)
    #expect(throws: Fault.self) { try c.wake(gen) }
    f.output.withLock { $0 = smart() }
    _ = try c.capture()
    #expect(c.scheduleStatus().failures.count == 2)
    f.set(10800)
    try c.wake(gen)
    #expect(try f.count("gap") == 2)
    #expect(c.scheduleStatus().failures.keys.sorted() == ["operator"])
    f.output.withLock { $0 = nil }
    f.set(14400)
    #expect(throws: Fault.self) { try c.wake(gen) }
    #expect(f.events.count == 4)
    f.output.withLock { $0 = smart() }
    try c.wake(gen)
    #expect(c.scheduleStatus().color == .green)
    #expect(try f.count("gap") == 2)
  }

  @Test func skippedAndRepeatedHoursDoNotDuplicateGaps() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    for (start, end, count) in [
      ("2024-03-10T05:00:00Z", "2024-03-10T08:05:00Z", 2),
      ("2024-11-03T04:00:00Z", "2024-11-03T08:05:00Z", 2),
    ] {
      let f = try JobFixture()
      let c = f.collector(zone: zone)
      f.set(try Date(start, strategy: .iso8601).timeIntervalSince1970)
      try c.changeSchedule(.install, cadence: .every(1))
      f.set(try Date(end, strategy: .iso8601).timeIntervalSince1970)
      try c.wake(f.job().generation)
      #expect(try f.count("gap") == count)
      #expect(try c.history().rows.count == 1)
    }
  }

  @Test func failedGapAccountingConsumesOnlyTwoAttempts() throws {
    for attempts in [1, 2] {
      let f = try JobFixture()
      let c = f.collector()
      try c.changeSchedule(.install, cadence: .every(1))
      let gen = try f.job().generation
      f.set(3600)
      try c.wake(gen)
      let saved = f.access.file("synthetic.saved")
      try FileManager.default.moveItem(at: f.access.database, to: saved)
      try FileManager.default.createSymbolicLink(at: f.access.database, withDestinationURL: saved)
      for i in 0..<attempts {
        let time = Double(10800 + i * 60)
        f.set(time)
        #expect(throws: Fault.self) { try c.wake(gen) }
        let status = c.scheduleStatus()
        #expect(status.color == .red && status.message == "Automatic collection failed")
        #expect(status.lastAttempt?.timeIntervalSince1970 == time)
        #expect(status.lastSuccess?.timeIntervalSince1970 == 3600)
        #expect(status.result == "Failed")
        #expect(status.nextDue?.timeIntervalSince1970 == 7200)
      }
      try FileManager.default.removeItem(at: f.access.database)
      try FileManager.default.moveItem(at: saved, to: f.access.database)
      try f.collector().wake(gen)
      #expect(try f.count("gap") == attempts)
      #expect(try c.history().rows.count == 3 - attempts)
      #expect(try f.job().next.timeIntervalSince1970 == 14400)
      #expect(f.events == [.failure])
      f.set(14400)
      try c.wake(gen)
      #expect(c.scheduleStatus().color == .green)
    }
  }

  @Test func restoreCursorBothDirections() throws {
    let f = try JobFixture()
    let c = f.collector()
    try c.changeSchedule(.install, cadence: .every(1))
    let initial = try f.job()
    _ = try c.capture()
    let early = try c.backup()
    f.set(3600)
    try c.wake(initial.generation)
    let later = try c.backup()
    _ = try c.rebuild(restore: early, dryRun: false) { _ in true }
    try c.wake(initial.generation)
    #expect(try c.history().rows.count == 1)
    try f.access.write(initial, "Schedule.json")
    _ = try c.rebuild(restore: later, dryRun: false) { _ in true }
    #expect(try f.job().next.timeIntervalSince1970 == 7200)
    try c.wake(initial.generation)
    #expect(try c.history().rows.count == 2)
  }
}

struct DeliveryTests {
  @Test func liveOnlyClaims() throws {
    let f = try JobFixture()
    let c = f.collector()
    func sample(_ wear: Int, _ warning: Int, _ pass: Bool, _ errors: Int, _ spare: Int) throws {
      var output = smart()
      let text = String(decoding: output.stdout, as: UTF8.self)
        .replacingOccurrences(
          of: "\"percentage_used\":11",
          with: "\"percentage_used\":\(wear),\"available_spare\":\(spare)"
        )
        .replacingOccurrences(of: "\"critical_warning\":0", with: "\"critical_warning\":\(warning)")
        .replacingOccurrences(of: "\"media_errors\":0", with: "\"media_errors\":\(errors)")
        .replacingOccurrences(of: "\"passed\":true", with: "\"passed\":\(pass)")
      output.stdout = Data(text.utf8)
      f.output.withLock { $0 = output }
      _ = try c.capture(note: "FAKE")
    }
    try sample(10, 1, false, 2, 90)
    #expect(f.events == [.warning])
    _ = try c.configure("notifications.note", "true")
    _ = try c.configure("notifications.spare", "true")
    try sample(11, 0, true, 3, 88)
    #expect(f.events == [.warning, .note, .wear, .media, .spare])
    try sample(10, 2, true, 3, 88)
    #expect(f.events.suffix(3) == [.note, .wear, .warning])
    let saved = try c.backup()
    try c.apply(
      c.preview(c.history(), target: "1", field: .note, value: "FAKE-EDIT", reason: "FAKE"))
    _ = try c.rebuild(restore: saved, dryRun: false) { _ in true }
    try f.collector().startup()
    #expect(f.events.count == 8)
    _ = try c.configure("notifications.device", "true")
    f.output.withLock { $0 = smart("FAKE-B") }
    _ = try c.capture()
    _ = try c.capture()
    #expect(f.events.count == 9 && f.events.last == .device)
  }

  @Test func restoreNeverReopensClosedEpisodes() throws {
    let f = try JobFixture()
    let c = f.collector()
    try c.changeSchedule(.install)
    _ = try c.capture()
    f.output.withLock { $0 = nil }
    #expect(throws: Fault.self) { try c.capture() }
    #expect(throws: Fault.self) { try c.runNow() }
    let prior = try c.backup()
    f.output.withLock { $0 = smart() }
    _ = try c.capture()
    _ = try c.runNow()
    _ = try c.rebuild(restore: prior, dryRun: false) { _ in true }
    try f.collector().startup()
    #expect(c.scheduleStatus().failures.isEmpty)
    f.output.withLock { $0 = nil }
    #expect(throws: Fault.self) { try c.capture() }
    #expect(throws: Fault.self) { try c.runNow() }
    #expect(f.events == [.failure, .failure, .failure, .failure])
    #expect(c.scheduleStatus().failures.values.allSatisfy { $0.count == 1 })
  }

  @Test func consumeRefusalAndNeverReplay() throws {
    let f = try JobFixture()
    let original = f.collector()
    let refused = Mutex(0)
    let c = Collector(
      access: f.access, probe: original.probe, now: original.now, zone: .gmt, agent: original.agent,
      notify: { _ in refused.withLock { $0 += 1 } })
    _ = try c.configure("notifications.note", "true")
    _ = try c.capture(note: "FAKE")
    #expect(refused.withLock { $0 } == 1)
    let db = try Store(f.access.database, write: false)
    #expect(try db.scalar("SELECT disposition FROM events WHERE category='note'") == "claimed")
    try original.startup()
    _ = try original.capture()
    #expect(f.events.isEmpty)
    _ = try original.configure("notifications.failure", "false")
    f.output.withLock { $0 = nil }
    #expect(throws: Fault.self) { try original.capture() }
    _ = try original.configure("notifications.failure", "true")
    #expect(throws: Fault.self) { try original.capture() }
    #expect(f.events.isEmpty)
    f.output.withLock { $0 = smart() }
    _ = try original.capture()
    f.output.withLock { $0 = nil }
    #expect(throws: Fault.self) { try c.capture() }
    #expect(throws: Fault.self) { try original.capture() }
    #expect(f.events.isEmpty && refused.withLock { $0 } == 2)
  }

  @Test func firstLiveClosingDayOnly() throws {
    let f = try JobFixture()
    let c = f.collector()
    _ = try c.configure("notifications.anomaly", "true")
    _ = try c.configure("anomaly.minimumDays", "1")
    for (day, units) in ["1", "2", "100002", "110002"].enumerated() {
      f.set(Double(min(day, 2)) * 86400 + (day == 3 ? 1800 : 60))
      f.output.withLock { $0 = smart(written: units) }
      _ = try c.capture()
    }
    #expect(f.events == [.anomaly])
    try c.apply(c.preview(c.history(), target: "3", field: .written, value: "3", reason: "FAKE"))
    try c.apply(
      c.preview(c.history(), target: "3", field: .written, value: "100002", reason: "FAKE"))
    #expect(f.events == [.anomaly])
  }

  @Test func unavailableAndRefused() throws {
    let f = try JobFixture()
    let c = f.collector()
    _ = try c.capture()
    let backup = f.access.file("fake.saved")
    try FileManager.default.moveItem(at: f.access.database, to: backup)
    try FileManager.default.createSymbolicLink(at: f.access.database, withDestinationURL: backup)
    #expect(throws: Fault.self) { try c.capture() }
    #expect(throws: Fault.self) { try f.collector().capture() }
    #expect(f.events == [.failure])
    #expect(try c.latestFailure()?.count == 2)
    try FileManager.default.removeItem(at: f.access.database)
    try FileManager.default.moveItem(at: backup, to: f.access.database)
    try f.collector().startup()
    try f.collector().startup()
    #expect(try f.count("failure") == 1)
    _ = try c.capture()
    #expect(f.events == [.failure])
    try FileManager.default.moveItem(at: f.access.database, to: backup)
    try FileManager.default.createSymbolicLink(at: f.access.database, withDestinationURL: backup)
    try FileManager.default.createSymbolicLink(
      at: f.access.file("ManualFailure.json"), withDestinationURL: backup)
    #expect(throws: Fault("Capture failed and neither store could save failure evidence.")) {
      try c.capture()
    }
    #expect(f.events == [.failure])
  }
}
