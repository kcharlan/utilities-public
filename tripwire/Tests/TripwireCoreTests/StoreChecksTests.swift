import Foundation
import Testing
import TripwireTestSupport

@testable import TripwireCore

@Test func linkHistoryAndCardsRemainIndependentAcrossChecksAndActions() throws {
  try withScratchDirectory { home in
    let db = TripwirePaths(home: home).database
    var store = try Store.open(db, mode: .readWrite)
    var now = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://fixture.invalid/feed"))
    let initial = try store.addPage(name: "Synthetic", url: url, mode: .newLinks, phrase: nil,
      intervalSeconds: nil, options: syntheticLinkOptions(), at: now)
    let id = initial.id
    func current() throws -> PageRecord { try #require(try store.page(id)) }
    @discardableResult func visit(_ ids: [Int], failure: LoadResult? = nil) throws -> PageRecord {
      let prior = try current()
      var snapshot = prior.snapshot(noise: .init(), userNoise: .init())
      snapshot.seenLinks = try store.seenLinks(pageID: id, among: syntheticLinks(ids))
      let sample = try failure ?? .loaded(syntheticLinkCapture(ids, prior.options))
      now.addTimeInterval(60)
      let decision = CheckEvaluator.evaluate(snapshot, first: sample, second: sample, beganAt: now, failuresBeforeAlert: 2)
      now.addTimeInterval(2)
      return try #require(try store.apply(decision, to: id, expectedRevision: prior.revision, at: now))
    }
    let seed = try visit([1, 2])
    #expect(seed.baseline?.linkKeys == syntheticLinks([1, 2]) && seed.openChange == nil)
    #expect(seed.linkInventory?.capturedAt == now && seed.pendingLinks.isEmpty)
    let pending = try visit([3])
    try store.requestCheck(pageID: id, at: now)
    #expect(try current().nextCheckAt == now.addingTimeInterval(60))
    store = try Store.open(db, mode: .readWriteExisting)
    #expect(try current().confirmation == pending.confirmation)
    let opened = try visit([3, 4])
    let first = try #require(opened.openChange)
    #expect(first.capture?.linkKeys == syntheticLinks([3]) && opened.pendingLinks == syntheticLinks([4]))
    store = try Store.open(db, mode: .readWriteExisting)
    #expect(try current() == opened)
    let updated = try visit([4, 5])
    let second = try #require(updated.openChange)
    #expect(second.difference.addedLinks == syntheticLinks([3, 4]) && updated.pendingLinks == syntheticLinks([5]))
    #expect(second.id == first.id && second.revision == first.revision + 1)
    #expect(throws: StoreError.self) { try store.markSeen(pageID: id, changeID: first.id, revision: first.revision, at: now) }
    for _ in 1...2 {
      let failed = try visit([], failure: .failed(.timeout))
      #expect(failed.linkInventory == updated.linkInventory && failed.pendingLinks.isEmpty && failed.openChange == second)
    }
    #expect(try store.noticeHead(id, channel: "failure")?.kind == .failure)
    let recovered = try visit([5])
    #expect(recovered.openChange == second && recovered.pendingSince == now)
    #expect(try store.noticeHead(id, channel: "failure")?.kind == .recovery)
    let denied = Capture.make(status: 401, finalURL: url.absoluteString, rawText: "", rawImages: [])
    let blocked = try visit([], failure: .loaded(denied))
    #expect(blocked.auth.episode != nil && blocked.pendingLinks.isEmpty && blocked.linkInventory == recovered.linkInventory)
    try store.requestCheckAfterSignIn(pageID: id, at: now)
    try visit([5])
    try store.sessionBoundary(at: now)
    #expect(try current().pendingLinks.isEmpty)
    try visit([5])
    try store.setPaused(true, pageID: id, at: now)
    try store.setPaused(false, pageID: id, at: now)
    #expect(try current().pendingLinks.isEmpty)
    let latest = try visit([5])
    try store.exec("CREATE TRIGGER reject_close BEFORE UPDATE ON changes BEGIN SELECT RAISE(ABORT,'synthetic'); END")
    #expect(throws: StoreError.self) { try store.markAllSeen(at: now) }
    #expect(try current() == latest)
    try store.exec("DROP TRIGGER reject_close")
    try store.markAllSeen(at: now)
    #expect(try store.seenLinks(pageID: id, among: syntheticLinks([1, 2, 3, 4, 5])) == Set(syntheticLinks([1, 2, 3, 4])))
    #expect(try current().linkInventory == latest.linkInventory)
    #expect(try visit([3]).pendingLinks.isEmpty)
    #expect(try visit([5]).pendingLinks == syntheticLinks([5]))
    let again = try #require(try visit([5]).openChange)
    try store.dismissFalseAlert(pageID: id, changeID: again.id, revision: again.revision, at: now)
    #expect(try visit([5]).pendingLinks == syntheticLinks([5]))
    let reopened = try visit([5])
    #expect(reopened.openChange != nil)
    #expect(throws: StoreError.self) { try store.resetBaseline(pageID: id, at: now) }
    #expect(throws: StoreError.self) { try store.resetBaseline(pageID: id, confirmedLinkRevision: latest.revision, at: now) }
    try store.resetBaseline(pageID: id, confirmedLinkRevision: reopened.revision, at: now)
    let reset = try current()
    #expect(reset.baseline == nil && reset.openChange == nil && reset.linkInventory == nil)
    #expect(try store.seenLinks(pageID: id, among: syntheticLinks([1, 2, 3, 4, 5])).isEmpty)
    try visit([1])
    try store.deletePage(pageID: id)
    #expect(try store.seenLinks(pageID: id, among: syntheticLinks([1])).isEmpty)
  }
}

@Test(arguments: ["missing", "retimed", "prestamped"])
func invalidLinkCandidateTransitionRollsBack(_ corruption: String) throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    var now = Date(timeIntervalSince1970: 1000)
    var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://fixture.invalid/feed")),
      mode: .newLinks, phrase: nil, intervalSeconds: nil, options: syntheticLinkOptions(), at: now)
    func check(_ ids: [Int]) throws -> CheckDecision {
      let capture = try syntheticLinkCapture(ids, page.options)
      return CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
        first: .loaded(capture), second: .loaded(capture), beganAt: now, failuresBeforeAlert: 2)
    }
    func apply(_ decision: CheckDecision) throws -> PageRecord? {
      try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now)
    }
    page = try #require(try apply(check([1])))
    now.addTimeInterval(1)
    if corruption == "retimed" {
      page = try #require(try apply(check([2])))
      now.addTimeInterval(10)
    }
    var decision = try check([1, 2])
    try #require(decision.confirmation.candidates.count == 1)
    if corruption == "missing" {
      decision.outcome = .unchanged(rebaseline: nil)
      decision.confirmation = .init()
    } else {
      decision.confirmation.candidates[0].since = now
    }
    let events = try store.events(pageID: page.id)
    #expect(throws: StoreError.self) { try apply(decision) }
    #expect(try store.page(page.id) == page)
    #expect(try store.events(pageID: page.id) == events)
    #expect(try store.noticeHeads().isEmpty)
  }
}

@Test func inconsistentLinkEvidenceCannotBeReadOrCommitted() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let url = try #require(URL(string: "https://fixture.invalid/feed"))
    let options = try syntheticLinkOptions()
    var now = Date(timeIntervalSince1970: 1000)
    #expect(throws: StoreError.self) {
      try store.addPage(name: "Synthetic", url: url, mode: .newLinks, phrase: "wrong", intervalSeconds: nil, options: options, at: now)
    }
    var page = try store.addPage(name: "Synthetic", url: url, mode: .newLinks, phrase: nil,
      intervalSeconds: nil, options: options, at: now)
    let id = page.id
    for ids in [[1], [2], [2, 3]] {
      let capture = try syntheticLinkCapture(ids, options)
      now.addTimeInterval(61)
      var decision = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
        first: .loaded(capture), second: .loaded(capture), beganAt: now, failuresBeforeAlert: 2)
      if ids == [2] {
        let good = decision
        decision.linkInventory = syntheticLinks([2, 2])
        #expect(throws: StoreError.self) { try store.apply(decision, to: id, expectedRevision: page.revision, at: now) }
        #expect(try store.page(id) == page)
        decision = good
      }
      page = try #require(try store.apply(decision, to: id, expectedRevision: page.revision, at: now))
    }
    var mismatch = Difference()
    mismatch.addedLinks = syntheticLinks([4])
    for sql in ["DELETE FROM seen_links", "UPDATE changes SET difference='\(try StoreJSON.encode(mismatch))'",
                "INSERT INTO seen_links VALUES(\(id),'https://fixture.invalid/entry/2')",
                "INSERT INTO seen_links VALUES(\(id),'https://fixture.invalid/entry/3')",
                "UPDATE pages SET phrase='invalid'"] {
      try store.exec("SAVEPOINT synthetic")
      try store.exec(sql)
      #expect(throws: StoreError.self) { try store.page(id) }
      try store.exec("ROLLBACK TO synthetic; RELEASE synthetic")
    }
  }
}

@Test(arguments: [true, false])
func dismissalIsAtomicAndKeepsAcceptedContent(paused: Bool) throws {
  try withScratchDirectory { home in
    let db = TripwirePaths(home: home).database
    var store = try Store.open(db, mode: .readWrite)
    var now = Date(timeIntervalSince1970: 1000)
    var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let id = page.id
    func visit(_ text: String) throws {
      now.addTimeInterval(61)
      let load = LoadResult.loaded(.make(status: 200, finalURL: page.url.absoluteString, rawText: text, rawImages: []))
      let check = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
        first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
      page = try #require(try store.apply(check, to: id, expectedRevision: page.revision, at: now))
    }
    try visit("Accepted")
    let line = "Synthetic Heading Alpha"
    try visit(line + "\nChanged")
    try visit(line + "\nChanged")
    let old = try #require(page.openChange)
    let source = LineRuleSource.card(key: line, id: old.id, revision: old.revision)
    let template = try #require(LineTemplate.words(line, range: 2...2))
    let preview = try LineRulePreview(page: page, noise: [], source: source, template: template)
    try store.ignoreSimilar(pageID: id, expectedRevision: page.revision, source: source,
      template: template, preview: preview, at: now)
    page = try #require(try store.page(id))
    try visit("Changed\nPending")
    #expect(page.pendingSince != nil)
    if paused { try store.setPaused(true, pageID: id, at: now) }
    try store.run("INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,'text','Ignored','user',?)",
      [.int(id), .date(now)])
    let before = try #require(try store.page(id))
    let card = try #require(before.openChange)
    let heads = try store.noticeHeads()
    let events = try store.events(pageID: id)
    let ignores = try store.noise(pageID: id)
    func baselineBytes() throws -> [String] {
      try store.query("SELECT hex(capture) FROM baselines WHERE page_id=?", [.int(id)]) { $0.text(0) }
    }
    let bytes = try baselineBytes()
    func dismiss(_ revision: Int) throws {
      try store.dismissFalseAlert(pageID: id, changeID: card.id, revision: revision, at: now)
    }
    #expect(old.id == card.id && old.revision != card.revision)
    #expect(throws: StoreError.self) { try dismiss(old.revision) }
    try store.exec("""
      CREATE TRIGGER reject_event BEFORE INSERT ON events
      BEGIN SELECT RAISE(ABORT, 'synthetic event failure'); END
      """)
    #expect(throws: StoreError.self) { try dismiss(card.revision) }
    #expect(try store.page(id) == before)
    #expect(try store.noticeHeads() == heads)
    #expect(try store.events(pageID: id) == events)
    try store.exec("DROP TRIGGER reject_event")
    try dismiss(card.revision)
    #expect(throws: StoreError.self) { try dismiss(card.revision) }
    store = try Store.open(db, mode: .readWriteExisting)
    let after = try #require(try store.page(id))
    #expect(after.openChange == nil && after.revision == before.revision + 1)
    #expect(after.pendingSince == nil && after.confirmation == ConfirmationState())
    #expect(try baselineBytes() == bytes)
    #expect(after.baselineAt == before.baselineAt)
    #expect(after.lineRules.manual.count == 1 && after.lineRules.manual == before.lineRules.manual)
    #expect(try store.noise(pageID: id) == ignores)
    #expect(try store.noticeHeads().isEmpty)
    #expect(try store.events(pageID: id).filter { $0.text == "False alert dismissed" }.count == 1)
    #expect(try store.query("SELECT resolution FROM changes WHERE id=?", [.int(card.id)]) { $0.text(0) } == ["dismissed"])
    #expect(after.nextCheckAt == (paused ? nil : now))
    if paused {
      now.addTimeInterval(10)
      try store.setPaused(false, pageID: id, at: now)
      #expect(try store.page(id)?.nextCheckAt == now)
    }
  }
}

