import Foundation
import Testing

@testable import DiskWearCore

@Suite(.serialized) struct LogTests {
  @Test func rotationRejectsSubstitutionAndActiveEdits() throws {
    for mode in ["link", "regular", "activeBefore", "activeAfter"] {
      try syntheticHome { a, c in
        _ = try c.capture()
        let active = a.file("Logs/events.jsonl")
        let original = try Data(contentsOf: active)
        let foreign = a.file("unrelated")
        let payload = Data("SYNTHETIC UNRELATED CONTENTS".utf8)
        try Access.create(foreign)
        try payload.write(to: foreign)
        var book = LogBook(access: a)
        let folder = try Folder(book.path)
        var state = try book.index
        book.checkpoint = { point in
          if mode == "activeAfter" ? point == "rotated" : point == "rotation" {
            if mode.hasPrefix("active") {
              try payload.write(to: active)
            } else {
              let scratch = try #require(try LogBook(access: a).index.scratch)
              let temp = folder.item(scratch.name)
              try FileManager.default.moveItem(at: temp, to: a.file("saved"))
              if mode == "link" {
                try FileManager.default.createSymbolicLink(at: temp, withDestinationURL: foreign)
              } else {
                try FileManager.default.copyItem(at: foreign, to: temp)
              }
            }
          }
        }
        #expect(throws: Fault.self) { try book.rotate(&state, folder) }
        #expect(try Data(contentsOf: foreign) == payload)
        #expect(try Data(contentsOf: active) == (mode.hasPrefix("active") ? payload : original))
        #expect(throws: Fault.self) { try LogBook(access: a).append(fields(Date()), at: Date()) }
        #expect(try Data(contentsOf: active) == (mode.hasPrefix("active") ? payload : original))
        if !mode.hasPrefix("active") {
          let scratch = try #require(try book.index.scratch)
          #expect(try Data(contentsOf: folder.item(scratch.name)) == payload)
        }
      }
    }
  }

  @Test func unregisteredLogIsNeverAdopted() throws {
    try syntheticHome { a, _ in
      try a.state(write: true) {}
      let book = LogBook(access: a)
      try Access.ensureDirectory(book.path)
      let path = book.path.appendingPathComponent("events.jsonl")
      try Access.create(path)
      let unknown = Data("SYNTHETIC FOREIGN".utf8)
      try unknown.write(to: path)
      #expect(throws: Fault.self) { try book.append(fields(Date()), at: Date()) }
      #expect(throws: Fault.self) { try book.read() }
      #expect(try book.index.active == nil)
      #expect(try Data(contentsOf: path) == unknown)
    }
  }

  @Test func oldestEntryAndContiguousBudget() throws {
    try syntheticHome { a, _ in
      try a.state(write: true) {}
      let book = LogBook(access: a)
      let now = Date(timeIntervalSince1970: 864000)
      let past = now.addingTimeInterval(-3600)
      try book.append(fields(now), at: now)
      try book.append(fields(past), at: past)
      var state = try book.index
      #expect(state.active?.oldest == past)
      let folder = try Folder(book.path)
      for size in [100, 950000, 1_200_000] {
        let name = "events-\(UUID()).jsonl.gz"
        let id = try folder.reserve(name)
        try folder.write(Data(repeating: 1, count: size), name, id)
        state.archives.append(
          Segment(name: name, id: id, oldest: now, hash: try folder.fingerprint(name).hash))
      }
      var policy = MaintenanceSettings()
      policy.values["logging.fileMiB"] = "1"
      policy.values["logging.totalMiB"] = "2"
      let removals = try book.removals(state, folder, now, policy)
      #expect(removals.map(\.name) == state.archives.prefix(2).map(\.name))
    }
  }

