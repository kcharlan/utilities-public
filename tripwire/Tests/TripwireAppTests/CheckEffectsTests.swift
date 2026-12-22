import Foundation
import Testing
import TripwireCore
@testable import Tripwire

@MainActor @Test func committedFailureAndRecoveryHaveDistinctIdentifiers() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-effects-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let service = EffectsNotificationService()
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  let before = page
  let failure = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .failed(.timeout), second: nil, beganAt: Date(), failuresBeforeAlert: 1)
  page = try #require(try store.apply(failure, to: page.id, expectedRevision: page.revision, at: Date()))
  effects.checkFinished(before: before, after: page, decision: failure)
  await notifier.drain()
  let failureID = try #require(store.noticeHeads().first).id
  #expect(service.requests.map(\.identifier) == [failureID])
  let capture = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "synthetic", rawImages: [])
  let recovery = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(capture), second: .loaded(capture), beganAt: Date(), failuresBeforeAlert: 1)
  let after = try #require(try store.apply(recovery, to: page.id, expectedRevision: page.revision, at: Date()))
  effects.checkFinished(before: page, after: after, decision: recovery)
  await notifier.drain()
  let recoveryID = try #require(store.noticeHeads().first).id
  #expect(failureID != recoveryID)
  #expect(service.requests.map(\.identifier) == [failureID, recoveryID])
  #expect(service.removed == [failureID])
}

import UserNotifications
@MainActor final class EffectsNotificationService: NotificationService {
  func install(delegate: any UNUserNotificationCenterDelegate) {}
  var requests: [UNNotificationRequest] = []
  var removed: [String] = []
  var fail = false
  var hold = false
  var pending: CheckedContinuation<Void, Never>?
  var events: [String] = []
  var status: UNAuthorizationStatus = .authorized
  var delivered: [String: String] = [:]
  func authorizationStatus() async -> UNAuthorizationStatus { status }
  func requestAuthorization() async throws -> Bool { true }
  func post(_ request: UNNotificationRequest) async throws {
    if hold { await withCheckedContinuation { pending = $0 } }
    if fail { throw EffectsError.failed }
    requests.append(request); delivered[request.identifier] = request.content.title; events.append("post:\(request.content.title)")
  }
  func remove(identifiers: [String]) { removed.append(contentsOf: identifiers); for id in identifiers { scheduled.remove(id); delivered[id] = nil }; events.append("remove:\(identifiers[0])") }
  var scheduled: Set<String> = []
  func requestIDs() async -> Set<String> { scheduled.union(delivered.keys) }
  func registerCategories() {}
}
private enum EffectsError: Error { case failed }

@MainActor @Test func failedReplacementRemovesObsoleteDeliveryAndRemainsRetryable() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-replacement-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let service = EffectsNotificationService()
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  func apply(_ first: LoadResult, _ second: LoadResult?) throws -> (PageRecord, CheckDecision) {
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: first, second: second, beganAt: Date(), failuresBeforeAlert: 1)
    return (try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: Date())), decision)
  }
  var (after, decision) = try apply(.failed(.timeout), nil)
  effects.checkFinished(before: page, after: after, decision: decision); page = after
  await notifier.drain()
  var id = try #require(store.noticeHeads().first).id
  #expect(service.delivered[id] == "Couldn't check Synthetic")
  let capture = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "synthetic", rawImages: [])
  service.fail = true
  (after, decision) = try apply(.loaded(capture), .loaded(capture))
  effects.checkFinished(before: page, after: after, decision: decision); page = after
  await notifier.drain()
  #expect(service.delivered[id] == nil && notifier.lastError != nil)
  service.fail = false; await notifier.retry()
  id = try #require(store.noticeHeads().first).id
  #expect(service.delivered[id] == "Synthetic can be checked again")
  service.status = .denied
  (after, decision) = try apply(.failed(.timeout), nil)
  effects.checkFinished(before: page, after: after, decision: decision); page = after
  await notifier.drain()
  #expect(service.delivered[id] == nil && notifier.lastError != nil)
  service.status = .authorized; await notifier.retry()
  id = try #require(store.noticeHeads().first).id
  #expect(service.delivered[id] == "Couldn't check Synthetic" && notifier.lastError == nil)
}

