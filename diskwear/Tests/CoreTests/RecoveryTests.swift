import Darwin
import Foundation
import Synchronization
import Testing

@testable import DiskWearCore

func syntheticHome(_ body: (Access, Collector) throws -> Void) throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("diskwear-\(UUID())")
  try Access.ensureDirectory(root)
  defer { try? FileManager.default.removeItem(at: root) }
  let access = Access(root: root.appendingPathComponent("state"))
  let collector = CaptureTests().collector(access)
  try body(access, collector)
}

func contents(_ root: URL) throws -> [String: Data] {
  let paths = try FileManager.default.subpathsOfDirectory(atPath: root.path)
  var files = [String: Data]()
  for path in paths {
    let url = root.appendingPathComponent(path)
    if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
      files[path] = Data()
    } else {
      files[path] = try Data(contentsOf: url)
    }
  }
  return files
}

@Suite(.serialized) struct RecoveryTests {
  @Test func invalidActiveEventsRefusedBeforeRestore() throws {
    for sql in [
      "UPDATE events SET evidence='{' WHERE id LIKE 'derived/%'",
      "INSERT INTO events(id,instant,category,evidence) VALUES('FAKE',100,'unknown','FAKE')",
    ] {
      try syntheticHome { a, c in
        _ = try c.capture()
        let copy = try c.backup()
        try Store(copy, write: true).execute(sql)
        _ = try c.capture()
        let before = try Data(contentsOf: a.database)
        #expect(throws: Fault.self) { try c.verify(copy) }
        var prompted = false
        #expect(throws: Fault.self) {
          try c.rebuild(restore: copy, dryRun: false) { _ in
            prompted = true
            return true
          }
        }
        #expect(!prompted)
        #expect(try Data(contentsOf: a.database) == before)
        _ = try c.capture()
        #expect(try c.history().rows.count == 3)
      }
    }
  }

  @Test func probeCrossingMidnightUsesCompletionBucket() throws {
    for failed in [false, true] {
      try syntheticHome { a, _ in
        let before = Date(timeIntervalSince1970: 86399)
        let after = Date(timeIntervalSince1970: 86401)
        let clock = Mutex(before)
        let prior = Collector(
          access: a, probe: { _ in try decode(smart()) }, now: { before }, zone: .gmt)
        _ = try prior.capture()
        let initial = try prior.recovery.manifest()
        #expect(initial.entries.count == 1)
        let crossing = Collector(
          access: a,
          probe: { _ in
            clock.withLock { $0 = after }
            if failed { throw Fault("Synthetic failure") }
            return try decode(smart())
          }, now: { clock.withLock { $0 } }, zone: .gmt)
        if failed {
          #expect(throws: Fault.self) { try crossing.capture() }
        } else {
          _ = try crossing.capture()
        }
        let final = try crossing.recovery.manifest()
        #expect(final.entries.count == 2)
        #expect(final.lastBucket == crossing.recovery.bucket(after, "daily"))
        #expect(final.lastAutomatic == after)
        let snapshot = try #require(final.entries.last)
        #expect(try Store.inspect(snapshot.url).stamp == Store.inspect(a.database).stamp)
        let logs = try crossing.logs()
        let probe = try #require(logs.last(where: { $0["phase"] == "probe" }))
        #expect(logs.last(where: { $0["phase"] == "backup" })?["operation"] == probe["operation"])
      }
    }
  }

  @Test func safetyMustRemainVerifiedUntilRollbackBytesRetire() throws {
    for phase in ["switch", "validated", "committed"] {
      for remove in [true, false] {
        try syntheticHome { a, c in
          _ = try c.capture()
          let manual = try c.backup()
          _ = try c.capture()
          let live = try c.recovery.livePreview()
          let input = try c.recovery.prepare(manual, live: live)
          var service = c.recovery
          var touched = false
          service.checkpoint = { point in
            if point == phase {
              let entry = try #require(try c.recovery.manifest().entries.first { $0.pin != nil })
              if remove {
                try FileManager.default.removeItem(at: entry.url)
              } else {
                try Data("SYNTHETIC DAMAGED".utf8).write(to: entry.url)
              }
              touched = true
            }
          }
          if phase == "committed" {
            let message = try service.replace(.restore, input: input)
            #expect(message.contains("Cleanup pending"))
            let op = try #require(try service.manifest().replacement)
            #expect(op.committed)
            #expect(try op.folder.fingerprint(op.name) == live.file)
            #expect(throws: Fault.self) { try c.recovery.resume() }
            #expect(try op.folder.fingerprint(op.name) == live.file)
          } else {
            #expect(throws: Fault.self) { try service.replace(.restore, input: input) }
            #expect(try Folder(a.root).fingerprint("DiskWear.sqlite") == live.file)
          }
          #expect(touched)
        }
      }
    }
  }

  @Test func inPlaceValidDatabaseCannotSubstituteForComparedSnapshot() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      let previous = try c.backup()
      _ = try c.capture()
      var service = c.recovery
      let initial = try service.manifest().entries
      var changedInPlace = false
      service.checkpoint = { point in
        if point == "snapshot" {
          let item = try #require(try c.recovery.manifest().automatic)
          let url = item.folder.item(item.partial)
          try Data(contentsOf: previous).write(to: url)
          #expect(try Store.inspect(url).revision == 1)
          #expect(try item.folder.fingerprint(item.partial).id == item.id)
          changedInPlace = true
        }
      }
      #expect(throws: Fault.self) { try service.managed(.automatic) }
      #expect(changedInPlace)
      try service.reconcile(.automatic)
      #expect(try service.manifest().entries == initial)
      #expect(try Store.inspect(a.database).revision == 2)
    }
  }

  @Test func changedOnlyDoesNotTrustMissingOrDamagedCopies() throws {
    for remove in [true, false] {
      try syntheticHome { a, c in
        _ = try c.capture()
        let previous = try #require(try c.recovery.manifest().entries.first)
        if remove {
          try FileManager.default.removeItem(at: previous.url)
        } else {
          try Data("SYNTHETIC DAMAGED".utf8).write(to: previous.url)
        }
        let later = Recovery(access: a, date: c.now().addingTimeInterval(86400), zone: c.zone)
        try later.automatic()
        let state = try later.manifest()
        let current = try #require(state.entries.last)
        #expect(current.file != previous.file)
        #expect(current.file == state.lastVerified)
        try current.verify()
        #expect(try Store.inspect(current.url).stamp == Store.inspect(a.database).stamp)
        #expect(try !c.inventory().problems.isEmpty)
      }
    }
  }

  @Test func archiveDatesPrecisionAndBoundaryOrder() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      let file = try c.backup()
      do {
        let db = try Store(file, write: true)
        try db.execute("INSERT INTO series VALUES('FAKE',NULL,2,'UTC','transfer')")
        for n in 1...4 {
          try db.execute("INSERT INTO boundaries VALUES(?,'FAKE',?)", ["B\(n)", String(n)])
        }
        for (order, start, end) in [
          (1, "2024-02-20", "2024-02-29"), (2, "2024-02-28", "2024-03-02"),
        ] {
          try db.execute(
            """
            INSERT INTO intervals VALUES(?,'FAKE',?,'{}','date',?,?,?,?,'{}',NULL,NULL,'synthetic')
            """, ["I\(order)", String(order), start, end, "B\(order)", "B\(order+1)"])
        }
      }
      #expect(try Store.inspect(file).counts["intervals"] == 2)
      let valid = try Data(contentsOf: file)
      for assignment in [
        "precision='timestamp'", "startLabel='bad'", "startLabel='2023-02-29'",
        "startLabel='2024-2-28'", "endLabel='2024-02-30'", "startLabel='2024-03-03'",
        "endLabel='2024-02-28'", "startBoundary='B1'", "endBoundary='B1'", "endBoundary='B2'",
      ] {
        try valid.write(to: file)
        try Store(file, write: true).execute("UPDATE intervals SET \(assignment) WHERE id='I2'")
        #expect(throws: Fault.self) { try c.verify(file) }
        #expect(throws: Fault.self) { try c.rebuild(restore: file, dryRun: true) { _ in false } }
      }
      #expect(try Store.inspect(a.database).counts["intervals"] == 0)
    }
  }

  @Test func overlappingRetentionUsesIdentityUnion() throws {
    try syntheticHome { a, c in
      _ = try c.configure("backup.enabled", "false")
      _ = try c.capture()
      #expect(try c.recovery.manifest().entries.isEmpty)
      for unit in ["daily", "weekly", "monthly"] {
        _ = try c.configure("backup.retention." + unit, "2")
      }
      for label in ["2021-01-31", "2021-02-28", "2021-03-07", "2021-03-08", "2021-03-09"] {
        let date = try Date(label + "T12:00:00Z", strategy: .iso8601)
        let service = Recovery(access: a, date: date, zone: .gmt)
        try service.managed(.automatic)
      }
      let service = Recovery(access: a, date: c.now(), zone: .gmt)
      let all = try service.manifest().entries
      #expect(all.count == 5)
      try service.rotate(.automatic)
      #expect(try service.manifest().entries.map(\.file) == all.dropFirst().map(\.file))
      #expect(try !Access.validate(all[0].url))
      for entry in all.dropFirst() { try entry.verify() }
    }
  }

  @Test func persistentFaultsAndBodyTampering() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      let good = try #require(try c.recovery.manifest().entries.first)
      var service = c.recovery
      service.checkpoint = { if $0 == "published" { throw Fault("Interrupted") } }
      #expect(throws: Fault.self) { try service.managed(.automatic) }
      let published = try #require(try service.manifest().automatic)
      let path = published.folder.item(published.final)
      try Data("damaged".utf8).write(to: path)
      service.checkpoint = { if $0 == "removeInvalid" { throw Fault("Denied") } }
      let before = try contents(a.root)
      for _ in 0..<4 {
        #expect(throws: Fault.self) { try service.managed(.automatic) }
        #expect(try contents(a.root) == before)
      }
      try c.recovery.reconcile(.automatic)
      #expect(try !Access.validate(path))
      try good.verify()
      let external = a.root.deletingLastPathComponent()
      _ = try c.configure("backup.location", external.path)
      #expect(try c.recovery.manifest().entries.isEmpty)
      try good.verify()
      #expect(try c.inventory().exclusions.contains("Previous root"))
    }
  }

  @Test func outputBoundAndExplicitAbandonment() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      let service = c.recovery
      var manifest = try service.manifest()
      let folder = try Folder(a.file("Exports"))
      for _ in 0..<32 {
        var record = service.reservation(folder, group: nil, parent: nil, stem: "FAKE", ext: "txt")
        record.id = try folder.reserve(record.partial)
        manifest.outputs.append(record)
      }
      try service.save(manifest)
      #expect(throws: Fault.self) { try c.backup() }
      let later = CaptureTests().collector(a, "FAKE", "100", 1000 + 86400)
      let before = try contents(a.root)
      #expect(throws: Fault.self) { try later.clean(general: true, dryRun: false) { _ in false } }
      #expect(try contents(a.root) == before)
      _ = try later.clean(general: false, dryRun: false) { _ in true }
      #expect(try service.manifest().outputs.count == 32)
      _ = try later.clean(general: true, dryRun: false) { _ in true }
      #expect(try service.manifest().outputs.isEmpty)
      let user = try c.backup()
      #expect(try Access.validate(user))
      var failed = service
      failed.checkpoint = { if $0 == "manualVerification" { throw Fault("Denied") } }
      #expect(throws: Fault.self) {
        try failed.output(folder: folder, stem: "FAKE", ext: "txt", bytes: 4) { url, _ in
          try Data("FAKE".utf8).write(to: url)
        } validate: { _ in
        }
      }
      #expect(try service.manifest().outputs.isEmpty)
      #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).count == 1)
    }
  }

  @Test func transferValidatorAndRecoveryPreserveAbsence() throws {
    try syntheticHome { a, c in
      try a.capture {
        try a.state(write: true) { () throws -> Void in
          var passes = 0
          #expect(throws: Fault.self) {
            try c.recovery.replace(
              .transfer,
              build: { db in
                try db.execute("INSERT INTO series VALUES('FAKE',NULL,1,'UTC','transfer')")
                try db.advance()
              },
              validate: { db in
                #expect(try db.scalar("SELECT id FROM series") == "FAKE")
                passes += 1
                if passes == 2 { throw Fault("Digest drift") }
              })
          }
          #expect(passes == 2)
          #expect(try !Access.validate(a.database))
          #expect(try c.recovery.manifest().replacement == nil)
        }
      }
    }
  }

  @Test func schemaAndOrderingRefusal() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      _ = try c.capture()
      for sql in [
        "ALTER TABLE readings ADD COLUMN unexpected TEXT",
        "UPDATE readings SET instant=0 WHERE id=2", "UPDATE readings SET written='0' WHERE id=2",
        "UPDATE series SET zone='Unknown/Synthetic'", "PRAGMA application_id=1",
      ] {
        let file = try c.backup()
        try Store(file, write: true).execute(sql)
        #expect(throws: Fault.self) { try c.verify(file) }
        #expect(throws: Fault.self) { try c.rebuild(restore: file, dryRun: true) { _ in false } }
      }
      #expect(try Store.inspect(a.database).revision == 2)
    }
  }

  @Test func replacedReservationRejectsPayload() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      var service = c.recovery
      service.checkpoint = { point in
        if point == "registered" {
          let item = try #require(try c.recovery.manifest().automatic)
          let path = item.folder.item(item.partial)
          try FileManager.default.moveItem(at: path, to: a.file("original"))
          try Access.create(path)
        }
      }
      #expect(throws: Fault.self) { try service.managed(.automatic) }
      let item = try #require(try service.manifest().automatic)
      #expect(try item.folder.inspect(item.partial)?.st_size == 0)
      #expect(throws: Fault.self) { try service.reconcile(.automatic) }
      #expect(try Access.validate(item.folder.item(item.partial)))
    }
  }

  @Test func roundTripAndNoPreviewWrites() throws {
    try syntheticHome { a, c in
      _ = try c.capture(note: "SYNTHETIC")
      let file = try c.backup()
      let copy = try c.backup()
      #expect(file != copy)
      let state = try c.recovery.manifest()
      #expect(state.entries.count == 1 && state.outputs.isEmpty)
      _ = try c.capture()
      try a.write(["slot": "synthetic wake"], "SyntheticJob.json")
      let before = try contents(a.root)
      let preview = try c.rebuild(restore: file, dryRun: true) { _ in
        Issue.record("Prompt during dry run")
        return true
      }
      #expect(preview.contains("revision 1") && preview.contains("revision 2"))
      #expect(throws: Fault.self) { try c.rebuild(restore: file, dryRun: false) { _ in false } }
      _ = try c.clean(general: true, dryRun: true) { _ in false }
      #expect(try contents(a.root) == before)
      let stamp = try Store.inspect(a.database)
      _ = try c.rebuild(restore: file, dryRun: false) { _ in
        try? a.write(["slot": "later synthetic wake"], "SyntheticJob.json")
        return true
      }
      let restored = try Store.inspect(a.database)
      #expect(
        restored.generation != stamp.generation && restored.revision == 1
          && restored.active == stamp.active)
      #expect(try Data(contentsOf: a.file("Settings.json")) == before["Settings.json"])
      #expect(try a.load("SyntheticJob.json", or: ["": ""])["slot"] == "later synthetic wake")
      #expect(try c.recovery.manifest().entries.map(\.group) == [.automatic, .restore])
      _ = try c.capture()
      #expect(try Store.inspect(a.database).revision == 2)
      #expect(try c.inventory().files.count == 4)
    }
  }

  @Test func missingSelectionAndInitialAbsence() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      try syntheticHome { other, fresh in
        let empty = try a.state(write: true) {
          let file = a.file("empty.sqlite")
          _ = try Store(file, write: true)
          return file
        }
        _ = try fresh.rebuild(restore: empty, dryRun: false) { _ in true }
        #expect(try fresh.recovery.manifest().entries.allSatisfy { $0.group != .restore })
        _ = try fresh.capture()
        #expect(try fresh.pending() != nil)
        #expect(try Store.inspect(other.database).counts["readings"] == 0)
        _ = try c.rebuild(restore: empty, dryRun: false) { _ in true }
        _ = try c.capture()
        #expect(try c.pending() != nil)
      }
    }
  }

  @Test func sourceAndCandidateSubstitution() throws {
    for mode in ["rename", "inPlace", "stale", "candidate", "sourceLate"] {
      try syntheticHome { a, c in
        _ = try c.capture()
        let file = try c.backup()
        let data = try Data(contentsOf: file)
        let stamp = try Store.inspect(a.database)
        if ["candidate", "sourceLate"].contains(mode) {
          var service = c.recovery
          let prepared = try service.prepare(file, live: service.livePreview())
          service.checkpoint = { point in
            if point == "switch" {
              let op = try #require(try c.recovery.manifest().replacement)
              let target = mode == "candidate" ? op.folder.item(op.name) : file
              try Data(repeating: 1, count: data.count).write(to: target)
            }
          }
          #expect(throws: Fault.self) { try service.replace(.restore, input: prepared) }
        } else {
          #expect(throws: Fault.self) {
            try c.rebuild(restore: file, dryRun: false) { _ in
              do {
                if mode == "stale" {
                  _ = try c.capture()
                } else if mode == "rename" {
                  try FileManager.default.moveItem(at: file, to: a.file("original"))
                  try Access.create(file)
                  try data.write(to: file)
                } else {
                  let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                  try Data(repeating: 1, count: data.count).write(to: file)
                  try FileManager.default.setAttributes(
                    [.modificationDate: attributes[.modificationDate]!], ofItemAtPath: file.path)
                }
              } catch { Issue.record(error) }
              return true
            }
          }
        }
        if mode != "stale" { #expect(try Store.inspect(a.database) == stamp) }
        #expect(try c.recovery.manifest().replacement == nil)
      }
    }
  }

  @Test func publicationInterruptionsAndRetry() throws {
    for phase in [
      "beforeReservation", "reserved", "created", "registered", "midSnapshot", "snapshot",
      "beforeRename", "published", "verifyFinal",
    ] {
      try syntheticHome { a, c in
        _ = try c.capture()
        let initial = try #require(try c.recovery.manifest().entries.first)
        let fault = Fault(phase)
        var service = c.recovery
        service.checkpoint = { if $0 == phase { throw fault } }
        for _ in 0..<3 {
          #expect(throws: Fault.self) { try service.managed(.automatic) }
          let state = try service.manifest()
          #expect(state.entries.contains(initial))
          try initial.verify()
          let files = try FileManager.default.contentsOfDirectory(atPath: initial.folder.url.path)
          #expect(files.count <= state.entries.count + 1)
          if phase == "created" {
            let item = try #require(state.automatic)
            #expect(throws: Fault.self) { try service.reconcile(.automatic) }
            #expect(try item.folder.inspect(item.partial)?.st_size == 0)
            // Simulate the owner resolving the unregistered file.
            try FileManager.default.removeItem(at: item.folder.item(item.partial))
          }
        }
        try c.recovery.reconcile(.automatic)
        try c.recovery.managed(.automatic)
        #expect(try c.recovery.manifest().automatic == nil)
        #expect(try Store.inspect(a.database).revision == 1)
      }
    }
  }

  @Test func rollbackAndBlocking() throws {
    for phase in ["parent", "safety", "staging", "switch", "switched", "validated", "committed"] {
      try syntheticHome { a, c in
        _ = try c.capture()
        let saved = try c.backup()
        _ = try c.capture()
        let before = try Store.inspect(a.database)
        var service = c.recovery
        let input = try service.prepare(saved, live: service.livePreview())
        service.checkpoint = {
          if $0 == phase || $0 == "rollback" { throw Fault("Synthetic fault") }
        }
        if phase == "committed" {
          try service.replace(.restore, input: input)
        } else {
          #expect(throws: Fault.self) { try service.replace(.restore, input: input) }
        }
        if ["switched", "validated", "committed"].contains(phase) {
          let files = try contents(a.root)
          #expect(throws: Fault.self) {
            try c.rebuild(restore: saved, dryRun: false) { _ in
              Issue.record("Unexpected confirmation")
              return false
            }
          }
          #expect(throws: Fault.self) { try c.clean(general: true, dryRun: true) { _ in false } }
          #expect(try contents(a.root) == files)
        }
        try c.recovery.resume()
        let after = try Store.inspect(a.database)
        if phase == "committed" { #expect(after.revision == 1) } else { #expect(before == after) }
        #expect(try c.recovery.manifest().entries.allSatisfy { $0.pin == nil })
      }
    }
  }

  @Test func disconnectedAutomaticAndFailedSafety() throws {
    try syntheticHome { a, c in
      let root = a.root.deletingLastPathComponent()
      _ = try c.configure("backup.location", root.path)
      _ = try c.capture()
      let saved = try c.backup()
      var service = c.recovery
      service.checkpoint = { if $0 == "published" { throw Fault("Offline") } }
      #expect(throws: Fault.self) { try service.managed(.automatic) }
      let external = root.appendingPathComponent("DiskWear")
      try FileManager.default.moveItem(at: external, to: root.appendingPathComponent("Detached"))
      #expect(try !c.inventory().problems.isEmpty)
      #expect(try !c.storage().problems.isEmpty)
      #expect(throws: Fault.self) { try c.configure("backup.location", "Backups") }
      _ = try c.rebuild(restore: saved, dryRun: false) { _ in true }
      do {
        let db = try Store(a.database, write: true)
        try db.execute("CREATE TABLE disposable(value)")
        try db.execute("INSERT INTO disposable VALUES(zeroblob(131072))")
        try db.execute("DROP TABLE disposable")
      }
      let compact = try c.rebuild(dryRun: false) { _ in true }
      #expect(compact.contains("bytes after"))
      do {
        let db = try Store(a.database, write: true)
        try db.execute("ALTER TABLE metadata DROP COLUMN rebind")
        try db.execute("PRAGMA user_version=1")
      }
      let before = try contents(a.root)
      #expect(try c.verify().contains("schema 1"))
      #expect(try contents(a.root) == before)
      try c.startup()
      #expect(try Store.inspect(a.database).schema == 2)
      let safety = a.file("Backups/Restore")
      try FileManager.default.moveItem(at: safety, to: a.file("SavedRestore"))
      try FileManager.default.createSymbolicLink(
        at: safety, withDestinationURL: a.file("SavedRestore"))
      let stamp = try Store.inspect(a.database)
      #expect(throws: Fault.self) { try c.rebuild(restore: saved, dryRun: false) { _ in true } }
      #expect(try Store.inspect(a.database) == stamp)
      #expect(try service.manifest().automatic != nil)
    }
  }

  @Test func retentionAndStalePrune() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      for unit in ["daily", "weekly", "monthly"] {
        _ = try c.configure("backup.retention." + unit, "1")
      }
      let manual = try c.backup()
      let initial = try #require(try c.recovery.manifest().entries.first)
      let later = Recovery(access: a, date: c.now().addingTimeInterval(86400), zone: c.zone)
      try later.managed(.automatic)
      let newest = try #require(try later.manifest().entries.last)
      let plan = try later.plan(general: false)
      #expect(plan.removals.map(\.file) == [initial.file])
      #expect(throws: Fault.self) {
        try c.clean(general: false, dryRun: false) { _ in
          try? FileManager.default.moveItem(at: initial.url, to: a.file("moved"))
          return true
        }
      }
      try FileManager.default.moveItem(at: a.file("moved"), to: initial.url)
      var blocked = later
      blocked.checkpoint = { if $0 == "retire" { throw Fault("Denied") } }
      #expect(throws: Fault.self) { try blocked.rotate(.automatic) }
      #expect(throws: Fault.self) { try later.managed(.automatic) }
      _ = try c.clean(general: false, dryRun: false) { _ in true }
      #expect(try later.manifest().entries == [newest])
      try newest.verify()
      #expect(try Access.validate(manual))
      #expect(try !Access.validate(initial.url))
    }
  }

  @Test func futureDamagedSidecarAndPartialInventory() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      let future = try c.backup()
      try Store(future, write: true).execute("PRAGMA user_version=99")
      let damaged = try c.backup()
      try Data("fake".utf8).write(to: damaged)
      let sidecar = try c.backup()
      try Access.create(URL(fileURLWithPath: sidecar.path + "-journal"))
      let link = a.file("alias")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: future)
      for path in [future, damaged, sidecar, link] {
        #expect(throws: Fault.self) { try c.verify(path) }
      }
      let inventory = try c.inventory()
      #expect(inventory.files.count == 1 && inventory.problems.count == 3)
    }
  }

  @Test func automaticCadenceFailureAndBudget() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      _ = try c.capture()
      var service = Recovery(access: a, date: c.now().addingTimeInterval(86400), zone: c.zone)
      service.checkpoint = { if $0 == "beforeRename" { throw POSIXError(.ENOSPC) } }
      #expect(throws: POSIXError.self) { try service.automatic() }
      try service.automatic()
      let initial = try service.manifest()
      #expect(initial.entries.count == 1 && initial.automatic != nil)
      let retry = Recovery(access: a, date: service.date.addingTimeInterval(3600), zone: c.zone)
      try retry.automatic()
      #expect(try retry.manifest().entries.count == 2)
      try c.recovery.automatic()
      #expect(try retry.manifest().entries.count == 2)
      var budget = StorageReport()
      budget.categories["fake"] = 950000
      budget.classify(1)
      #expect(budget.warning == "90% warning")
      budget.categories["fake"] = 1_048_576
      budget.classify(1)
      #expect(budget.warning == "Threshold reached")
      _ = try c.configure("storage.warningMiB", "off")
      #expect(try c.storage().warning == "Warning off")
    }
  }
}