@Test(arguments: [true, false])
func scrollingAndActiveRegionChangesResetTheSameState(paused: Bool) throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let url = try #require(URL(string: "https://example.invalid"))
    var now = Date(timeIntervalSince1970: 1000)
    let control = try store.addPage(name: "Control", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let rules = RegionRules(watch: "main")
    let initial = regionOptions(rules)
    for mode in Scrolling.allCases {
      let changed = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [], requiredText: nil,
        regions: mode == .fullPage ? .init(watch: "section") : rules, scrolling: mode))
      var page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil,
        intervalSeconds: nil, options: initial, at: now)
      let id = page.id
      let key = try #require(CookieIdentity(name: "synthetic", domain: "example.invalid", path: "/",
        secure: true, httpOnly: true, expires: nil, at: now, url: url))
      for text in ["Accepted", "Changed", "Changed", "Pending"] {
        now.addTimeInterval(61)
        var sample = Capture.make(status: 200, finalURL: url.absoluteString, rawText: text, rawImages: [])
        sample.auth = AuthEvidence(form: false, control: .member)
        let decision = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
          first: .loaded(sample), second: .loaded(sample), beganAt: now, failuresBeforeAlert: 3)
        page = try #require(try store.apply(decision, to: id, expectedRevision: page.revision, at: now, memberCookies: [key]))
      }
      #expect(page.pendingSince != nil && page.confirmation != .init())
      if paused { try store.setPaused(true, pageID: id, at: now) }
      for source in ["auto", "user"] {
        try store.run("INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,'text',?,?,?)",
          [.int(id), .text("Synthetic " + source), .text(source), .date(now)])
      }
      try store.run("UPDATE pages SET consecutive_failures=1,failure_detail='Synthetic failure',failure_episode_id=? WHERE id=?",
        [.text(UUID().uuidString), .int(id)])
      var state = try store.observation(id)
      state.learning = NoiseLearning(overrides: [.init(kind: "text", value: "Synthetic protection"): now])
      state.lineRules = .init()
      state.lineRules?.stopDelivery()
      try store.saveObservation(id, state)
      let before = try #require(try store.page(id))
      #expect(before.baseline != nil && before.openChange != nil && before.auth.learned == .member)
      #expect(before.failureEpisodeID != nil && before.lineRules.deliveryStopped == true)
      now.addTimeInterval(12)
      func edit(_ options: WatchOptions) throws {
        try store.updatePage(pageID: id, name: before.name, url: url, mode: .any,
          phrase: nil, intervalSeconds: nil, options: options, at: now)
      }
      try edit(initial)
      #expect(try store.page(id) == before)
      #expect(try store.noise(pageID: id).count == 2)
      try edit(changed)
      let after = try #require(try store.page(id))
      #expect(after.revision == before.revision + 1 && after.options == changed)
      #expect(after.lineRules == .init() && after.confirmation == .init() && after.pendingSince == nil)
      #expect(after.openChange == nil && after.baseline == nil && after.automaticNoiseLocationKey == nil)
      #expect(after.nextCheckAt == (paused ? nil : now) && after.paused == paused)
      #expect(after.failureEpisodeID == before.failureEpisodeID && after.consecutiveFailures == 1)
      #expect(after.failureDetail == "Synthetic failure")
      #expect(after.auth == before.auth && after.retainedLocation == before.accessLocation)
      #expect(store.cookieCandidates[id] == [key])
      #expect(try store.observation(id).learning == nil)
      #expect(try store.noise(pageID: id).map(\.value) == ["Synthetic user"])
      #expect(try store.page(control.id) == control)
    }
  }
}

@Test(arguments: [true, false])
func similarLinesRestoreAcceptedCopiesAndRequireNewProof(seen: Bool) throws {
  try withScratchDirectory { home in
    let path = TripwirePaths(home: home).database
    var store = try Store.open(path, mode: .readWrite)
    var now = Date(timeIntervalSince1970: 1000)
    var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let old = "Synthetic Heading Alpha", new = "Synthetic Heading Beta"
    func visit(_ text: String) throws {
      now.addTimeInterval(61)
      let load = LoadResult.loaded(.make(status: 200, finalURL: page.url.absoluteString, rawText: text, rawImages: []))
      let check = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
        first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
      page = try #require(try store.apply(check, to: page.id, expectedRevision: page.revision, at: now))
    }
    try visit([old, old, "Item"].joined(separator: "\n"))
    let replacement = new + "\nItem\nItem"
    try visit(replacement)
    try visit(replacement)
    let card = try #require(page.openChange)
    let source = LineRuleSource.card(key: new, id: card.id, revision: card.revision)
    let template = try #require(LineTemplate.words(new, range: 2...2))
    let preview = try LineRulePreview(page: page, noise: [], source: source, template: template)
    #expect(preview.baselineMatches == [old, old] && preview.cardMatches == [new])
    func apply() throws {
      try store.ignoreSimilar(pageID: page.id, expectedRevision: page.revision,
        source: source, template: template, preview: preview, at: now)
    }
    try store.run("UPDATE pages SET name='Renamed' WHERE id=?", [.int(page.id)])
    #expect(throws: StoreError.self) { try apply() }
    try store.run("UPDATE pages SET name='Synthetic' WHERE id=?", [.int(page.id)])
    try apply()
    store = try Store.open(path, mode: .readWrite)
    page = try #require(try store.page(page.id))
    #expect(throws: StoreError.self) { try apply() }
    let edited = try #require(page.openChange)
    #expect(edited.id == card.id && edited.revision == card.revision + 1)
    #expect(edited.difference.addedLines == ["Item"] && edited.difference.removedLines.isEmpty)
    #expect(edited.capture?.textLines.filter { $0 == old }.count == 2)
    #expect(throws: StoreError.self) {
      try store.markSeen(pageID: page.id, changeID: card.id, revision: card.revision, at: now)
    }
    if seen {
      try store.markSeen(pageID: page.id, changeID: edited.id, revision: edited.revision, at: now)
      page = try #require(try store.page(page.id))
      #expect(page.baseline?.textLines.filter { $0 == old }.count == 2)
    }
    let third = "Synthetic Heading Gamma\nItem\nItem\nItem"
    try visit(third)
    #expect(page.pendingSince != nil)
    try visit(third)
    #expect(page.openChange?.difference.addedLines == Array(repeating: "Item", count: seen ? 1 : 2))
    #expect(page.openChange?.difference.removedLines.isEmpty == true)
    let rule = try #require(page.lineRules.manual.first)
    #expect(rule.lastMatched == now)
    try store.stopIgnoringSimilar(pageID: page.id, expectedRevision: page.revision, ruleID: rule.id, at: now)
    page = try #require(try store.page(page.id))
    let before = page.openChange
    try visit(third)
    #expect(page.openChange == before && page.pendingSince != nil)
    try visit(third)
    #expect(page.openChange?.difference.removedLines == [old, old])
  }
}


@Test func similarLinesFromExactAreAtomicPausedAndBackwardsCompatible() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let key = "Synthetic Heading Alpha Beta"
    var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let base = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: key, rawImages: [])
    try store.saveBaseline(page.id, capture: base, at: now)
    try store.run("INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,'text',?,'user',?)",
      [.int(page.id), .text(key), .date(now)])
    try store.setPaused(true, pageID: page.id, at: now)
    page = try #require(try store.page(page.id))
    let source = LineRuleSource.exact(key: key, source: .user, addedAt: now)
    let noise = try store.noise(pageID: page.id)
    func preview(_ range: ClosedRange<Int>) throws -> LineRulePreview {
      try LineRulePreview(page: page, noise: noise, source: source, template: #require(LineTemplate.words(key, range: range)))
    }
    func apply(_ token: LineRulePreview) throws {
      try store.ignoreSimilar(pageID: page.id, expectedRevision: page.revision,
        source: source, template: token.template, preview: token, at: now)
    }
    let first = try preview(3...3)
    #expect(first.ignoredMatches == noise && first.cardMatches.isEmpty)
    try store.run("CREATE TRIGGER fail_rule BEFORE UPDATE ON pages BEGIN SELECT RAISE(ABORT,'synthetic'); END")
    #expect(throws: StoreError.self) { try apply(first) }
    #expect(try store.page(page.id) == page)
    try store.run("DROP TRIGGER fail_rule")
    try apply(first)
    page = try #require(try store.page(page.id))
    #expect(page.nextCheckAt == nil && page.lineRules.manual.count == 1)
    #expect(throws: StoreError.self) { try preview(3...3) }
    let next = try preview(2...3)
    #expect(next.overlaps == page.lineRules.manual)
    try apply(next)
    #expect(try store.noise(pageID: page.id) == noise)
    var state = try store.observation(page.id)
    state.lineRules?.manual.append(try #require(page.lineRules.manual.first))
    try store.saveObservation(page.id, state)
    #expect(throws: StoreError.self) { try store.page(page.id) }
    state.lineRules = nil
    try store.saveObservation(page.id, state)
    #expect(try store.page(page.id)?.lineRules.manual.isEmpty == true)
  }
}

