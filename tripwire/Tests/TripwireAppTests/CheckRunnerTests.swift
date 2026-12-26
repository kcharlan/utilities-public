import Foundation
import Testing
import TripwireTestSupport

@testable import Tripwire
@testable import TripwireCore

@MainActor @Test func linkVerificationRequiresTwoEqualFreshLoadsAndAnInteractivePositive() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-link-pair-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let rule = try JSONDecoder().decode(LinkRule.self, from: Data("""
    {"version":1,"scope":["main"],"rows":"article","role":"first","origin":"https://fixture.invalid",
     "path":[""],"index":0,"kind":"digits","ignoreQuery":false}
    """.utf8))
  var draft = PageDraft(name: "Synthetic", address: "https://fixture.invalid/feed", mode: .newLinks,
    phrase: "", interval: nil, requiredText: "Required label", regions: .init(watch: "#dormant"),
    scrolling: .stayAtTop, linkRule: rule)
  // This fixture verifies a previously saved selection, not a pending edit.
  draft.savedRegions[draft.address] = draft.regions
  let page = try draft.preview(at: Date())
  let policy = CapturePolicy(page.snapshot(noise: .init(), userNoise: .init()))
  var redirected = Capture.make(status: 200, finalURL: "https://fixture.invalid/sign-in", documents: [],
    rawImages: [], policy: policy, reason: "Missing list")
  redirected.auth = AuthEvidence(form: true, missingTarget: true)
  let access = AuthAssessment.assess(page.snapshot(noise: .init(), userNoise: .init()),
    .loaded(redirected), .loaded(redirected))
  #expect(access.blocked == .form && !access.eligible)
  #expect(policy.options.regions == draft.regions && policy.options.effectiveRegions == .init())
  let one = "https://fixture.invalid/1", two = "https://fixture.invalid/2"
  func sample(_ keys: [String], text: String = "Required label", url: String? = nil) throws -> Capture {
    var value = try #require(Capture.links(status: 200, finalURL: url ?? page.url.absoluteString,
      keys: keys, listText: text, policy: policy))
    value.auth = AuthEvidence(form: false, control: .absent)
    value.auth.readable = true
    return value
  }
  let deep = try sample([one, two]), shallow = try sample([one])
  let loader = ScriptedLoader([.loaded(shallow), .loaded(deep)])
  let effects = Effects()
  let runner = CheckRunner(store: store, loader: loader, effects: effects, now: Date.init,
    reportFailure: { Issue.record(Comment(rawValue: $0)) })
  let pair = await runner.loadTwice(page.url, policy: policy)
  #expect(pair.0 == .loaded(shallow) && pair.1 == .loaded(deep))
  #expect(loader.policies == [policy, policy] && effects.decisions.isEmpty)
  #expect(try store.pages().isEmpty)
  #expect(try !page.validateRegions(deep, shallow, saved: nil, cookieLoss: false, interactiveExamples: [one]))
  #expect(try !page.validateRegions(shallow, shallow, saved: nil, cookieLoss: false))
  #expect(throws: RegionValidationError.self) {
    try page.validateRegions(deep, shallow, saved: nil, cookieLoss: false, interactiveExamples: [two])
  }
  var form = shallow, unreadable = shallow
  form.auth.form = true
  unreadable.auth.readable = false
  for invalid in [deep, form, unreadable, try sample([one], text: "Missing"),
                  try sample([one], url: "https://fixture.invalid/elsewhere")] {
    #expect(throws: RegionValidationError.self) {
      try page.validateRegions(shallow, invalid, saved: nil, cookieLoss: false)
    }
  }
  var saved = page
  saved.auth.learned = .member
  var guest = shallow
  guest.auth.control = .guest
  #expect(throws: RegionValidationError.self) {
    try page.validateRegions(guest, guest, saved: saved, cookieLoss: true)
  }
  saved.baseline = try sample([one], url: "https://fixture.invalid/accepted")
  #expect(throws: RegionValidationError.self) {
    try page.validateRegions(shallow, shallow, saved: saved, cookieLoss: false)
  }
  for keys in [[], [one, one], [two, one], [one + "?x"], ["bad"], [one + String(repeating: "1", count: 4096)]] {
    #expect(Capture.links(status: 200, finalURL: page.url.absoluteString, keys: keys, listText: "", policy: policy) == nil)
  }
  let maximum = one + String(repeating: "1", count: 4096 - one.utf8.count)
  #expect(rule.validInventory([maximum]))
  #expect(!rule.validInventory([maximum + "1"]))
  #expect(rule.validInventory((0..<500).map { one + String($0) }.sorted()))
  #expect(!rule.validInventory((0...500).map { one + String($0) }.sorted()))

  // The automated path alone seeds history. A failed notice write rolls
  // back promotion and does not publish effects.
  let stored = try store.addPage(name: page.name, url: page.url, mode: .newLinks, phrase: nil,
    intervalSeconds: nil, options: page.options, at: Date())
  var now = Date(timeIntervalSince1970: 1000)
  var errors: [String] = []
  let checks = CheckRunner(store: store, loader: loader, effects: effects, now: { now }, reportFailure: { errors.append($0) })
  let navigation = try draft.transport(at: now)
  let invalid = await checks.check(navigation)
  #expect(invalid == .internalError && loader.calls == 2)
  #expect(errors.count == 1)
  errors.removeAll()
  func read() throws -> PageRecord { try #require(try store.page(stored.id)) }
  func visit(_ capture: Capture, expecting deferral: CheckDeferral? = nil) async throws {
    now.addTimeInterval(61)
    loader.results = [.loaded(capture), .loaded(capture)]
    let before = try read()
    let result = await checks.check(before)
    #expect(result == deferral)
  }
  try await visit(shallow)
  try await visit(deep)
  let pending = try read()
  loader.results = Array(repeating: .obscured, count: 4)
  let interrupted = await checks.check(pending)
  #expect(interrupted == .obscured)
  #expect(try read() == pending)
  try store.exec("CREATE TRIGGER reject_notice BEFORE INSERT ON delivery BEGIN SELECT RAISE(ABORT,'synthetic notice'); END")
  try await visit(deep, expecting: .internalError)
  #expect(try read() == pending)
  #expect(errors.count == 1 && errors[0].contains("synthetic notice"))
  #expect(effects.decisions.count == 2)
  try store.exec("DROP TRIGGER reject_notice")
  try await visit(deep)
  let card = try #require(try read().openChange)
  try store.markSeen(pageID: stored.id, changeID: card.id, revision: card.revision, at: now)
  try await visit(shallow)
  try await visit(deep)
  #expect(effects.decisions.last?.outcome == .unchanged(rebaseline: nil))
  #expect(try read().pendingLinks.isEmpty)
  #expect(try store.noticeHeads().isEmpty)
}

