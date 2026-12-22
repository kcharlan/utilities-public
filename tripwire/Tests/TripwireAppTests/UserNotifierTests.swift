import Foundation
import Testing
import UserNotifications
@testable import Tripwire

@MainActor private final class FakeNotificationService: NotificationService {
  func install(delegate: any UNUserNotificationCenterDelegate) {}
  var requests: [UNNotificationRequest] = []
  var removals: [String] = []
  var status: UNAuthorizationStatus = .authorized
  var suspended: CheckedContinuation<Void, Never>?
  var hold = false
  var failIDs: Set<String> = []
  var events: [String] = []
  func authorizationStatus() async -> UNAuthorizationStatus { status }
  func requestAuthorization() async throws -> Bool { events.append("authorization"); return true }
  func post(_ request: UNNotificationRequest) async throws {
    if hold { await withCheckedContinuation { suspended = $0 } }
    if failIDs.contains(request.identifier) { throw SyntheticError.failed }
    requests.append(request)
    events.append("post:\(request.content.title)")
  }
  func remove(identifiers: [String]) { removals.append(contentsOf: identifiers); events.append("remove:\(identifiers[0])") }
  func requestIDs() async -> Set<String> { [] }
  func registerCategories() { events.append("categories") }
}
private enum SyntheticError: Error { case failed }

@MainActor @Test func categoriesAreRegisteredBeforeAuthorization() async {
  let service = FakeNotificationService()
  service.status = .notDetermined
  let notifier = UserNotifier(service: service)
  notifier.start()
  for _ in 0..<1000 where service.events.count < 2 { await Task.yield() }
  #expect(service.events == ["categories", "authorization"])
}

@MainActor @Test func unrelatedSuccessKeepsRetryVisible() async {
  let service = FakeNotificationService()
  service.failIDs = ["change-1"]
  let notifier = UserNotifier(service: service)
  notifier.enqueue(Notice(id: "change-1", pageID: 1, episode: "1", title: "First", body: "", category: "tripwire.change"))
  await notifier.drain()
  notifier.enqueue(Notice(id: "change-2", pageID: 2, episode: "2", title: "Second", body: "", category: "tripwire.change"))
  await notifier.drain()
  #expect(notifier.lastError != nil)
  service.failIDs = []
  await notifier.retry()
  #expect(service.requests.map(\.identifier) == ["change-2", "change-1"])
  #expect(notifier.lastError == nil)
}

@MainActor @Test func invalidatedInFlightPostIsRemovedBeforeReplacement() async {
  let service = FakeNotificationService()
  let notifier = UserNotifier(service: service)
  service.hold = true
  notifier.enqueue(Notice(id: "change-1", pageID: 1, episode: "1", title: "Synthetic", body: "", category: "tripwire.change"))
  for _ in 0..<1000 where service.suspended == nil { await Task.yield() }
  notifier.invalidate("change-1")
  notifier.enqueue(Notice(id: "change-1", pageID: 1, episode: "2", title: "Synthetic newer", body: "", category: "tripwire.change"))
  service.hold = false; service.suspended?.resume()
  await notifier.drain()
  #expect(service.requests.map(\.content.title) == ["Synthetic", "Synthetic newer"])
  #expect(service.removals == ["change-1", "change-1"])
  #expect(service.events == ["post:Synthetic", "remove:change-1", "remove:change-1", "post:Synthetic newer"])
}

@MainActor @Test func directReplacementUsesSameIdentifierWithoutRemoval() async {
  let service = FakeNotificationService()
  let notifier = UserNotifier(service: service)
  notifier.enqueue(Notice(id: "failure-1", pageID: 1, episode: "1", title: "Failure", body: "", category: "tripwire.failure"))
  await notifier.drain()
  notifier.enqueue(Notice(id: "failure-1", pageID: 1, episode: "1", title: "Recovery", body: "", category: ""))
  await notifier.drain()
  #expect(service.events == ["post:Failure", "post:Recovery"])
  #expect(service.requests.map(\.identifier) == ["failure-1", "failure-1"])
}

