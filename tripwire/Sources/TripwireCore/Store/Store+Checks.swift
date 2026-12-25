import Foundation

extension Store {
  struct Observation: Codable {
    var linkInventory: LinkInventory?
    var retainedLocation: String?
    var auth: AuthState?
    var learning: NoiseLearning?
    var lineRules: LineRuleState?
    var observedURL: String?
    var version = 1
    var confirmation = ConfirmationState()
    var boundary: Date?
    var remaining = 2

    mutating func honorDeliveryOverride() {
      if learning?.overrides.keys.contains(where: NoiseLearning.delivery) == true {
        if lineRules == nil { lineRules = LineRuleState() }
        lineRules?.stopDelivery()
      }
    }
  }
  func observation(_ id: Int64) throws -> Observation {
    guard let json = try query("SELECT payload FROM observations WHERE page_id=?", [.int(id)], { $0.text(0) }).first
    else { return Observation() }
    guard var state = try? StoreJSON.decode(Observation.self, from: json), state.lineRules?.valid != false
    else { throw StoreError.invalidData("Invalid observation data") }
    guard state.version == 1 else { throw StoreError.invalidData("Unsupported observation version") }
    state.honorDeliveryOverride()
    return state
  }
  func saveObservation(_ id: Int64, _ state: Observation) throws {
    var state = state
    state.honorDeliveryOverride()
    try run("INSERT OR REPLACE INTO observations(page_id,payload) VALUES(?,?)",
      [.int(id), .text(try StoreJSON.encode(state))])
  }
  func discardEvidence(_ id: Int64, resetDelivery: Bool = false, reason: String = "Waiting for the next verified check.") throws {
    var state = try observation(id)
    state.learning?.interrupt()
    if resetDelivery { state.lineRules?.delivery = nil }
    else { state.lineRules?.delivery?.suspend(reason) }
    state.confirmation = ConfirmationState()
    try saveObservation(id, state)
  }
  func resetHistory(_ state: inout Observation, pageID: Int64, moved: Bool) {
    state.auth?.learned = nil
    state.auth?.possible = false
    if moved { pendingCookies[pageID] = [] }
  }

  private func block(_ pageID: Int64, reason: AuthReason, now: Date, next: Date) throws -> PageRecord? {
    try discardEvidence(pageID, reason: "Sign-in required.")
    var state = try observation(pageID)
    var auth = state.auth ?? AuthState()
    if auth.episode == nil {
      auth.episode = AuthEpisode(reason)
      try event(pageID, at: now, text: "Sign-in required")
    }
    auth.possible = false
    auth.episode?.latest = reason
    state.auth = auth
    state.remaining = 2
    state.boundary = next
    try saveObservation(pageID, state)
    try run("""
      UPDATE pages SET last_check_at=?,next_check_at=?,explicit_request=0,
        pending_since=NULL,pending_location_key=NULL WHERE id=?
      """, [.date(now), .date(next), .int(pageID)])
    return try page(pageID)
  }

