import Foundation

public struct FailureSummary: Encodable, Sendable {
  public let instant: Double
  public let count: Int
  public let cause: String
  public let episode, disposition: String

  public var explanation: String {
    switch cause {
    case "invalidDiskMetadata": "Could not verify the startup disk"
    case "invalidSMART": "Invalid SMART response"
    case "probeUnavailable": "Drive check unavailable"
    default: cause.replacing(/([a-z])([A-Z])/) { "\($0.1) \($0.2.lowercased())" }.capitalized
    }
  }
}

public struct Decision: Codable, Equatable, Sendable {
  public let fingerprint: String
  public let event: String
  public let cause: String
  public let instant: Double
  public let written: String
  public let generation: String
  public let revision: Int
  public let linkableSeries: String?
  public var linkToken: String { "\(event).\(generation).\(revision)" }
}

public enum CaptureResult: Sendable {
  case recorded(Observation)
  case pending(Decision)
}

public struct Collector: Sendable {
  let access: Access
  let probe: @Sendable (Settings) throws -> Drive
  let now: @Sendable () -> Date
  private let currentZone: @Sendable () -> TimeZone
  package var zone: TimeZone { currentZone() }
  var backupDiagnostic: @Sendable (String) -> Void = Recovery.standardError
  let agent: Agent?
  let notify: @Sendable (Notice) -> Void

  public init() {
    self.init(
      access: .live, probe: { try Discovery().probe($0) }, agent: .live, notify: { $0.submit() })
  }

  init(
    access: Access, probe: @escaping @Sendable (Settings) throws -> Drive,
    now: @escaping @Sendable () -> Date = Date.init, zone: TimeZone? = nil,
    currentZone: @escaping @Sendable () -> TimeZone = { .current }, agent: Agent? = nil,
    notify: @escaping @Sendable (Notice) -> Void = { _ in }
  ) {
    self.access = access
    self.probe = probe
    self.now = now
    self.currentZone = { zone ?? currentZone() }
    self.agent = agent
    self.notify = notify
  }

  private var database: URL { access.file("DiskWear.sqlite") }

  public func status() throws -> Observation {
    let settings = try access.state(write: false) { try access.settings() }
    let result = try probe(settings)
    guard try access.state(write: false, { try access.settings() }) == settings else {
      throw Fault("Settings changed. Reload.")
    }
    return result.observation
  }

  public func latestFailure() throws -> FailureSummary? {
    try access.state(write: false) {
      guard let record = try Evidence(access: access).latest() else { return nil }
      return record.summary
    }
  }

  public func pending() throws -> Decision? {
    try access.state(write: false) {
      try recovery.checkInspection()
      guard try Access.validate(database) else { return nil }
      try Store.standalone(database)
      return try Store(database, write: false, allowPrevious: true).decision()
    }
  }

  public func capture(
    note: String? = nil, confirming decision: Decision? = nil, linkImport: Bool = false
  ) throws
    -> CaptureResult
  {
    try access.capture {
      try collect(.manual, note: note, decision: decision, linkImport: linkImport)
    }
  }