@MainActor @Test func postMismatchRetriesOneWholePairBeforeRecordingAnOutcome() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-post-retry-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let rule = try JSONDecoder().decode(LinkRule.self, from: Data("""
    {"version":1,"scope":["main"],"rows":"statusLinks","role":"first","origin":"https://fixture.invalid",
     "path":["sample","status",""],"index":2,"kind":"digits","ignoreQuery":false}
    """.utf8))
  let options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
    requiredText: nil, scrolling: .stayAtTop, linkRule: rule))
  let url = try #require(URL(string: "https://fixture.invalid/sample"))
  let page = try store.addPage(name: "Synthetic", url: url, mode: .newLinks, phrase: nil,
    intervalSeconds: nil, options: options, at: Date())
  let one = "https://fixture.invalid/sample/status/1", two = "https://fixture.invalid/sample/status/2"
  func sample(_ keys: [String], landing: String? = nil) throws -> LoadResult {
    var value = try #require(Capture.links(status: 200, finalURL: landing ?? url.absoluteString,
      keys: keys, listText: "", policy: CapturePolicy(options: options)))
    value.auth = AuthEvidence(form: false, control: .absent)
    value.auth.readable = true
    return .loaded(value)
  }
  let short = try sample([one]), long = try sample([one, two])
  let loader = ScriptedLoader([short, long, short, short])
  let effects = Effects()
  var samples = 0
  let runner = CheckRunner(store: store, loader: loader, effects: effects, now: Date.init,
    reportFailure: { Issue.record("\($0)") })
  runner.readCookies = { _, reply in samples += 1; reply([]) }
  #expect(await runner.check(page) == nil)
  let seeded = try #require(try store.page(page.id))
  #expect(loader.calls == 4 && samples == 4 && effects.decisions.count == 1)
  #expect(seeded.baseline?.linkKeys == [one] && seeded.consecutiveFailures == 0)
  #expect(try store.seenLinks(pageID: page.id, among: [two]).isEmpty)
  loader.results = [short, long, long, short]
  #expect(await runner.check(seeded) == nil)
  let failed = try #require(try store.page(page.id))
  #expect(loader.calls == 8 && effects.decisions.count == 2)
  #expect(failed.consecutiveFailures == 1 && failed.baseline == seeded.baseline)
  #expect(failed.openChange == nil && failed.pendingLinks.isEmpty)
  loader.results = [short, try sample([two], landing: "https://fixture.invalid/other"), long, long]
  #expect(await runner.check(failed) == nil)
  #expect(loader.calls == 10 && effects.decisions.count == 3)
  #expect(try store.page(page.id)?.consecutiveFailures == 2)
}

@MainActor final class ScriptedLoader: PageLoading {
  var results: [LoadResult]
  var policies: [CapturePolicy] = []
  var calls = 0
  var onLoad: (() -> Void)?
  init(_ results: [LoadResult]) { self.results = results }
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult {
    policies.append(policy)
    calls += 1
    onLoad?()
    return results.removeFirst()
  }
}
@MainActor final class Effects: CheckEffects {
  var decisions: [CheckDecision] = []
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {
    decisions.append(decision)
  }
}
@MainActor private final class OverlapLoader: PageLoading {
  var started = 0
  var waiting: [CheckedContinuation<Void, Never>] = []
  var finished: [Int] = []
  var released = false
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult {
    started += 1
    let index = started
    if !released { await withCheckedContinuation { waiting.append($0) } }
    finished.append(index)
    return .loaded(
      Capture.make(status: 200, finalURL: url.absoluteString, rawText: "synthetic \(index)", rawImages: []))
  }
}
@MainActor @Test func editedScrollAndRegionPoliciesDiscardBothObsoleteOutcomes() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-policy-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(), url = try #require(URL(string: "https://fixture.invalid"))
  let load = LoadResult.loaded(.make(status: 200, finalURL: url.absoluteString, rawText: "Synthetic", rawImages: []))
  for mode in Scrolling.allCases {
    for result in [load, .obscured] {
      let rules = RegionRules(watch: "main")
      let initial = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
        requiredText: nil, regions: rules, scrolling: mode))
      let updated = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
        requiredText: nil, regions: mode == .fullPage ? .init(watch: "article") : rules, scrolling: .fullPage))
      let page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil,
        intervalSeconds: nil, options: initial, at: now)
      let loader = ScriptedLoader([result, load])
      loader.onLoad = { [weak loader] in
        guard loader?.calls == 1 else { return }
        do {
          try store.updatePage(pageID: page.id, name: page.name, url: url, mode: .any,
            phrase: nil, intervalSeconds: nil, options: updated, at: now)
        } catch { Issue.record("\(error)") }
      }
      let effects = Effects()
      let runner = CheckRunner(store: store, loader: loader, effects: effects, now: { now },
        reportFailure: { Issue.record("\($0)") })
      #expect(await runner.check(page) == nil)
      #expect(loader.policies == Array(repeating: CapturePolicy(options: initial), count: 2))
      #expect(effects.decisions.isEmpty)
      let saved = try #require(try store.page(page.id))
      #expect(saved.options == updated && saved.lastCheckAt == nil && saved.baseline == nil)
    }
  }
}

