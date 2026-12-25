import Foundation
import zlib

// A stored ZIP with fixed ASCII member names. Validate both archive bytes and
// the member CRCs with the system reader before making it visible.
struct DiagnosticArchive {
  var data = Data()
  var directory = Data()
  var count: UInt16 = 0
  mutating func add(_ name: String, _ member: Data) throws {
    guard let size = UInt32(exactly: member.count), let offset = UInt32(exactly: data.count) else {
      throw Fault("Diagnostic output too large.")
    }
    let crc = member.withUnsafeBytes {
      UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, size))
    }
    var header = Data()
    for value: UInt16 in [20, 0, 0, 0, 33] { header.le(value) }
    header.le(crc)
    header.le(size)
    header.le(size)
    header.le(UInt16(name.utf8.count))
    header.le(UInt16(0))
    directory.le(UInt32(0x0201_4b50))
    directory.le(UInt16(20))
    directory.append(header)
    directory.append(Data(repeating: 0, count: 10))
    directory.le(offset)
    directory.append(contentsOf: name.utf8)
    data.le(UInt32(0x0403_4b50))
    data.append(header)
    data.append(contentsOf: name.utf8)
    data.append(member)
    count += 1
  }
  mutating func finish() throws -> Data {
    guard let offset = UInt32(exactly: data.count) else {
      throw Fault("Diagnostic output too large.")
    }
    data.append(directory)
    data.le(UInt32(0x0605_4b50))
    data.le(UInt32(0))
    data.le(count)
    data.le(count)
    data.le(UInt32(directory.count))
    data.le(offset)
    data.le(UInt16(0))
    return data
  }
}

extension Data {
  fileprivate mutating func le<T: FixedWidthInteger>(_ value: T) {
    Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
  }
}

extension Collector {
  public func doctor(verbose: Bool = false) -> [String: String] {
    let health = scheduleStatus()
    // Ownership and filesystem diagnostics can carry private paths.
    let label = health.message.contains("/") ? "Registration conflict" : health.message
    var result = ["version": diskWearVersion, "schedule": label]
    for (mode, failure) in health.failures {
      result[mode + "Failure"] = "\(failure.cause) (\(failure.count))"
    }
    let settings = try? access.state(write: false) { try access.settings() }
    result["permissions"] = settings == nil ? "check settings or access" : "ok"
    let paths =
      settings?.smartctl == "auto"
      ? ["/opt/homebrew/bin/smartctl", "/usr/local/bin/smartctl"] : [settings?.smartctl ?? ""]
    result["binary"] =
      paths.contains(where: FileManager.default.isExecutableFile(atPath:))
      ? "available" : "not found"
    do {
      guard let settings else { throw changed }
      let observed = try probe(settings)
      result["SMART"] = "accessible"
      do {
        let active = try access.state(write: false) {
          guard try access.settings() == settings else { throw changed }
          return try recovery.livePreview().summary?.fingerprint
        }
        result["identity"] =
          active == nil ? "unbound" : active == observed.fingerprint ? "confirmed" : "changed"
      } catch { result["identity"] = "unconfirmed" }
    } catch let fault as Fault where fault.tool == .diskutil {
      result["SMART"] = "not checked"
      result["startupDisk"] = "invalid disk metadata"
      result["identity"] = "unconfirmed"
    } catch {
      result["SMART"] = "unavailable"
      result["identity"] = "unconfirmed"
    }
    do {
      let live = try access.state(write: false) { try recovery.livePreview() }
      result["database"] = live.summary == nil ? "empty" : "verified"
      if verbose, let summary = live.summary {
        result["schema"] = String(summary.schema)
        result["revision"] = String(summary.revision)
        for (key, value) in summary.counts { result["count." + key] = String(value) }
      }
    } catch { result["database"] = "blocked or invalid" }
    if let report = try? storage() {
      result["space"] = report.problems.isEmpty ? report.warning : "incomplete"
      if verbose { result["allocatedBytes"] = String(report.total) }
    } else {
      result["space"] = "unavailable"
    }
    if let report = try? inventory() {
      result["backups"] = report.problems.isEmpty ? "verified \(report.files.count)" : "incomplete"
    } else {
      result["backups"] = "unavailable"
    }
    return result
  }

  public func diagnostics(output: URL? = nil) throws -> URL {
    let report = doctor(verbose: true)
    return try access.capture {
      try access.state(write: true) {
        let service = recovery
        return try service.evidence.measured(.export) {
          try service.resume()
          let book = LogBook(access: access)
          let records = try book.locked { try book.read().suffix(1000) }
          var archive = DiagnosticArchive()
          let encoder = JSONEncoder()
          encoder.outputFormatting = [.sortedKeys]
          try archive.add("doctor.json", encoder.encode(report))
          let prefs = try access.settings()
          var settings = prefs.policy.effective(now()).filter {
            !["backup.location", "collection.device", "collection.smartctl"].contains($0.key)
          }
          settings["collection.catchUp"] = String(prefs.catchUp)
          try archive.add("settings.json", encoder.encode(settings))
          var lines = Data()
          for record in records {
            lines.append(try encoder.encode(LogBook.sanitize(record)))
            lines.append(10)
          }
          try archive.add("events.jsonl", lines)
          let bytes = try archive.finish()
          let folder = try Folder(output ?? access.file("Exports"), privateRoot: output == nil)
          let url = try service.output(
            folder: folder, stem: "Diagnostics", ext: "zip", bytes: Int64(bytes.count)
          ) { path, reserved in
            try folder.write(bytes, path.lastPathComponent, reserved)
          } validate: { path in
            guard try Data(contentsOf: path) == bytes,
              try Command().run("/usr/bin/unzip", ["-tqq", path.path]).status == 0
            else { throw Fault("Invalid diagnostic archive.") }
          }
          return url
        }
      }
    }
  }
}
