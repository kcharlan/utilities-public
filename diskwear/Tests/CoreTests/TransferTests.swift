import Foundation
import Synchronization
import Testing

@testable import DiskWearCore

@Suite(.serialized) struct TransferTests {
  private let hash = String(repeating: "a", count: 64)
  private var records: [ImportedInterval] {
    [
      ImportedInterval(
        order: 2, start: "1969-12-26", end: "1969-12-28", low: "1", high: "10", cells: "FAKE-CELLS",
        results: "FAKE-RESULTS",
        provenance: "FAKE-A", note: "FAKE 17% wear",
        wear: WearEvidence(percent: 17, bound: false, qualifierTB: nil)),
      ImportedInterval(
        order: 3, start: "1969-12-27", end: "1969-12-29", low: "10", high: "20",
        cells: "FAKE-CELLS", results: "FAKE-RESULTS",
        provenance: "FAKE-B", note: nil, wear: nil),
    ]
  }

  @Test func qualifiedCrossingSurvivesEditsAndSupersedesOldEvidence() throws {
    try syntheticHome { a, c in
      let wear = WearEvidence(percent: 18, bound: true, qualifierTB: "after 0.000008")
      let row = ImportedInterval(
        order: 3, start: "1969-12-29", end: "1969-12-30", low: "10", high: "20",
        cells: "FAKE", results: "FAKE", provenance: "FAKE", note: "FAKE crossing", wear: wear)
      _ = try c.preserve([records[0], row], source: "FAKE", hash: hash) {}
      let history = try c.history()
      let target = try #require(history.rows.last?.id)
      let db = try Store(a.database, write: true)
      let prior = try #require(
        try db.activeDerivedEvents().values.first {
          $0.1.category == .wear && $0.1.source == target
        })
      // Simulate the pre-fix JSON retained by an earlier transfer.
      try db.execute(
        """
        UPDATE events SET evidence=json_remove(json_set(evidence,'$.evidence',?),'$.wear')
        WHERE id=?
        """, ["18% rise at 20 units (+10 units)", prior.0])
      _ = try c.verify()
      func assertEvidence() throws {
        let report = try c.report(ReportQuery())
        let event = try #require(report.events.first { $0.id == prior.1.id })
        #expect(event.wear == wear)
        #expect(event.evidence.contains("crossed 18%"))
        #expect(event.evidence.contains("after 0.000008 TB"))
        #expect(event.evidence.contains("row-end counter 20 units"))
        #expect(event.deltaUnits == "10")
        #expect(report.html().contains(event.evidence))
        let json = try JSONEncoder().encode(event)
        #expect(try JSONDecoder().decode(ReportEvent.self, from: json).wear == wear)
      }
      try assertEvidence()
      try c.apply(
        c.preview(history, target: target, field: .note, value: "FAKE edit", reason: "FAKE"))
      try assertEvidence()
      let current = try #require(try db.activeDerivedEvents()[prior.1.id])
      #expect(current.1.wear == wear)
      #expect(try db.scalar("SELECT supersededBy FROM events WHERE id=?", [prior.0]) == current.0)
    }
  }

  @Test func mixedIdentifiersHaveConsistentOrder() throws {
    try syntheticHome { a, c in
      _ = try c.preserve(records, source: "FAKE", hash: hash) {}
      let imported = "1A000000-0000-0000-0000-000000000000"
      try Store(a.database, write: true).execute(
        "UPDATE intervals SET id=? WHERE sourceOrder=3", [imported])
      _ = try c.capture()
      _ = try c.capture(confirming: c.pending(), linkImport: true)
      for _ in 2...10 { _ = try c.capture() }
      let report = try c.report(ReportQuery())
      let expected = (1...10).map(String.init) + report.rows.prefix(2).map(\.id).sorted()
      #expect(expected.contains(imported))
      #expect(report.selected(sort: .id, descending: false).rows.map(\.id) == expected)
      #expect(report.selected(sort: .id).rows.map(\.id) == Array(expected.reversed()))
    }
  }

  @Test func emptyDestinationRepeatJoinAndRevert() throws {
    try syntheticHome { a, c in
      _ = try c.preserve(records, source: "FAKE", hash: hash) {}
      let history = try c.history()
      #expect(history.stamp[2] == nil)
      #expect(history.rows.compactMap(\.original) == records)
      #expect(history.rows.first?.inclusiveDays == 3)
      let first = try #require(history.rows.first)
      let boundary = try #require(first.endBoundary)
      let change = try c.preview(
        history, target: boundary, field: .written, value: "14", reason: "FAKE")
      #expect(change.before.map(\.delta) == [9, 10])
      #expect(change.after.map(\.delta) == [13, 6])
      try c.apply(change)
      #expect(throws: Fault.self) { try c.apply(change) }
      let revised = try c.history()
      let undo = try c.revert(revised, revision: 1, reason: "FAKE undo")
      try c.apply(undo)
      let restored = try c.history()
      #expect(restored.rows == history.rows)
      #expect(restored.revisions.count == 2)
      try c.apply(
        c.preview(restored, target: first.id, field: .note, value: "FAKE 88% wear", reason: "FAKE"))
      let annotated = try c.history()
      #expect(annotated.rows[0].wear?.percent == 17)
      #expect(annotated.rows[0].original == records[0])
      for (target, field, value) in [
        (boundary, EditableField.written, "21"), (boundary, .written, "-1"),
        (first.id, .startLabel, "1969-12-30"), (first.id, .endLabel, "1970-02-29"),
        (first.id, .endLabel, "1970-01-01"),
      ] {
        #expect(throws: Fault.self) {
          try c.preview(annotated, target: target, field: field, value: value, reason: "FAKE")
        }
      }
      #expect(throws: Fault.self) {
        try c.preview(annotated, target: boundary, field: .written, value: "5", reason: " ")
      }
      guard case .pending(let pending) = try c.capture() else {
        Issue.record("Missing pending decision")
        return
      }
      #expect(pending.linkableSeries == first.series)
      _ = try c.capture(confirming: pending, linkImport: true)
      let linked = try c.history()
      #expect(linked.rows.count == 3 && linked.stamp[2] == first.series)
      let final = try #require(linked.rows[1].endBoundary)
      #expect(throws: Fault.self) {
        try c.preview(linked, target: final, field: .written, value: "101", reason: "FAKE")
      }
      #expect(throws: Fault.self) {
        try c.preview(
          linked, target: linked.rows[1].id, field: .endLabel, value: "1970-01-02", reason: "FAKE")
      }
      #expect(throws: Fault.self) {
        try c.preview(linked, target: "1", field: .instant, value: "-9999999", reason: "FAKE")
      }
      let before = try Data(contentsOf: a.database)
      _ = try c.preserve(records, source: "FAKE", hash: hash) {}
      #expect(try c.history().stamp == linked.stamp)
      #expect(try Data(contentsOf: a.database) == before)
      #expect(throws: Fault.self) {
        try c.preserve(records, source: "FAKE", hash: String(repeating: "b", count: 64)) {}
      }
    }
  }

  @Test func pendingImportCanBecomeCompatible() throws {
    try syntheticHome { a, _ in
      let early = CaptureTests().collector(a, "FAKE", "5")
      _ = try early.preserve(records, source: "FAKE", hash: hash) {}
      _ = try early.capture()
      let original = try #require(try early.pending())
      #expect(original.linkableSeries == nil)
      let later = CaptureTests().collector(a, "FAKE", "100")
      _ = try later.capture()
      let updated = try #require(try later.pending())
      #expect(updated.linkableSeries != nil)
      #expect(updated.event == original.event)
      #expect(updated.linkToken != original.linkToken)
      let store = try Store(a.database, write: false)
      #expect(try store.scalar("SELECT count(*) FROM events WHERE category='device'") == "1")
      #expect(throws: Fault.self) { try later.capture(confirming: original) }
      // Rejecting the stale decision records a failure and advances the revision.
      let refreshed = try #require(try later.pending())
      #expect(refreshed.event == updated.event)
      _ = try later.capture(confirming: refreshed, linkImport: true)
      #expect(try later.history().rows.count == 3)
    }
  }

  @Test func liveHistoryAndIncompatibleJoin() throws {
    try syntheticHome { _, c in
      _ = try c.capture()
      #expect(throws: Fault.self) { try c.preserve(records, source: "FAKE", hash: hash) {} }
      #expect(try c.history().rows.count == 1)
    }
    try syntheticHome { a, _ in
      let c = CaptureTests().collector(a, "FAKE", "5")
      _ = try c.preserve(records, source: "FAKE", hash: hash) {}
      _ = try c.capture()
      let pending = try #require(try c.pending())
      #expect(pending.linkableSeries == nil)
      #expect(throws: Fault.self) { try c.capture(confirming: pending, linkImport: true) }
      _ = try c.capture(confirming: c.pending())
      #expect(try c.history().rows.count == 1)
      #expect(try c.history(series: "all").rows.count == 3)
      _ = try c.capture()
      #expect(try c.pending() == nil)
    }
  }

  @Test func lateMismatchRollsBackAndOfflineSafetyWorks() throws {
    for exists in [false, true] {
      try syntheticHome { a, original in
        var c = original
        let errors = Mutex([String]())
        c.backupDiagnostic = { message in errors.withLock { $0.append(message) } }
        let root = a.root.deletingLastPathComponent()
        _ = try c.configure("backup.location", root.path)
        let offline = try #require(try a.settings().policy.external?.url)
        try FileManager.default.moveItem(
          at: root.appending(path: "DiskWear"), to: root.appending(path: "FAKE-OFFLINE"))
        if exists { try a.state(write: true) { _ = try Store(a.database, write: true) } }
        let before = try? Data(contentsOf: a.database)
        var checks = 0
        #expect(throws: Fault.self) {
          try c.preserve(records, source: "FAKE", hash: hash) {
            checks += 1
            if checks == 3 { throw Fault("FAKE source mismatch") }
          }
        }
        #expect(checks == 3)
        let after = try? Data(contentsOf: a.database)
        #expect(before == after)
        _ = try c.preserve(records, source: "FAKE", hash: hash) {}
        #expect(try c.history().rows.count == 2)
        #expect(try c.recovery.manifest().entries.contains { $0.group == .maintenance } == exists)
        #expect(
          errors.withLock { $0 } == [
            "Automatic backup unavailable. Unavailable or unsafe directory \(offline.path)"
          ])
      }
    }
  }

  @Test func concurrentAttempts() throws {
    try syntheticHome { _, c in
      let attempts = Mutex([String]())
      let input = records
      let digest = hash
      DispatchQueue.concurrentPerform(iterations: 4) { _ in
        do {
          let result = try c.preserve(input, source: "FAKE", hash: digest) {}
          attempts.withLock { $0.append(result) }
        } catch { attempts.withLock { $0.append(error.localizedDescription) } }
      }
      let results = attempts.withLock { $0 }
      #expect(results.filter { $0.hasPrefix("transfer complete") }.count == 1)
      #expect(
        results.allSatisfy {
          $0.hasPrefix("transfer complete") || $0.hasPrefix("Identical") || $0.contains("busy")
        })
      let snapshot = try c.history()
      #expect(snapshot.rows.count == 2)
    }
  }

  @Test func effectiveCaptureAndPostRestoreCorrection() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      let initial = try c.history()
      try c.apply(c.preview(initial, target: "1", field: .written, value: "50", reason: "FAKE"))
      try c.apply(
        c.preview(c.history(), target: "1", field: .instant, value: "500", reason: "FAKE"))
      _ = try CaptureTests().collector(a, "FAKE-A", "60", 700).capture()
      let corrected = try c.history()
      #expect(corrected.rows.map(\.written) == ["50", "60"])
      #expect(throws: Fault.self) { try c.revert(corrected, revision: 1, reason: "FAKE") }
      #expect(throws: Fault.self) { try c.revert(corrected, revision: 2, reason: "FAKE") }
      let backup = try c.backup()
      let stale = try c.preview(corrected, target: "1", field: .note, value: "FAKE", reason: "FAKE")
      _ = try c.rebuild(restore: backup, dryRun: false) { _ in true }
      #expect(throws: Fault.self) { try c.apply(stale) }
      try c.apply(c.preview(c.history(), target: "1", field: .note, value: "FAKE", reason: "FAKE"))
      #expect(try c.history().rows.first?.note == "FAKE")
      _ = try c.verify()
    }
  }
}