@MainActor @Test func runnerStartsBothLoadsBeforeEitherFinishes() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-runner-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(
    name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
    phrase: nil, intervalSeconds: nil, at: time)
  let loader = OverlapLoader()
  let effects = Effects()
  let runner = CheckRunner(
    store: store, loader: loader, effects: effects, now: { time },
    reportFailure: { _ in Issue.record("Unexpected store error") })
  let task = Task { await runner.check(page) }
  for _ in 0..<2000 where loader.waiting.count < 2 { await Task.yield() }
  #expect(loader.started == 2)
  guard loader.waiting.count == 2 else {
    task.cancel()
    loader.released = true
    for continuation in loader.waiting { continuation.resume() }
    _ = await task.value
    return
  }
  loader.waiting[1].resume()
  for _ in 0..<2000 where !loader.finished.contains(2) { await Task.yield() }
  #expect(loader.finished == [2])
  loader.waiting[0].resume()
  #expect(await task.value == nil)
  // Completion order must not change sample order. Neither disputed line is accepted.
  #expect(effects.decisions.last?.diagnosticSample?.textLines == ["synthetic 2"])
  #expect(try store.page(page.id)?.baseline?.textLines == [])
}
@MainActor @Test func runnerLoadsTwiceAndRecordsAFailure() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-runner-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(
    name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
    phrase: nil, intervalSeconds: nil, at: time)
  let loader = ScriptedLoader([.failed(.network("synthetic")), .failed(.timeout)])
  let effects = Effects()
  let runner = CheckRunner(
    store: store, loader: loader, effects: effects, now: { time },
    reportFailure: { _ in Issue.record("Unexpected store error") })
  #expect(await runner.check(page) == nil)
  #expect(loader.calls == 2)
  #expect(try store.page(page.id)?.consecutiveFailures == 1)
  #expect(try store.page(page.id)?.failureKind == .network)
  #expect(effects.decisions.count == 1)
}
@MainActor @Test func runnerDiscardsEditedPage() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-runner-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let url = try #require(URL(string: "https://example.invalid"))
  let page = try store.addPage(
    name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: time)
  let capture = Capture.make(
    status: 200, finalURL: url.absoluteString, rawText: "synthetic", rawImages: [])
  let loader = ScriptedLoader([.loaded(capture), .loaded(capture)])
  loader.onLoad = { try? store.setPaused(true, pageID: page.id, at: time) }
  let effects = Effects()
  let runner = CheckRunner(
    store: store, loader: loader, effects: effects, now: { time },
    reportFailure: { _ in Issue.record("Unexpected store error") })
  #expect(await runner.check(page) == nil)
  #expect(try store.page(page.id)?.baseline == nil)
  #expect(effects.decisions.isEmpty)
}
@MainActor final class CancellableLoader: PageLoading {
  var started = 0
  var cancelled = 0
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult {
    started += 1
    do {
      try await Task.sleep(for: .seconds(2))
    } catch {
      if Task.isCancelled { cancelled += 1 }
    }
    return .failed(.timeout)
  }
}
@MainActor @Test func runnerCancellationDoesNotWrite() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-runner-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(
    name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
    phrase: nil, intervalSeconds: nil, at: time)
  let loader = CancellableLoader()
  let effects = Effects()
  let runner = CheckRunner(
    store: store, loader: loader, effects: effects, now: { time },
    reportFailure: { _ in Issue.record("Unexpected store error") })
  let clock = ContinuousClock()
  // Measure the runner's start, excluding time queued behind other main-actor tests.
  let (starts, started) = AsyncStream.makeStream(of: ContinuousClock.Instant.self)
  let task = Task {
    started.yield(clock.now)
    started.finish()
    return await runner.check(page)
  }
  var iterator = starts.makeAsyncIterator()
  let startDeadline = try #require(await iterator.next()) + .seconds(1)
  while loader.started < 2 && clock.now < startDeadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(loader.started == 2)
  task.cancel()
  let cancellationDeadline = clock.now + .seconds(1)
  while loader.cancelled < 2 && clock.now < cancellationDeadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(loader.cancelled == 2)
  #expect(await task.value == nil)
  #expect(try store.page(page.id)?.lastCheckAt == nil)
  #expect(effects.decisions.isEmpty)
  #expect(try store.noticeHeads().isEmpty)
}
@MainActor @Test func runnerDiscardsNoiseAndSignInEdits() async throws {
  for signIn in [false, true] {
    let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-runner-\(UUID())")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let time = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid"))
    let initial = try store.addPage(
      name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: time)
    let capture = Capture.make(
      status: 200, finalURL: url.absoluteString, rawText: "synthetic", rawImages: [])
    if !signIn {
      let baseline = Capture.make(
        status: 200, finalURL: url.absoluteString, rawText: "old", rawImages: [])
      let d = Comparison.difference(from: baseline, to: capture, noise: Noise())
      _ = try store.apply(
        CheckDecision(
          outcome: .baselineCaptured(baseline), observedLandingKey: baseline.locationKey,
          newNoise: Noise(), postFailureAlert: false, postRecoveryNotice: false), to: initial.id,
        expectedRevision: initial.revision, at: time)
      _ = try store.apply(
        CheckDecision(
          outcome: .changed(capture, d), observedLandingKey: capture.locationKey, newNoise: Noise(),
          postFailureAlert: false, postRecoveryNotice: false), to: initial.id,
        expectedRevision: initial.revision, at: time)
    }
    let page = try #require(try store.page(initial.id))
    let loader = ScriptedLoader([.loaded(capture), .loaded(capture)])
    var edited = false
    loader.onLoad = {
      guard !edited else { return }
      edited = true
      if signIn {
        try? store.requestCheckAfterSignIn(pageID: page.id, at: time)
      } else {
        try? store.ignore(value: "synthetic", kind: .text, pageID: page.id, changeID: page.openChange!.id, revision: page.openChange!.revision, at: time)
      }
    }
    let effects = Effects()
    let runner = CheckRunner(
      store: store, loader: loader, effects: effects, now: { time },
      reportFailure: { _ in Issue.record("Unexpected store error") })
    #expect(await runner.check(page) == nil)
    #expect(try store.page(page.id)?.baseline == page.baseline)
    #expect(effects.decisions.isEmpty)
  }
}
@MainActor @Test func vetoDuringLoadPreventsAnAnchor() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-veto-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
    mode: .any, phrase: nil, intervalSeconds: nil, at: time)
  let key = "Deliver to Synthetic " + String(repeating: "0", count: 5)
  let result = LoadResult.loaded(.make(status: 200, finalURL: page.url.absoluteString, documents: [key],
    rawImages: [], policy: .init(), deliveryHint: .init(line: key, index: 0, path: ["nav:1:nav", "button:1:"])))
  let loader = ScriptedLoader([result, result])
  loader.onLoad = {
    guard loader.calls == 1 else { return }
    do { try store.setDeliveryLearning(false, pageID: page.id, expectedRevision: page.revision, at: time) }
    catch { Issue.record("\(error)") }
  }
  defer { loader.onLoad = nil }
  let effects = Effects()
  let runner = CheckRunner(store: store, loader: loader, effects: effects, now: { time },
                           reportFailure: { Issue.record("\($0)") })
  #expect(await runner.check(page) == nil)
  let saved = try #require(try store.page(page.id))
  #expect(saved.lineRules.deliveryStopped == true && saved.lineRules.delivery == nil && saved.baseline == nil)
  #expect(effects.decisions.isEmpty)
}

