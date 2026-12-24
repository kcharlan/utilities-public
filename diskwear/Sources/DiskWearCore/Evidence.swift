// Based on brew_version/Sources/BrewVersionCore/EventLog.swift.
// Closed fields only. Never serialize child output, user strings or device identifiers.
import Foundation

struct Evidence {
  let access: Access
  let operation: String
  let started: Date

  init(access: Access, operation: UUID = UUID(), started: Date = Date()) {
    self.access = access
    self.operation = operation.uuidString
    self.started = started
  }

  enum Phase: String {
    case settings, database, probe, startup, shutdown, backup, restore, maintenance, pruning,
      export, schedule, verification
  }
  enum Cause: String, Codable, Sendable {
    case invalidSettings, databaseUnavailable, invalidDiskMetadata, invalidSMART, probeUnavailable
    case timeout, oversizedOutput, staleDecision, backwardClock
    case capacity, permission, destinationUnavailable, invalidSnapshot, backupFailed,
      replacementFailed, exportFailed, cleanupFailed

    init(_ phase: Phase, _ error: any Error) {
      let fault = error as? Fault
      if let posix = error as? POSIXError {
        switch posix.code {
        case .ENOSPC, .EDQUOT:
          self = .capacity
          return
        case .EACCES, .EPERM, .EROFS:
          self = .permission
          return
        default: break
        }
      }
      if fault?.message == "Not enough free space." {
        self = .capacity
        return
      }
      if fault?.message.hasPrefix("Unavailable") == true {
        self = .destinationUnavailable
        return
      }
      if fault == changed {
        self = .staleDecision
        return
      }
      switch (phase, fault?.tool, fault?.message) {
      case (.verification, _, _): self = .invalidSnapshot
      case (.backup, _, _): self = .backupFailed
      case (.export, _, _): self = .exportFailed
      case (.pruning, _, _): self = .cleanupFailed
      case (.maintenance, _, _), (.restore, _, _): self = .replacementFailed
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

  func measured<T>(_ phase: Phase, trigger: String = "manual", _ body: () throws -> T) rethrows -> T
  {
    do {
      let result = try body()
      record(phase, result: "success", trigger: trigger)
      return result
    } catch {
      record(phase, result: "failure", cause: Cause(phase, error), trigger: trigger)
      throw error
    }
  }

  func record(
    _ phase: Phase, result: String, cause: Cause? = nil, tool: Fault.Tool? = nil,
    exit: Int32? = nil,
    key: String? = nil, recovery: String = "none", trigger: String = "manual"
  ) {
    do {
      let date = Date()
      let book = LogBook(access: access)
      try book.locked {
        var fields = [
          "timestamp": Date().ISO8601Format(), "level": result == "failure" ? "error" : "info",
          "component": [.database, .probe].contains(phase) ? "collection" : phase.rawValue,
          "operation": operation, "trigger": trigger,
          "version": diskWearVersion,
          "phase": phase.rawValue, "duration": String(Date().timeIntervalSince(started)),
          "result": result,
          "recovery": recovery,
        ]
        fields["cause"] = cause?.rawValue
        fields["key"] = key
        if let exit { fields["exit"] = String(exit) }
        if let tool {
          fields["executable"] = tool.rawValue
          fields["arguments"] = tool == .smartctl ? "-j -i -H -A <disk>" : "info -plist <disk>"
        }
        try book.append(fields, at: date)
      }
    } catch { LogBook.unavailable() }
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
        guard try access.load("Recovery.json", or: Manifest()).replacement == nil else {
          throw recoveryRequired
        }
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
