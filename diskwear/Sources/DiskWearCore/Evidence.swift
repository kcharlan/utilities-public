// Based on brew_version/Sources/BrewVersionCore/EventLog.swift.
// Closed fields only. Never serialize child output, user strings or device identifiers.
import Foundation

struct Evidence {
  let access: Access
  let operation = UUID().uuidString
  let started = Date()

  enum Phase: String { case settings, database, probe }
  enum Cause: String, Codable, Sendable {
    case invalidSettings, databaseUnavailable, invalidDiskMetadata, invalidSMART, probeUnavailable
    case timeout, oversizedOutput, staleDecision, backwardClock

    init(_ phase: Phase, _ error: any Error) {
      let fault = error as? Fault
      switch (phase, fault?.tool, fault?.message) {
      case (.settings, _, _): self = .invalidSettings
      case (.database, _, "Clock moved backwards."): self = .backwardClock
      case (.database, _, "Drive or continuity changed. Reload and capture again."),
        (.database, _, "Decision changed. Reload."), (.database, _, "History changed. Reload."),
        (.database, _, "State changed. Reload."):
        self = .staleDecision
      case (.database, _, _): self = .databaseUnavailable
      case (.probe, .diskutil, _): self = .invalidDiskMetadata
      case (.probe, .smartctl, _): self = .invalidSMART
      case (.probe, _, "Probe timed out."): self = .timeout
      case (.probe, _, "Probe output exceeds 1 MiB."): self = .oversizedOutput
      default: self = .probeUnavailable
      }
    }
  }

  func record(
    _ phase: Phase, result: String, cause: Cause? = nil, tool: Fault.Tool? = nil, exit: Int32? = nil
  ) {
    do {
      try access.locked("log.lock") {
        try Access.ensureDirectory(access.file("Logs"))
        let url = access.file("Logs/events.jsonl")
        try Access.create(url)
        var fields = [
          "timestamp": Date().ISO8601Format(), "level": result == "failure" ? "error" : "info",
          "component": "collection", "operation": operation, "trigger": "manual",
          "version": diskWearVersion,
          "phase": phase.rawValue, "duration": String(Date().timeIntervalSince(started)),
          "result": result,
          "recovery": "none",
        ]
        fields["cause"] = cause?.rawValue
        if let exit { fields["exit"] = String(exit) }
        if let tool {
          fields["executable"] = tool.rawValue
          fields["arguments"] = tool == .smartctl ? "-j -i -H -A <disk>" : "info -plist <disk>"
        }
        var line = try JSONEncoder().encode(fields)
        line.append(10)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
      }
    } catch { FileHandle.standardError.write(Data("Disk Wear logging unavailable.\n".utf8)) }
  }

  struct Failure: Codable {
    let episode: String
    let id: String
    let instant: Double
    let count: Int
    let disposition: String
    let cause: Cause?
  }

  func latest() throws -> Failure? {
    let url = access.file("ManualFailure.json")
    guard try Access.validate(url) else { return nil }
    return try JSONDecoder().decode(Failure.self, from: Data(contentsOf: url))
  }

  func clear() throws {
    let url = access.file("ManualFailure.json")
    if try Access.validate(url) { try FileManager.default.removeItem(at: url) }
  }

  func failure(at date: Date, database: URL, cause: Cause) throws {
    try access.state(write: true) {
      let previous = try latest()
      let next = Failure(
        episode: previous?.episode ?? UUID().uuidString, id: operation,
        instant: date.timeIntervalSince1970, count: (previous?.count ?? 0) + 1,
        disposition: "unclaimed", cause: cause)
      var persisted = false
      do {
        guard try Access.validate(database) else { throw Fault("Missing history.") }
        let store = try Store(database, write: true)
        try store.transaction {
          if let previous { try save(previous, store) }
          try save(next, store)
        }
        persisted = true
      } catch { /* The latest episode is still recoverable from host state below. */  }
      do { try access.write(next, "ManualFailure.json") } catch {
        if !persisted {
          throw Fault("Capture failed and neither store could save failure evidence.")
        }
      }
    }
  }

  func reconcile(_ store: Store) throws {
    if let previous = try latest() { try save(previous, store) }
  }

  private func save(_ failure: Failure, _ store: Store) throws {
    let evidence = String(decoding: try JSONEncoder().encode(failure), as: UTF8.self)
    if try store.scalar("SELECT id FROM events WHERE id=?", [failure.id]) == nil {
      try store.execute(
        "INSERT INTO events(id,instant,category,evidence,disposition) VALUES(?,?,'failure',?,?)",
        [failure.id, String(failure.instant), evidence, failure.disposition])
      try store.advance()
    }
  }
}