@MainActor @Test func newFailureSupersedesRetryableRecovery() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-retry-recovery-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let service = EffectsNotificationService()
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  func apply(_ first: LoadResult, _ second: LoadResult?) throws -> (PageRecord, CheckDecision) {
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: first, second: second, beganAt: Date(), failuresBeforeAlert: 1)
    let after = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: Date()))
    return (after, decision)
  }
  var (after, decision) = try apply(.failed(.timeout), nil)
  effects.checkFinished(before: page, after: after, decision: decision); page = after
  await notifier.drain()
  let capture = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "synthetic", rawImages: [])
  service.fail = true
  (after, decision) = try apply(.loaded(capture), .loaded(capture))
  effects.checkFinished(before: page, after: after, decision: decision); page = after
  await notifier.drain()
  #expect(notifier.lastError != nil)
  service.fail = false
  service.hold = true
  let retry = Task { await notifier.retry() }
  for _ in 0..<1000 where service.pending == nil { await Task.yield() }
  #expect(service.pending != nil)
  (after, decision) = try apply(.failed(.timeout), nil)
  effects.checkFinished(before: page, after: after, decision: decision); page = after
  service.hold = false; service.pending?.resume()
  await retry.value; await notifier.drain()
  let ids = service.requests.map(\.identifier)
  #expect(Set(ids).count == 3)
  #expect(service.events == ["post:Couldn't check Synthetic", "remove:\(ids[0])", "post:Synthetic can be checked again", "remove:\(ids[1])", "remove:\(ids[1])", "post:Couldn't check Synthetic"])
  #expect(Set(service.delivered.keys) == [ids[2]])
  #expect(notifier.lastError == nil)
}

@MainActor @Test func staleFailureAcknowledgementCannotAffectNewEpisode() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-stale-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
  let notifier = UserNotifier(service: EffectsNotificationService())
  let effects = NotificationEffects(store: store, notifier: notifier)
  effects.model = model
  var shown = 0
  effects.showConsole = { shown += 1 }
  func fail(_ page: PageRecord) throws -> PageRecord {
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .failed(.timeout), second: nil, beganAt: Date(), failuresBeforeAlert: 1)
    return try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: Date()))
  }
  page = try fail(page)
  let oldEpisode = try #require(page.failureEpisodeID).uuidString
  let capture = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "synthetic", rawImages: [])
  let recovery = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(capture), second: .loaded(capture), beganAt: Date(), failuresBeforeAlert: 1)
  page = try #require(try store.apply(recovery, to: page.id, expectedRevision: page.revision, at: Date()))
  page = try fail(page)
  #expect(page.failureEpisodeID?.uuidString != oldEpisode)
  effects.route(page: page.id, episode: oldEpisode, id: "failure-\(page.id)", action: "acknowledge")
  #expect(try store.page(page.id)?.failureAcknowledged == false)
  effects.route(page: page.id, episode: oldEpisode, id: "failure-\(page.id)", action: UNNotificationDefaultActionIdentifier)
  effects.route(page: page.id, episode: try #require(page.failureEpisodeID).uuidString, id: "failure-\(page.id)", action: UNNotificationDefaultActionIdentifier)
  #expect(model.selection == page.id && shown == 2)
  effects.route(page: -1, episode: oldEpisode, id: "failure--1", action: UNNotificationDefaultActionIdentifier)
  #expect(shown == 2)
}

@MainActor @Test(arguments: [true, false])
func dismissalWithdrawsOnlyChangeNotices(scheduled: Bool) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-dismiss-effects-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 1000)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
    mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let service = EffectsNotificationService()
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  let model = try PagesModel(store: store, kick: {}, now: { now })
  effects.model = model
  model.recordChanged = { effects.changed(before: $0, after: $1) }
  for text in ["Old", "New", "New", nil] {
    now.addTimeInterval(61)
    let load = text.map { LoadResult.loaded(.make(status: 200, finalURL: page.url.absoluteString,
      rawText: $0, rawImages: [])) }
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
      first: load ?? .failed(.timeout), second: load, beganAt: now, failuresBeforeAlert: 1)
    let after = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now))
    effects.checkFinished(before: page, after: after, decision: decision)
    page = after
    await notifier.drain()
  }
  let change = try #require(try store.noticeHead(page.id, channel: "change"))
  let failure = try #require(try store.noticeHead(page.id, channel: "failure"))
  #expect(service.delivered[change.id] != nil)
  if scheduled {
    service.delivered[change.id] = nil
    service.scheduled.insert(change.id)
  }
  model.dismissFalseAlert(page)
  await notifier.drain()
  #expect(await service.requestIDs() == [failure.id])
  #expect(try store.noticeHeads() == [failure])
  #expect(model.pages.first?.failureKind == .timeout && model.pages.first?.failureAcknowledged == false)
  #expect(model.pages.first?.consecutiveFailures == page.consecutiveFailures)
  #expect(model.pages.first?.nextCheckAt == now)
}

