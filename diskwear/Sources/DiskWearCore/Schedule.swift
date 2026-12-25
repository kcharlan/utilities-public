import Foundation

public enum Cadence: Codable, Equatable, Sendable {
  case daily(String)
  case every(Int)

  public var valid: Bool {
    switch self {
    case .daily(let time): time.wholeMatch(of: /([01][0-9]|2[0-3]):[0-5][0-9]/) != nil
    case .every(let hours): [1, 2, 3, 4, 6, 8, 12].contains(hours)
    }
  }
  public var description: String {
    switch self {
    case .daily(let at): "Daily at \(at)"
    case .every(let n): "Every \(n)h"
    }
  }
  var minutes: [Int] {
    var offsets = Set([0, 15, 30, 45])
    if case .daily(let time) = self, let minute = Int(time.suffix(2)) {
      offsets.formUnion(offsets.map { $0 + minute % 15 })
    }
    return offsets.sorted()
  }

  // Independently resolve each nominal time and skip all previously handled instants.
  func next(after date: Date, zone: TimeZone) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let times: [DateComponents]
    switch self {
    case .daily(let at):
      times = [DateComponents(hour: Int(at.prefix(2)), minute: Int(at.suffix(2)), second: 0)]
    case .every(let n):
      times = stride(from: 0, to: 24, by: n).map { DateComponents(hour: $0, minute: 0, second: 0) }
    }
    var day = calendar.startOfDay(for: date)
    while true {
      for time in times {
        if let value = calendar.nextDate(
          after: day.addingTimeInterval(-1), matching: time,
          matchingPolicy: .nextTime, repeatedTimePolicy: .first), value > date
        {
          return value
        }
      }
      day = calendar.dateInterval(of: .day, for: day)!.end
    }
  }
}

public enum JobAction: String, CaseIterable, Sendable {
  case install, update, enable, disable, remove, repair
}

enum CaptureMode: String, Codable, CaseIterable, Sendable {
  case manual, automatic
  case operatorRun = "operator"
  var failureFile: String { rawValue.capitalized + "Failure.json" }
}

struct Slot: Codable, Equatable, Sendable {
  let generation: UUID
  let due: Date
}

struct BlockedAttempt: Codable, Equatable, Sendable {
  let due: Date
  let attempts: Int
}

struct Schedule: Codable, Equatable, Sendable {
  var generation: UUID
  var cadence: Cadence
  let zone: String
  var enabled = true
  var next: Date
  // Repair rotates the bootstrap generation, but does not start a new cadence.
  // A gap already committed before a host write must keep its original ID.
  var gapEpoch: UUID? = UUID()
  var blocked: BlockedAttempt?
  var attempts = 0
  var active: Slot?
  var lastAttempt, lastSuccess: Date?
  var missed = false
  var result: String?
  var timeZone: TimeZone { TimeZone(identifier: zone)! }
  func gapID(_ date: Date) -> String {
    "gap/\(gapEpoch ?? generation)/\(date.timeIntervalSince1970)"
  }

  mutating func prepareBootstrap() {
    if gapEpoch == nil { gapEpoch = generation }
    generation = UUID()
  }
  mutating func advance() {
    next = cadence.next(after: next, zone: timeZone)
    attempts = 0
    if let blocked, blocked.due < next { self.blocked = nil }
    active = nil
  }
  mutating func success(_ date: Date) {
    result = "Recorded"
    lastSuccess = date
    missed = false
    advance()
  }
  // The earliest unaccounted gap can lag the latest attempted slot. Consume
  // blocked attempts only at that slot, even when we skipped older gaps first.
  mutating func skipMisses(through time: Date, settings: Settings) -> [Date] {
    var gaps = [Date]()
    while next <= time {
      if let blocked, blocked.due == next {
        attempts = max(attempts, blocked.attempts)
        self.blocked = nil
      }
      if attempts < 2 && eligible(time, settings) { break }
      gaps.append(next)
      advance()
      missed = true
    }
    return gaps
  }