@Test func similarLinePreviewRejectsChangedEpisodeAndPreservesUnrelatedNotices() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let key = "Synthetic Heading Alpha"
    let base = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: key, rawImages: [])
    try store.saveBaseline(page.id, capture: base, at: now)
    try store.run("INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,'text',?,'user',?)",
                  [.int(page.id), .text(key), .date(now)])
    let noise = try store.noise(pageID: page.id)
    let source = LineRuleSource.exact(key: key, source: .user, addedAt: now)
    let template = try #require(LineTemplate.words(key, range: 2...2))
    func edit(_ token: LineRulePreview) throws {
      try store.ignoreSimilar(pageID: page.id, expectedRevision: page.revision, source: source,
        template: template, preview: token, at: now)
    }
    func commit(_ outcome: CheckOutcome, alert: Bool = false) throws -> PageRecord {
      try #require(try store.apply(.init(outcome: outcome, observedLandingKey: base.locationKey,
        newNoise: .init(), postFailureAlert: alert, postRecoveryNotice: false), to: page.id,
        expectedRevision: page.revision, at: now))
    }
    let one = Capture.make(status: 200, finalURL: base.finalURL, rawText: key + "\nItem", rawImages: [])
    let two = Capture.make(status: 200, finalURL: base.finalURL, rawText: key + "\nItem\nItem", rawImages: [])
    let first = try commit(.changed(one, Comparison.difference(from: base, to: one, noise: .init())))
    let stale = try LineRulePreview(page: first, noise: noise, source: source, template: template)
    let second = try commit(.changeUpdated(two, Comparison.difference(from: base, to: two, noise: .init())))
    #expect(first.openChange?.id == second.openChange?.id)
    #expect(throws: StoreError.self) { try edit(stale) }
    var invalid = second
    invalid.openChange?.capture = nil
    #expect(LineRulePreview.unavailable(invalid, key: key) != nil)
    invalid.openChange?.capture = .make(status: 200, finalURL: base.finalURL + "/other", rawText: key, rawImages: [])
    #expect(LineRulePreview.unavailable(invalid, key: key) != nil)
    let failed = try commit(.failed(kind: .timeout, detail: ""), alert: true)
    let notices = try store.noticeHeads()
    #expect(notices.count == 2)
    let token = try LineRulePreview(page: failed, noise: noise, source: source, template: template)
    try store.run("UPDATE noise SET added_at=added_at+1 WHERE page_id=?", [.int(page.id)])
    #expect(throws: StoreError.self) { try edit(token) }
    try store.run("UPDATE noise SET added_at=added_at-1 WHERE page_id=?", [.int(page.id)])
    try edit(token)
    let edited = try #require(try store.page(page.id))
    #expect(edited.failureEpisodeID == failed.failureEpisodeID && edited.openChange == second.openChange)
    #expect(try store.noticeHeads() == notices)
    #expect(edited.nextCheckAt == now)
    var full = edited
    full.lineRules.manual = Array(repeating: try #require(edited.lineRules.manual.first), count: 32)
    #expect(LineRulePreview.unavailable(full, key: key)?.contains("32") == true)
  }
}