@MainActor @Test func committedChangeIsPostedOnceAndSeenRemovesIt() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-change-effects-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let service = EffectsNotificationService()
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  var opened: [URL] = []
  let model = try PagesModel(store: store, kick: {}, openURL: { opened.append($0) })
  effects.model = model
  model.recordChanged = { effects.changed(before: $0, after: $1) }
  let old = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "old", rawImages: [])
  let new = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "new", rawImages: [])
  for (capture, at) in [(old, now), (new, now), (new, now.addingTimeInterval(61)), (new, now.addingTimeInterval(120))] {
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(capture), second: .loaded(capture), beganAt: at, failuresBeforeAlert: 3)
    let after = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: at))
    effects.checkFinished(before: page, after: after, decision: decision); page = after
    await notifier.drain()
  }
  #expect(service.requests.map(\.identifier) == [try #require(store.noticeHeads().first).id])
  let request = try #require(service.requests.first)
  #expect(request.content.categoryIdentifier == "tripwire.change")
  #expect(request.content.threadIdentifier == "page-\(page.id)")
  #expect(request.content.userInfo["pageID"] as? Int64 == page.id)
  let episode = try #require(page.openChange).episode
  #expect(request.content.userInfo["episode"] as? String == episode)
  effects.route(page: page.id, episode: "obsolete", id: request.identifier, action: "seen")
  #expect(try store.page(page.id)?.openChange != nil)
  effects.route(page: page.id, episode: episode, id: request.identifier, action: "open")
  effects.route(page: page.id, episode: episode, id: request.identifier, action: UNNotificationDefaultActionIdentifier)
  effects.route(page: -1, episode: episode, id: "change--1", action: UNNotificationDefaultActionIdentifier)
  #expect(opened == [page.url, page.url])
  effects.route(page: page.id, episode: episode, id: request.identifier, action: "seen")
  await notifier.drain()
  #expect(service.removed.contains(request.identifier))
  #expect(try store.page(page.id)?.openChange == nil)
}

@MainActor @Test func similarLineEditSupersedesPostingAndRunningCheck() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-rule-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 1000)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
    mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let service = EffectsNotificationService()
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  let model = try PagesModel(store: store, kick: {})
  effects.model = model
  model.recordChanged = { effects.changed(before: $0, after: $1) }
  service.hold = true
  defer { service.hold = false; service.pending?.resume() }
  let key = "Synthetic Heading Beta"
  func decision(_ text: String) -> CheckDecision {
    let load = LoadResult.loaded(.make(status: 200, finalURL: page.url.absoluteString,
      rawText: text, rawImages: []))
    return CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
      first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
  }
  for text in ["Synthetic Heading Alpha", key, key] {
    now.addTimeInterval(61)
    let before = page, check = decision(text)
    page = try #require(try store.apply(check, to: page.id, expectedRevision: page.revision, at: now))
    effects.checkFinished(before: before, after: page, decision: check)
  }
  let card = try #require(page.openChange)
  for _ in 0..<2000 where service.pending == nil { await Task.yield() }
  let post = try #require(service.pending)
  let noticeBefore = try store.noticeHeads().map(\.id)
  #expect(model.perform(pageIDs: [page.id]) {
    try store.setDeliveryLearning(false, pageID: page.id, expectedRevision: page.revision, at: now)
  })
  page = try #require(try store.page(page.id))
  #expect(page.openChange == card && page.lineRules.deliveryStopped == true)
  #expect(try store.noticeHeads().map(\.id) == noticeBefore)
  let stale = decision("Unrelated")
  let draft = SimilarLinesDraft(page: page, noise: [], source: .card(key: key, id: card.id, revision: card.revision))
  let view = SimilarLinesView(model: model, draft: draft)
  let preview = try LineRulePreview(page: page, noise: [], source: draft.source, template: #require(view.template))
  #expect(model.ignoreSimilar(preview))
  #expect(try store.apply(stale, to: page.id, expectedRevision: page.revision, at: now) == nil)
  service.pending = nil
  service.hold = false
  post.resume()
  await notifier.drain()
  #expect(service.delivered.isEmpty && model.openChangeCount == 0)
  #expect(try store.noticeHeads().isEmpty)
  let request = try #require(service.requests.first)
  effects.route(page: page.id, episode: card.episode, id: request.identifier, action: "seen")
  #expect(try store.page(page.id)?.baseline == page.baseline)
}