@MainActor @Test func closingQueuedChangePreventsPosting() async {
  let service = FakeNotificationService()
  let notifier = UserNotifier(service: service)
  notifier.enqueue(Notice(id: "change-1", pageID: 1, episode: "1", title: "Synthetic", body: "", category: "tripwire.change"))
  notifier.invalidate("change-1")
  await notifier.drain()
  #expect(service.requests.isEmpty)
  #expect(service.removals == ["change-1"])
}

@MainActor private final class ControlledAuthorizationService: NotificationService {
  var probes = 0
  var pending: [CheckedContinuation<UNAuthorizationStatus, Never>] = []
  var status: UNAuthorizationStatus = .denied
  var hold = true
  var failRequest = false
  func install(delegate: any UNUserNotificationCenterDelegate) {}
  func requestIDs() async -> Set<String> { [] }
  func registerCategories() {}
  func authorizationStatus() async -> UNAuthorizationStatus {
    probes += 1
    if hold { return await withCheckedContinuation { pending.append($0) } }
    return status
  }
  func requestAuthorization() async throws -> Bool { if failRequest { throw SyntheticError.failed }; return true }
  func post(_ request: UNNotificationRequest) async throws {}
  func remove(identifiers: [String]) {}
}

@MainActor @Test func concurrentAuthorizationProbesShareOneResultAndRetryRefreshesIt() async {
  let service = ControlledAuthorizationService()
  let notifier = UserNotifier(service: service)
  let first = Task { await notifier.requestAuthorization() }
  for _ in 0..<1000 where service.pending.isEmpty { await Task.yield() }
  let second = Task { await notifier.requestAuthorization() }
  for _ in 0..<100 { await Task.yield() }
  #expect(service.probes == 1)
  service.hold = false
  for continuation in service.pending { continuation.resume(returning: .denied) }
  await first.value; await second.value
  #expect(notifier.lastError != nil)
  service.status = .notDetermined; service.failRequest = true
  await notifier.retry()
  #expect(notifier.lastError != nil)
  service.status = .authorized
  await notifier.retry()
  #expect(notifier.lastError == nil)
}

@MainActor @Test func launchPostsAndRetryShareAnAuthorizationProbe() async {
  let service = ControlledAuthorizationService()
  let notifier = UserNotifier(service: service)
  notifier.start()
  notifier.enqueue(Notice(id: "change-1", pageID: 1, episode: "1", title: "One", body: "", category: "tripwire.change"))
  notifier.enqueue(Notice(id: "change-2", pageID: 2, episode: "2", title: "Two", body: "", category: "tripwire.change"))
  let retry = Task { await notifier.retry() }
  for _ in 0..<1000 where service.pending.isEmpty { await Task.yield() }
  for _ in 0..<100 { await Task.yield() }
  #expect(service.probes == 1)
  service.hold = false
  for continuation in service.pending { continuation.resume(returning: .denied) }
  await retry.value; await notifier.drain()
  #expect(notifier.lastError != nil)
  service.status = .authorized
  await notifier.retry()
  #expect(notifier.lastError == nil)
}

@MainActor private final class DelayedReplacementFailureService: NotificationService {
  var waiting: CheckedContinuation<Void, Never>?
  var delivered = "Prior synthetic"
  var events: [String] = []
  func install(delegate: any UNUserNotificationCenterDelegate) {}
  func requestIDs() async -> Set<String> { [] }
  func registerCategories() {}
  func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
  func requestAuthorization() async throws -> Bool { true }
  func post(_ request: UNNotificationRequest) async throws {
    if request.content.title == "Obsolete synthetic" {
      await withCheckedContinuation { waiting = $0 }
      throw SyntheticError.failed
    }
    delivered = request.content.title; events.append("post:\(request.content.title)")
  }
  func remove(identifiers: [String]) { delivered = ""; events.append("remove") }
}
@MainActor @Test func failedObsoleteReplacementDoesNotRemoveNewerGeneration() async {
  let service = DelayedReplacementFailureService()
  let notifier = UserNotifier(service: service)
  notifier.enqueue(Notice(id: "failure-1", pageID: 1, episode: "1", title: "Obsolete synthetic", body: "", category: "", removeObsoleteOnFailure: true))
  for _ in 0..<1000 where service.waiting == nil { await Task.yield() }
  #expect(service.waiting != nil)
  notifier.enqueue(Notice(id: "failure-1", pageID: 1, episode: "2", title: "New synthetic", body: "", category: "tripwire.failure", removeObsoleteOnFailure: true))
  service.waiting?.resume()
  await notifier.drain()
  #expect(service.events == ["post:New synthetic"])
  #expect(service.delivered == "New synthetic" && notifier.lastError == nil)
}

