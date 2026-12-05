import Foundation

extension Store {
  public func openChangeCount() throws -> Int {
    try query("SELECT COUNT(*) FROM changes WHERE closed_at IS NULL") { $0.int(0) }.first ?? 0
  }
  public func openChangePageIDs() throws -> [Int64] {
    try query("SELECT page_id FROM changes WHERE closed_at IS NULL") { Int64($0.int(0)) }
  }
}

extension Store {
  public func page(_ id: Int64) throws -> PageRecord? {
    try query(
      "SELECT id,name,url,mode,phrase,interval_seconds,paused,revision,created_at,last_check_at,next_check_at,pending_since,pending_location_key,automatic_noise_location_key,consecutive_failures,failure_kind,failure_detail,failure_episode_id,failure_acknowledged,failure_notified FROM pages WHERE id=?",
      [.int(id)]
    ) { r in
      guard let url = URL(string: r.text(2)), let mode = WatchMode(rawValue: r.text(3)) else {
        throw StoreError.invalidData("Invalid page")
      }
      let baseline = try query(
        "SELECT captured_at,capture FROM baselines WHERE page_id=?", [.int(id)]
      ) { (try StoreJSON.decode(Capture.self, from: $0.text(1)), $0.date(0)) }.first
      let change = try query(
        "SELECT id,detected_at,updated_at,difference FROM changes WHERE page_id=? AND closed_at IS NULL",
        [.int(id)]
      ) {
        OpenChange(
          id: Int64($0.int(0)), detectedAt: $0.date(1), updatedAt: $0.date(2),
          difference: try StoreJSON.decode(Difference.self, from: $0.text(3)))
      }.first
      return PageRecord(
        id: Int64(r.int(0)), name: r.text(1), url: url, mode: mode, phrase: r.optionalText(4),
        intervalSeconds: r.optionalInt(5), paused: r.bool(6), revision: r.int(7),
        createdAt: r.date(8), lastCheckAt: r.optionalDate(9), nextCheckAt: r.optionalDate(10),
        pendingSince: r.optionalDate(11), pendingLocationKey: r.optionalText(12),
        automaticNoiseLocationKey: r.optionalText(13), consecutiveFailures: r.int(14),
        failureKind: r.optionalText(15).flatMap(FailureKind.init(rawValue:)),
        failureDetail: r.optionalText(16),
        failureEpisodeID: r.optionalText(17).flatMap(UUID.init(uuidString:)),
        failureAcknowledged: r.bool(18), failureNotified: r.bool(19), baseline: baseline?.0,
        baselineAt: baseline?.1, openChange: change)
    }.first
  }
  public func pages() throws -> [PageRecord] {
    let order = schemaVersion < 2 ? "id" : "position,id"
    return try query("SELECT id FROM pages ORDER BY \(order)") { Int64($0.int(0)) }.compactMap { try page($0) }
  }
  public func addPage(
    name: String, url: URL, mode: WatchMode, phrase: String?, intervalSeconds: Int?, at now: Date
  ) throws -> PageRecord {
    try transaction {
      try run(
        "INSERT INTO pages(name,url,mode,phrase,interval_seconds,created_at,next_check_at,position) VALUES(?,?,?,?,?,?,?,(SELECT COALESCE(MAX(position),0)+1 FROM pages))",
        [
          .text(name), .text(url.absoluteString), .text(mode.rawValue), .string(phrase),
          .integer(intervalSeconds), .date(now), .date(now),
        ])
      guard let result = try page(lastInsertedRowID) else {
        throw StoreError.invalidData("Page insertion failed")
      }
      return result
    }
  }
  public func movePage(pageID: Int64, toIndex: Int) throws {
    try transaction {
      var ids = try query("SELECT id FROM pages ORDER BY position,id") { Int64($0.int(0)) }
      guard let oldIndex = ids.firstIndex(of: pageID) else { return }
      ids.remove(at: oldIndex)
      ids.insert(pageID, at: max(0, min(toIndex, ids.count)))
      let update = try prepare("UPDATE pages SET position=? WHERE id=?")
      for (index, id) in ids.enumerated() { try update.run([.integer(index + 1), .int(id)]) }
    }
  }
  public func deletePage(pageID: Int64) throws {
    try run("DELETE FROM pages WHERE id=?", [.int(pageID)])
  }
  public func setPaused(_ paused: Bool, pageID: Int64, at now: Date) throws {
    try transaction {
      guard let p = try page(pageID), p.paused != paused else { return }
      try run(
        "UPDATE pages SET paused=?, revision=revision+1,pending_since=NULL,pending_location_key=NULL,next_check_at=? WHERE id=?",
        [.bool(paused), paused ? .null : .date(now), .int(pageID)])
      try event(pageID, at: now, text: paused ? "Paused" : "Resumed")
    }
  }
  public func noise(pageID: Int64) throws -> [NoiseRecord] {
    try query(
      "SELECT kind,value,source,added_at FROM noise WHERE page_id=? ORDER BY added_at,rowid",
      [.int(pageID)]
    ) { r in
      guard let kind = NoiseKind(rawValue: r.text(0)), let source = NoiseSource(rawValue: r.text(2))
      else { throw StoreError.invalidData("Invalid noise") }
      return NoiseRecord(kind: kind, value: r.text(1), source: source, addedAt: r.date(3))
    }
  }
  public func events(pageID: Int64) throws -> [EventRecord] {
    try query(
      "SELECT id,at,text FROM events WHERE page_id=? ORDER BY at DESC,id DESC", [.int(pageID)]
    ) { EventRecord(id: Int64($0.int(0)), at: $0.date(1), text: $0.text(2)) }
  }
  func event(_ id: Int64, at: Date, text: String) throws {
    try run(
      "INSERT INTO events(page_id,at,text) VALUES(?,?,?)", [.int(id), .date(at), .text(text)])
    try run(
      "DELETE FROM events WHERE page_id=? AND id NOT IN (SELECT id FROM events WHERE page_id=? ORDER BY at DESC,id DESC LIMIT 200)",
      [.int(id), .int(id)])
  }
  func saveBaseline(_ id: Int64, capture: Capture, at: Date) throws {
    try run(
      "INSERT INTO baselines(page_id,captured_at,capture) VALUES(?,?,?) ON CONFLICT(page_id) DO UPDATE SET captured_at=excluded.captured_at,capture=excluded.capture",
      [.int(id), .date(at), .text(try StoreJSON.encode(capture))])
  }
  func closeChange(_ id: Int64, at: Date, resolution: String) throws -> Bool {
    let count = try run(
      "UPDATE changes SET closed_at=?,resolution=?,capture=NULL,captured_at=NULL WHERE page_id=? AND closed_at IS NULL",
      [.date(at), .text(resolution), .int(id)])
    try run(
      "DELETE FROM changes WHERE page_id=? AND closed_at IS NOT NULL AND id NOT IN (SELECT id FROM changes WHERE page_id=? AND closed_at IS NOT NULL ORDER BY closed_at DESC,id DESC LIMIT 50)",
      [.int(id), .int(id)])
    return count > 0
  }
}
extension Store {
  public func updatePage(
    pageID: Int64, name: String, url: URL, mode: WatchMode, phrase: String?, intervalSeconds: Int?,
    at now: Date
  ) throws {
    try transaction {
      guard let p = try page(pageID) else { return }
      let addressChanged = p.url != url
      let reset = addressChanged || p.mode != mode || p.phrase != phrase
      try run(
        "UPDATE pages SET name=?,url=?,mode=?,phrase=?,interval_seconds=? WHERE id=?",
        [
          .text(name), .text(url.absoluteString), .text(mode.rawValue), .string(phrase),
          .integer(intervalSeconds), .int(pageID),
        ])
      if reset {
        try run(
          "UPDATE pages SET revision=revision+1,pending_since=NULL,pending_location_key=NULL,next_check_at=CASE WHEN paused=1 THEN NULL ELSE ? END WHERE id=?",
          [.date(now), .int(pageID)])
        try run("DELETE FROM baselines WHERE page_id=?", [.int(pageID)])
        _ = try closeChange(pageID, at: now, resolution: "reset")
        if addressChanged {
          try run("DELETE FROM noise WHERE page_id=?", [.int(pageID)])
          try run(
            "UPDATE pages SET automatic_noise_location_key=NULL,consecutive_failures=0,failure_kind=NULL,failure_detail=NULL,failure_episode_id=NULL,failure_acknowledged=0,failure_notified=0 WHERE id=?",
            [.int(pageID)])
        }
      } else if p.intervalSeconds != intervalSeconds {
        try rescheduleInterval(
          p, seconds: try intervalSeconds ?? value(.defaultIntervalSeconds), at: now)
      }
    }
  }
  func rescheduleInterval(_ p: PageRecord, seconds: Int, at now: Date) throws {
    guard !p.paused, p.pendingSince == nil, let due = p.nextCheckAt, now < due else { return }
    try run(
      "UPDATE pages SET next_check_at=? WHERE id=?",
      [.date(try nextBoundary(intervalSeconds: seconds, after: now)), .int(p.id)])
  }
  func nextBoundary(intervalSeconds: Int, after now: Date) throws -> Date {
    guard intervalSeconds > 0 else { throw StoreError.invalidData("Interval must be positive") }
    let interval = TimeInterval(intervalSeconds)
    guard let anchor = try query("SELECT anchor_at FROM cadences WHERE interval_seconds=?", [.integer(intervalSeconds)], { $0.date(0) }).first else {
      try run("INSERT INTO cadences(interval_seconds,anchor_at) VALUES(?,?)", [.integer(intervalSeconds), .date(now)])
      return now.addingTimeInterval(interval)
    }
    return anchor.addingTimeInterval((floor(now.timeIntervalSince(anchor) / interval) + 1) * interval)
  }
  public func setDefaultInterval(_ seconds: Int, at now: Date) throws {
    try transaction {
      try set(.defaultIntervalSeconds, seconds)
      for p in try pages() where p.intervalSeconds == nil {
        try rescheduleInterval(p, seconds: seconds, at: now)
      }
    }
  }
  public func requestCheck(pageID: Int64, at now: Date) throws {
    try run(
      "UPDATE pages SET next_check_at=CASE WHEN pending_since IS NULL THEN ? ELSE MAX(?,pending_since+?) END WHERE id=? AND paused=0",
      [.date(now), .date(now), .double(CheckEvaluator.confirmationDelay), .int(pageID)])
  }
  public func requestCheckAll(at now: Date) throws {
    try transaction { for p in try pages() { try requestCheck(pageID: p.id, at: now) } }
  }
  public func requestCheckAfterSignIn(pageID: Int64, at now: Date) throws {
    try run(
      "UPDATE pages SET revision=revision+1,pending_since=NULL,pending_location_key=NULL,next_check_at=? WHERE id=? AND paused=0",
      [.date(now), .int(pageID)])
  }
  /// The WHERE clause shared by the schedule queries: unpaused, scheduled pages, optionally due by
  /// `dueAt`, other than `excluding`.
  private func scheduleFilter(excluding: Set<Int64>, dueAt: Date?) -> (String, [SQLValue]) {
    let excluded = excluding.sorted()
    let exclusion =
      excluded.isEmpty
      ? ""
      : " AND id NOT IN (" + Array(repeating: "?", count: excluded.count).joined(separator: ",")
        + ")"
    let due = dueAt == nil ? "" : " AND next_check_at <= ?"
    let parameters = excluded.map { SQLValue.int($0) } + (dueAt.map { [SQLValue.date($0)] } ?? [])
    return (" WHERE paused=0 AND next_check_at IS NOT NULL" + exclusion + due, parameters)
  }
  public func dueOrder(at now: Date, excluding: Set<Int64> = []) throws -> [Int64] {
    let (filter, parameters) = scheduleFilter(excluding: excluding, dueAt: now)
    if try userVersion() < 2 {
      return try query("SELECT id FROM pages" + filter + " ORDER BY next_check_at,id", parameters) { Int64($0.int(0)) }
    }
    return try query("SELECT id FROM pages" + filter + " ORDER BY CASE WHEN last_check_at IS NOT NULL AND last_check_at >= (SELECT MIN(next_check_at) FROM pages" + filter + ") THEN 1 ELSE 0 END, position,id", parameters + parameters) { Int64($0.int(0)) }
  }
  public func nextDuePage(at now: Date, excluding: Set<Int64> = []) throws -> PageRecord? {
    guard let id = try dueOrder(at: now, excluding: excluding).first else { return nil }
    return try page(id)
  }
  public func nextCheckDate(excluding: Set<Int64> = []) throws -> Date? {
    let (filter, parameters) = scheduleFilter(excluding: excluding, dueAt: nil)
    return try query("SELECT MIN(next_check_at) FROM pages" + filter, parameters) { $0.optionalDate(0) }.first ?? nil
  }
  /// The unpaused page scheduled soonest, other than `excluding`, whether or not it is due.
  public func nextScheduledPageID(at now: Date, excluding: Set<Int64> = []) throws -> Int64? {
    if let due = try dueOrder(at: now, excluding: excluding).first { return due }
    return try nextFuturePageID(at: now, excluding: excluding)
  }
  /// The soonest eligible scheduled page, used after a due-order query is empty.
  package func nextFuturePageID(at now: Date, excluding: Set<Int64> = []) throws -> Int64? {
    let (filter, parameters) = scheduleFilter(excluding: excluding, dueAt: nil)
    let order = try userVersion() < 2 ? "next_check_at,id" : "next_check_at,position,id"
    return try query("SELECT id FROM pages" + filter + " AND next_check_at > ? ORDER BY " + order + " LIMIT 1", parameters + [.date(now)]) { Int64($0.int(0)) }.first
  }
  /// Unpaused pages due at `now`, other than `excluding`.
  public func dueCount(at now: Date, excluding: Set<Int64> = []) throws -> Int {
    try dueOrder(at: now, excluding: excluding).count
  }
  public func markSeen(pageID: Int64, at now: Date) throws {
    try transaction {
      guard
        let row = try query(
          "SELECT capture,captured_at FROM changes WHERE page_id=? AND closed_at IS NULL",
          [.int(pageID)], { ($0.optionalText(0), $0.optionalDate(1)) }
        ).first, let encoded = row.0, let captured = row.1
      else { return }
      try saveBaseline(pageID, capture: StoreJSON.decode(Capture.self, from: encoded), at: captured)
      try run("UPDATE pages SET revision=revision+1 WHERE id=?", [.int(pageID)])
      _ = try closeChange(pageID, at: now, resolution: "seen")
      try event(pageID, at: now, text: "Marked as seen")
    }
  }
  public func markAllSeen(at now: Date) throws {
    try transaction {
      for p in try pages() where p.openChange != nil { try markSeen(pageID: p.id, at: now) }
    }
  }
  public func ignore(value: String, kind: NoiseKind, pageID: Int64, at now: Date) throws {
    try transaction {
      guard let p = try page(pageID), p.mode == .any, let card = p.openChange,
        let baseline = p.baseline
      else { return }
      let values =
        kind == .text
        ? card.difference.addedLines + card.difference.removedLines
        : card.difference.addedImages + card.difference.removedImages
      guard values.contains(value),
        let encoded = try query(
          "SELECT capture FROM changes WHERE id=?", [.int(card.id)], { $0.optionalText(0) }
        ).first ?? nil
      else { return }
      let capture = try StoreJSON.decode(Capture.self, from: encoded)
      try run(
        "INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,?,?,'user',?) ON CONFLICT(page_id,kind,value) DO UPDATE SET source='user',added_at=excluded.added_at",
        [.int(pageID), .text(kind.rawValue), .text(value), .date(now)])
      try run("UPDATE pages SET revision=revision+1 WHERE id=?", [.int(pageID)])
      let rows = try noise(pageID: pageID)
      let snapshot = p.snapshot(
        noise: Noise(rows: rows), userNoise: Noise(rows: rows, userOnly: true))
      let d = Comparison.difference(
        from: baseline, to: capture, noise: snapshot.selectedNoise(for: capture.locationKey))
      if d.isEmpty {
        _ = try closeChange(pageID, at: now, resolution: "ignored")
      } else {
        try run(
          "UPDATE changes SET difference=? WHERE id=?",
          [.text(try StoreJSON.encode(d)), .int(card.id)])
      }
    }
  }
  public func stopIgnoring(value: String, kind: NoiseKind, pageID: Int64, at now: Date) throws {
    try transaction {
      if try run(
        "DELETE FROM noise WHERE page_id=? AND kind=? AND value=?",
        [.int(pageID), .text(kind.rawValue), .text(value)]) > 0
      {
        try invalidateNoise(pageID, at: now)
      }
    }
  }
  public func clearAutoNoise(pageID: Int64, at now: Date) throws {
    try transaction {
      if try run("DELETE FROM noise WHERE page_id=? AND source='auto'", [.int(pageID)]) > 0 {
        try invalidateNoise(pageID, at: now)
      }
    }
  }
  func invalidateNoise(_ pageID: Int64, at now: Date) throws {
    try run(
      "UPDATE pages SET revision=revision+1,pending_since=NULL,pending_location_key=NULL,next_check_at=CASE WHEN paused=1 THEN NULL ELSE ? END WHERE id=?",
      [.date(now), .int(pageID)])
  }
  public func resetBaseline(pageID: Int64, at now: Date) throws {
    try transaction {
      guard try page(pageID) != nil else { return }
      try invalidateNoise(pageID, at: now)
      try run("DELETE FROM baselines WHERE page_id=?", [.int(pageID)])
      try run("DELETE FROM noise WHERE page_id=? AND source='auto'", [.int(pageID)])
      try run("UPDATE pages SET automatic_noise_location_key=NULL WHERE id=?", [.int(pageID)])
      _ = try closeChange(pageID, at: now, resolution: "reset")
      try event(pageID, at: now, text: "Started fresh")
    }
  }
  public func acknowledgeFailure(pageID: Int64, at now: Date) throws {
    try transaction {
      if try run(
        "UPDATE pages SET revision=revision+1,failure_acknowledged=1 WHERE id=? AND consecutive_failures>0 AND failure_acknowledged=0",
        [.int(pageID)]) > 0
      {
        try event(pageID, at: now, text: "Acknowledged")
      }
    }
  }
}
