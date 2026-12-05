import Foundation

extension Store {
  public func apply(
    _ decision: CheckDecision, to pageID: Int64, expectedRevision: Int, at now: Date
  ) throws -> PageRecord? {
    try transaction {
      guard let p = try page(pageID), !p.paused, p.revision == expectedRevision else { return nil }
      let interval = try p.intervalSeconds ?? value(.defaultIntervalSeconds)
      var next = try nextBoundary(intervalSeconds: interval, after: now)
      if let landing = decision.observedLandingKey {
        if landing != p.automaticNoiseLocationKey {
          try run("DELETE FROM noise WHERE page_id=? AND source='auto'", [.int(pageID)])
          try run(
            "UPDATE pages SET automatic_noise_location_key=? WHERE id=?",
            [.text(landing), .int(pageID)])
        }
        for (kind, values) in [
          ("image", decision.newNoise.images), ("text", decision.newNoise.text),
        ] {
          for value in values.sorted() {
            try run(
              "INSERT OR IGNORE INTO noise(page_id,kind,value,source,added_at) VALUES(?,?,?,'auto',?)",
              [.int(pageID), .text(kind), .text(value), .date(now)])
          }
        }
        try run(
          "DELETE FROM noise WHERE rowid IN (SELECT rowid FROM noise WHERE page_id=? AND source='auto' ORDER BY added_at DESC,rowid DESC LIMIT -1 OFFSET ?)",
          [.int(pageID), .integer(CheckEvaluator.automaticNoiseLimit)])
      }
      switch decision.outcome {
      case .baselineCaptured(let c):
        try saveBaseline(pageID, capture: c, at: now)
        try event(pageID, at: now, text: "Started watching")
      case .rebased(let c, let reason):
        try saveBaseline(pageID, capture: c, at: now)
        _ = try closeChange(pageID, at: now, resolution: "reset")
        try clearPending(pageID)
        try event(
          pageID, at: now,
          text: {
            switch reason {
            case .returnedToAddress: "Now loads at its own address. Started fresh"
            case .firstReadableText: "Started watching readable text"
            case .refusalText: "Now reads the page's text"
            }
          }())
      case .refusalContinues(let c):
        if p.baseline?.locationKey != c.locationKey || p.baseline?.status != c.status {
          try saveBaseline(pageID, capture: c, at: now)
        }
        if try closeChange(pageID, at: now, resolution: "reverted") {
          try event(pageID, at: now, text: "Page unavailable again")
        }
        try clearPending(pageID)
      case .unchanged(let c):
        try clearPending(pageID)
        if let c { try saveBaseline(pageID, capture: c, at: now) }
      case .pending:
        try run(
          "UPDATE pages SET pending_since=?,pending_location_key=? WHERE id=?",
          [.date(now), .string(decision.observedLandingKey), .int(pageID)])
        next = now.addingTimeInterval(CheckEvaluator.confirmationDelay)
      case .awaitingConfirmation:
        if let since = p.pendingSince {
          next = since.addingTimeInterval(CheckEvaluator.confirmationDelay)
        }
      case .changed(let c, let d):
        try run(
          "INSERT INTO changes(page_id,detected_at,updated_at,capture,captured_at,difference) VALUES(?,?,?,?,?,?)",
          [
            .int(pageID), .date(now), .date(now), .text(try StoreJSON.encode(c)), .date(now),
            .text(try StoreJSON.encode(d)),
          ])
        try clearPending(pageID)
        try event(pageID, at: now, text: "Changed: \(d.summary)")
      case .changeUpdated(let c, let d):
        try run(
          "UPDATE changes SET capture=?,captured_at=?,difference=?,updated_at=? WHERE page_id=? AND closed_at IS NULL",
          [
            .text(try StoreJSON.encode(c)), .date(now), .text(try StoreJSON.encode(d)), .date(now),
            .int(pageID),
          ])
      case .stillChanged(let c):
        try run(
          "UPDATE changes SET capture=?,captured_at=? WHERE page_id=? AND closed_at IS NULL",
          [.text(try StoreJSON.encode(c)), .date(now), .int(pageID)])
      case .reverted:
        _ = try closeChange(pageID, at: now, resolution: "reverted")
        try event(pageID, at: now, text: "Changed back")
      case .failed(let kind, let detail):
        try clearPending(pageID)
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
      } else if p.consecutiveFailures > 0 {
        try event(pageID, at: now, text: "Can be checked again")
        try run(
          "UPDATE pages SET consecutive_failures=0,failure_kind=NULL,failure_detail=NULL,failure_episode_id=NULL,failure_acknowledged=0,failure_notified=0 WHERE id=?",
          [.int(pageID)])
      }
      try run(
        "UPDATE pages SET last_check_at=?,next_check_at=? WHERE id=?",
        [.date(now), .date(next), .int(pageID)])
      return try page(pageID)
    }
  }
  func clearPending(_ id: Int64) throws {
    try run("UPDATE pages SET pending_since=NULL,pending_location_key=NULL WHERE id=?", [.int(id)])
  }
}