  public func apply(
    _ decision: CheckDecision, to pageID: Int64, expectedRevision: Int, at now: Date,
    memberCookies: Set<CookieIdentity>? = nil
  ) throws -> PageRecord? {
    try transaction {
      guard let p = try page(pageID), !p.paused, p.revision == expectedRevision else { return nil }
      if p.mode == .newLinks {
        try validateLinkDecision(decision, for: p)
        try run("UPDATE pages SET revision=revision+1 WHERE id=?", [.int(pageID)])
      } else if decision.linkInventory != nil {
        throw StoreError.invalidData("Unexpected link inventory")
      }
      let interval = try p.intervalSeconds ?? value(.defaultIntervalSeconds)
      var next = try nextBoundary(intervalSeconds: interval, after: now)
      if case .signInRequired(let reason) = decision.outcome {
        return try block(pageID, reason: reason, now: now, next: next)
      }
      var state = try observation(pageID)
      if let keys = decision.linkInventory { state.linkInventory = LinkInventory(keys: keys, capturedAt: now) }
      if state.auth?.episode != nil {
        state.auth?.episode = nil
        try event(pageID, at: now, text: "Sign-in restored")
      }
      state.lineRules = decision.lineRules
      var learning = state.learning ?? NoiseLearning()
      if p.mode != .newLinks, let landing = decision.observedLandingKey {
        if landing != p.automaticNoiseLocationKey {
          learning.interrupt()
          try run("DELETE FROM noise WHERE page_id=? AND source='auto'", [.int(pageID)])
          try run(
            "UPDATE pages SET automatic_noise_location_key=? WHERE id=?",
            [.text(landing), .int(pageID)])
        }
        if decision.disputed != nil {
          let variation = decision.newNoise
          let updates = learning.observe(variation, rows: try noise(pageID: pageID))
          for item in updates.retire {
            try run("DELETE FROM noise WHERE page_id=? AND source='auto' AND kind=? AND value=?",
              [.int(pageID), .text(item.kind), .text(item.value)])
          }
          for item in updates.promote.sorted() {
            try run(
              "INSERT OR IGNORE INTO noise(page_id,kind,value,source,added_at) VALUES(?,?,?,'auto',?)",
              [.int(pageID), .text(item.kind), .text(item.value), .date(now)])
          }
        } else { learning.interrupt() }
        try run(
          "DELETE FROM noise WHERE rowid IN (SELECT rowid FROM noise WHERE page_id=? AND source='auto' ORDER BY added_at DESC,kind DESC,value DESC LIMIT -1 OFFSET ?)",
          [.int(pageID), .integer(CheckEvaluator.automaticNoiseLimit)])
      } else { learning.interrupt() }
      state.learning = p.mode == .newLinks ? nil : learning
      switch decision.outcome {
      case .signInRequired: preconditionFailure("Handled before comparison")
      case .baselineCaptured(let c):
        if p.mode == .newLinks { try acceptLinks(c.linkKeys ?? [], for: p) }
        try saveBaseline(pageID, capture: c, at: now)
        try event(pageID, at: now, text: "Started watching")
      case .rebased(let c, let reason):
        try saveBaseline(pageID, capture: c, at: now)
        _ = try closeChange(pageID, at: now, resolution: "reset")
        try event(
          pageID, at: now,
          text: {
            switch reason {
            case .returnedToAddress: "Now loads at its own address. Started fresh"
            case .firstReadableText: "Started watching readable text"
            case .phraseUpgrade: "Started tracking the phrase separately in each document"
            case .previewUpgrade: "Started comparing full lines beyond the preview"
            case .refusalText: "Now reads the page's text"
            }
          }())
      case .refusalContinues(let c):
        if p.baseline?.locationKey(options: p.options) != c.locationKey(options: p.options) || p.baseline?.status != c.status {
          try saveBaseline(pageID, capture: c, at: now)
        }
        if try closeChange(pageID, at: now, resolution: "reverted") {
          try event(pageID, at: now, text: "Page unavailable again")
        }
      case .unchanged(let c):
        if let c { try saveBaseline(pageID, capture: c, at: now) }
      case .pending, .awaitingConfirmation:
        break
      case .changed(let c, let d):
        try run(
          "INSERT INTO changes(page_id,detected_at,updated_at,capture,captured_at,difference) VALUES(?,?,?,?,?,?)",
          [
            .int(pageID), .date(now), .date(now), .text(try StoreJSON.encode(c)), .date(now),
            .text(try StoreJSON.encode(d)),
          ])
        try event(pageID, at: now, text: "Changed: \(d.summary)")
      case .changeUpdated(let c, let d):
        try run(
          "UPDATE changes SET revision=revision+1,capture=?,captured_at=?,difference=?,updated_at=? WHERE page_id=? AND closed_at IS NULL",
          [
            .text(try StoreJSON.encode(c)), .date(now), .text(try StoreJSON.encode(d)), .date(now),
            .int(pageID),
          ])
      case .stillChanged:
        break
      case .reverted:
        _ = try closeChange(pageID, at: now, resolution: "reverted")
        try event(pageID, at: now, text: "Changed back")
      case .failed(let kind, let detail):
        if p.consecutiveFailures == 0 {
          try event(
            pageID, at: now,
            text: "Couldn't check: \(Copy.failureSentence(kind: kind, detail: detail))")
        }
        try run(
          "UPDATE pages SET consecutive_failures=consecutive_failures+1,failure_kind=?,failure_detail=?,failure_episode_id=?,failure_notified=? WHERE id=?",
          [
            .text(kind.rawValue), .text(detail),
            .text(p.failureEpisodeID?.uuidString ?? UUID().uuidString),
            .bool(p.failureNotified || decision.postFailureAlert), .int(pageID),
          ])
      }
      if case .failed = decision.outcome {
      } else if decision.confirmation.phraseRetry != true, p.consecutiveFailures > 0 {
        try event(pageID, at: now, text: "Can be checked again")
        try run(
          "UPDATE pages SET consecutive_failures=0,failure_kind=NULL,failure_detail=NULL,failure_episode_id=NULL,failure_acknowledged=0,failure_notified=0 WHERE id=?",
          [.int(pageID)])
      }
      switch decision.outcome {
      case .baselineCaptured(let saved), .rebased(let saved, _), .refusalContinues(let saved), .unchanged(.some(let saved)):
        let moved = p.accessLocation != saved.locationKey(options: p.options)
        state.retainedLocation = nil
        if moved { resetHistory(&state, pageID: pageID, moved: true) }
        else if case .rebased = decision.outcome { resetHistory(&state, pageID: pageID, moved: false) }
        if state.lineRules?.delivery?.matches(saved, options: p.options) == false {
          state.lineRules?.delivery = nil
        }
      default: break
      }
      // Suspicion uses the old landing. Learn against the accepted one only after any reset.
      if decision.auth.eligible {
        var auth = state.auth ?? AuthState()
        auth.possible = decision.auth.possible
        if case .failed = decision.outcome {
          // A readable return can end an episode even when comparison fails.
        } else if !auth.possible, decision.confirmation.phraseRetry != true, let control = decision.auth.learn {
          if control != .absent || auth.learned == nil { auth.learned = control }
          if control == .member, let memberCookies { pendingCookies[pageID] = memberCookies }
        }
        state.auth = auth
      }
      if let url = decision.observedURL { state.observedURL = url }
      if let boundary = state.boundary, now < boundary {
        let requested = try query("SELECT explicit_request FROM pages WHERE id=?", [.int(pageID)]) {
          $0.bool(0)
        }.first == true
        if !requested, p.pendingSince != nil, p.nextCheckAt.map({ $0 <= now }) == true {
          state.remaining = max(0, state.remaining - 1)
        }
      } else { state.remaining = 2 }
      state.boundary = next
      state.confirmation = decision.confirmation.stamped(at: now)
      // Explicit pending decisions can also come from callers that have no matching units yet.
      let since: Date?
      switch decision.outcome {
      case .pending: since = state.confirmation.oldest ?? now
      case .awaitingConfirmation: since = state.confirmation.oldest ?? p.pendingSince
      default: since = state.confirmation.oldest ?? (decision.retrySplit ? now : nil)
      }
      if let since {
        let floor = since.addingTimeInterval(CheckEvaluator.confirmationDelay)
        if state.remaining > 0 { next = floor } else { next = max(next, floor) }
      }
      try saveObservation(pageID, state)
      try run("UPDATE pages SET pending_since=?,pending_location_key=? WHERE id=?",
        [.date(since), .string(since == nil ? nil : decision.observedLandingKey), .int(pageID)])
      try run(
        "UPDATE pages SET last_check_at=?,next_check_at=?,explicit_request=0 WHERE id=?",
        [.date(now), .date(next), .int(pageID)])
      let after = try page(pageID)
      if let after { try recordNotices(decision, before: p, after: after) }
      return after
    }
  }
}