  func collect(
    _ mode: CaptureMode, slot: Slot? = nil, note: String? = nil,
    decision: Decision? = nil, linkImport: Bool = false
  ) throws -> CaptureResult {
    var service = recovery
    func maintain() {
      try? access.state(write: true) {
        service.date = now()
        service.afterChange()
      }
    }
    let evidence = service.evidence
    var phase = Evidence.Phase.settings
    do {
      try access.state(write: true) {
        if decision != nil {
          try service.checkInspection()
        } else if try Access.validate(access.file("Recovery.json"))
          && service.manifest().replacement != nil
        {
          try service.recoverReplacement()
        }
      }
      let (settings, stamp) = try access.state(write: true) {
        if slot == nil { try access.reconcileSlot(allowDamagedSchedule: mode == .manual) }
        let settings = try access.settings(create: true)
        phase = .database
        try service.resume()
        let store = try Store(database, write: true)
        try evidence.reconcileClosures(store)
        if let decision, try store.decision() != decision {
          throw Fault("Decision changed. Reload.")
        }
        return (settings, try store.stamp())
      }
      phase = .probe
      let drive = try probe(settings)
      let date = now()
      evidence.record(
        .probe, result: "success", tool: .smartctl, exit: drive.observation.alerts,
        trigger: mode.rawValue)
      phase = .database
      if let slot, let agent {
        let proof = try registration(agent).inspect()
        guard proof.job?.active == slot, proof.presence == .present else { throw changed }
      }
      let (result, notices) = try access.state(write: true) {
        guard try Access.validate(database), try access.settings() == settings else {
          throw Fault("State changed. Reload.")
        }
        if let slot {
          guard let job = try access.schedule(), job.active == slot, job.eligible(now(), settings),
            try !Access.validate(access.file("RegistrationTransition.json"))
          else { throw changed }
        }
        let store = try Store(database, write: true)
        return try store.transaction {
          guard try store.stamp() == stamp else { throw Fault("History changed. Reload.") }
          try evidence.reconcile(store)
          let prior = try store.decision()
          let outcome = try store.append(
            drive, date: date, zone: service.zone, note: note, confirming: decision,
            linkImport: linkImport, mode: mode, slot: slot)
          if case .recorded = outcome { try evidence.close(mode, store) }
          return (outcome, try store.liveNotices(outcome, previous: prior, policy: settings.policy))
        }
      }
      agent?.checkpoint("captured")
      if case .recorded = result { try? access.state(write: true) { try evidence.clear(mode) } }
      notices.forEach(notify)
      evidence.record(.database, result: decisionResult(result), trigger: mode.rawValue)
      maintain()
      return result
    } catch {
      let cause = Evidence.Cause(phase, error)
      let fault = error as? Fault
      evidence.record(
        phase, result: "failure", cause: cause, tool: fault?.tool, exit: fault?.status,
        trigger: mode.rawValue)
      if let alert = try evidence.failure(at: now(), database: database, cause: cause, mode: mode) {
        notify(alert)
      }
      maintain()
      throw error
    }
  }

  private func decisionResult(_ result: CaptureResult) -> String {
    if case .recorded = result { return "recorded" }
    return "pending"
  }
}

extension Store {
  func stamp() throws -> [String?] {
    guard let row = try rows("SELECT generation,revision,active FROM metadata").first else {
      throw Fault("Missing metadata.")
    }
    return row
  }

  func decision() throws -> Decision? {
    guard
      let row = try rows(
        "SELECT event,cause,printf('%!.17g',instant),written,generation,revision,fingerprint FROM pending,metadata"
      ).first
    else { return nil }
    guard let event = row[0], let cause = row[1], let instant = Double(row[2] ?? ""),
      let written = row[3], let generation = row[4], let revision = Int(row[5] ?? ""),
      let fingerprint = row[6]
    else { throw Fault("Invalid pending decision.") }
    return Decision(
      fingerprint: fingerprint, event: event, cause: cause, instant: instant, written: written,
      generation: generation,
      revision: revision, linkableSeries: try linkable(instant, written))
  }

  private func linkable(_ instant: Double, _ written: String) throws -> String? {
    guard try scalar("SELECT active FROM metadata") == nil,
      try scalar("SELECT count(*) FROM series") == "1",
      let row = try rows("SELECT id,zone FROM series WHERE device IS NULL").first,
      let id = row[0], let zone = TimeZone(identifier: row[1] ?? ""),
      let last = try timeline(id).last, let end = last.endLabel,
      end < HistoryRow.label(instant, in: zone),
      let units = UInt128(written), let minimum = UInt128(last.written), units >= minimum
    else { return nil }
    return id
  }

  func advance() throws { try execute("UPDATE metadata SET revision=revision+1") }