@MainActor @Test func runnerReportsStoreFailure() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-runner-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  let writer = try Store.open(paths.database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let page = try writer.addPage(
    name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
    phrase: nil, intervalSeconds: nil, at: time)
  let reader = try Store.open(paths.database, mode: .readOnly)
  let loader = ScriptedLoader([.failed(.timeout), .failed(.timeout)])
  let effects = Effects()
  var failures: [String] = []
  let runner = CheckRunner(
    store: reader, loader: loader, effects: effects, now: { time },
    reportFailure: { failures.append($0) })
  #expect(await runner.check(page) == .internalError)
  #expect(failures.count == 1)
  #expect(effects.decisions.isEmpty)
}
@MainActor @Test func runnerSignInRequiresConfirmationThenUpdatesOpenChange() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-runner-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var time = Date(timeIntervalSince1970: 1000)
  let url = try #require(URL(string: "https://example.invalid"))
  let page = try store.addPage(
    name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: time)
  let base = Capture.make(status: 200, finalURL: url.absoluteString, rawText: "old", rawImages: [])
  let changed = Capture.make(
    status: 200, finalURL: url.absoluteString, rawText: "new", rawImages: [])
  let newer = Capture.make(
    status: 200, finalURL: url.absoluteString, rawText: "newer", rawImages: [])
  let loader = ScriptedLoader([
    .loaded(base), .loaded(base), .loaded(changed), .loaded(changed), .loaded(changed),
    .loaded(changed), .loaded(newer), .loaded(newer), .loaded(newer), .loaded(newer),
  ])
  let effects = Effects()
  let runner = CheckRunner(
    store: store, loader: loader, effects: effects, now: { time },
    reportFailure: { _ in Issue.record("Unexpected store error") })
  #expect(await runner.check(page) == nil)
  try store.requestCheckAfterSignIn(pageID: page.id, at: time)
  #expect(await runner.check(try #require(try store.page(page.id))) == nil)
  #expect(effects.decisions.last?.outcome == .pending)
  time.addTimeInterval(60)
  #expect(await runner.check(try #require(try store.page(page.id))) == nil)
  guard case .changed = effects.decisions.last?.outcome else {
    Issue.record("Expected confirmed change")
    return
  }
  try store.requestCheckAfterSignIn(pageID: page.id, at: time)
  #expect(await runner.check(try #require(try store.page(page.id))) == nil)
  #expect(effects.decisions.last?.outcome == .pending)
  var projected = changed
  projected.singleDocument = nil
  #expect(try store.page(page.id)?.openChange?.capture == projected)
  time.addTimeInterval(60)
  #expect(await runner.check(try #require(try store.page(page.id))) == nil)
  guard case .changeUpdated = effects.decisions.last?.outcome else {
    Issue.record("Expected existing change update")
    return
  }
  #expect(try store.page(page.id)?.openChange != nil)
}
/// Reads a seconds clock when a load starts, as a page with a countdown would show it.
@MainActor private final class ClockLoader: PageLoading {
  var second = 0
  var started = 0
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult {
    started += 1
    return .loaded(
      Capture.make(
        status: 200, finalURL: url.absoluteString, rawText: "synthetic\n00:00:0\(second)", rawImages: []))
  }
}
@MainActor @Test func runnerStaggersTheSecondLoadSoAClockIsLearnedAsNoise() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-runner-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(
    name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
    phrase: nil, intervalSeconds: nil, at: time)
  let loader = ClockLoader()
  let effects = Effects()
  var pauses: [Duration] = []
  var startedBeforePause: [Int] = []
  let runner = CheckRunner(
    store: store, loader: loader, effects: effects, now: { time },
    reportFailure: { _ in Issue.record("Unexpected store error") },
    secondLoadDelay: CheckRunner.defaultSecondLoadDelay,
    pause: { duration in
      pauses.append(duration)
      for _ in 0..<2000 where loader.started < 1 { await Task.yield() }
      startedBeforePause.append(loader.started)
      loader.second += 3
    })
  #expect(CheckRunner.defaultSecondLoadDelay == .seconds(3))
  #expect(await runner.check(page) == nil)
  #expect(pauses == [.seconds(3)])
  #expect(startedBeforePause == [1])
  #expect(loader.started == 2)
  #expect(effects.decisions.first?.newNoise.text == ["00:00:00", "00:00:03"])
  #expect(effects.decisions.first?.diagnosticSample?.textLines == ["synthetic", "00:00:03"])
  #expect(try store.page(page.id)?.baseline?.textLines == ["synthetic"])
  #expect(try store.noise(pageID: page.id).isEmpty)
}
@MainActor @Test func runnerCancelledWhileWaitingStartsNoSecondLoad() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-runner-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(
    name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
    phrase: nil, intervalSeconds: nil, at: time)
  let loader = ClockLoader()
  let effects = Effects()
  var waiting = false
  let runner = CheckRunner(
    store: store, loader: loader, effects: effects, now: { time },
    reportFailure: { _ in Issue.record("Unexpected store error") },
    secondLoadDelay: .seconds(3),
    pause: { _ in
      waiting = true
      try await Task.sleep(for: .seconds(30))
    })
  let task = Task { await runner.check(page) }
  for _ in 0..<2000 where !waiting { await Task.yield() }
  #expect(waiting)
  task.cancel()
  _ = await task.value
  #expect(loader.started == 1)
  #expect(try store.page(page.id)?.lastCheckAt == nil)
  #expect(effects.decisions.isEmpty)
}