@testable import TripwireCore

@MainActor @Test func acceptanceFailureStillPostsOtherPendingRequests() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-accept-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  for suffix in ["first", "second"] {
    let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid/\(suffix)")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
      first: .failed(.timeout), second: nil, beganAt: now, failuresBeforeAlert: 1)
    _ = try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now)
  }
  let heads = try store.noticeHeads()
  try #require(heads.count == 2)
  try store.exec("""
    CREATE TRIGGER synthetic_failure BEFORE INSERT ON delivery WHEN NEW.page_id = \(heads[0].pageID)
    BEGIN SELECT RAISE(FAIL, 'synthetic failure'); END
    """)
  let service = EffectsNotificationService()
  service.scheduled.insert(heads[0].id)
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  defer { withExtendedLifetime(effects) {} }
  await notifier.retry()
  #expect(notifier.lastError != nil)
  #expect(service.requests.map(\.identifier) == [heads[1].id])
  #expect(try store.noticeHeads().filter(\.accepted).map(\.id) == [heads[1].id])
  try store.exec("DROP TRIGGER synthetic_failure")
  await notifier.retry()
  #expect(notifier.lastError == nil)
  #expect(try store.noticeHeads().allSatisfy(\.accepted))
  #expect(service.requests.map(\.identifier) == [heads[1].id])
}

@MainActor @Test func reconciliationDuringPostKeepsTheAcceptedRequest() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-accept-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
    mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let service = EffectsNotificationService()
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  defer { withExtendedLifetime(effects) {} }
  let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
    first: .failed(.timeout), second: nil, beganAt: now, failuresBeforeAlert: 1)
  let after = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now))
  service.hold = true
  effects.checkFinished(before: page, after: after, decision: decision)
  for _ in 0..<2000 where service.pending == nil { await Task.yield() }
  let completion = try #require(service.pending)
  defer { service.pending?.resume() }
  let head = try #require(store.noticeHeads().first)
  service.scheduled.insert(head.id)
  let retry = Task { await notifier.retry() }
  for _ in 0..<2000 where try store.noticeHeads().first?.accepted != true { await Task.yield() }
  #expect(try store.noticeHeads().first?.accepted == true)
  service.hold = false
  service.pending = nil
  completion.resume()
  await retry.value
  #expect(service.requests.map(\.identifier) == [head.id])
  #expect(service.removed.isEmpty)
}

@MainActor @Test func authQueueReconcilesAcceptedAndObsoleteIDs() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-auth-notice-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
    mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let denied = LoadResult.loaded(.make(status: 401, finalURL: page.url.absoluteString, rawText: "", rawImages: []))
  let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
    first: denied, second: denied, beganAt: now, failuresBeforeAlert: 1)
  _ = try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now)
  let head = try #require(try store.noticeHead(page.id, channel: "auth"))
  let service = EffectsNotificationService()
  let obsolete = "auth-\(page.id)-auth-synthetic-0"
  service.scheduled = [head.id, obsolete]
  let notifier = UserNotifier(service: service)
  let effects = NotificationEffects(store: store, notifier: notifier)
  defer { withExtendedLifetime(effects) {} }
  await notifier.retry()
  #expect(try store.noticeHead(page.id, channel: "auth")?.accepted == true)
  #expect(service.removed == [obsolete] && service.requests.isEmpty)
}