@Test func pageSchedulingAndRevision() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    #expect(page.nextCheckAt == now)
    try store.setPaused(true, pageID: page.id, at: now)
    let paused = try #require(try store.page(page.id))
    #expect(paused.paused && paused.nextCheckAt == nil && paused.revision == 1)
    #expect(
      try store.apply(
        CheckDecision(
          outcome: .pending, observedLandingKey: "key", newNoise: Noise(), postFailureAlert: false,
          postRecoveryNotice: false), to: page.id, expectedRevision: 0, at: now) == nil)
  }
}
@Test func ignoringUsesNoiseForCaptureLanding() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    let base = Capture.make(
      status: 200, finalURL: "https://example.invalid", rawText: "old", rawImages: [])
    let current = Capture.make(
      status: 200, finalURL: "https://example.invalid", rawText: "new", rawImages: [])
    _ = try store.apply(
      CheckDecision(
        outcome: .baselineCaptured(base), observedLandingKey: base.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    let d = Comparison.difference(from: base, to: current, noise: Noise())
    _ = try store.apply(
      CheckDecision(
        outcome: .changed(current, d), observedLandingKey: current.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    try store.ignore(value: "new", kind: .text, pageID: page.id, changeID: #require(try store.page(page.id)?.openChange?.id), revision: 0, at: now)
    #expect(try store.page(page.id)?.openChange?.difference.addedLines.isEmpty == true)
    #expect(try store.noise(pageID: page.id).first?.source == .user)
  }
}
@Test func refusalLandingRetainsUserNoiseAndClearsOldAutomaticNoise() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    let redirected = Capture.make(
      status: 403, finalURL: "https://example.invalid/redirect", rawText: "", rawImages: [])
    let entered = Capture.make(
      status: 403, finalURL: "https://example.invalid", rawText: "", rawImages: [])
    _ = try store.apply(
      CheckDecision(
        outcome: .baselineCaptured(redirected), observedLandingKey: redirected.locationKey,
        newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: false), to: page.id,
      expectedRevision: 0, at: now)
    try store.run(
      "INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?, 'text', 'auto synthetic', 'auto', ?), (?, 'text', 'user synthetic', 'user', ?)",
      [.int(page.id), .date(now), .int(page.id), .date(now)])
    _ = try store.apply(
      CheckDecision(
        outcome: .refusalContinues(entered), observedLandingKey: entered.locationKey,
        newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: false), to: page.id,
      expectedRevision: 0, at: now)
    #expect(try store.page(page.id)?.automaticNoiseLocationKey == entered.locationKey)
    #expect(try store.page(page.id)?.baseline == entered)
    #expect(try store.noise(pageID: page.id).map(\.value) == ["user synthetic"])
    let recovery = Capture.make(
      status: 200, finalURL: "https://example.invalid", rawText: "readable", rawImages: [])
    let p = try #require(try store.page(page.id))
    let result = CheckEvaluator.evaluate(
      p.snapshot(
        noise: Noise(text: ["user synthetic"]), userNoise: Noise(text: ["user synthetic"])),
      first: .loaded(recovery), second: .loaded(recovery), beganAt: now, failuresBeforeAlert: 3)
    #expect(result.outcome == .pending)
  }
}
@Test func schedulerDoesNotDecodeUnrelatedPages() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    let due = try store.addPage(
      name: "Due", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let later = try store.addPage(
      name: "Later", url: url, mode: .any, phrase: nil, intervalSeconds: nil,
      at: now.addingTimeInterval(100))
    try store.run(
      "INSERT INTO baselines(page_id,captured_at,capture) VALUES(?,?,?)",
      [.int(later.id), .date(now), .text("invalid JSON")])
    #expect(try store.nextDuePage(at: now)?.id == due.id)
    #expect(try store.nextCheckDate() == now)
    #expect(try store.nextCheckDate(excluding: [due.id]) == now.addingTimeInterval(100))
  }
}
@Test func editingResetAndManualConfirmationSchedule() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    let other = try #require(URL(string: "https://example.invalid/new"))
    let page = try store.addPage(
      name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: 3600, at: now)
    _ = try store.apply(
      CheckDecision(
        outcome: .pending, observedLandingKey: "landing", newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    try store.requestCheck(pageID: page.id, at: now.addingTimeInterval(10))
    #expect(try store.page(page.id)?.nextCheckAt == now.addingTimeInterval(60))
    try store.updatePage(
      pageID: page.id, name: "Edited", url: other, mode: .any, phrase: nil, intervalSeconds: 7200,
      at: now.addingTimeInterval(10))
    let edited = try #require(try store.page(page.id))
    #expect(edited.nextCheckAt == now.addingTimeInterval(10))
    #expect(edited.revision == 1 && edited.pendingSince == nil)
    try store.setPaused(true, pageID: page.id, at: now)
    try store.resetBaseline(pageID: page.id, at: now)
    #expect(try store.page(page.id)?.nextCheckAt == nil)
    #expect(try store.page(page.id)?.revision == 3)
  }
}
@Test func seenPromotesOnlyConfirmedCaptureAndCascadeDeletes() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    func c(_ text: String) -> Capture {
      Capture.make(status: 200, finalURL: "https://example.invalid", rawText: text, rawImages: [])
    }
    let base = c("old")
    let first = c("first")
    let latest = c("latest")
    _ = try store.apply(
      CheckDecision(
        outcome: .baselineCaptured(base), observedLandingKey: base.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    let d = Comparison.difference(from: base, to: first, noise: Noise())
    _ = try store.apply(
      CheckDecision(
        outcome: .changed(first, d), observedLandingKey: first.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    _ = try store.apply(
      CheckDecision(
        outcome: .stillChanged(latest), observedLandingKey: latest.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now.addingTimeInterval(5))
    try store.markSeen(pageID: page.id, changeID: #require(try store.page(page.id)?.openChange?.id), revision: 0, at: now.addingTimeInterval(6))
    #expect(try store.page(page.id)?.baseline == first)
    #expect(try store.page(page.id)?.baselineAt == now)
    #expect(try store.page(page.id)?.openChange == nil)
    try store.deletePage(pageID: page.id)
    #expect(try store.events(pageID: page.id).isEmpty)
    #expect(try store.query("SELECT COUNT(*) FROM baselines") { $0.int(0) }.first == 0)
  }
}
@Test func noiseEditsRejectStaleResultsAndPreserveCard() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    func c(_ text: String) -> Capture {
      Capture.make(status: 200, finalURL: "https://example.invalid", rawText: text, rawImages: [])
    }
    let base = c("base")
    let changed = c("changed")
    _ = try store.apply(
      CheckDecision(
        outcome: .baselineCaptured(base), observedLandingKey: base.locationKey,
        newNoise: Noise(text: ["rotation"]), postFailureAlert: false, postRecoveryNotice: false),
      to: page.id, expectedRevision: 0, at: now)
    let d = Comparison.difference(from: base, to: changed, noise: Noise())
    _ = try store.apply(
      CheckDecision(
        outcome: .changed(changed, d), observedLandingKey: changed.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    try store.clearAutoNoise(pageID: page.id, at: now.addingTimeInterval(1))
    #expect(try store.page(page.id)?.openChange != nil)
    #expect(
      try store.apply(
        CheckDecision(
          outcome: .reverted, observedLandingKey: changed.locationKey, newNoise: Noise(),
          postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
        at: now) == nil)
    #expect(try store.page(page.id)?.openChange != nil)
  }
}
@Test func firstFailureAndRecoveryAreRecorded() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    let failed = CheckDecision(
      outcome: .failed(kind: .timeout, detail: ""), observedLandingKey: nil, newNoise: Noise(),
      postFailureAlert: false, postRecoveryNotice: false)
    let result = try #require(try store.apply(failed, to: page.id, expectedRevision: 0, at: now))
    #expect(
      result.consecutiveFailures == 1 && result.failureKind == .timeout
        && result.failureEpisodeID != nil)
    #expect(result.status == .couldntCheck)
    #expect(try store.events(pageID: page.id).first?.text == "Couldn't check: timed out")
    try store.acknowledgeFailure(pageID: page.id, at: now)
    let baseline = Capture.make(
      status: 200, finalURL: "https://example.invalid", rawText: "ok", rawImages: [])
    let success = CheckDecision(
      outcome: .baselineCaptured(baseline), observedLandingKey: baseline.locationKey,
      newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: true)
    let recovered = try #require(
      try store.apply(success, to: page.id, expectedRevision: 1, at: now))
    #expect(
      recovered.consecutiveFailures == 0 && recovered.failureEpisodeID == nil
        && !recovered.failureAcknowledged)
  }
}
@Test func statusCopyShowsFailureForRetainedEpisode() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    _ = try store.apply(
      CheckDecision(
        outcome: .failed(kind: .timeout, detail: ""), observedLandingKey: nil, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    try store.setPaused(true, pageID: page.id, at: now)
    let paused = try #require(try store.page(page.id))
    #expect(Copy.failureDetail(for: paused) == "Couldn't check on the last try (timed out).")
    #expect(Copy.statusSentence(for: paused, relativeTime: "just now") == "Paused")
  }
}
@Test func retentionAndUniqueOpenChange() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    let c = Capture.make(
      status: 200, finalURL: "https://example.invalid", rawText: "changed", rawImages: [])
    var d = Difference()
    d.addedLines = ["changed"]
    let change = CheckDecision(
      outcome: .changed(c, d), observedLandingKey: c.locationKey, newNoise: Noise(),
      postFailureAlert: false, postRecoveryNotice: false)
    _ = try store.apply(change, to: page.id, expectedRevision: 0, at: now)
    #expect(throws: (any Error).self) {
      try store.apply(change, to: page.id, expectedRevision: 0, at: now)
    }
    for i in 0..<205 {
      try store.event(page.id, at: now.addingTimeInterval(Double(i)), text: "Synthetic event \(i)")
    }
    #expect(try store.events(pageID: page.id).count == 200)
    #expect(try store.events(pageID: page.id).first?.text == "Synthetic event 204")
    for i in 0..<55 {
      _ = try store.closeChange(page.id, at: now.addingTimeInterval(Double(i)), resolution: "reset")
      try store.run(
        "INSERT INTO changes(page_id,detected_at,updated_at,difference,closed_at,resolution) VALUES(?,?,?,?,?,?)",
        [
          .int(page.id), .date(now), .date(now), .text(try StoreJSON.encode(d)),
          .date(now.addingTimeInterval(Double(i))), .text("reset"),
        ])
    }
    _ = try store.closeChange(page.id, at: now.addingTimeInterval(100), resolution: "reset")
    #expect(
      try store.query(
        "SELECT COUNT(*) FROM changes WHERE page_id=? AND closed_at IS NOT NULL", [.int(page.id)]
      ) { $0.int(0) }.first == 50)
  }
}
@Test func refusalNoiseSurvivesSameLandingAndFailedRedirect() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    func c(_ path: String, _ status: Int, _ text: String = "") -> Capture {
      Capture.make(
        status: status, finalURL: "https://example.invalid\(path)", rawText: text, rawImages: [])
    }
    let original = c("/redirect", 403)
    _ = try store.apply(
      CheckDecision(
        outcome: .baselineCaptured(original), observedLandingKey: original.locationKey,
        newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: false), to: page.id,
      expectedRevision: 0, at: now)
    try store.run(
      "INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,'text','automatic','auto',?),(?,'text','manual','user',?)",
      [.int(page.id), .date(now), .int(page.id), .date(now)])
    var record = try #require(try store.page(page.id))
    let rows = try store.noise(pageID: page.id)
    let snapshot = record.snapshot(
      noise: Noise(rows: rows), userNoise: Noise(rows: rows, userOnly: true))
    #expect(snapshot.selectedNoise(for: original.locationKey).text == ["automatic", "manual"])
    #expect(snapshot.selectedNoise(for: c("/", 200).locationKey).text == ["manual"])
    let same = CheckEvaluator.evaluate(
      snapshot, first: .loaded(original), second: .loaded(original), beganAt: now,
      failuresBeforeAlert: 3)
    _ = try store.apply(same, to: page.id, expectedRevision: 0, at: now)
    #expect(try store.noise(pageID: page.id).count == 2)
    let wrong = c("/other", 200, "new")
    let failed = CheckEvaluator.evaluate(
      snapshot, first: .loaded(wrong), second: .loaded(wrong), beganAt: now, failuresBeforeAlert: 3)
    #expect(failed.outcome == .failed(kind: .redirected, detail: wrong.finalURL))
    _ = try store.apply(failed, to: page.id, expectedRevision: 0, at: now)
    record = try #require(try store.page(page.id))
    #expect(record.automaticNoiseLocationKey == original.locationKey)
    #expect(try store.noise(pageID: page.id).count == 2)
  }
}
@Test func ignorePreservesEmbeddedNULAndDoesNotIgnorePrefix() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    let base = Capture.make(
      status: 200, finalURL: "https://example.invalid", rawText: "old", rawImages: [])
    let current = Capture.make(
      status: 200, finalURL: "https://example.invalid", rawText: "a\na\u{0000}b", rawImages: [])
    _ = try store.apply(
      CheckDecision(
        outcome: .baselineCaptured(base), observedLandingKey: base.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    let d = Comparison.difference(from: base, to: current, noise: Noise())
    _ = try store.apply(
      CheckDecision(
        outcome: .changed(current, d), observedLandingKey: current.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    try store.ignore(value: "a\u{0000}b", kind: .text, pageID: page.id, changeID: #require(try store.page(page.id)?.openChange?.id), revision: 0, at: now)
    #expect(try store.noise(pageID: page.id).map(\.value) == ["a\u{0000}b"])
    #expect(try store.page(page.id)?.openChange?.difference.addedLines == ["a"])
  }
}
@Test func automaticNoiseCapUsesAgeThenKindAndValue() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    let c = Capture.make(
      status: 200, finalURL: "https://example.invalid", rawText: "ok", rawImages: [])
    let learned = Noise(text: ["a", "z"], images: ["image"])
    // History now takes two consecutive disagreements to promote.
    let split = CheckDecision(disputed: learned, outcome: .baselineCaptured(c),
      observedLandingKey: c.locationKey, newNoise: learned, postFailureAlert: false, postRecoveryNotice: false)
    _ = try store.apply(split, to: page.id, expectedRevision: 0, at: now)
    try store.transaction {
      for i in 0..<4999 {
        try store.run(
          "INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?, 'text', ?, 'auto', ?)",
          [.int(page.id), .text("old \(i)"), .date(now.addingTimeInterval(1))])
      }
      try store.run(
        "INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?, 'text', 'user', 'user', ?)",
        [.int(page.id), .date(now)])
      try store.run(
        "UPDATE pages SET automatic_noise_location_key=? WHERE id=?",
        [.text(c.locationKey), .int(page.id)])
    }
    // Seed legacy rows only after probation so two agreements cannot retire them.
    #expect(try store.noise(pageID: page.id).filter { $0.source == .auto }.count == 4999)
    _ = try store.apply(split, to: page.id, expectedRevision: 0, at: now)
    let rows = try store.noise(pageID: page.id)
    #expect(rows.filter { $0.source == .auto }.count == 5000)
    #expect(rows.contains { $0.value == "z" && $0.source == .auto })
    #expect(!rows.contains { $0.value == "a" || $0.value == "image" })
    #expect(rows.contains { $0.value == "user" && $0.source == .user })
  }
}
@Test func recoveryConfirmationMovesToEnteredLanding() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    func c(_ path: String, _ status: Int, _ text: String) -> Capture {
      Capture.make(
        status: status, finalURL: "https://example.invalid\(path)", rawText: text, rawImages: [])
    }
    let refused = c("/redirect", 403, "")
    let first = CheckEvaluator.evaluate(
      page.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(refused),
      second: .loaded(refused), beganAt: now, failuresBeforeAlert: 3)
    _ = try store.apply(first, to: page.id, expectedRevision: 0, at: now)
    try store.run(
      "INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,'text','old automatic','auto',?),(?,'text','manual','user',?)",
      [.int(page.id), .date(now), .int(page.id), .date(now)])
    func snapshot() throws -> PageSnapshot {
      let p = try #require(try store.page(page.id))
      let rows = try store.noise(pageID: page.id)
      return p.snapshot(noise: Noise(rows: rows), userNoise: Noise(rows: rows, userOnly: true))
    }
    let recovered = c("/redirect", 200, "readable")
    let pending = CheckEvaluator.evaluate(
      try snapshot(), first: .loaded(recovered), second: .loaded(recovered), beganAt: now,
      failuresBeforeAlert: 3)
    #expect(pending.outcome == .pending)
    _ = try store.apply(pending, to: page.id, expectedRevision: 0, at: now)
    let later = now.addingTimeInterval(61)
    let a = c("/", 200, "readable\nrotate-a")
    let b = c("/", 200, "readable\nrotate-b")
    let moved = CheckEvaluator.evaluate(
      try snapshot(), first: .loaded(a), second: .loaded(b), beganAt: later, failuresBeforeAlert: 3)
    #expect(moved.outcome == .pending)
    #expect(moved.newNoise.text == ["rotate-a", "rotate-b"])
    _ = try store.apply(moved, to: page.id, expectedRevision: 0, at: later)
    let movedPage = try #require(try store.page(page.id))
    #expect(movedPage.pendingSince == later && movedPage.pendingLocationKey == b.locationKey)
    #expect(movedPage.automaticNoiseLocationKey == b.locationKey)
    #expect(try store.noise(pageID: page.id).map(\.value) == ["manual"])
    #expect(try store.observation(page.id).learning?.probation.count == 2)
    let confirmed = CheckEvaluator.evaluate(
      try snapshot(), first: .loaded(a), second: .loaded(b), beganAt: later.addingTimeInterval(60),
      failuresBeforeAlert: 3)
    if case .changed = confirmed.outcome {
    } else {
      Issue.record("expected confirmation at new landing")
    }
    _ = try store.apply(
      confirmed, to: page.id, expectedRevision: 0, at: later.addingTimeInterval(60))
    #expect(try store.page(page.id)?.openChange != nil)
    #expect(Set(try store.noise(pageID: page.id).map(\.value)) == ["manual", "rotate-a", "rotate-b"])
  }
}
@Test func ignoreDoesNotUseAutomaticNoiseFromAnotherLanding() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    func c(_ text: String) -> Capture {
      Capture.make(status: 200, finalURL: "https://example.invalid", rawText: text, rawImages: [])
    }
    let base = c("old")
    let current = c("new\nretained")
    _ = try store.apply(
      CheckDecision(
        outcome: .baselineCaptured(base), observedLandingKey: base.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    let d = Comparison.difference(from: base, to: current, noise: Noise())
    _ = try store.apply(
      CheckDecision(
        outcome: .changed(current, d), observedLandingKey: current.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    try store.run(
      "UPDATE pages SET automatic_noise_location_key='another landing' WHERE id=?", [.int(page.id)])
    try store.run(
      "INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,'text','retained','auto',?)",
      [.int(page.id), .date(now)])
    try store.ignore(value: "new", kind: .text, pageID: page.id, changeID: #require(try store.page(page.id)?.openChange?.id), revision: 0, at: now)
    #expect(try store.page(page.id)?.openChange?.difference.addedLines == ["retained"])
  }
}
@Test func intervalChangesSignInAndStopIgnoringScheduleChecks() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    let c = Capture.make(
      status: 200, finalURL: "https://example.invalid", rawText: "ok", rawImages: [])
    _ = try store.apply(
      CheckDecision(
        disputed: Noise(text: ["rotating"]), outcome: .baselineCaptured(c), observedLandingKey: c.locationKey,
        newNoise: Noise(text: ["rotating"]), postFailureAlert: false, postRecoveryNotice: false),
      to: page.id, expectedRevision: 0, at: now)
    // The old expectations counted from the last check and encoded drifting slots.
    try store.setDefaultInterval(7200, at: now.addingTimeInterval(10))
    #expect(try store.page(page.id)?.nextCheckAt == now.addingTimeInterval(7210))
    try store.updatePage(
      pageID: page.id, name: page.name, url: page.url, mode: .any, phrase: nil,
      intervalSeconds: 120, at: now.addingTimeInterval(20))
    #expect(try store.page(page.id)?.nextCheckAt == now.addingTimeInterval(140))
    try store.stopIgnoring(
      value: "rotating", kind: .text, pageID: page.id, at: now.addingTimeInterval(30))
    #expect(try store.noise(pageID: page.id).isEmpty)
    #expect(try store.page(page.id)?.revision == 1)
    #expect(try store.page(page.id)?.nextCheckAt == now.addingTimeInterval(30))
    _ = try store.apply(
      CheckDecision(
        outcome: .pending, observedLandingKey: c.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 1,
      at: now.addingTimeInterval(30))
    try store.requestCheckAfterSignIn(pageID: page.id, at: now.addingTimeInterval(40))
    let replacement = try #require(try store.page(page.id))
    #expect(
      replacement.revision == 2 && replacement.pendingSince == nil
        && replacement.nextCheckAt == now.addingTimeInterval(40))
    #expect(
      try store.apply(
        CheckDecision(
          outcome: .unchanged(rebaseline: nil), observedLandingKey: c.locationKey,
          newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: false), to: page.id,
        expectedRevision: 1, at: now) == nil)
  }
}
@Test func replacementCheckAfterSignInUsesCurrentChangeState() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    func c(_ text: String) -> Capture {
      Capture.make(status: 200, finalURL: "https://example.invalid", rawText: text, rawImages: [])
    }
    let base = c("old")
    let current = c("new")
    let updated = c("newer")
    _ = try store.apply(
      CheckDecision(
        outcome: .baselineCaptured(base), observedLandingKey: base.locationKey, newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false), to: page.id, expectedRevision: 0,
      at: now)
    try store.requestCheckAfterSignIn(pageID: page.id, at: now)
    var p = try #require(try store.page(page.id))
    var result = CheckEvaluator.evaluate(
      p.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(current),
      second: .loaded(current), beganAt: now, failuresBeforeAlert: 3)
    #expect(result.outcome == .pending)
    _ = try store.apply(result, to: page.id, expectedRevision: p.revision, at: now)
    p = try #require(try store.page(page.id))
    result = CheckEvaluator.evaluate(
      p.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(current),
      second: .loaded(current), beganAt: now.addingTimeInterval(60), failuresBeforeAlert: 3)
    _ = try store.apply(
      result, to: page.id, expectedRevision: p.revision, at: now.addingTimeInterval(60))
    try store.requestCheckAfterSignIn(pageID: page.id, at: now.addingTimeInterval(61))
    p = try #require(try store.page(page.id))
    result = CheckEvaluator.evaluate(
      p.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(updated),
      second: .loaded(updated), beganAt: now.addingTimeInterval(61), failuresBeforeAlert: 3)
    #expect(result.outcome == .pending)
    p = try #require(try store.apply(
      result, to: page.id, expectedRevision: p.revision, at: now.addingTimeInterval(61)))
    var projected = current
    projected.singleDocument = nil
    #expect(p.openChange?.capture == projected)
    result = CheckEvaluator.evaluate(
      p.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(updated),
      second: .loaded(updated), beganAt: now.addingTimeInterval(121), failuresBeforeAlert: 3)
    if case .changeUpdated = result.outcome {} else { Issue.record("expected open change update") }
    _ = try store.apply(
      result, to: page.id, expectedRevision: p.revision, at: now.addingTimeInterval(121))
    #expect(try store.page(page.id)?.openChange?.difference.addedLines == ["newer"])
  }
}