  @Test func operationCorrelationAndFailureClassification() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      let automatic = try c.logs()
      #expect(Set(automatic.compactMap { $0["operation"] }).count == 1)
      #expect(automatic.contains { $0["phase"] == "verification" && $0["trigger"] == "automatic" })
      let manual = try c.backup()
      _ = try c.rebuild(restore: manual, dryRun: false) { _ in true }
      _ = try c.diagnostics()
      for phase in ["restore", "export"] {
        let records = try c.logs()
        let op = try #require(records.last(where: { $0["phase"] == phase })?["operation"])
        #expect(
          records.contains {
            $0["operation"] == op && $0["phase"] == "verification" && $0["result"] == "success"
          })
      }
      let missing = a.file("absent")
      #expect(throws: Fault.self) { try c.backup(output: missing) }
      #expect(throws: Fault.self) { try c.diagnostics(output: missing) }
      let context = c.recovery.evidence
      for code in [POSIXErrorCode.ENOSPC, .EACCES, .ENOSPC] {
        #expect(throws: POSIXError.self) {
          try context.measured(.backup) { throw POSIXError(code) }
        }
      }
      let errors = try c.logs().filter { $0["result"] == "failure" }
      #expect(errors.filter { $0["phase"] == "backup" && $0["cause"] == "capacity" }.count == 1)
      #expect(errors.contains { $0["phase"] == "backup" && $0["cause"] == "permission" })
      #expect(
        errors.contains { $0["phase"] == "backup" && $0["cause"] == "destinationUnavailable" })
      #expect(
        errors.contains { $0["phase"] == "export" && $0["cause"] == "destinationUnavailable" })
      #expect(try LogBook(access: a).index.errors["backup.capacity"]?.count == 1)
    }
  }

  func fields(_ time: Date, level: String = "info") -> Fields {
    [
      "timestamp": time.ISO8601Format(), "level": level, "component": "collection",
      "phase": "database",
      "operation": UUID().uuidString, "trigger": "manual", "version": diskWearVersion,
      "duration": "1",
      "result": level == "error" ? "failure" : "success", "cause": "databaseUnavailable",
      "recovery": "none",
      "raw": "FAKE-PRIVATE", "arguments": "FAKE-PRIVATE", "executable": "/FAKE-PRIVATE",
    ]
  }

  @Test func repeatedErrorsClockAndExpiration() throws {
    try syntheticHome { a, c in
      _ = try c.configure("logging.level", "warning")
      _ = try c.configure("logging.level", "trace", hours: 3)
      let later = CaptureTests().collector(a, "FAKE", "100", 1000 + 3 * 3600)
      #expect(try c.configuration()["logging.level"] == "trace")
      #expect(try later.configuration()["logging.level"] == "warning")
      #expect(throws: Fault.self) { try c.configure("logging.fileMiB", "11") }
      let book = LogBook(access: a)
      let start = Date()
      for i in 0..<6 {
        let time = start.addingTimeInterval(Double(i))
        try book.append(fields(time, level: "error"), at: time)
      }
      #expect(try book.index.errors.values.first?.count == 5)
      let next = start.addingTimeInterval(300)
      try book.append(fields(next, level: "error"), at: next)
      let records = try c.logs()
      #expect(records.contains { $0["result"] == "summary" && $0["count"] == "5" })
      try book.append(fields(start, level: "error"), at: start)
      #expect(try book.index.errors.values.first?.first == start)
      let late = start.addingTimeInterval(86400 * 31)
      try book.append(fields(late, level: "error"), at: late)
      #expect(try c.logs().count == 1)
    }
  }

  @Test func rotationRedactionAndDiagnostics() throws {
    try syntheticHome { a, c in
      _ = try c.configure("logging.fileMiB", "1")
      _ = try c.configure("logging.totalMiB", "2")
      _ = try c.capture(note: "FAKE-PRIVATE")
      let book = LogBook(access: a)
      let now = Date()
      try book.append(fields(now), at: now)
      let path = a.file("Logs/events.jsonl")
      let first = try c.logs()
      let sample = try Data(contentsOf: path)
      let file = try FileHandle(forWritingTo: path)
      try file.seekToEnd()
      var payload = Data()
      while payload.count + sample.count < 1_048_576 - sample.count { payload.append(sample) }
      try file.write(contentsOf: payload)
      try file.close()
      for _ in 0...10 { try book.append(fields(now), at: now) }
      let segment = try #require(try book.index.archives.first)
      let data = try book.decompress(book.path.appendingPathComponent(segment.name))
      #expect(!String(decoding: data, as: UTF8.self).contains("FAKE-PRIVATE"))
      let logs = try c.logs()
      #expect(first.allSatisfy { logs.contains($0) })
      let handle = try FileHandle(forWritingTo: path)
      try handle.seekToEnd()
      try handle.write(
        contentsOf: Data(
          "{\"component\":\"FAKE-PRIVATE\",\"note\":\"FAKE-PRIVATE\",\"cause\":\"FAKE-PRIVATE\"}\n"
            .utf8))
      try handle.close()
      let archive = try c.diagnostics()
      let output = try Command().run("/usr/bin/unzip", ["-p", archive.path])
      #expect(output.status == 0)
      let text = String(decoding: output.stdout, as: UTF8.self)
      #expect(!text.contains("FAKE-PRIVATE") && !text.contains(a.root.path))
      #expect(
        text.contains("allocatedBytes") && text.contains("logging.level")
          && text.contains("operation"))
      #expect(try c.storage().categories["Logs"] ?? 0 < 2_097_152)
    }
  }

  @Test func rotationRecoveryAndFullDisk() throws {
    for point in ["rotation", "rotated", "append"] {
      try syntheticHome { a, c in
        _ = try c.capture()
        let original = try Store.inspect(a.database)
        var book = LogBook(access: a)
        book.checkpoint = { if $0 == point { throw POSIXError(.ENOSPC) } }
        var state = try book.index
        if point == "append" {
          #expect(throws: POSIXError.self) { try book.append(fields(Date()), at: Date()) }
        } else {
          #expect(throws: POSIXError.self) { try book.rotate(&state, Folder(book.path)) }
          #expect(throws: Fault.self) { try c.logs() }
        }
        let recovered = LogBook(access: a)
        try recovered.append(fields(Date()), at: Date())
        #expect(try recovered.index.scratch == nil)
        #expect(try c.logs().count >= 3)
        #expect(try Store.inspect(a.database) == original)
      }
    }
  }

  @Test func concurrentWritersAndUnsafeTarget() throws {
    try syntheticHome { a, c in
      _ = try c.capture()
      let before = try c.logs().count
      DispatchQueue.concurrentPerform(iterations: 16) { _ in
        Evidence(access: a).record(.database, result: "success")
      }
      let result = try c.logs()
      #expect(result.count == before + 16)
      #expect(Set(result.compactMap { $0["entry"] }).count == result.count)
      let path = a.file("Logs/events.jsonl")
      let other = a.file("foreign")
      try FileManager.default.moveItem(at: path, to: other)
      try FileManager.default.createSymbolicLink(at: path, withDestinationURL: other)
      let bytes = try Data(contentsOf: other)
      #expect(throws: Fault.self) { try LogBook(access: a).append(fields(Date()), at: Date()) }
      #expect(try Data(contentsOf: other) == bytes)
    }
  }
}