@MainActor @Test func replacingAnInFlightCardRejectsOldAndLegacyActions() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-effects-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 1000)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
    mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let service = EffectsNotificationService()
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  let model = try PagesModel(store: store, kick: {})
  effects.model = model
  model.recordChanged = { effects.changed(before: $0, after: $1) }
  func visit(_ text: String) throws {
    now.addTimeInterval(60)
    let load = LoadResult.loaded(.make(status: 200, finalURL: page.url.absoluteString,
      rawText: text, rawImages: []))
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
      first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
    let before = page
    page = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now))
    effects.checkFinished(before: before, after: page, decision: decision)
  }
  service.hold = true
  defer { service.hold = false; service.pending?.resume() }
  try visit("Heading")
  try visit("Heading\nA")
  try visit("Heading\nA")
  let first = try #require(page.openChange)
  for _ in 0..<2000 where service.pending == nil { await Task.yield() }
  let post = try #require(service.pending)
  try visit("Heading\nA\nB")
  try visit("Heading\nA\nB")
  service.hold = false
  service.pending = nil
  post.resume()
  await notifier.drain()
  let second = try #require(page.openChange)
  #expect(first.id == second.id && second.revision == first.revision + 1)
  #expect(service.requests.map { $0.content.userInfo["episode"] as? String } == [first.episode, second.episode])
  let request = try #require(service.requests.last).identifier
  #expect(service.delivered.count == 1 && service.delivered[request] != nil)
  let obsolete = try #require(service.requests.first).identifier
  #expect(notifier.canPresent(request) && !notifier.canPresent(obsolete) && notifier.canPresent("test"))
  // A crash can leave the prior revision in Notification Center even after the new one was accepted.
  func relaunch() async throws {
    let reopened = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let replacement = UserNotifier(service: service)
    let observer = NotificationEffects(store: reopened, notifier: replacement)
    defer { withExtendedLifetime(observer) {} }
    await replacement.retry()
  }
  service.delivered[obsolete] = "Prior revision"
  try await relaunch()
  #expect(Set(service.delivered.keys) == [request])
  effects.route(page: page.id, episode: second.episode, id: obsolete, action: "seen")
  #expect(try store.page(page.id)?.openChange == second)
  for stale in [first.episode, String(first.id), ""] {
    model.selection = nil
    effects.route(page: page.id, episode: stale, id: request, action: "seen")
    #expect(model.selection == page.id)
    #expect(try store.page(page.id)?.openChange == second)
  }
  model.ignore(try #require(second.difference.rows.first), on: page)
  await notifier.drain()
  #expect(service.delivered[request] == nil && service.requests.count == 2)
  service.delivered[request] = "Ignored revision"
  try await relaunch()
  #expect(service.delivered.isEmpty && service.requests.count == 2)
  #expect(try store.page(page.id)?.openChange?.revision == 2)
}

@MainActor @Test(arguments: [false, true])
func acceptedBeforeCrash(_ accepted: Bool) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-crash-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let database = TripwirePaths(home: home).database
  let service = EffectsNotificationService()
  let now = Date(timeIntervalSince1970: 1000)
  do {
    let store = try Store.open(database, mode: .readWrite)
    let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
      first: .failed(.timeout), second: nil, beganAt: now, failuresBeforeAlert: 1)
    _ = try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now)
    if accepted { service.delivered[try #require(store.noticeHeads().first).id] = "Synthetic" }
  }
  let store = try Store.open(database, mode: .readWrite)
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  defer { withExtendedLifetime(effects) {} }
  service.delivered["failure-1"] = "Legacy"
  service.delivered["change-99"] = "Deleted"
  service.delivered["memory"] = "Keep"
  await notifier.retry()
  #expect(service.requests.count == (accepted ? 0 : 1))
  let head = try #require(store.noticeHeads().first)
  #expect(head.accepted)
  #expect(Set(service.delivered.keys) == [head.id, "memory"])
  service.delivered[head.id] = nil
  await notifier.retry()
  #expect(service.requests.count == (accepted ? 0 : 1))
}