@Test func confirmationTimingSurvivesRestartAndRespectsBudget() throws {
  try withScratchDirectory { home in
    let database = TripwirePaths(home: home).database
    let store = try Store.open(database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    func check(_ text: String, start: TimeInterval, duration: TimeInterval = 0) throws -> PageRecord {
      let reopened = try Store.open(database, mode: .readWriteExisting)
      let p = try #require(try reopened.page(page.id))
      let load = LoadResult.loaded(.make(status: 200, finalURL: p.url.absoluteString,
        rawText: "Heading\n" + text, rawImages: []))
      let decision = CheckEvaluator.evaluate(p.snapshot(noise: Noise(), userNoise: Noise()),
        first: load, second: load, beganAt: now.addingTimeInterval(start), failuresBeforeAlert: 3)
      return try #require(try reopened.apply(decision, to: p.id, expectedRevision: p.revision,
        at: now.addingTimeInterval(start + duration)))
    }
    _ = try check("", start: 0)
    let initial = try check("A", start: 3600, duration: 70)
    #expect(initial.pendingSince == now.addingTimeInterval(3670))
    let early = try check("A", start: 3700)
    #expect(early.nextCheckAt == now.addingTimeInterval(3730) && early.openChange == nil)
    #expect(try check("B", start: 3730).nextCheckAt == now.addingTimeInterval(3790))
    let exhausted = try check("C", start: 3790)
    #expect(exhausted.nextCheckAt == now.addingTimeInterval(7200))
    try store.setDefaultInterval(1800, at: now.addingTimeInterval(3800))
    #expect(try store.page(page.id)?.nextCheckAt == exhausted.nextCheckAt)
    try store.requestCheck(pageID: page.id, at: now.addingTimeInterval(3800))
    try store.requestCheckAll(at: now.addingTimeInterval(3801))
    #expect(try store.page(page.id)?.nextCheckAt == now.addingTimeInterval(3850))
    let manual = try check("D", start: 3850)
    #expect(manual.nextCheckAt == now.addingTimeInterval(5650))
    let rollover = try check("E", start: 5650)
    #expect(rollover.nextCheckAt == now.addingTimeInterval(5710))
    #expect(try check("E", start: 5710).openChange?.difference.addedLines == ["E"])
  }
}

@Test func missingAndCorruptOpenCapturesAreInvalid() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: Date(timeIntervalSince1970: 1000))
    try store.run("INSERT INTO changes(page_id,detected_at,updated_at,difference) VALUES(?,1,1,?)",
      [.int(page.id), .text(try StoreJSON.encode(Difference()))])
    for payload in [SQLValue.null, .text("corrupt")] {
      try store.run("UPDATE changes SET capture=?", [payload])
      #expect(throws: StoreError.invalidData("Invalid open change")) { try store.page(page.id) }
    }
  }
}

@Test(arguments: [false, true])
func stopIgnoringRequiresFreshProofBeforeAcceptingHiddenChanges(removal: Bool) throws {
  try withScratchDirectory { home in
    let database = TripwirePaths(home: home).database
    let store = try Store.open(database, mode: .readWrite)
    var now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    func visit(_ lines: String) throws -> PageRecord {
      now.addTimeInterval(60)
      let reopened = try Store.open(database, mode: .readWriteExisting)
      let p = try #require(try reopened.page(page.id))
      let load = LoadResult.loaded(.make(status: 200, finalURL: p.url.absoluteString,
        rawText: "Heading\n" + lines, rawImages: []))
      let rows = try reopened.noise(pageID: p.id)
      let decision = CheckEvaluator.evaluate(
        p.snapshot(noise: Noise(rows: rows), userNoise: Noise(rows: rows, userOnly: true)),
        first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
      return try #require(try reopened.apply(decision, to: p.id, expectedRevision: p.revision, at: now))
    }
    _ = try visit(removal ? "A" : "")
    let changed = removal ? "B" : "A\nB"
    _ = try visit(changed)
    let first = try #require(try visit(changed).openChange)
    try store.ignore(value: "A", kind: .text, pageID: page.id, changeID: first.id,
      revision: first.revision, at: now)
    let ignored = try #require(try store.page(page.id)?.openChange)
    #expect(ignored.difference.addedLines == ["B"])
    #expect(ignored.capture?.textLines.contains("A") == removal)
    // Also exercise a legacy card which still contains the ignored delta.
    if removal {
      try store.run("UPDATE changes SET capture=? WHERE id=?",
        [.text(try StoreJSON.encode(first.capture)), .int(first.id)])
    }
    try store.stopIgnoring(value: "A", kind: .text, pageID: page.id, at: now)
    let pending = try visit(changed)
    #expect(pending.pendingSince == now)
    #expect(pending.openChange?.capture?.textLines.contains("A") == removal)
    let confirmed = try #require(try visit(changed).openChange)
    #expect(confirmed.id == first.id && confirmed.revision == first.revision + 2)
    #expect(confirmed.difference.addedLines.sorted() == first.difference.addedLines.sorted())
    #expect(confirmed.difference.removedLines == first.difference.removedLines)
    try store.markSeen(pageID: page.id, changeID: confirmed.id, revision: confirmed.revision, at: now)
    #expect(try store.page(page.id)?.baseline == confirmed.capture)
    #expect(try store.page(page.id)?.baseline?.textLines.contains("A") == !removal)
    #expect(try store.page(page.id)?.openChange == nil)
  }
}

@Test func ignoreRejectsLegacyAmbiguityStaleRevisionAndClosedCardWithoutWriting() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let clipped = String(repeating: "X", count: Capture.maxLineLength)
    let base = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "Heading", rawImages: [])
    let capture = Capture.make(status: 200, finalURL: page.url.absoluteString,
      rawText: "Heading\nA\n\(clipped)", rawImages: [])
    try store.saveBaseline(page.id, capture: base, at: now)
    var legacy = Difference()
    legacy.addedLines = ["A", clipped]
    try store.run("INSERT INTO changes(page_id,detected_at,updated_at,capture,difference) VALUES(?,1,1,?,?)",
      [.int(page.id), .text(try StoreJSON.encode(capture)), .text(try StoreJSON.encode(legacy))])
    let card = try #require(try store.page(page.id)?.openChange)
    func rejected(_ value: String, revision: Int) throws {
      let before = try store.page(page.id)
      let writes = try store.query("SELECT total_changes()") { $0.int(0) }
      #expect(throws: StoreError.self) {
        try store.ignore(value: value, kind: .text, pageID: page.id, changeID: card.id,
          revision: revision, at: now)
      }
      #expect(try store.query("SELECT total_changes()") { $0.int(0) } == writes)
      #expect(try store.page(page.id) == before)
      #expect(try store.noise(pageID: page.id).isEmpty)
    }
    try rejected(clipped, revision: card.revision)
    // A visible legacy preview cannot authorize Ignore, but must survive Stop ignoring.
    try store.run("INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,'text',?,'auto',?)",
      [.int(page.id), .text(clipped), .date(now)])
    try store.stopIgnoring(value: clipped, kind: .text, pageID: page.id, at: now)
    #expect(try store.noise(pageID: page.id).isEmpty)
    #expect(try store.page(page.id)?.openChange == card)
    try store.run("UPDATE changes SET revision=revision+1 WHERE id=?", [.int(card.id)])
    try rejected("A", revision: card.revision)
    try store.markSeen(pageID: page.id, changeID: card.id, revision: card.revision + 1, at: now)
    #expect(try store.page(page.id)?.baseline == capture)
    try rejected("A", revision: card.revision + 1)
  }
}