@MainActor @Test func transientOcclusionRestartsBothLoadsWithFreshEvidence() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-restart-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let url = try #require(URL(string: "https://fixture.invalid/"))
  let page = try store.addPage(name: "Synthetic", url: url, mode: .any,
    phrase: nil, intervalSeconds: nil, at: Date())
  func result(_ text: String) -> LoadResult {
    .loaded(.make(status: 200, finalURL: url.absoluteString, rawText: text, rawImages: []))
  }
  let loader = ScriptedLoader([result("Discard"), .obscured, result("Fresh"), result("Fresh")])
  let effects = Effects()
  var pauses: [Duration] = []
  var samples = 0
  let runner = CheckRunner(store: store, loader: loader, effects: effects, now: Date.init,
    reportFailure: { Issue.record("\($0)") }, secondLoadDelay: .seconds(3), pause: { pauses.append($0) })
  runner.readCookies = { _, reply in samples += 1; reply([]) }
  #expect(await runner.check(page) == nil)
  #expect(loader.calls == 4)
  #expect(pauses == [.seconds(3), .seconds(3), .seconds(3)])
  #expect(samples == 3)
  #expect(effects.decisions.count == 1)
  #expect(try store.page(page.id)?.baseline?.textLines == ["Fresh"])
}

@MainActor @Test(arguments: [false, true])
func interruptedPairStopsIfEditedOrCancelledDuringRetryDelay(cancel: Bool) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-retry-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://fixture.invalid/")),
    mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let loader = ScriptedLoader([.obscured, .obscured])
  let effects = Effects()
  var pauses = 0
  let runner = CheckRunner(store: store, loader: loader, effects: effects, now: Date.init,
    reportFailure: { Issue.record("\($0)") }, secondLoadDelay: .seconds(3), pause: { _ in
      pauses += 1
      guard pauses == 2 else { return }
      if cancel { withUnsafeCurrentTask { $0?.cancel() } }
      else { try store.setPaused(true, pageID: page.id, at: Date()) }
    })
  let task = Task { await runner.check(page) }
  #expect(await task.value == nil)
  #expect(pauses == 2)
  #expect(loader.calls == 2)
  #expect(effects.decisions.isEmpty)
  #expect(try store.page(page.id)?.lastCheckAt == nil)
}

@MainActor @Test func obscuredLoadDefersPairAndPreservesRealImageChanges() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-runner-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 1000)
  let url = try #require(URL(string: "https://example.invalid/"))
  let page = try store.addPage(name: "Synthetic", url: url, mode: .any,
    phrase: nil, intervalSeconds: nil, at: now)
  let image = url.appending(path: "synthetic.svg").absoluteString
  let full = LoadResult.loaded(.make(status: 200, finalURL: url.absoluteString,
    rawText: "Fixture", rawImages: [image]))
  let empty = LoadResult.loaded(.make(status: 200, finalURL: url.absoluteString,
    rawText: "Fixture", rawImages: []))
  let effects = Effects()
  func visit(_ first: LoadResult, _ second: LoadResult) async throws -> PageRecord {
    let before = try #require(try store.page(page.id))
    let deferred = first == .obscured || second == .obscured
    // A persistent interruption must exhaust exactly one fresh pair.
    let loader = ScriptedLoader(deferred ? [first, second, first, second] : [first, second])
    let runner = CheckRunner(store: store, loader: loader, effects: effects,
      now: { now }, reportFailure: { Issue.record("\($0)") })
    let completed = await runner.check(before)
    #expect(loader.results.isEmpty)
    #expect(completed == (deferred ? .obscured : nil))
    let after = try #require(try store.page(page.id))
    if deferred { #expect(after == before) }
    now.addTimeInterval(300)
    return after
  }
  _ = try await visit(.obscured, empty)
  #expect(effects.decisions.isEmpty)
  _ = try await visit(full, full)
  _ = try await visit(empty, .obscured)
  _ = try await visit(.obscured, .obscured)
  let pending = try await visit(empty, empty)
  #expect(pending.pendingSince != nil && pending.openChange == nil)
  _ = try await visit(.obscured, full)
  let confirmed = try await visit(empty, empty)
  #expect(confirmed.openChange?.difference.removedImages == [image])
  _ = try await visit(full, .obscured)
  #expect(effects.decisions.count == 3)
  #expect(try store.noise(pageID: page.id).isEmpty)
}

@MainActor @Test(arguments: [WatchMode.any, .textAppears, .textDisappears])
func dismissedChangeRequiresFreshChecks(mode: WatchMode) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-dismiss-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 1000)
  let url = try #require(URL(string: "https://example.invalid/"))
  let id = try store.addPage(name: "Synthetic", url: url, mode: mode,
    phrase: mode == .any ? nil : "Target", intervalSeconds: nil, at: now).id
  let effects = Effects()
  func visit(_ text: String, dismissDuringLoad: Bool = false) async throws -> PageRecord {
    let page = try #require(try store.page(id))
    now = try #require(page.nextCheckAt)
    let load = LoadResult.loaded(.make(status: 200, finalURL: url.absoluteString, rawText: text, rawImages: []))
    let loader = ScriptedLoader([load, load])
    if dismissDuringLoad {
      let card = try #require(page.openChange)
      loader.onLoad = { [weak loader] in
        loader?.onLoad = nil
        do { try store.dismissFalseAlert(pageID: id, changeID: card.id, revision: card.revision, at: now) }
        catch { Issue.record("\(error)") }
      }
    }
    let runner = CheckRunner(store: store, loader: loader, effects: effects, now: { now },
      reportFailure: { Issue.record("\($0)") })
    #expect(await runner.check(page) == nil)
    return try #require(try store.page(id))
  }
  let accepted = mode == .textDisappears ? "Target" : "Home"
  let changed = mode == .textDisappears ? "Home" : "Target"
  let original = try await visit(accepted)
  _ = try await visit(changed)
  let confirmed = try await visit(changed)
  #expect(confirmed.openChange != nil && confirmed.pendingSince == nil)
  let count = effects.decisions.count
  let dismissed = try await visit(changed, dismissDuringLoad: true)
  #expect(dismissed.nextCheckAt == now && dismissed.openChange == nil)
  #expect(dismissed.revision == confirmed.revision + 1 && effects.decisions.count == count)
  let quiet = try await visit(accepted)
  #expect(quiet.openChange == nil && quiet.pendingSince == nil && quiet.baseline == original.baseline)
  let waiting = try await visit(changed)
  #expect(waiting.openChange == nil && waiting.pendingSince == now)
  let reopened = try await visit(changed)
  #expect(reopened.openChange != nil && reopened.openChange?.id != confirmed.openChange?.id)
}

