import Foundation
import Testing

@testable import DiskWearCore

@Suite(.serialized) struct CaptureTests {
  private func temporary(_ body: (Access) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "diskwear-\(UUID())")
    try Access.ensureDirectory(url)
    defer { try? FileManager.default.removeItem(at: url) }
    try body(Access(root: url.appending(path: "state")))
  }

  func collector(
    _ access: Access, _ serial: String = "FAKE-A", _ units: String = "100", _ time: Double = 1000
  ) -> Collector {
    Collector(
      access: access, probe: { _ in try decode(smart(serial, written: units)) },
      now: { Date(timeIntervalSince1970: time) })
  }

  @Test func startupMetadataFailureIsActionable() throws {
    try temporary { access in
      let c = Collector(access: access, probe: { _ in
        throw Fault("Synthetic metadata error", tool: .diskutil, status: nil)
      })
      #expect(throws: Fault.self) { try c.capture() }
      let failure = try #require(try c.latestFailure())
      #expect(failure.cause == "invalidDiskMetadata")
      #expect(failure.explanation == "Could not verify the startup disk")
      let diagnosis = c.doctor()
      #expect(diagnosis["SMART"] == "not checked")
      #expect(diagnosis["startupDisk"] == "invalid disk metadata")
    }
  }

  @Test func replacementReturnReset() throws {
    try temporary { access in
      let first = collector(access)
      _ = try first.status()
      #expect(try first.pending() == nil)
      #expect(!FileManager.default.fileExists(atPath: access.root.path))
      _ = try first.capture(note: "fake")
      _ = try first.capture()
      let replacement = collector(access, "FAKE-B")
      guard case .pending(let decision) = try replacement.capture() else {
        Issue.record("Appended replacement")
        return
      }
      _ = try replacement.capture()
      #expect(try first.pending() == decision)
      #expect(try decision.fingerprint == decode(smart("FAKE-B")).fingerprint)
      #expect(throws: Fault.self) { try first.capture(confirming: decision) }
      let fresh = try #require(try first.pending())
      _ = try replacement.capture(confirming: fresh)
      _ = try first.capture()
      let returning = try #require(try first.pending())
      _ = try first.capture(confirming: returning)
      let reset = collector(access, "FAKE-A", "1")
      _ = try reset.capture()
      let change = try #require(try reset.pending())
      #expect(change.cause == "counter")
      _ = try reset.capture(confirming: change)
      #expect(throws: Fault.self) { try collector(access, "FAKE-A", "1", 900).capture() }
      try access.state(write: false) {
        let db = try Store(access.file("DiskWear.sqlite"), write: false)
        #expect(try db.scalar("SELECT count(*) FROM series") == "3")
        #expect(try db.scalar("SELECT count(*) FROM readings") == "5")
        #expect(
          try db.scalar("SELECT count(DISTINCT series) FROM readings WHERE id IN (1,2,4)") == "1")
        #expect(try db.scalar("SELECT count(*) FROM events WHERE category='device'") == "2")
        #expect(try db.scalar("SELECT count(*) FROM readings WHERE spare IS NULL") == "5")
      }
    }
  }

  @Test func failureSurvivesUnavailableHistory() throws {
    try temporary { access in
      let live = collector(access)
      _ = try live.capture()
      let db = access.file("DiskWear.sqlite")
      let saved = access.file("saved")
      try FileManager.default.moveItem(at: db, to: saved)
      try FileManager.default.createSymbolicLink(at: db, withDestinationURL: saved)
      #expect(throws: Fault.self) { try live.capture() }
      #expect(try Access.validate(access.file("ManualFailure.json")))
      try FileManager.default.removeItem(at: db)
      try FileManager.default.moveItem(at: saved, to: db)
      _ = try live.capture()
      _ = try live.capture()
      #expect(try !Access.validate(access.file("ManualFailure.json")))
      try access.state(write: false) {
        let store = try Store(db, write: false)
        #expect(try store.scalar("SELECT count(*) FROM events WHERE category='failure'") == "1")
        #expect(try store.scalar("SELECT count(*) FROM readings") == "3")
      }
    }
  }

  @Test func reconcileBeforeAnotherFailureAndRedactLogs() throws {
    try temporary { access in
      let live = collector(access)
      _ = try live.capture()
      let db = access.file("DiskWear.sqlite")
      let saved = access.file("saved")
      try FileManager.default.moveItem(at: db, to: saved)
      try FileManager.default.createSymbolicLink(at: db, withDestinationURL: saved)
      #expect(throws: Fault.self) { try live.capture(note: "FAKE-PRIVATE-NOTE") }
      let first = try #require(try live.latestFailure())
      #expect(first.count == 1 && first.cause == "databaseUnavailable")
      let firstID = try #require(
        try access.state(write: false) { try Evidence(access: access).latest()?.id })
      try FileManager.default.removeItem(at: db)
      try FileManager.default.moveItem(at: saved, to: db)
      let broken = Collector(
        access: access,
        probe: { _ in
          var output = smart("FAKE-PRIVATE-SERIAL", status: 4)
          output.stderr = Data("FAKE-PRIVATE-OUTPUT".utf8)
          return try decode(output)
        })
      #expect(throws: Fault.self) { try broken.capture(note: "FAKE-PRIVATE-NOTE") }
      #expect(try live.latestFailure()?.count == 2)
      try access.state(write: false) {
        let store = try Store(db, write: false)
        #expect(try store.scalar("SELECT count(*) FROM events WHERE category='failure'") == "2")
        #expect(try store.scalar("SELECT id FROM events WHERE id=?", [firstID]) == firstID)
      }
      _ = try live.capture()
      #expect(try live.latestFailure() == nil)
      try access.state(write: false) {
        let store = try Store(db, write: false)
        #expect(try store.scalar("SELECT count(*) FROM events WHERE category='failure'") == "2")
      }
      let lines = try String(contentsOf: access.file("Logs/events.jsonl"), encoding: .utf8)
      #expect(!lines.contains("FAKE-PRIVATE") && !lines.contains(access.root.path))
      let logs = try lines.split(separator: "\n").map {
        try JSONDecoder().decode([String: String].self, from: Data($0.utf8))
      }
      #expect(logs.contains { $0["phase"] == "database" && $0["cause"] == "databaseUnavailable" })
      #expect(
        logs.contains {
          $0["phase"] == "probe" && $0["cause"] == "invalidSMART" && $0["exit"] == "4"
        })
    }
  }

  @Test func interruptedFirstCreationAndCollision() throws {
    try temporary { access in
      let file = access.file("DiskWear.sqlite")
      try access.state(write: true) {
        #expect(throws: Fault("simulated interruption")) {
          try Store.initialize(file) { throw Fault("simulated interruption") }
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(throws: Fault.self) {
          try Store.initialize(file) { try Access.create(file) }
        }
        #expect(throws: Fault.self) { try Store(file, write: true) }
        #expect(try Data(contentsOf: file).isEmpty)
        try FileManager.default.removeItem(at: file)
      }
      _ = try collector(access).capture()
      try access.state(write: false) {
        let db = try Store(file, write: false)
        #expect(try db.scalar("SELECT count(*) FROM readings") == "1")
      }
    }
  }

  @Test func staleProbeAndRepeatedReset() throws {
    try temporary { access in
      _ = try collector(access).capture()
      let reset = collector(access, "FAKE-A", "9")
      _ = try reset.capture()
      let pending = try #require(try reset.pending())
      let lower = collector(access, "FAKE-A", "5")
      #expect(throws: Fault.self) { try lower.capture(confirming: pending) }
      _ = try lower.capture()
      let fresh = try #require(try lower.pending())
      #expect(fresh.event != pending.event)
      _ = try lower.capture(confirming: fresh)
      let changed = Collector(
        access: access,
        probe: { _ in
          try access.state(write: true) {
            var settings = Settings()
            settings.catchUp = false
            try access.write(settings, "Settings.json")
          }
          return try decode(smart())
        })
      #expect(throws: Fault("State changed. Reload.")) { try changed.capture() }
    }
  }

  @Test func settingsAndMissingLock() throws {
    try temporary { access in
      let live = collector(access)
      _ = try live.capture()
      var settings = Settings()
      settings.version = 2
      try access.state(write: true) { try access.write(settings, "Settings.json") }
      #expect(throws: Fault.self) { try live.status() }
      try FileManager.default.removeItem(at: access.file("state.lock"))
      #expect(throws: Fault.self) { try live.capture() }
      #expect(!FileManager.default.fileExists(atPath: access.file("state.lock").path))
    }
  }
}