@MainActor @Test func authNoticesRetryReconcileAndRouteIndependently() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-auth-effects-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
                               mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let service = EffectsNotificationService()
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  let model = try PagesModel(store: store, kick: {})
  effects.model = model
  var shown = 0
  effects.showConsole = { shown += 1 }
  func apply(_ status: Int) throws {
    let before = page
    var capture = Capture.make(status: status, finalURL: page.url.absoluteString, rawText: "Synthetic", rawImages: [])
    capture.auth = AuthEvidence(form: false, control: .member)
    let check = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
      first: .loaded(capture), second: .loaded(capture), beganAt: Date(), failuresBeforeAlert: 1)
    page = try #require(try store.apply(check, to: page.id, expectedRevision: page.revision, at: Date()))
    effects.checkFinished(before: before, after: page, decision: check)
  }
  service.fail = true
  try apply(401)
  await notifier.drain()
  let head = try #require(try store.noticeHead(page.id, channel: "auth"))
  #expect(!head.accepted && service.requests.isEmpty)
  service.fail = false
  await notifier.retry()
  let request = try #require(service.requests.first)
  #expect(request.content.title == "Sign-in required" && request.content.body == page.name)
  #expect(request.content.categoryIdentifier == "tripwire.auth")
  #expect(try store.noticeHead(page.id, channel: "auth")?.accepted == true)
  await notifier.retry()
  #expect(service.requests.count == 1)
  try model.reload()
  #expect(OverviewView(model: model, now: Date()).noChangeHeadline == "No confirmed changes")
  #expect(PagePresentation(page).overviewKind == .warning)
  #expect(!PagePresentation(page).accessibilityLabel.contains("First check pending"))
  func route(_ action: String = "browser") {
    effects.route(page: page.id, episode: head.episode, id: head.id, action: action)
  }
  #expect(!model.canOpenAuth(page))
  route()
  #expect(shown == 1 && model.selection == page.id)
  var calls = 0
  model.openAuthBrowser = { id, request, episode in
    calls += 1
    #expect(id == head.pageID && request == head.id && episode == head.episode)
    return .opened
  }
  var paused = page
  paused.paused = true
  #expect(model.canOpenAuth(page) && !model.canOpenAuth(paused))
  route()
  model.sessionBusy = true
  #expect(!model.canOpenAuth(page))
  for _ in 0..<100 where shown < 2 { await Task.yield() }
  #expect(calls == 0 && shown == 2)
  model.sessionBusy = false
  route(UNNotificationDefaultActionIdentifier)
  for _ in 0..<100 where calls == 0 { await Task.yield() }
  #expect(calls == 1 && shown == 2)
  model.openAuthBrowser = { _, _, _ in .rejected }
  route()
  for _ in 0..<100 where shown < 3 { await Task.yield() }
  #expect(shown == 3)
  model.openAuthBrowser = { _, _, _ in throw EffectsError.failed }
  route()
  for _ in 0..<100 where shown < 4 { await Task.yield() }
  #expect(model.error != nil && shown == 4)
  try apply(200)
  await notifier.drain()
  #expect(service.removed.contains(head.id))
  service.hold = true
  try apply(401)
  for _ in 0..<500 where service.pending == nil { await Task.yield() }
  let pending = try #require(service.pending)
  try apply(200)
  pending.resume()
  await notifier.drain()
  #expect(service.delivered.isEmpty)
}

@MainActor @Test func authRecoveryLeavesIndependentChangeNoticeAndAnnotatesSuspicion() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-auth-channel-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 1000)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
    mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let service = EffectsNotificationService()
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  func visit(_ text: String?, control: AccountControl) async throws {
    now.addTimeInterval(65)
    let before = page
    var snapshot = page.snapshot(noise: .init(), userNoise: .init())
    snapshot.cookieLoss = control == .absent
    var result = LoadResult.failed(.timeout)
    if let text {
      var capture = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: text, rawImages: [])
      capture.auth = AuthEvidence(form: false, control: control)
      result = .loaded(capture)
    }
    let decision = CheckEvaluator.evaluate(snapshot, first: result, second: result, beganAt: now, failuresBeforeAlert: 1)
    page = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now))
    effects.checkFinished(before: before, after: page, decision: decision)
    await notifier.drain()
  }
  try await visit("Initial", control: .member)
  try await visit("Changed", control: .absent)
  try await visit("Changed", control: .absent)
  let change = try #require(service.requests.first)
  #expect(change.content.body.contains("Possible sign-in required"))
  try await visit(nil, control: .member)
  let failure = try #require(try store.noticeHead(page.id, channel: "failure"))
  try await visit("Challenge", control: .guest)
  let auth = try #require(try store.noticeHead(page.id, channel: "auth"))
  #expect(service.delivered.count == 3 && service.removed.isEmpty)
  #expect(PagePresentation(page).overviewKind == .change)
  try await visit("Changed", control: .member)
  #expect(service.removed.contains(auth.id) && service.removed.contains(failure.id))
  #expect(service.delivered[change.identifier] != nil)
  #expect(try store.noticeHead(page.id, channel: "failure")?.kind == .recovery)
}