  func eligible(_ now: Date, _ settings: Settings) -> Bool {
    enabled && now >= next && now < cadence.next(after: next, zone: timeZone)
      && (settings.catchUp || now.timeIntervalSince(next) <= 900)
  }
}

extension Access {
  func schedule() throws -> Schedule? {
    let value = try load("Schedule.json", or: Optional<Schedule>.none)
    guard let value else {
      guard try !Self.validate(file("Schedule.json")) else { throw registrationConflict }
      return nil
    }
    guard value.cadence.valid, TimeZone(identifier: value.zone) != nil,
      (0...2).contains(value.attempts),
      value.blocked.map({ (1...2).contains($0.attempts) && $0.due >= value.next }) ?? true,
      value.active.map({
        $0.generation == value.generation && $0.due == value.next && value.attempts > 0
      }) ?? true
    else { throw registrationConflict }
    return value
  }

  // Caller owns capture and state. The host cursor survives replacement in either direction.
  func reconcileSlot(
    restored: Bool = false, allowDamagedSchedule: Bool = false, includeGaps: Bool = false
  ) throws {
    // Registration conflicts must not strand manual collection. An intact claim
    // still requires reconciliation, even while its receipt needs repair.
    let state: Schedule?
    do { state = try schedule() } catch {
      if allowDamagedSchedule { return }
      throw error
    }
    guard var job = state, job.active != nil || restored || includeGaps else { return }
    let old = job
    if try Self.validate(database) {
      let db = try Store(database, write: true, allowPrevious: true)
      // A batch of misses may already be durable although the process died
      // before the host cursor was saved. Consume exactly the contiguous prefix.
      while try db.scalar(
        "SELECT id FROM events WHERE id=? AND category='gap'", [job.gapID(job.next)]) != nil
      {
        job.advance()
        job.missed = true
      }
      if let row = try db.rows(
        """
        SELECT slot,instant FROM readings WHERE registration=? AND slot>=? ORDER BY slot DESC LIMIT 1
        """, [job.generation.uuidString, String(job.next.timeIntervalSince1970)]
      ).first,
        let slot = Double(row[0] ?? ""), let instant = Double(row[1] ?? "")
      {
        job.next = Date(timeIntervalSince1970: slot)
        job.success(Date(timeIntervalSince1970: instant))
        try Evidence(access: self).clear(.automatic)
      }
    }
    if job.active != nil {
      job.active = nil
      job.result = "Interrupted"
    }
    if job != old { try write(job, "Schedule.json") }
  }
}

public struct ScheduleStatus: Encodable, Sendable {
  public enum Color: String, Encodable, Sendable { case red, yellow, green }
  public var color: Color = .red
  public var message = "Not installed"
  public var enabled: Bool?
  public var cadence: Cadence?
  public var zone: String?
  public var lastAttempt, lastSuccess, nextDue: Date?
  public var result, operatorResult: String?
  public var failures = [String: FailureSummary]()
  package var displayClock: DateFormatter {
    let clock = DateFormatter()
    clock.locale = Locale(identifier: "en_US_POSIX")
    clock.timeZone = zone.flatMap(TimeZone.init(identifier:)) ?? .current
    clock.dateFormat = "yyyy-MM-dd HH:mm:ss z"
    return clock
  }
  package var operatorSummary: String? {
    guard let operatorResult else { return nil }
    let fields = operatorResult.split(separator: " ", maxSplits: 1)
    guard fields.count == 2, let date = try? Date(String(fields[0]), strategy: .iso8601)
    else { return operatorResult }
    return displayClock.string(from: date) + " " + fields[1]
  }
  public var symbol: String {
    switch color {
    case .green: "checkmark.circle.fill"
    case .yellow: "pause.circle.fill"
    case .red: "exclamationmark.triangle.fill"
    }
  }
  public init() {}
}