  func append(
    _ drive: Drive, date: Date, zone: TimeZone, note: String?, confirming: Decision?,
    linkImport: Bool = false, mode: CaptureMode = .manual, slot: Slot? = nil
  )
    throws -> CaptureResult
  {
    let observation = drive.observation
    let fingerprint = drive.fingerprint
    let time = date.timeIntervalSince1970
    let active = try scalar("SELECT active FROM metadata")
    let known = try scalar(
      """
      SELECT series.id FROM series JOIN devices ON series.device=devices.id
      WHERE devices.fingerprint=? ORDER BY opening DESC LIMIT 1
      """, [fingerprint])
    let pending = try decision()
    let pendingFingerprint = pending?.fingerprint
    let historyExists = try scalar("SELECT id FROM series LIMIT 1") != nil
    let rebind = try scalar("SELECT rebind FROM metadata") == "1"
    var reset = false
    if let known, let last = try timeline(known).last {
      guard let instant = last.instant, time >= instant else {
        throw Fault("Clock moved backwards.")
      }
      guard let units = UInt128(last.written), let current = UInt128(observation.written) else {
        throw Fault("Invalid counter.")
      }
      reset = current < units
    }
    let cause = reset ? "counter" : "device"
    if let confirming {
      guard pending == confirming, pendingFingerprint == fingerprint, confirming.cause == cause,
        time >= confirming.instant, let baseline = UInt128(confirming.written),
        let current = UInt128(observation.written), current >= baseline
      else { throw Fault("Drive or continuity changed. Reload and capture again.") }
    } else if rebind || reset || active != known || (active == nil && historyExists)
      || pending != nil
    {
      if let pending, pendingFingerprint == fingerprint, pending.cause == cause,
        let baseline = UInt128(pending.written), let current = UInt128(observation.written),
        current >= baseline
      {
        if try pending.linkableSeries == linkable(time, observation.written) {
          return .pending(pending)
        }
        // Keep the original event and notification while refreshing the approval.
        try execute("UPDATE pending SET instant=?,written=?", [String(time), observation.written])
      } else {
        let id = UUID().uuidString
        let evidence = [fingerprint, observation.written].joined(separator: ":")
        try execute(
          "INSERT INTO events(id,series,instant,category,evidence) VALUES(?,?,?,?,?)",
          [id, active, String(time), cause, evidence])
        try execute(
          "INSERT OR REPLACE INTO pending VALUES(1,?,?,?,?,?)",
          [id, cause, fingerprint, String(time), observation.written])
      }
      try advance()
      guard let decision = try decision() else { throw Fault("Missing pending evidence.") }
      return .pending(decision)
    }

    let series: String
    if linkImport {
      guard let id = confirming?.linkableSeries, known == nil,
        try linkable(time, observation.written) == id
      else { throw changed }
      series = id
      let device = UUID().uuidString
      try execute(
        "INSERT INTO devices VALUES(?,?,?,?)",
        [device, fingerprint, observation.model, String(observation.capacity)])
      try execute("UPDATE series SET device=? WHERE id=?", [device, series])
    } else if let known, !reset {
      series = known
    } else {
      try execute(
        "INSERT OR IGNORE INTO devices VALUES(?,?,?,?)",
        [UUID().uuidString, fingerprint, observation.model, String(observation.capacity)])
      series = UUID().uuidString
      try execute(
        """
        INSERT INTO series SELECT ?,id,(SELECT COALESCE(MAX(opening),0)+1 FROM series),?,?
        FROM devices WHERE fingerprint=?
        """, [series, zone.identifier, historyExists ? cause : "initial", fingerprint])
    }
    try execute("UPDATE metadata SET active=?,rebind=0", [series])
    try execute("DELETE FROM pending")
    try execute(
      """
      INSERT INTO readings(series,instant,offset,source,written,read,percentageUsed,spare,temperature,
          powerOnHours,mediaErrors,warning,passed,alerts,note,registration,slot) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
      """,
      [
        series, String(time), String(zone.secondsFromGMT(for: date)), mode.rawValue,
        observation.written,
        observation.read, String(observation.percentageUsed), observation.spare.map(String.init),
        observation.temperature.map(String.init), observation.powerOnHours, observation.mediaErrors,
        String(observation.warning), observation.passed ? "1" : "0", String(observation.alerts),
        note, slot?.generation.uuidString, slot.map { String($0.due.timeIntervalSince1970) },
      ])
    try advance()
    return .recorded(observation)
  }
}
