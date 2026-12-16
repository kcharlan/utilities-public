import Foundation
import Testing
import TripwireCore
@testable import Tripwire

@MainActor @Test func committedFailureAndRecoveryUseSameIdentifier() async throws {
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
  #expect(service.requests.map(\.identifier) == ["failure-\(page.id)"])
  let capture = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "synthetic", rawImages: [])
  let recovery = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(capture), second: .loaded(capture), beganAt: Date(), failuresBeforeAlert: 1)
  let after = try #require(try store.apply(recovery, to: page.id, expectedRevision: page.revision, at: Date()))
  effects.checkFinished(before: page, after: after, decision: recovery)
  await notifier.drain()
  #expect(service.requests.map(\.identifier) == ["failure-\(page.id)", "failure-\(page.id)"])
  #expect(service.removed.isEmpty)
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
  func remove(identifiers: [String]) { removed.append(contentsOf: identifiers); for id in identifiers { delivered[id] = nil }; events.append("remove:\(identifiers[0])") }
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
  let id = "failure-\(page.id)"
  #expect(service.delivered[id] == "Couldn't check Synthetic")
  let capture = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "synthetic", rawImages: [])
  service.fail = true
  (after, decision) = try apply(.loaded(capture), .loaded(capture))
  effects.checkFinished(before: page, after: after, decision: decision); page = after
  await notifier.drain()
  #expect(service.delivered[id] == nil && notifier.lastError != nil)
  service.fail = false; await notifier.retry()
  #expect(service.delivered[id] == "Synthetic can be checked again")
  service.status = .denied
  (after, decision) = try apply(.failed(.timeout), nil)
  effects.checkFinished(before: page, after: after, decision: decision); page = after
  await notifier.drain()
  #expect(service.delivered[id] == nil && notifier.lastError != nil)
  service.status = .authorized; await notifier.retry()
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
  #expect(service.events == ["post:Couldn't check Synthetic", "remove:failure-\(page.id)", "post:Synthetic can be checked again", "remove:failure-\(page.id)", "post:Couldn't check Synthetic"])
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
  #expect(service.requests.map(\.identifier) == ["change-\(page.id)"])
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
  #expect(service.removed.contains("change-\(page.id)"))
  #expect(try store.page(page.id)?.openChange == nil)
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
  let request = "change-\(page.id)"
  for stale in [first.episode, String(first.id), ""] {
    model.selection = nil
    effects.route(page: page.id, episode: stale, id: request, action: "seen")
    #expect(model.selection == page.id)
    #expect(try store.page(page.id)?.openChange == second)
  }
  model.ignore(try #require(second.difference.rows.first), on: page)
  await notifier.drain()
  #expect(service.delivered[request] == nil && service.requests.count == 2)
  #expect(try store.page(page.id)?.openChange?.revision == 2)
}