@Test(arguments: [false, true], [false, true])
func intermittentSlotPreservesIndependentEvidence(excluded: Bool, edit: Bool) throws {
  try withScratchDirectory { home in
    let database = TripwirePaths(home: home).database
    let url = try #require(URL(string: "https://example.invalid"))
    let options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
      requiredText: nil, regions: .init(exclude: excluded ? [".slot"] : [])))
    let ad = "https://example.invalid/ad.svg", genuine = "https://example.invalid/genuine.svg"
    var now = Date(timeIntervalSince1970: 1000)
    let additions = edit ? ["Available"] : []
    func capture(_ slot: Bool, _ extra: [String], image: Bool = false) -> Capture {
      let included = slot && !excluded
      return Capture.make(status: 200, finalURL: url.absoluteString,
        rawText: (["Heading"] + (included ? ["Sponsor"] : []) + extra).joined(separator: "\n"),
        rawImages: (included ? [ad] : []) + (image ? [genuine] : []), options: options)
    }
    func check(_ id: Int64, _ first: Capture, _ second: Capture? = nil) throws -> PageRecord {
      let store = try Store.open(database, mode: .readWrite)
      let page = try #require(try store.page(id))
      now.addTimeInterval(61)
      let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
        first: .loaded(first), second: .loaded(second ?? first), beganAt: now, failuresBeforeAlert: 3)
      #expect(decision.newNoise == Noise())
      let saved = try #require(try store.apply(decision, to: id, expectedRevision: page.revision, at: now))
      #expect(saved.consecutiveFailures == 0)
      #expect(try store.noise(pageID: id).isEmpty)
      return saved
    }
    func start() throws -> Int64 {
      let store = try Store.open(database, mode: .readWrite)
      let id = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil,
        intervalSeconds: nil, options: options, at: now).id
      _ = try check(id, capture(true, []))
      return id
    }
    let empty = capture(false, additions), filled = capture(true, additions)
    for seen in [false, true] {
      let id = try start()
      #expect(try check(id, empty).openChange == nil)
      let absent = try check(id, empty)
      #expect((absent.openChange?.difference.removedLines ?? []) == (excluded ? [] : ["Sponsor"]))
      #expect((absent.openChange?.difference.removedImages ?? []) == (excluded ? [] : [ad]))
      #expect((absent.openChange?.difference.addedLines ?? []) == additions)
      if seen, let card = absent.openChange {
        try Store.open(database, mode: .readWrite).markSeen(pageID: id, changeID: card.id,
          revision: card.revision, at: now)
      }
      let first = try check(id, filled)
      #expect(first.openChange == (seen ? nil : absent.openChange))
      let restored = try check(id, filled)
      if seen && !excluded {
        #expect(restored.openChange?.difference.addedImages == [ad])
        #expect(restored.openChange?.difference.addedLines == ["Sponsor"])
      } else if edit && !seen {
        #expect(restored.openChange?.id == absent.openChange?.id)
        #expect(restored.openChange?.difference.addedLines == additions)
        #expect(restored.openChange?.difference.removedImages.isEmpty == true)
      } else { #expect(restored.openChange == nil) }
    }
    let id = try start()
    if excluded {
      _ = try check(id, empty, filled)
      let stable = try check(id, filled, empty)
      #expect((stable.openChange?.difference.addedLines ?? []) == additions)
      let late = capture(true, additions, image: true)
      _ = try check(id, empty, late)
      #expect(try check(id, late, empty).openChange?.difference.addedImages == [genuine])
    } else {
      // A repeated independent addition can accompany a common deletion
      // even when the replacement itself rotates.
      _ = try check(id, capture(false, additions + ["First"]))
      let rotated = try check(id, capture(false, additions + ["Second"]))
      #expect((rotated.openChange?.difference.removedLines ?? []) == (edit ? ["Sponsor"] : []))
      #expect((rotated.openChange?.difference.addedLines ?? []) == additions)
    }
  }
}

@Test(arguments: ["A", "B", "C"], [false, true])
func splitBaselineNeverSeedsUnprovenCopies(value: String, images: Bool) throws {
  try withScratchDirectory { home in
    let database = TripwirePaths(home: home).database
    let store = try Store.open(database, mode: .readWrite)
    var now = Date(timeIntervalSince1970: 1000)
    let id = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now).id
    func visit(_ left: String, _ right: String) throws -> PageRecord {
      now.addTimeInterval(61)
      let s = try Store.open(database, mode: .readWriteExisting)
      let p = try #require(try s.page(id))
      func load(_ symbols: String) -> LoadResult {
        if symbols == "!" { return .failed(.timeout) }
        return .loaded(.make(status: 200, finalURL: p.url.absoluteString,
          rawText: images ? "Home" : "Home\n" + symbols.map(String.init).joined(separator: "\n"),
          rawImages: images ? symbols.map { "https://example.invalid/\($0)" } : []))
      }
      let rows = try s.noise(pageID: id)
      let result = CheckEvaluator.evaluate(p.snapshot(noise: Noise(rows: rows), userNoise: Noise(rows: rows, userOnly: true)),
        first: load(left), second: load(right), beganAt: now, failuresBeforeAlert: 3)
      return try #require(try s.apply(result, to: id, expectedRevision: p.revision, at: now))
    }
    let first = try visit("A", "B")
    #expect(first.baseline?.textLines == ["Home"] && first.baseline?.imageURLs == [])
    #expect(first.pendingSince == now)
    #expect(try store.noise(pageID: id).isEmpty)
    #expect(try visit("B", "A").pendingSince == nil)
    #expect(try store.noise(pageID: id).count == 2)
    _ = try visit("!", "!")
    now.addTimeInterval(90_000)
    #expect(try visit("", "").openChange == nil)
    #expect(try store.noise(pageID: id).count == 2)
    #expect(try visit(value, value).openChange == nil)
    #expect(try store.noise(pageID: id).isEmpty)
    let card = try #require(try visit(value, value).openChange)
    #expect(card.difference.addedImages.count + card.difference.addedLines.count == 1)
    try store.markSeen(pageID: id, changeID: card.id, revision: card.revision, at: now)
    try store.sessionBoundary(at: now)
    // One sample must still contain the accepted value. A/B both prove C absent.
    for _ in 0..<2 { _ = try visit(value, value == "A" ? "B" : "A") }
    #expect(try visit(value, value).openChange == nil)
    #expect(try visit("", "").openChange == nil)
    let removal = try #require(try visit("", "").openChange)
    #expect(removal.difference.removedImages.count + removal.difference.removedLines.count == 1)
    let kind: NoiseKind = images ? .image : .text
    let key = images ? "https://example.invalid/A" : "A"
    for _ in 0..<2 { _ = try visit("A", "B") }
    #expect(try store.page(id)?.openChange?.id == removal.id)
    try store.stopIgnoring(value: key, kind: kind, pageID: id, at: now)
    try store.clearAutoNoise(pageID: id, at: now)
    try store.sessionBoundary(at: now)
    for _ in 0..<2 { _ = try visit("A", "B") }
    #expect(try store.noise(pageID: id).map(\.value) == [images ? "https://example.invalid/B" : "B"])
    try store.resetBaseline(pageID: id, at: now)
    for _ in 0..<2 { _ = try visit("A", "B") }
    #expect(try store.noise(pageID: id).count == 2)
  }
}

@Test(arguments: [0, 2])
func deliveryActivationKeepsIndependentProofAndRetryBudget(remaining: Int) throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let start = Date(timeIntervalSince1970: 1000)
    func run(header: Bool) throws -> PageRecord {
      var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
                                  mode: .any, phrase: nil, intervalSeconds: nil, at: start)
      for (i, name) in ["One", "Two", "Three"].enumerated() {
        let now = try #require(page.nextCheckAt)
        let body = i == 0 ? ["Independent"] : ["Changed"]
        let capture = header ? deliverySample(name, body: body)
          : Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: body[0], rawImages: [])
        let decision = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
          first: .loaded(capture), second: .loaded(capture), beganAt: now, failuresBeforeAlert: 3)
        page = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now))
        if i == 0 {
          var state = try store.observation(page.id)
          state.remaining = remaining
          try store.saveObservation(page.id, state)
          try store.requestCheck(pageID: page.id, at: now.addingTimeInterval(1))
          page = try #require(try store.page(page.id))
        } else if i == 1 {
          #expect(page.pendingSince == now && decision.outcome == .pending)
          #expect(page.nextCheckAt == (remaining == 0 ? try store.observation(page.id).boundary : now.addingTimeInterval(60)))
        } else {
          #expect(page.openChange?.difference.removedLines == ["Independent"])
          #expect(page.openChange?.difference.addedLines == ["Changed"])
          #expect(page.pendingSince == nil)
          if header {
            #expect(page.lineRules.delivery?.activation == .rotation)
            #expect(page.openChange?.capture?.deliveryLines == page.baseline?.deliveryLines)
          }
        }
      }
      return page
    }
    let control = try run(header: false), learned = try run(header: true)
    #expect(control.openChange?.detectedAt == learned.openChange?.detectedAt)
    #expect(control.nextCheckAt == learned.nextCheckAt)
    #expect(try store.observation(control.id).remaining == store.observation(learned.id).remaining)
    #expect(try store.page(control.id)?.lineRules.delivery == nil)
  }
}

@Test func deliveryLearningStaysWithOneWatchAcrossReopening() throws {
  try withScratchDirectory { home in
    let path = TripwirePaths(home: home).database
    var store = try Store.open(path, mode: .readWrite)
    var now = Date(timeIntervalSince1970: 1000)
    func add(_ name: String) throws -> Int64 {
      try store.addPage(name: name, url: #require(URL(string: "https://example.invalid")),
                        mode: .any, phrase: nil, intervalSeconds: nil, at: now).id
    }
    let trained = try add("Synthetic trained"), control = try add("Synthetic control")
    func visit(_ id: Int64, _ value: String) throws -> PageRecord {
      let page = try #require(try store.page(id))
      let result = LoadResult.loaded(deliverySample(value))
      let check = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
        first: result, second: result, beganAt: now, failuresBeforeAlert: 3)
      return try #require(try store.apply(check, to: id, expectedRevision: page.revision, at: now))
    }
    for value in ["One", "Two", "Three"] {
      _ = try visit(trained, value)
      _ = try visit(control, "One")
      now.addTimeInterval(61)
    }
    for pass in 0...1 {
      store = try Store.open(path, mode: .readWrite)
      let learned = try visit(trained, "Four"), ordinary = try visit(control, "Four")
      #expect(learned.lineRules.delivery?.filtering == true && learned.openChange == nil && learned.pendingSince == nil)
      #expect(ordinary.lineRules.delivery?.filtering == false)
      #expect(learned.baseline?.textLines == ordinary.baseline?.textLines)
      if pass == 0 {
        #expect(ordinary.pendingSince == now && ordinary.openChange == nil)
      } else {
        #expect(ordinary.openChange?.difference.addedLines == deliverySample("Four").textLines)
        #expect(ordinary.openChange?.difference.removedLines == deliverySample("One").textLines)
        #expect(try store.openChangePageIDs() == [control])
      }
      now.addTimeInterval(61)
    }
  }
}

