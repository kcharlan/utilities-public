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
  private func watchOptions(_ id: Int64) throws -> WatchOptions {
    try query("SELECT payload FROM watch_options WHERE page_id=?", [.int(id)]) {
      try StoreJSON.decode(WatchOptions.self, from: $0.text(0))
    }.first ?? WatchOptions()
  }

  private func saveOptions(_ options: WatchOptions, pageID: Int64) throws {
    try run("INSERT OR REPLACE INTO watch_options(page_id,payload) VALUES(?,?)",
      [.int(pageID), .text(try StoreJSON.encode(options))])
  }

  public func page(_ id: Int64) throws -> PageRecord? {
    let record = try query(
      "SELECT id,name,url,mode,phrase,interval_seconds,paused,revision,created_at,last_check_at,next_check_at,pending_since,pending_location_key,automatic_noise_location_key,consecutive_failures,failure_kind,failure_detail,failure_episode_id,failure_acknowledged,failure_notified FROM pages WHERE id=?",
      [.int(id)]
    ) { r in
      guard let url = URL(string: r.text(2)), let mode = WatchMode(rawValue: r.text(3)) else {
        throw StoreError.invalidData("Invalid page")
      }
      let baseline = try query(
        "SELECT captured_at,capture FROM baselines WHERE page_id=?", [.int(id)]
      ) { (try StoreJSON.decode(Capture.self, from: $0.text(1)), $0.date(0)) }.first
      let modern = try userVersion() >= 3
      let observation = modern ? try observation(id) : Observation()
      let change = try query(
        "SELECT id,detected_at,updated_at,difference,capture,\(modern ? "revision" : "0"),captured_at FROM changes WHERE page_id=? AND closed_at IS NULL",
        [.int(id)]
      ) {
        guard let encoded = $0.optionalText(4),
          let capture = try? StoreJSON.decode(Capture.self, from: encoded),
          let difference = try? StoreJSON.decode(Difference.self, from: $0.text(3))
        else { throw StoreError.invalidData("Invalid open change") }
        return OpenChange(
          id: Int64($0.int(0)), revision: $0.int(5), capture: capture, capturedAt: $0.optionalDate(6), detectedAt: $0.date(1), updatedAt: $0.date(2),
          difference: difference)
      }.first
      let options = modern ? try watchOptions(id) : WatchOptions()
      let count = options.effectiveRegions.regionCount
      guard baseline?.0.validRegions(count) != false, change?.capture?.validRegions(count) != false,
            change?.difference.validRegions(count) != false, observation.confirmation.validRegions(count)
      else { throw StoreError.invalidData("Invalid region indices") }
      let page = PageRecord(
        retainedLocation: observation.retainedLocation, auth: observation.auth ?? .init(),
        id: Int64(r.int(0)), name: r.text(1), url: url, mode: mode, phrase: r.optionalText(4),
        intervalSeconds: r.optionalInt(5), paused: r.bool(6), revision: r.int(7),
        createdAt: r.date(8), lastCheckAt: r.optionalDate(9), nextCheckAt: r.optionalDate(10),
        pendingSince: r.optionalDate(11), pendingLocationKey: r.optionalText(12),
        automaticNoiseLocationKey: r.optionalText(13), consecutiveFailures: r.int(14),
        failureKind: r.optionalText(15).flatMap(FailureKind.init(rawValue:)),
        failureDetail: r.optionalText(16),
        failureEpisodeID: r.optionalText(17).flatMap(UUID.init(uuidString:)),
        failureAcknowledged: r.bool(18), failureNotified: r.bool(19), baseline: baseline?.0,
        baselineAt: baseline?.1, openChange: change, options: options,
        observedURL: observation.observedURL ?? baseline?.0.finalURL, confirmation: observation.confirmation,
        linkInventory: observation.linkInventory, lineRules: observation.lineRules ?? .init())
      try validateLinks(page)
      return page
    }.first
    // Older keys discarded hash routes. Recompute from the observed URL, never from
    // a filtered key. A writable reader also retires the stale rows atomically.
    guard var page = record, let observed = page.observedURL.flatMap(PageAddress.validate) else {
      return record
    }
    let key = PageAddress.locationKey(observed, options: page.options)
    let saved = [page.automaticNoiseLocationKey, page.pendingLocationKey, page.confirmation.landing]
    guard saved.compactMap({ $0 }).contains(where: { $0 != key }) else { return page }
    let due = page.lastCheckAt ?? page.createdAt
    if writes {
      try transaction { try discardSessionEvidence(id, at: due) }
      page.revision += 1
    }
    page.pendingSince = nil
    page.pendingLocationKey = nil
    page.automaticNoiseLocationKey = nil
    page.confirmation = .init()
    page.nextCheckAt = page.paused ? nil : due
    return page
  }
  public func pages() throws -> [PageRecord] {
    let order = schemaVersion < 2 ? "id" : "position,id"
    return try query("SELECT id FROM pages ORDER BY \(order)") { Int64($0.int(0)) }.compactMap { try page($0) }
  }
  public func addPage(
    name: String, url: URL, mode: WatchMode, phrase: String?, intervalSeconds: Int?,
    options: WatchOptions = .init(), at now: Date
  ) throws -> PageRecord {
    return try transaction {
      try run(
        "INSERT INTO pages(name,url,mode,phrase,interval_seconds,created_at,next_check_at,position) VALUES(?,?,?,?,?,?,?,(SELECT COALESCE(MAX(position),0)+1 FROM pages))",
        [
          .text(name), .text(url.absoluteString), .text(mode.rawValue), .string(phrase),
          .integer(intervalSeconds), .date(now), .date(now),
        ])
      let id = lastInsertedRowID
      if options != WatchOptions() { try saveOptions(options, pageID: id) }
      guard let result = try page(id) else {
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
    try transaction {
      try run("DELETE FROM pages WHERE id=?", [.int(pageID)])
      pendingCookies[pageID] = []
    }
  }
  public func setPaused(_ paused: Bool, pageID: Int64, at now: Date) throws {
    try transaction {
      guard let p = try page(pageID), p.paused != paused else { return }
      try run(
        "UPDATE pages SET paused=?, revision=revision+1,pending_since=NULL,pending_location_key=NULL,next_check_at=? WHERE id=?",
        [.bool(paused), paused ? .null : .date(now), .int(pageID)])
      try discardEvidence(pageID, reason: paused ? "The watch is paused." : "Waiting for a new check.")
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
    try discardNotice(id, channel: "change")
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
    options: WatchOptions? = nil, original: PageRecord? = nil, confirmLinkReset: Bool = false,
    validate: (PageRecord) throws -> Void = { _ in }, at now: Date
  ) throws {
    try transaction {
      let current = try page(pageID)
      if let original, current?.sameEditorFields(original) != true { throw RegionValidationError.conflict }
      guard let p = current else { return }
      try validate(p)
      let addressChanged = p.url != url
      let policy = options ?? p.options
      let reset = p.resetsDefinition(url: url, mode: mode, phrase: phrase, options: policy)
      if reset && (mode == .newLinks || p.mode == .newLinks) && !confirmLinkReset {
        throw StoreError.invalidData("Confirm the change to this watch before resetting its history.")
      }
      if p.options != policy { try saveOptions(policy, pageID: pageID) }
      try run(
        "UPDATE pages SET name=?,url=?,mode=?,phrase=?,interval_seconds=? WHERE id=?",
        [
          .text(name), .text(url.absoluteString), .text(mode.rawValue), .string(phrase),
          .integer(intervalSeconds), .int(pageID),
        ])
      if reset {
        try run("DELETE FROM seen_links WHERE page_id=?", [.int(pageID)])
        if p.keepsAccess(url: url, mode: mode, phrase: phrase, options: policy) {
          try saveObservation(pageID, Observation(retainedLocation: p.accessLocation, auth: p.auth))
        } else {
          pendingCookies[pageID] = []
          try run("DELETE FROM observations WHERE page_id=?", [.int(pageID)])
        }
        try run("DELETE FROM noise WHERE page_id=? AND source='auto'", [.int(pageID)])
        try run(
          "UPDATE pages SET revision=revision+1,automatic_noise_location_key=NULL,explicit_request=0,pending_since=NULL,pending_location_key=NULL,next_check_at=CASE WHEN paused=1 THEN NULL ELSE ? END WHERE id=?",
          [.date(now), .int(pageID)])
        try run("DELETE FROM baselines WHERE page_id=?", [.int(pageID)])
        _ = try closeChange(pageID, at: now, resolution: "reset")
        if addressChanged {
          try discardNotice(pageID, channel: "failure")
          try run("DELETE FROM noise WHERE page_id=?", [.int(pageID)])
          try run(
            "UPDATE pages SET automatic_noise_location_key=NULL,consecutive_failures=0,failure_kind=NULL,failure_detail=NULL,failure_episode_id=NULL,failure_acknowledged=0,failure_notified=0 WHERE id=?",
            [.int(pageID)])
        }
      } else if p.intervalSeconds != intervalSeconds {
        try rescheduleInterval(
          p, seconds: try intervalSeconds ?? value(.defaultIntervalSeconds), at: now)
      }
      _ = try page(pageID)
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
      "UPDATE pages SET next_check_at=CASE WHEN pending_since IS NULL THEN ? ELSE MAX(?,pending_since+?) END,explicit_request=1 WHERE id=? AND paused=0",
      [.date(now), .date(now), .double(CheckEvaluator.confirmationDelay), .int(pageID)])
  }
  public func requestCheckAll(at now: Date) throws {
    try transaction { for p in try pages() { try requestCheck(pageID: p.id, at: now) } }
  }
  /// Commit before allowing any browser to mutate shared cookies.
  public func sessionBoundary(at now: Date) throws {
    try transaction {
      for page in try pages() {
        try discardSessionEvidence(page.id, at: now)
      }
    }
  }
  func discardSessionEvidence(_ id: Int64, at now: Date) throws {
    try invalidateNoise(id, at: now, resetDelivery: true)
    try run("DELETE FROM noise WHERE page_id=? AND source='auto'", [.int(id)])
    try run("UPDATE pages SET automatic_noise_location_key=NULL,explicit_request=0 WHERE id=?", [.int(id)])
  }
  public func requestCheckAfterSignIn(pageID: Int64, at now: Date) throws {
    try transaction {
      try discardEvidence(pageID, resetDelivery: true)
      try run(
        "UPDATE pages SET revision=revision+1,pending_since=NULL,pending_location_key=NULL,next_check_at=? WHERE id=? AND paused=0",
        [.date(now), .int(pageID)])
    }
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
  private func currentCard(_ id: Int64, _ changeID: Int64, _ revision: Int) throws -> PageRecord {
    guard let p = try page(id), let card = p.openChange,
      card.id == changeID, card.revision == revision else {
      throw StoreError.invalidData("The change has been updated or closed. Review the latest page.")
    }
    return p
  }
  public func markSeen(pageID: Int64, changeID: Int64, revision: Int, at now: Date) throws {
    try transaction {
      let p = try currentCard(pageID, changeID, revision)
      guard let card = p.openChange, let capture = card.capture else {
        throw StoreError.invalidData("Invalid open change")
      }
      if p.mode == .newLinks {
        try acceptLinks(capture.linkKeys ?? [], for: p)
      } else {
        try saveBaseline(pageID, capture: capture, at: card.capturedAt ?? card.updatedAt)
      }
      if p.baseline?.locationKey(options: p.options) != capture.locationKey(options: p.options) {
        var state = try observation(pageID)
        resetHistory(&state, pageID: pageID, moved: true)
        try saveObservation(pageID, state)
      }
      if let slot = p.lineRules.delivery, !slot.matches(capture, options: p.options) {
        var state = try observation(pageID)
        state.lineRules?.delivery = nil
        try saveObservation(pageID, state)
      }
      try invalidateCardEvidence(pageID, at: now)
      _ = try closeChange(pageID, at: now, resolution: "seen")
      if p.mode == .newLinks { _ = try page(pageID) }
      try event(pageID, at: now, text: "Marked as seen")
    }
  }
  public func dismissFalseAlert(pageID: Int64, changeID: Int64, revision: Int, at now: Date) throws {
    try transaction {
      let page = try currentCard(pageID, changeID, revision)
      try invalidateCardEvidence(pageID, at: now)
      _ = try closeChange(pageID, at: now, resolution: "dismissed")
      try event(pageID, at: now, text: "False alert dismissed")
      if !page.paused { try requestCheck(pageID: pageID, at: now) }
    }
  }
  public func markAllSeen(at now: Date) throws {
    try transaction {
      for p in try pages() {
        if let card = p.openChange {
          try markSeen(pageID: p.id, changeID: card.id, revision: card.revision, at: now)
        }
      }
    }
  }
  private func invalidateCardEvidence(_ id: Int64, at now: Date) throws {
    try discardEvidence(id)
    try run("""
      UPDATE pages SET revision=revision+1,
        next_check_at=CASE WHEN paused=0 AND pending_since IS NOT NULL THEN ? ELSE next_check_at END,
        pending_since=NULL,pending_location_key=NULL WHERE id=?
      """, [.date(now), .int(id)])
  }
  /// A hidden difference must not be accepted by Seen or mask a later observation.
  /// Restore only this identity's accepted count and keep all other confirmed edits.
  private func restoring(_ value: String, kind: NoiseKind, in capture: Capture,
                         from reference: Capture) -> Capture {
    Comparison.restoring([value], kind: kind, in: capture, from: reference)
  }
  public func ignore(value: String, kind: NoiseKind, pageID: Int64, changeID: Int64,
                     revision: Int, at now: Date) throws {
    try transaction {
      let p = try currentCard(pageID, changeID, revision)
      guard p.mode == .any, let card = p.openChange, let baseline = p.baseline,
        let capture = card.capture, !value.isEmpty, card.difference.keys(kind).contains(value)
      else { throw StoreError.invalidData("This item is unavailable. Review the latest page.") }
      try run(
        "INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,?,?,'user',?) ON CONFLICT(page_id,kind,value) DO UPDATE SET source='user',added_at=excluded.added_at",
        [.int(pageID), .text(kind.rawValue), .text(value), .date(now)])
      var state = try observation(pageID)
      state.learning?.overrides.removeValue(forKey: .init(kind: kind.rawValue, value: value))
      try saveObservation(pageID, state)
      try invalidateCardEvidence(pageID, at: now)
      let reference = Comparison.acceptedReference(baseline, for: capture)
      let projection = restoring(value, kind: kind, in: capture, from: reference)
      try reviseAfterIgnore(pageID, card: card, reference: reference, projection: projection,
        noise: Noise(rows: try noise(pageID: pageID), userOnly: true), at: now)
    }
  }
  public func stopIgnoring(value: String, kind: NoiseKind, pageID: Int64, at now: Date) throws {
    try transaction {
      var state = try observation(pageID)
      var learning = state.learning ?? NoiseLearning()
      let item = NoiseLearning.Item(kind: kind.rawValue, value: value)
      let deleted = try run(
        "DELETE FROM noise WHERE page_id=? AND kind=? AND value=?",
        [.int(pageID), .text(kind.rawValue), .text(value)])
      if deleted > 0 || learning.probation.contains(item) {
        learning.protect(item, at: now)
        state.learning = learning
        try saveObservation(pageID, state)
        // Older cards can still carry the hidden occurrence in their capture.
        if let p = try page(pageID), p.mode == .any, let card = p.openChange,
          !card.difference.mayDisplay(value, kind: kind), let capture = card.capture,
          let baseline = p.baseline {
          let reference = Comparison.acceptedReference(baseline, for: capture)
          let projection = restoring(value, kind: kind, in: capture, from: reference)
          if projection != capture {
            try run("UPDATE changes SET capture=? WHERE id=?",
              [.text(try StoreJSON.encode(projection)), .int(card.id)])
          }
        }
        try invalidateNoise(pageID, at: now)
      }
    }
  }
  private func reviseAfterIgnore(_ pageID: Int64, card: OpenChange, reference: Capture,
                                 projection: Capture, noise: Noise, at now: Date) throws {
    let difference = Comparison.difference(from: reference, to: projection, noise: noise)
    if difference.isEmpty {
      _ = try closeChange(pageID, at: now, resolution: "ignored")
    } else if difference != card.difference {
      try discardNotice(pageID, channel: "change")
      try run("UPDATE changes SET revision=revision+1,difference=?,capture=? WHERE id=?",
        [.text(try StoreJSON.encode(difference)), .text(try StoreJSON.encode(projection)), .int(card.id)])
    }
  }

  public func ignoreSimilar(pageID: Int64, expectedRevision: Int, source: LineRuleSource,
                            template: LineTemplate, preview: LineRulePreview, at now: Date) throws {
    try transaction {
      let stale = StoreError.invalidData("This preview changed. Review the latest page.")
      let current: PageRecord
      switch source {
      case .card(_, let id, let revision): current = try currentCard(pageID, id, revision)
      case .exact:
        guard let record = try page(pageID) else { throw stale }
        current = record
      }
      let noise = try noise(pageID: pageID)
      guard current.revision == expectedRevision,
            try LineRulePreview(page: current, noise: noise, source: source, template: template) == preview
      else { throw stale }
      var state = try observation(pageID)
      var rules = current.lineRules
      rules.manual.append(LineRule(id: UUID(), landing: preview.landing, source: source, template: template))
      state.lineRules = rules
      try saveObservation(pageID, state)
      if let card = current.openChange, let capture = card.capture, let base = current.baseline {
        let reference = Comparison.acceptedReference(base, for: capture)
        let keys = Comparison.manualKeys(&rules, captures: [reference, capture], options: current.options)
        if !keys.isDisjoint(with: card.difference.keys(.text)) {
          let projection = Comparison.restoring(keys, kind: .text, in: capture, from: reference)
          let excluded = Noise(rows: noise, userOnly: true).union(Noise(text: keys))
          try reviseAfterIgnore(pageID, card: card, reference: reference, projection: projection,
                                noise: excluded, at: now)
        }
      }
      try invalidateNoise(pageID, at: now)
    }
  }

  public func stopIgnoringSimilar(pageID: Int64, expectedRevision: Int, ruleID: UUID, at now: Date) throws {
    try transaction {
      var state = try observation(pageID)
      guard let current = try page(pageID), current.revision == expectedRevision,
            let index = state.lineRules?.manual.firstIndex(where: { $0.id == ruleID })
      else { throw StoreError.invalidData("The rule changed. Review the latest page.") }
      if state.lineRules?.manual.remove(at: index).template.field == .delivery {
        state.lineRules?.stopDelivery()
      }
      try saveObservation(pageID, state)
      try invalidateNoise(pageID, at: now)
    }
  }

  public func setDeliveryLearning(_ allowed: Bool, pageID: Int64, expectedRevision: Int, at now: Date) throws {
    try transaction {
      guard let page = try page(pageID), page.revision == expectedRevision else {
        throw StoreError.invalidData("The watch changed. Review the latest page.")
      }
      var state = try observation(pageID)
      var rules = page.lineRules
      if allowed {
        rules.deliveryStopped = nil
        rules.delivery = nil
        if let learning = state.learning {
          state.learning?.overrides = learning.overrides.filter { !NoiseLearning.delivery($0.key) }
        }
      } else { rules.stopDelivery() }
      state.lineRules = rules
      try saveObservation(pageID, state)
      try invalidateNoise(pageID, at: now)
    }
  }

  public func clearAutoNoise(pageID: Int64, at now: Date) throws {
    try transaction {
      try run("DELETE FROM noise WHERE page_id=? AND source='auto'", [.int(pageID)])
      var state = try observation(pageID)
      if state.lineRules == nil { state.lineRules = LineRuleState() }
      state.lineRules?.stopDelivery()
      try saveObservation(pageID, state)
      try invalidateNoise(pageID, at: now)
    }
  }
  func invalidateNoise(_ pageID: Int64, at now: Date, resetDelivery: Bool = false) throws {
    try discardEvidence(pageID, resetDelivery: resetDelivery)
    try run(
      "UPDATE pages SET revision=revision+1,pending_since=NULL,pending_location_key=NULL,next_check_at=CASE WHEN paused=1 THEN NULL ELSE ? END WHERE id=?",
      [.date(now), .int(pageID)])
  }
  public func resetBaseline(pageID: Int64, confirmedLinkRevision: Int? = nil, at now: Date) throws {
    try transaction {
      guard let page = try page(pageID) else { return }
      if page.mode == .newLinks || confirmedLinkRevision != nil {
        guard confirmedLinkRevision == page.revision else {
          throw StoreError.invalidData("Review the current watch and confirm clearing its link history.")
        }
      }
      try invalidateNoise(pageID, at: now)
      var state = try observation(pageID)
      state.learning = nil
      state.retainedLocation = nil
      state.linkInventory = nil
      try run("DELETE FROM seen_links WHERE page_id=?", [.int(pageID)])
      state.auth = nil
      pendingCookies[pageID] = []
      state.lineRules?.delivery = nil
      try saveObservation(pageID, state)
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
        try discardNotice(pageID, channel: "failure")
        try event(pageID, at: now, text: "Acknowledged")
      }
    }
  }
}
