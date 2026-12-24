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
    var mode: CaptureMode?
    // Only the current store may supply fallback progress when host writes fail.
    // Restored events remain history even when their original episode was open.
    var generation: String?
    var summary: FailureSummary {
      FailureSummary(
        instant: instant, count: count, cause: cause?.rawValue ?? "unknown", episode: episode,
        disposition: disposition)
    }
  }

  func failures() throws -> [Failure] { try CaptureMode.allCases.compactMap { try latest($0) } }

  func latest(_ mode: CaptureMode = .manual) throws -> Failure? {
    let url = access.file(mode.failureFile)
    guard try Access.validate(url) else { return nil }
    return try JSONDecoder().decode(Failure.self, from: Data(contentsOf: url))
  }

  func clear(_ mode: CaptureMode = .manual) throws {
    try access.removeState(mode.failureFile)
  }

  @discardableResult func failure(
    at date: Date, database: URL, cause: Cause, mode: CaptureMode = .manual
  ) throws -> Notice? {
    try access.state(write: true) {
      var previous = try? latest(mode)
      let allowed = (try? access.settings().policy["notifications.failure"]) == "true"
      let db: Store? = try? {
        guard try access.load("Recovery.json", or: Manifest()).replacement == nil,
          try Access.validate(database)
        else { throw recoveryRequired }
        return try Store(database, write: true)
      }()
      let generation = try? db?.scalar("SELECT generation FROM metadata")
      if let db, let generation,
        let raw = try? db.scalar(
          "SELECT evidence FROM events WHERE category='failure' AND disposition LIKE ? ORDER BY rowid DESC LIMIT 1",
          ["open/" + mode.rawValue + "/%"]),
        let record = try? JSONDecoder().decode(Failure.self, from: Data(raw.utf8)),
        record.generation == generation, record.instant >= previous?.instant ?? -.infinity
      {
        previous = record
      }
      let notify = allowed && previous == nil
      let next = Failure(
        episode: previous?.episode ?? UUID().uuidString, id: operation,
        instant: date.timeIntervalSince1970, count: (previous?.count ?? 0) + 1,
        disposition: notify
          ? "claimed"
          : (previous?.disposition == "claimed" || previous?.disposition == "consumed"
            ? "consumed" : "silent"), cause: cause, mode: mode, generation: generation)
      var persisted = false
      do {
        guard let store = db else { throw recoveryRequired }
        try store.transaction {
          if let previous { try save(previous, store) }
          try save(next, store)
        }
        persisted = true
      } catch { /* The latest episode is still recoverable from host state below. */  }
      do { try access.write(next, mode.failureFile) } catch {
        if !persisted {
          throw Fault("Capture failed and neither store could save failure evidence.")
        }
      }
      return notify ? Notice(id: operation, category: .failure) : nil
    }
  }

  // Successful capture closes the SQLite episode atomically with the reading.
  // A process can die before removing the matching host record. Consult its
  // exact event ID before another probe, normal startup or replacing history.
  func reconcileClosures(_ store: Store) throws {
    for record in try failures() {
      let mode = record.mode ?? .manual
      guard
        let disposition = try store.scalar(
          "SELECT disposition FROM events WHERE category='failure' AND id=?", [record.id]),
        !disposition.hasPrefix("open/"), disposition != "unclaimed"
      else { continue }
      if mode == .operatorRun,
        let raw = try store.scalar(
          "SELECT instant FROM readings WHERE source='operator' ORDER BY id DESC LIMIT 1"),
        let instant = Double(raw)
      {
        try access.write(
          Date(timeIntervalSince1970: instant).ISO8601Format() + " Recorded", "OperatorResult.json")
      }
      try clear(mode)
    }
  }

  func reconcile(_ store: Store) throws {
    for previous in try failures() { try save(previous, store) }
  }

  func close(_ mode: CaptureMode, _ store: Store) throws {
    try store.execute(
      "UPDATE events SET disposition=substr(disposition,?) WHERE category='failure' AND disposition LIKE ?",
      [String(mode.rawValue.count + 7), "open/" + mode.rawValue + "/%"])
  }

  private func save(_ failure: Failure, _ store: Store) throws {
    let evidence = String(decoding: try JSONEncoder().encode(failure), as: UTF8.self)
    if try store.scalar("SELECT id FROM events WHERE id=?", [failure.id]) == nil {
      try store.execute(
        "INSERT INTO events(id,instant,category,evidence,disposition) VALUES(?,?,'failure',?,?)",
        [
          failure.id, String(failure.instant), evidence,
          "open/" + (failure.mode ?? .manual).rawValue + "/" + failure.disposition,
        ])
      try store.advance()
    }
  }
}