@Test func deliveryLifecycleAndLegacyVetoSurviveReopening() throws {
  try withScratchDirectory { home in
    let path = TripwirePaths(home: home).database
    var store = try Store.open(path, mode: .readWrite)
    var now = Date(timeIntervalSince1970: 1000)
    var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
                                mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    func reload() throws { page = try #require(try store.page(page.id)) }
    func visit(_ name: String?) throws {
      now.addTimeInterval(61)
      let load: LoadResult = name.map { .loaded(deliverySample($0)) } ?? .failed(.timeout)
      let decision = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
        first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
      page = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now))
    }
    for value in ["One", "Two", "Three"] { try visit(value) }
    store = try Store.open(path, mode: .readWrite)
    try reload()
    #expect(page.lineRules.delivery?.filtering == true)
    try visit(nil)
    #expect(page.lineRules.delivery?.checks == 0 && page.lineRules.delivery?.suspension != nil)
    try visit("Four")
    #expect(page.lineRules.delivery?.filtering == true && page.openChange == nil)
    try store.setPaused(true, pageID: page.id, at: now)
    try reload()
    #expect(page.lineRules.delivery?.checks == 0 && page.lineRules.delivery?.filtering == false)
    try store.setPaused(false, pageID: page.id, at: now)
    try reload()
    try visit("Four")
    #expect(page.lineRules.delivery?.filtering == true)
    try store.sessionBoundary(at: now)
    try reload()
    #expect(page.lineRules.delivery == nil)
    try visit("Four")
    #expect(page.pendingSince == now && page.lineRules.delivery == nil)
    try visit("Four")
    let card = try #require(page.openChange)
    let key = try #require(card.difference.addedLines.first)
    var state = try store.observation(page.id)
    let item = NoiseLearning.Item(kind: "text", value: key)
    state.learning?.protect(item, at: now)
    state.lineRules = nil
    let legacy = try StoreJSON.encode(state)
    try store.run("UPDATE observations SET payload=? WHERE page_id=?", [.text(legacy), .int(page.id)])
    let reader = try Store.open(path, mode: .readOnly)
    #expect(try reader.page(page.id)?.lineRules.deliveryStopped == true)
    #expect(try store.query("SELECT payload FROM observations", []) { $0.text(0) }.first == legacy)
    // Ignore removes the old protection in the first write after migration.
    try store.ignore(value: key, kind: .text, pageID: page.id, changeID: card.id, revision: card.revision, at: now)
    store = try Store.open(path, mode: .readWrite)
    try reload()
    #expect(page.lineRules.deliveryStopped == true)
    #expect(try store.observation(page.id).learning?.overrides[item] == nil)
    try store.stopIgnoring(value: key, kind: .text, pageID: page.id, at: now)
    try reload()
    #expect(try store.observation(page.id).learning?.overrides[item] == now)
    try store.setDeliveryLearning(true, pageID: page.id, expectedRevision: page.revision, at: now)
    try reload()
    #expect(page.lineRules.deliveryStopped == nil && page.lineRules.delivery == nil)
    #expect(try store.observation(page.id).learning?.overrides[item] == nil)
    #expect(throws: StoreError.self) {
      try store.setDeliveryLearning(false, pageID: page.id, expectedRevision: page.revision - 1, at: now)
    }
    let current = try #require(page.openChange)
    let removed = try #require(current.difference.removedLines.first)
    let source = LineRuleSource.card(key: removed, id: current.id, revision: current.revision)
    let template = try #require(LineTemplate.delivery(removed))
    let preview = try LineRulePreview(page: page, noise: store.noise(pageID: page.id), source: source, template: template)
    try store.ignoreSimilar(pageID: page.id, expectedRevision: page.revision,
      source: source, template: template, preview: preview, at: now)
    try reload()
    try store.stopIgnoringSimilar(pageID: page.id, expectedRevision: page.revision,
      ruleID: #require(page.lineRules.manual.first).id, at: now)
    try reload()
    #expect(page.lineRules.deliveryStopped == true)
    try store.setDeliveryLearning(true, pageID: page.id, expectedRevision: page.revision, at: now)
    try store.clearAutoNoise(pageID: page.id, at: now)
    try store.resetBaseline(pageID: page.id, at: now)
    try reload()
    #expect(page.lineRules.deliveryStopped == true && page.baseline == nil)
  }
}

@Test func probationAndOverridesHaveIndependentCaps() {
  var learning = NoiseLearning()
  let now = Date(timeIntervalSince1970: 1000)
  let keys = (0...CheckEvaluator.automaticNoiseLimit).map { String($0) }
  for key in keys.reversed() { learning.protect(.init(kind: "text", value: key), at: now) }
  let variation = Noise(images: Set(keys))
  #expect(learning.observe(variation, rows: []).promote.isEmpty)
  #expect(learning.overrides.count == CheckEvaluator.automaticNoiseLimit)
  #expect(learning.probation.count == CheckEvaluator.automaticNoiseLimit)
  #expect(learning.overrides[.init(kind: "text", value: "0")] == nil)
  #expect(!learning.probation.contains(.init(kind: "image", value: "0")))
  learning.interrupt()
  #expect(learning.observe(variation, rows: []).promote.isEmpty)
  #expect(learning.observe(variation, rows: []).promote.count == CheckEvaluator.automaticNoiseLimit)
}

@Test(arguments: ["both", "ignore", "seen"])
func ignoringOneCountdownRemovalKeepsTheOtherOnTheCard(action: String) throws {
  try withScratchDirectory { home in
    let db = TripwirePaths(home: home).database
    let store = try Store.open(db, mode: .readWrite)
    var now = Date(timeIntervalSince1970: 1000)
    let id = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now).id
    let first = "Ends in 01:00", second = "Ends in 02:00"
    func visit(_ lines: [String]) throws -> PageRecord {
      now.addTimeInterval(61)
      let s = try Store.open(db, mode: .readWriteExisting)
      let page = try #require(try s.page(id))
      let rows = try s.noise(pageID: id)
      let observation = LoadResult.loaded(.make(status: 200, finalURL: page.url.absoluteString,
        rawText: (["Home"] + lines).joined(separator: "\n"), rawImages: []))
      let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(rows: rows),
        userNoise: Noise(rows: rows, userOnly: true)), first: observation, second: observation,
        beganAt: now, failuresBeforeAlert: 3)
      return try #require(try s.apply(decision, to: id, expectedRevision: page.revision, at: now))
    }
    _ = try visit([first, second])
    if action != "both" {
      let survivor = action == "ignore" ? first : second
      let removed = action == "ignore" ? second : first
      _ = try visit([survivor])
      let card = try #require(try visit([survivor]).openChange)
      #expect(card.capture?.textLines == ["Home", survivor])
      #expect(card.difference.removedLines == [removed])
      if action == "ignore" {
        try store.ignore(value: removed, kind: .text, pageID: id, changeID: card.id, revision: card.revision, at: now)
      } else {
        try store.markSeen(pageID: id, changeID: card.id, revision: card.revision, at: now)
        #expect(try store.page(id)?.baseline?.textLines == ["Home", survivor])
      }
      #expect(try store.page(id)?.openChange == nil)
      #expect(try visit([survivor]).openChange == nil)
      #expect(try visit([survivor]).openChange == nil)
      return
    }
    _ = try visit([])
    let card = try #require(try visit([]).openChange)
    #expect(Set(card.difference.removedLines) == [first, second])
    try store.ignore(value: first, kind: .text, pageID: id, changeID: card.id, revision: card.revision, at: now)
    let remaining = try #require(try store.page(id)?.openChange)
    #expect(remaining.difference.removedLines == [second])
    #expect(try visit([first]).openChange?.difference.removedLines == [second])
    #expect(try visit(["Ends in 02:30"]).openChange?.id == card.id)
    #expect(try visit(["Ends in 02:20"]).openChange == nil)
    _ = try visit([])
    let again = try #require(try visit([]).openChange)
    #expect(again.difference.removedLines == [second])
    #expect(again.capture?.textLines == ["Home", first])
    // Start fresh keeps manual ignores. An ignored copy cannot establish an
    // unignored copy even though the two readings have the same timer key.
    try store.resetBaseline(pageID: id, at: now)
    let reset = try #require(try store.page(id))
    let rows = try store.noise(pageID: id)
    func sample(_ line: String) -> LoadResult {
      .loaded(.make(status: 200, finalURL: reset.url.absoluteString, rawText: "Home\n" + line, rawImages: []))
    }
    let decision = CheckEvaluator.evaluate(reset.snapshot(noise: Noise(rows: rows),
      userNoise: Noise(rows: rows, userOnly: true)), first: sample(first), second: sample(second),
      beganAt: now, failuresBeforeAlert: 3)
    guard case .baselineCaptured(let fresh) = decision.outcome else {
      Issue.record("Expected fresh baseline"); return
    }
    #expect(fresh.textLines == ["Home"])
  }
}

@Test func acknowledgedFailureRecoversOnceAndOldAcceptanceCannotReplaceIt() throws {
  try withScratchDirectory { home in
    let db = TripwirePaths(home: home).database
    let now = Date(timeIntervalSince1970: 1000)
    let store = try Store.open(db, mode: .readWrite)
    var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    func visit(_ load: LoadResult) throws {
      let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
        first: load, second: load, beganAt: now, failuresBeforeAlert: 1)
      page = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now))
    }
    try visit(.failed(.timeout))
    let old = try #require(store.noticeHeads().first)
    try store.acknowledgeFailure(pageID: page.id, at: now)
    #expect(try store.noticeHeads().isEmpty)
    page = try #require(try store.page(page.id))
    let success = LoadResult.loaded(.make(status: 200, finalURL: page.url.absoluteString, rawText: "Intro", rawImages: []))
    try visit(success)
    try visit(success)
    let reopened = try Store.open(db, mode: .readWrite)
    try reopened.acceptNotice(old)
    let recovery = try #require(reopened.noticeHeads().first)
    #expect(recovery.kind == .recovery && recovery.episode == old.episode && !recovery.accepted)
    try reopened.acceptNotice(recovery)
    #expect(try store.noticeHeads().first?.accepted == true)
    try visit(.failed(.timeout))
    #expect(try store.noticeHeads().first?.episode != old.episode)
    try store.deletePage(pageID: page.id)
    #expect(try reopened.noticeHeads().isEmpty)
  }
}

// The observation fields encoded by 281e6e30.
private struct LegacyAuthObservation: Codable {
  var learning: NoiseLearning?
  var lineRules: LineRuleState?
  var observedURL: String?
  var version = 1
  var confirmation = ConfirmationState()
  var boundary: Date?
  var remaining = 2
}