@MainActor @Test func phraseRetrySurvivesRestartAndProtectsCard() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-retry-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let db = TripwirePaths(home: home).database
  let store = try Store.open(db, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 1000)
  let url = try #require(URL(string: "https://example.invalid/"))
  let page = try store.addPage(name: "Synthetic", url: url, mode: .textAppears, phrase: "Target",
    intervalSeconds: nil, at: now)
  let effects = Effects()
  func visit(_ a: String, _ b: String) async throws -> PageRecord {
    let reopened = try Store.open(db, mode: .readWriteExisting)
    let current = try #require(try reopened.page(page.id))
    now = try #require(current.nextCheckAt)
    let loader = ScriptedLoader([a, b].map {
      .loaded(.make(status: 200, finalURL: url.absoluteString, rawText: $0, rawImages: []))
    })
    let runner = CheckRunner(store: reopened, loader: loader, effects: effects,
      now: { now }, reportFailure: { Issue.record("\($0)") })
    #expect(await runner.check(current) == nil)
    return try #require(try reopened.page(page.id))
  }
  _ = try await visit("Home", "Home")
  _ = try await visit("Target", "Target")
  let confirmed = try await visit("Target", "Target")
  let card = try #require(confirmed.openChange)
  let retry = try await visit("Home", "Target")
  #expect(retry.pendingSince == now && retry.consecutiveFailures == 0)
  try store.requestCheck(pageID: page.id, at: now)
  #expect(try store.page(page.id)?.nextCheckAt == now.addingTimeInterval(60))
  for count in 1...3 {
    let failed = try await visit("Target", "Home")
    #expect(failed.consecutiveFailures == count && failed.openChange == card)
    #expect(failed.failureKind == .unstable && failed.pendingSince == nil)
    #expect(effects.decisions.last?.postFailureAlert == (count == 3))
  }
  let recovered = try await visit("Target", "Target")
  #expect(recovered.consecutiveFailures == 0 && recovered.openChange == card)
  #expect(effects.decisions.last?.postRecoveryNotice == true)
  let waiting = try await visit("Home", "Target")
  #expect(waiting.pendingSince != nil)
  for source in ["user", "auto"] {
    try store.run("INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,'text',?,?,?)",
      [.int(page.id), .text(source), .text(source), .date(now)])
  }
  try store.exec("""
    CREATE TRIGGER synthetic_failure BEFORE DELETE ON noise
    BEGIN SELECT RAISE(ABORT, 'synthetic transaction failure'); END
    """)
  #expect(throws: StoreError.self) { try store.sessionBoundary(at: now) }
  #expect(try store.page(page.id) == waiting)
  #expect(try store.noise(pageID: page.id).count == 2)
  try store.exec("DROP TRIGGER synthetic_failure")
  try store.sessionBoundary(at: now)
  #expect(try store.noise(pageID: page.id).map(\.source) == [.user])
  let after = try #require(try store.page(page.id))
  #expect(after.pendingSince == nil && after.confirmation == ConfirmationState())
  #expect(after.openChange == card && after.baseline == confirmed.baseline)
  #expect(try store.apply(effects.decisions.last!, to: page.id, expectedRevision: waiting.revision, at: now) == nil)
}

@MainActor @Test func failedPhraseRetryAtEnteredAddressWaitsForRegularCheck() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-retry-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let db = TripwirePaths(home: home).database
  let store = try Store.open(db, mode: .readWrite)
  let origin = Date(timeIntervalSince1970: 1000)
  let entered = try #require(URL(string: "https://example.invalid/"))
  let redirected = entered.appending(path: "other")
  let added = try store.addPage(name: "Synthetic", url: entered, mode: .textAppears,
    phrase: "Target", intervalSeconds: 3600, at: origin)
  func visit(_ url: URL, disagree: Bool) async throws -> PageRecord {
    let writer = try Store.open(db, mode: .readWriteExisting)
    let page = try #require(try writer.page(added.id))
    let now = try #require(page.nextCheckAt)
    let loader = ScriptedLoader(["Home", disagree ? "Target" : "Home"].map {
      .loaded(.make(status: 200, finalURL: url.absoluteString, rawText: $0, rawImages: []))
    })
    let runner = CheckRunner(store: writer, loader: loader, effects: Effects(), now: { now },
      reportFailure: { Issue.record("\($0)") })
    #expect(await runner.check(page) == nil)
    return try #require(try Store.open(db, mode: .readWriteExisting).page(page.id))
  }
  _ = try await visit(redirected, disagree: false)
  let first = try await visit(redirected, disagree: true)
  #expect(first.nextCheckAt == origin.addingTimeInterval(3660))
  let failed = try await visit(entered, disagree: true)
  #expect(failed.failureKind == .unstable && failed.revision == first.revision)
  #expect(failed.confirmation.phraseRetry == true && failed.pendingSince == nil)
  #expect(failed.nextCheckAt == origin.addingTimeInterval(7200))
  let repeated = try await visit(redirected, disagree: true)
  #expect(repeated.consecutiveFailures == 2 && repeated.nextCheckAt == origin.addingTimeInterval(10800))
}

