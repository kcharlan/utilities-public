import Foundation

extension Collector {
  public func runNow() throws -> CaptureResult {
    guard try access.state(write: false, { try access.schedule() != nil }) else {
      throw Fault("No schedule installed.")
    }
    return try access.capture {
      guard let agent, try registration(agent).inspect().job != nil else {
        throw Fault("No schedule installed.")
      }
      let result = Result { try collect(.operatorRun) }
      let outcome: String
      switch result {
      case .success(.recorded): outcome = "Recorded"
      case .success(.pending): outcome = "Pending"
      case .failure: outcome = "Failed"
      }
      try access.state(write: true) {
        try access.write("\(now().ISO8601Format()) \(outcome)", "OperatorResult.json")
      }
      return try result.get()
    }
  }

  public func wake(_ generation: UUID) throws {
    // Even RunAtLoad during bootstrap must return without waiting on the installer.
    guard let agent,
      let snapshot = try access.state(
        write: false,
        {
          guard try !Access.validate(access.file("RegistrationTransition.json")) else {
            return Optional<Schedule>.none
          }
          return try access.schedule()
        }), snapshot.enabled, snapshot.generation == generation, snapshot.next <= now()
    else { return }
    try access.capture {
      let state = try registration(agent).inspect()
      guard state.job == snapshot, state.presence == .present else { return }
      let time = now()
      var failedAttempt: BlockedAttempt?
      var exhausted = false
      let slot: Slot?
      do {
        let prepared = try access.state(write: true) { () -> (Schedule, Schedule, Notice?)? in
          guard try access.schedule() == snapshot else { throw changed }
          try recovery.recoverReplacement()
          try access.reconcileSlot()
          guard let original = try access.schedule(), original.next <= time else { return nil }
          let settings = try access.settings()
          var job = original
          let gaps = job.skipMisses(through: time, settings: settings)
          if job.next <= time {
            failedAttempt = BlockedAttempt(due: job.next, attempts: job.attempts + 1)
            job.active = Slot(generation: generation, due: job.next)
            job.attempts += 1
            job.lastAttempt = time
            job.result = "Collecting"
          } else {
            exhausted = original.blocked?.attempts == 2 || original.attempts == 2
          }
          return (original, job, try account(gaps, job: job, settings: settings))
        }
        guard let (original, job, notice) = prepared else { return }
        // Submit after SQLite committed and outside the state lock. The capture
        // lock still excludes repair, replacement and competing claims.
        if let notice { notify(notice) }
        if job.next > original.next { agent.checkpoint("gapsCommitted") }
        try access.state(write: true) {
          guard try access.schedule() == original else { throw changed }
          try access.write(job, "Schedule.json")
          if job.active == nil { recovery.afterChange() }
        }
        slot = job.active
      } catch {
        // Keep the cursor on the oldest gap. Retain the candidate slot and
        // its attempt count separately so a recovered database cannot grant
        // a third capture. Repeating cleanup is not a new capture attempt.
        if exhausted { throw error }
        try? access.state(write: true) {
          guard var job = try access.schedule(), job.generation == generation else { return }
          job.lastAttempt = time
          job.result = "Failed"
          if let failedAttempt { job.blocked = failedAttempt }
          try access.write(job, "Schedule.json")
        }
        if let notice = try recovery.evidence.failure(
          at: time, database: access.database, cause: Evidence.Cause(.database, error),
          mode: .automatic)
        {
          notify(notice)
        }
        throw error
      }
      guard let slot else { return }
      agent.checkpoint("claimed")
      let result = Result { try collect(.automatic, slot: slot) }
      let notice = try access.state(write: true) { () -> Notice? in
        guard var job = try access.schedule(), job.active == slot else { throw changed }
        if case .success(.recorded) = result {
          job.success(now())
        } else {
          job.active = nil
          job.result = "Failed"
          if case .success(.pending) = result { job.result = "Pending" }
        }
        try access.write(job, "Schedule.json")
        if job.attempts == 2 {
          let settings = try access.settings()
          let gaps = job.skipMisses(through: slot.due, settings: settings)
          let alert = try account(gaps, job: job, settings: settings)
          try access.write(job, "Schedule.json")
          recovery.afterChange()
          return alert
        }
        return nil
      }
      if let notice { notify(notice) }
      if case .pending = try result.get() { throw Fault("Continuity decision pending.") }
    }
  }

  private func account(_ gaps: [Date], job: Schedule, settings: Settings) throws -> Notice? {
    guard !gaps.isEmpty else { return nil }
    let store = try Store(access.database, write: true)
    return try store.transaction {
      var group: Notice?
      var inserted = false
      for due in gaps {
        let id = job.gapID(due)
        guard try store.scalar("SELECT id FROM events WHERE id=?", [id]) == nil else { continue }
        try store.execute(
          """
          INSERT INTO events(id,series,instant,category,evidence)
          SELECT ?,active,?,'gap','Missed collection' FROM metadata
          """, [id, String(due.timeIntervalSince1970)])
        inserted = true
        if let notice = try store.claim(id, .gap, settings.policy) {
          if group == nil { group = notice } else { group?.count += 1 }
        }
      }
      if inserted {
        try store.advance()
        try store.refreshEvents(policy: settings.policy)
      }
      return group
    }
  }
}