@Test(arguments: [true, false])
func blockedChecksKeepCardsAndFreezeFailures(bulk: Bool) throws {
  try withScratchDirectory { home in
    let db = TripwirePaths(home: home).database
    var store = try Store.open(db, mode: .readWrite)
    var now = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    var page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let id = page.id
    let identity = try #require(CookieIdentity(name: "SyntheticPrivate", domain: "example.invalid", path: "/",
      secure: true, httpOnly: true, expires: nil, at: now, url: url))
    func visit(_ text: String?, blocked: Bool = false) throws {
      now.addTimeInterval(65)
      var load = LoadResult.failed(.timeout)
      if let text {
        var c = Capture.make(status: 200, finalURL: url.absoluteString + (blocked ? "/SyntheticChallenge" : ""),
          rawText: text, rawImages: [])
        c.auth = AuthEvidence(form: blocked, control: blocked ? .guest : .member)
        load = .loaded(c)
      }
      let decision = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
        first: load, second: load, beganAt: now, failuresBeforeAlert: 1)
      if blocked {
        #expect(decision.diagnosticSample == nil && decision.observedURL == nil && decision.disputed == nil)
      }
      page = try #require(try store.apply(decision, to: id, expectedRevision: page.revision,
                                     at: now, memberCookies: [identity]))
    }
    try visit("Baseline")
    try visit("Changed")
    try visit("Changed")
    try visit(nil)
    try visit("SyntheticPrivate", blocked: true)
    let card = try #require(page.openChange)
    let head = try #require(try store.noticeHead(id, channel: "auth"))
    #expect(try store.noticeHeads().count == 3)
    try store.acceptNotice(head)
    try visit(nil)
    #expect(page.auth.episode?.latest == .unverified && page.auth.episode?.accepted == true)
    #expect(page.consecutiveFailures == 1 && page.openChange == card)
    #expect(page.baseline?.textLines == ["Baseline"] && page.pendingSince == nil)
    #expect(page.observedURL == url.absoluteString)
    #expect(try store.noise(pageID: id).isEmpty)
    let json = try StoreJSON.encode(store.observation(id))
    #expect(!json.contains("SyntheticPrivate") && !json.contains("SyntheticChallenge"))
    #expect(try store.events(pageID: id).filter { $0.text == "Sign-in required" }.count == 1)
    let old = try StoreJSON.decode(LegacyAuthObservation.self, from: json)
    let rewritten = try StoreJSON.decode(Store.Observation.self, from: StoreJSON.encode(old))
    #expect(rewritten.auth == nil && rewritten.observedURL == page.observedURL)
    try store.setPaused(true, pageID: id, at: now)
    try store.sessionBoundary(at: now)
    try store.setPaused(false, pageID: id, at: now)
    #expect(try store.page(id)?.auth == page.auth)
    #expect(store.cookieCandidates[id] == [identity])
    let moved = Capture.make(status: 200, finalURL: "https://example.invalid/new", rawText: "Changed", rawImages: [])
    func accept() throws {
      if bulk { try store.markAllSeen(at: now) }
      else { try store.markSeen(pageID: id, changeID: card.id, revision: card.revision, at: now) }
    }
    enum Rollback: Error { case test }
    for changed in [false, true] {
      if changed {
        try store.run("UPDATE changes SET capture=? WHERE id=?", [.text(try StoreJSON.encode(moved)), .int(card.id)])
      }
      do {
        try store.transaction {
          try accept()
          let accepted = try #require(try store.page(id))
          #expect(accepted.auth.learned == (changed ? nil : .member))
          #expect(accepted.auth.episode == page.auth.episode && store.cookieCandidates[id] == [identity])
          throw Rollback.test
        }
      } catch Rollback.test {}
      #expect(try store.page(id)?.auth == page.auth)
      #expect(store.cookieCandidates[id] == [identity])
    }
    try accept()
    #expect(store.cookieCandidates[id] == nil)
    store = try Store.open(db, mode: .readWrite)
    page = try #require(try store.page(id))
    #expect(page.auth.episode?.accepted == true && page.auth.learned == nil)
    try visit("New edit")
    #expect(page.auth.episode == nil && page.consecutiveFailures == 0)
    #expect(try store.noticeHead(id, channel: "auth") == nil)
    try visit("SyntheticPrivate", blocked: true)
    #expect(page.auth.episode?.id.uuidString != head.episode)
    try store.resetBaseline(pageID: id, at: now)
    #expect(try store.page(id)?.auth == AuthState())
    #expect(store.cookieCandidates[id] == nil)
  }
}

@Test(arguments: [RebaseReason.returnedToAddress, .phraseUpgrade, .previewUpgrade])
func possibleSignInSurvivesRebase(reason: RebaseReason) throws {
  try withScratchDirectory { home in
    let db = TripwirePaths(home: home).database
    let store = try Store.open(db, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    let phrase = reason == .phraseUpgrade
    let p = try store.addPage(name: "Synthetic", url: url, mode: phrase ? .textAppears : .any,
      phrase: phrase ? "Synthetic" : nil, intervalSeconds: nil, at: now)
    let text = reason == .previewUpgrade ? String(repeating: "Z", count: 550) : "Synthetic"
    var old = Capture.make(status: 200, finalURL: url.absoluteString + (reason == .returnedToAddress ? "/old" : ""),
                           rawText: text, rawImages: [])
    old.singleDocument = nil
    old.digests = nil
    try store.saveBaseline(p.id, capture: old, at: now)
    var history = AuthState()
    history.learned = .member
    try store.saveObservation(p.id, .init(auth: history))
    var snapshot = try #require(try store.page(p.id)).snapshot(noise: .init(), userNoise: .init())
    snapshot.cookieLoss = true
    var current = Capture.make(status: 200, finalURL: url.absoluteString, rawText: text, rawImages: [])
    current.auth = AuthEvidence(form: false, control: .absent)
    let decision = CheckEvaluator.evaluate(snapshot, first: .loaded(current), second: .loaded(current),
                                            beganAt: now, failuresBeforeAlert: 3)
    guard case .rebased(_, let actual) = decision.outcome else { Issue.record("Expected rebase"); return }
    #expect(actual == reason)
    let cookie = try #require(CookieIdentity(name: "Synthetic", domain: "example.invalid", path: "/",
      secure: true, httpOnly: true, expires: nil, at: now, url: url))
    _ = try store.apply(decision, to: p.id, expectedRevision: p.revision, at: now, memberCookies: [cookie])
    #expect(store.cookieCandidates[p.id] == nil)
    let reopened = try Store.open(db, mode: .readWrite)
    let after = try #require(try reopened.page(p.id))
    #expect(after.auth.possible && after.auth.learned == nil)
  }
}

@Test(arguments: [WatchMode.any, .textAppears, .textDisappears])
func recoveryRestartsConfirmationAndRespectsIgnores(_ mode: WatchMode) throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let url = try #require(URL(string: "https://example.invalid"))
    var now = Date(timeIntervalSince1970: 1000)
    var page = try store.addPage(name: "Synthetic", url: url, mode: mode,
                                 phrase: mode == .any ? nil : "Present", intervalSeconds: nil, at: now)
    let id = page.id
    let baseline = mode == .textDisappears ? "Present" : "Initial"
    let edit = mode == .textDisappears ? "Initial" : "Present\nIgnored"
    func visit(_ text: String, challenge: Bool = false) throws {
      now.addTimeInterval(65)
      var capture = Capture.make(status: 200, finalURL: url.absoluteString, rawText: text, rawImages: [])
      capture.auth = AuthEvidence(form: challenge, control: challenge ? .guest : .member)
      let rows = try store.noise(pageID: id)
      let result = CheckEvaluator.evaluate(page.snapshot(noise: Noise(rows: rows), userNoise: Noise(rows: rows, userOnly: true)),
        first: .loaded(capture), second: .loaded(capture), beganAt: now, failuresBeforeAlert: 1)
      page = try #require(try store.apply(result, to: id, expectedRevision: page.revision, at: now))
    }
    try visit(baseline)
    try store.run("INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,'text','Ignored','user',?)",
                  [.int(id), .date(now)])
    try visit(edit)
    #expect(page.pendingSince != nil)
    try visit("Synthetic challenge", challenge: true)
    #expect(page.auth.episode != nil && page.pendingSince == nil)
    try visit(edit)
    #expect(page.auth.episode == nil && page.openChange == nil && page.pendingSince != nil)
    try visit(edit)
    let card = try #require(page.openChange)
    #expect(try !StoreJSON.encode(card.difference).contains("Ignored"))
    try visit("Synthetic challenge", challenge: true)
    let episode = page.auth.episode
    try store.dismissFalseAlert(pageID: id, changeID: card.id, revision: card.revision, at: now)
    #expect(try store.page(id)?.auth.episode == episode)
    try store.updatePage(pageID: id, name: "New name", url: url, mode: mode, phrase: page.phrase,
                         intervalSeconds: 7200, at: now)
    #expect(try store.page(id)?.auth.episode == episode)
    try store.updatePage(pageID: id, name: "New name", url: url.appending(path: "new"), mode: mode,
                         phrase: page.phrase, intervalSeconds: nil, at: now)
    #expect(try store.page(id)?.auth == AuthState())
  }
}

@Test func regionalCardsAndEvidenceSurviveReopen() throws {
  try withScratchDirectory { home in
    let db = TripwirePaths(home: home).database
    var store = try Store.open(db, mode: .readWrite)
    let url = try #require(URL(string: "https://example.invalid"))
    var now = Date(timeIntervalSince1970: 1000)
    var page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil,
      options: regionOptions(), at: now)
    let id = page.id
    let other = try store.addPage(name: "Other", url: url, mode: .any, phrase: nil, intervalSeconds: nil,
      options: regionOptions(), at: now)
    func refresh() throws { page = try #require(try store.page(id)) }
    func visit(_ sample: Capture) throws {
      now.addTimeInterval(61)
      let noise = try store.noise(pageID: id)
      let check = CheckEvaluator.evaluate(page.snapshot(noise: Noise(rows: noise), userNoise: Noise(rows: noise, userOnly: true)),
        first: .loaded(sample), second: .loaded(sample), beganAt: now, failuresBeforeAlert: 3)
      page = try #require(try store.apply(check, to: id, expectedRevision: page.revision, at: now))
    }
    let image = "https://example.invalid/asset"
    let baseline = regions("A\nA", "A", images: [[image], []])
    let edited = regions("A", "A\nA\nNew", images: [[], [image]])
    try visit(baseline)
    try visit(edited)
    #expect(page.pendingSince == now)
    store = try Store.open(db, mode: .readWriteExisting)
    try refresh()
    #expect(page.confirmation.oldest == now)
    try visit(edited)
    let card = try #require(page.openChange)
    #expect(card.difference.rowRegions == [1, 1, 0, 1, 0])
    store = try Store.open(db, mode: .readWriteExisting)
    try refresh()
    #expect(page.openChange == card)
    try visit(regions("Pending", "A\nA\nNew", images: [[], [image]]))
    #expect(page.pendingSince != nil)
    try store.ignore(value: "A", kind: .text, pageID: id, changeID: card.id, revision: card.revision, at: now)
    try refresh()
    #expect(page.pendingSince == nil && page.confirmation == .init())
    let revised = try #require(page.openChange)
    #expect(revised.capture?.slices.map(\.textLines) == [["A", "A"], ["New", "A"]])
    #expect(revised.difference.rowRegions == [1, 1, 0])
    try store.markSeen(pageID: id, changeID: revised.id, revision: revised.revision, at: now)
    try refresh()
    #expect(page.baseline == revised.capture && page.openChange == nil)
    try visit(edited)
    #expect(page.pendingSince == nil)
    try store.stopIgnoring(value: "A", kind: .text, pageID: id, at: now)
    try refresh()
    #expect(page.confirmation == .init())
    try visit(edited)
    try visit(edited)
    let final = try #require(page.openChange)
    #expect(final.difference.rowRegions == [1, 0])
    try store.dismissFalseAlert(pageID: id, changeID: final.id, revision: final.revision, at: now)
    try refresh()
    #expect(page.baseline == revised.capture && page.openChange == nil && page.confirmation == .init())
    #expect(try store.page(other.id) == other)
  }
}

@Test func editingDormantRulesPreservesPendingEvidence() throws {
  try withScratchDirectory { home in
    let db = TripwirePaths(home: home).database
    let store = try Store.open(db, mode: .readWrite)
    let url = try #require(URL(string: "https://example.invalid"))
    let now = Date(timeIntervalSince1970: 1000)
    var page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    for text in ["First", "Next"] {
      let load = LoadResult.loaded(.make(status: 200, finalURL: url.absoluteString, rawText: text, rawImages: []))
      let decision = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()), first: load,
        second: load, beganAt: now, failuresBeforeAlert: 1)
      page = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now))
    }
    var dormant = regionOptions().regions
    dormant.scope = .entirePage
    try store.updatePage(pageID: page.id, name: page.name, url: url, mode: .any, phrase: nil,
      intervalSeconds: nil, options: regionOptions(dormant), at: now)
    let saved = try #require(try Store.open(db, mode: .readWriteExisting).page(page.id))
    #expect(saved.options.regions == dormant && saved.options.effectiveRegions == .init())
    #expect(saved.baseline == page.baseline && saved.pendingSince == now && saved.confirmation == page.confirmation)
  }
}