@MainActor @Test func legacyPhraseRequiresAgreedPairAfterSeenAndRestart() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-upgrade-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let db = TripwirePaths(home: home).database
  let store = try Store.open(db, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 1000)
  let url = try #require(URL(string: "https://example.invalid"))
  let page = try store.addPage(name: "Synthetic", url: url, mode: .textAppears, phrase: "find me",
    intervalSeconds: nil, at: now)
  let legacy = try StoreJSON.decode(Capture.self, from:
    #"{"status":200,"finalURL":"https://example.invalid","textLines":["find","me"],"imageURLs":[]}"#)
  try store.saveBaseline(page.id, capture: legacy, at: now)
  var change = Difference()
  change.phrase = .appeared
  change.watchedText = page.phrase
  try store.run("INSERT INTO changes(page_id,detected_at,updated_at,capture,difference) VALUES(?,1,1,?,?)",
    [.int(page.id), .text(try StoreJSON.encode(legacy)), .text(try StoreJSON.encode(change))])
  let policy = CapturePolicy(phrase: page.phrase)
  let effects = Effects()
  func visit(_ docs: [String], reason: String? = nil) async throws -> PageRecord {
    let reopened = try Store.open(db, mode: .readWriteExisting)
    let current = try #require(try reopened.page(page.id))
    now = try #require(current.nextCheckAt)
    let load = LoadResult.loaded(.make(status: 200, finalURL: url.absoluteString,
      documents: docs, rawImages: [], policy: policy, reason: reason))
    let loader = ScriptedLoader([load, load])
    let runner = CheckRunner(store: reopened, loader: loader, effects: effects,
      now: { now }, reportFailure: { Issue.record("\($0)") })
    #expect(await runner.check(current) == nil)
    #expect(loader.policies == [policy, policy])
    return try #require(try reopened.page(page.id))
  }
  let split = ["find", "me"]
  let blocked = try await visit(split)
  let card = try #require(blocked.openChange)
  #expect(blocked.failureKind == .unstable && blocked.baseline == legacy)
  try store.markSeen(pageID: page.id, changeID: card.id, revision: card.revision, at: now)
  let failed = try await visit(split, reason: "page did not settle")
  #expect(failed.baseline == legacy)
  let reset = try await visit(split)
  #expect(reset.baseline?.match("find me") == false && reset.openChange == nil)
  #expect(try store.events(pageID: page.id).contains { $0.text.contains("each document") })
  let clipped = [String(repeating: "x", count: 501) + " find\nme"]
  let pending = try await visit(clipped)
  #expect(pending.pendingSince != nil)
  let interrupted = try await visit(clipped, reason: "page did not settle")
  #expect(interrupted.pendingSince == nil && interrupted.openChange == nil)
  let fresh = try await visit(clipped)
  #expect(fresh.pendingSince != nil && fresh.openChange == nil)
  let confirmed = try await visit(clipped)
  #expect(confirmed.openChange?.difference.phrase == .appeared)
}

@MainActor @Test func cookieEvidenceIsScopedBoundedAndCommittedWithItsWatch() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-cookies-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  let url = try #require(URL(string: "https://example.invalid/a/b"))
  func cookie(_ name: String = "Synthetic", domain: String = ".EXAMPLE.INVALID", path: String = "/a",
              expires: Date? = nil, secure: Bool = true, httpOnly: Bool = true) -> CookieIdentity? {
    CookieIdentity(name: name, domain: domain, path: path, secure: secure, httpOnly: httpOnly,
                   expires: expires, at: now, url: url)
  }
  let original = try #require(cookie())
  let other = try #require(cookie("Other"))
  #expect(cookie(domain: "example.invalid", expires: now.addingTimeInterval(60)) == original)
  #expect(cookie(domain: "invalid") == nil && cookie(domain: "sub.example.invalid") == nil)
  #expect(cookie(path: "/a/bc") == nil && cookie(path: "/a/") != nil && cookie(path: "/a/b") != nil)
  #expect(cookie(expires: now) == nil && cookie(secure: false) == nil && cookie(httpOnly: false) == nil)
  let watch = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let second = try store.addPage(name: "Second", url: #require(URL(string: "https://example.invalid/a/c")),
                                 mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  func load(_ url: URL, _ control: AccountControl?) -> LoadResult {
    var c = Capture.make(status: 200, finalURL: url.absoluteString, rawText: "Synthetic", rawImages: [])
    c.auth = AuthEvidence(form: false, control: control)
    return .loaded(c)
  }
  let loader = ScriptedLoader([])
  let effects = Effects()
  let runner = CheckRunner(store: store, loader: loader, effects: effects, now: { now },
                           reportFailure: { Issue.record(Comment(rawValue: $0)) })
  func check(_ control: AccountControl?, before: Set<CookieIdentity>?, after: Set<CookieIdentity>?) async throws -> PageRecord {
    var samples = [before, after]
    runner.readCookies = { _, send in send(samples.removeFirst()) }
    let pair = load(url, control)
    loader.results = [pair, pair]
    let page = try #require(try store.page(watch.id))
    let completed = await runner.check(page)
    #expect(completed == nil && samples.isEmpty)
    return try #require(try store.page(watch.id))
  }
  _ = try await check(.member, before: [other], after: [original])
  #expect(store.cookieCandidates[watch.id] == [original])
  _ = try await check(.member, before: nil, after: [other])
  #expect(store.cookieCandidates[watch.id] == [original])
  for samples: (Set<CookieIdentity>?, Set<CookieIdentity>?) in [([original], []), ([], [original]), ([], nil), (nil, [])] {
    let page = try await check(.absent, before: samples.0, after: samples.1)
    #expect(!page.auth.possible && page.auth.learned == .member)
  }
  let unknown = try await check(nil, before: [], after: [])
  #expect(!unknown.auth.possible)
  let lost = try await check(.absent, before: [], after: [])
  #expect(lost.auth.possible && lost.auth.learned == .member)
  var late: (@MainActor (Set<CookieIdentity>?) -> Void)?
  var count = 0
  runner.readCookies = { _, send in
    count += 1
    if count == 1 { late = send } else { send([other]) }
  }
  let member = load(url, .member)
  loader.results = [member, member]
  _ = await runner.check(lost)
  late?([])
  #expect(count == 2 && store.cookieCandidates[watch.id] == [original])
  late = nil
  runner.readCookies = { _, send in late = send }
  let calls = loader.calls
  let cancelled = Task { await runner.check(second) }
  for _ in 0..<1000 where late == nil { await Task.yield() }
  #expect(late != nil)
  cancelled.cancel()
  _ = await cancelled.value
  late?([other])
  #expect(loader.calls == calls && store.cookieCandidates[second.id] == nil)
  var callbacks: [URL: @MainActor (Set<CookieIdentity>?) -> Void] = [:]
  runner.readCookies = { request, send in callbacks[request] = send }
  let sibling = load(second.url, .member)
  loader.results = [sibling, sibling, member, member]
  let siblingTask = Task { await runner.check(second) }
  let watchTask = Task { await runner.check(lost) }
  for _ in 0..<1000 where callbacks.count != 2 { await Task.yield() }
  try #require(callbacks.count == 2)
  callbacks.removeValue(forKey: second.url)?([original])
  for _ in 0..<1000 where callbacks[second.url] == nil { await Task.yield() }
  callbacks.removeValue(forKey: url)?([other])
  for _ in 0..<1000 where callbacks[url] == nil { await Task.yield() }
  callbacks[url]?([original])
  callbacks[second.url]?([other])
  _ = await (siblingTask.value, watchTask.value)
  #expect(store.cookieCandidates[second.id] == [other] && store.cookieCandidates[watch.id] == [original])
  try store.deletePage(pageID: second.id)
  #expect(store.cookieCandidates[second.id] == nil)
  store.forgetCookies()
  #expect(store.cookieCandidates.isEmpty)
}