extension Collector {
  private func confirmationMessage(for job: Schedule) throws -> String? {
    try access.state(write: false) {
      guard try access.schedule() == job else { throw changed }
      try recovery.checkInspection()
      guard try Access.validate(access.database) else { return nil }
      try Store.standalone(access.database)
      let db = try Store(access.database, write: false, allowPrevious: true)
      if try db.scalar("SELECT id FROM pending") != nil {
        return "Confirm the drive in Disk Wear"
      }
      let rebind = try db.scalar("PRAGMA user_version") == "2"
        && db.scalar("SELECT rebind FROM metadata") == "1"
      if try rebind || db.scalar("SELECT active FROM metadata") == nil
        && db.scalar("SELECT id FROM series LIMIT 1") != nil
      {
        return "Capture and confirm the drive in Disk Wear"
      }
      return nil
    }
  }

  public func scheduleStatus() -> ScheduleStatus {
    var status = ScheduleStatus()
    do {
      let job = try access.state(write: false) {
        for mode in CaptureMode.allCases {
          if let failure = try Evidence(access: access).latest(mode) {
            status.failures[mode.rawValue] = failure.summary
          }
        }
        status.operatorResult = try access.load("OperatorResult.json", or: Optional<String>.none)
        _ = try access.settings()
        return try access.schedule()
      }
      status.enabled = job?.enabled
      status.cadence = job?.cadence
      status.zone = job?.zone
      status.lastAttempt = job?.lastAttempt
      status.lastSuccess = job?.lastSuccess
      status.result = job?.result
      if job?.enabled == true { status.nextDue = job?.next }
      guard let agent else { return status }
      let state = try registration(agent).inspect()
      guard job == state.job else { throw changed }
      guard let job else { return status }
      if job.enabled && state.file == nil {
        status.message = "Startup plist missing. Use repair or remove."
      } else if !job.enabled {
        status.color = .yellow
        status.message = "Disabled"
      } else if state.presence == .denied {
        status.color = .yellow
        status.message = "Approval required"
      } else if state.presence == .absent {
        status.message = "Service absent. Repair the schedule."
      } else if job.active != nil && access.captureInProgress() {
        status.color = .green
        status.message = "Collecting"
      } else if job.result == "Pending" && job.active == nil {
        status.message = try confirmationMessage(for: job)
          ?? "Last automatic collection needed confirmation"
      } else if job.active != nil || job.attempts > 0 || job.result == "Failed"
        || job.result == "Interrupted"
      {
        status.message = "Automatic collection failed"
      } else if job.missed {
        status.message = "Missed collection"
      } else if now().timeIntervalSince(job.next) > 900 {
        status.message = "Overdue"
      } else if let message = try confirmationMessage(for: job) {
        status.message = message
      } else if job.lastSuccess == nil {
        status.color = .yellow
        status.message = "Awaiting first success"
      } else {
        status.color = .green
        status.message = "Waiting"
      }
    } catch { status.message = (error as? Fault)?.message ?? registrationConflict.message }
    return status
  }

  func registration(_ agent: Agent) -> Registration {
    Registration(access: access, agent: agent, now: now, zone: zone)
  }

  public func changeSchedule(_ action: JobAction, cadence: Cadence? = nil, timeOnly: Bool = false)
    throws
  {
    guard let agent, cadence?.valid != false,
      action != .update || cadence != nil, cadence == nil || [.install, .update].contains(action)
    else { throw Fault("Invalid schedule request.") }
    let manager = registration(agent)
    if action != .install, try !Access.validate(access.root, directory: true),
      try manager.inspect().job == nil
    {
      if action == .remove { return }
      throw Fault("No schedule installed.")
    }
    try access.state(write: true) { try Access.create(access.file("registration.lock")) }
    try access.locked("registration.lock", wait: false) {
      try access.capture {
        try Evidence(access: access).measured(.schedule) {
          try manager.recover()
          try access.state(write: true) {
            try recovery.recoverReplacement()
            try access.reconcileSlot(includeGaps: action == .repair)
          }
          try manager.change(action, cadence, timeOnly)
        }
      }
    }
  }
}

extension Access {
  func captureInProgress() -> Bool {
    if Self.capturing.withLock({ $0.contains(root) }) { return true }
    return (try? locked("capture.lock", wait: false) { true }) == nil
  }
}