@MainActor @Test func repeatedScopeResetRetainsRedirectAndRecoversImageOnlyEpisode() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-access-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let db = TripwirePaths(home: home).database
  var store = try Store.open(db, mode: .readWrite)
  let now = Date()
  let url = try #require(URL(string: "https://fixture.invalid/"))
  let landing = "https://fixture.invalid/landing"
  let key = try #require(CookieIdentity(name: "synthetic", domain: "fixture.invalid", path: "/",
    secure: true, httpOnly: true, expires: nil, at: now, url: url))
  var page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let id = page.id
  func commit(_ sample: Capture) throws -> PageRecord {
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
      first: .loaded(sample), second: .loaded(sample), beganAt: now, failuresBeforeAlert: 3)
    return try #require(try store.apply(decision, to: id, expectedRevision: page.revision, at: now, memberCookies: [key]))
  }
  var sample = Capture.make(status: 200, finalURL: landing, rawText: "Synthetic", rawImages: [])
  sample.auth = AuthEvidence(form: false, control: .member)
  page = try commit(sample)
  page = try commit(.make(status: 401, finalURL: landing, rawText: "", rawImages: []))
  let episode = try #require(page.auth.episode)
  for css in ["#one", "#two"] {
    let policy = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
      requiredText: nil, regions: .init(watch: css)))
    try store.updatePage(pageID: id, name: "Synthetic", url: url, mode: .any, phrase: nil,
      intervalSeconds: 120, options: policy, at: now)
    try store.sessionBoundary(at: now)
    page = try #require(try store.page(id))
    #expect(page.auth.episode == episode && page.auth.learned == .member)
    #expect(page.baseline == nil && page.retainedLocation == sample.locationKey)
    #expect(try store.noticeHead(id, channel: "auth") == episode.head(for: id))
    #expect(store.cookieCandidates[id] == [key])
  }
  store = try Store.open(db, mode: .readWriteExisting)
  page = try #require(try store.page(id))
  #expect(page.retainedLocation == sample.locationKey && page.auth.episode == episode)
  var image = Capture.make(status: 200, finalURL: landing, rawText: "", rawImages: ["https://fixture.invalid/image"])
  image.auth = sample.auth
  image.auth.readable = true
  let preview = PageRecord.preview(name: page.name, url: url, mode: .any, phrase: nil, interval: nil, options: page.options, at: now)
  #expect(try !preview.validateRegions(image, image, saved: page, cookieLoss: false))
  page = try commit(image)
  #expect(page.auth.episode == nil && page.retainedLocation == nil && page.baseline?.imageURLs == image.imageURLs)
}

@Test func livePairUsesBothLandingPoliciesAndRequiresReadablePhraseAgreement() throws {
  let url = try #require(URL(string: "https://fixture.invalid/"))
  func record(_ ignored: [String]) throws -> PageRecord {
    let options = try #require(WatchOptions(ignoredPageQueryNames: ignored, retainedImageQueryNames: [],
      requiredText: "Synthetic", regions: .init(watch: "#row")))
    return .preview(name: "Synthetic", url: url, mode: .textAppears, phrase: "needle", interval: nil, options: options, at: Date())
  }
  func sample(_ suffix: String, _ text: String = "Synthetic") -> Capture {
    var c = Capture.make(status: 200, finalURL: url.absoluteString + suffix, rawText: text, rawImages: [])
    c.auth = AuthEvidence(form: false, control: .absent)
    return c
  }
  let a = sample("?v=1"), b = sample("?v=2")
  for ignored in [true,false] {
    var saved = try record(ignored ? ["v"] : [])
    saved.baseline = a
    let draft = try record(ignored ? [] : ["v"])
    #expect(try !draft.validateRegions(a, a, saved: saved, cookieLoss: false))
    #expect(throws: RegionValidationError.self) { try draft.validateRegions(a, b, saved: saved, cookieLoss: false) }
    for bad in [sample("?v=1",""), sample("?v=1","Synthetic needle"), sample("unexpected"), sample("?v=1","other")] {
      #expect(throws: RegionValidationError.self) { try draft.validateRegions(a, bad, saved: saved, cookieLoss: false) }
    }
    var form = a
    form.auth.form = true
    #expect(throws: RegionValidationError.self) { try draft.validateRegions(a, form, saved: saved, cookieLoss: false) }
  }
}
