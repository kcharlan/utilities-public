import Foundation
import Testing
import UserNotifications
@testable import Tripwire

@MainActor final class MemoryNotificationService: NotificationService {
  var requests: [UNNotificationRequest] = []
  var removals: [String] = []
  func install(delegate: any UNUserNotificationCenterDelegate) {}
  func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
  func requestAuthorization() async throws -> Bool { true }
  func post(_ request: UNNotificationRequest) async throws { requests.append(request) }
  func remove(identifiers: [String]) { removals.append(contentsOf: identifiers) }
  func requestIDs() async -> Set<String> { [] }
  func registerCategories() {}
}

@MainActor @Test func memoryCopyCoversEachState() throws {
  let today = Date()
  let older = try #require(Calendar.current.date(byAdding: .day, value: -2, to: today))
  let slowed = MemoryState.slowed(since: today)
  #expect(ActivityCopy.memoryChip(.normal) == nil)
  #expect(ActivityCopy.memoryHeadline(.normal, limit: 4) == nil)
  #expect(ActivityCopy.memoryDetail(.normal, limit: 4) == nil)
  let chip = try #require(ActivityCopy.memoryChip(slowed))
  #expect(chip.hasPrefix("One page at a time since "))
  #expect(try #require(ActivityCopy.memoryChip(.slowed(since: older))).count > chip.count)
  #expect(ActivityCopy.memoryHeadline(slowed, limit: 4) == "Memory is low, so Tripwire is checking one page at a time instead of 4.")
  #expect(ActivityCopy.memoryDetail(slowed, limit: 4) == "It goes back to 4 when macOS reports normal memory. Quitting other apps frees memory.")
  #expect(ActivityCopy.memoryChip(.unreadable) == "Memory check unavailable")
  #expect(ActivityCopy.memoryHeadline(.unreadable, limit: 4) == "Tripwire can't read memory pressure on this Mac.")
  #expect(ActivityCopy.memoryDetail(.unreadable, limit: 4) == "It keeps checking 4 pages at once and won't slow down if memory runs low.")
  #expect(ActivityCopy.memoryDetail(.unreadable, limit: 1) == "It keeps checking 1 page at once and won't slow down if memory runs low.")
}

@MainActor @Test func memoryNoticeIsSentForAnEpisodeAndWithdrawnOnRecovery() async {
  let service = MemoryNotificationService()
  let notifier = UserNotifier(service: service)
  let notices = MemoryNotices(notifier: notifier)
  notices.changed(to: .slowed(since: Date()), limit: 4)
  await notifier.drain()
  #expect(service.requests.map(\.identifier) == [MemoryNotices.id])
  #expect(service.requests.first?.content.title == "Tripwire is checking one page at a time")
  #expect(service.requests.first?.content.body == "Memory is low. Checks go back to 4 at once when it recovers.")
  notices.changed(to: .normal, limit: 4)
  await notifier.drain()
  notices.changed(to: .unreadable, limit: 4)
  await notifier.drain()
  #expect(service.requests.count == 1)
  #expect(service.removals == [MemoryNotices.id, MemoryNotices.id])
}

@MainActor private final class SleepGate {
  let events = AsyncStream<Duration>.makeStream()
  private var continuation: CheckedContinuation<Void, Never>?
  func sleep(_ wait: Duration) async {
    events.continuation.yield(wait)
    await withCheckedContinuation { continuation = $0 }
  }
  func release() { continuation?.resume(); continuation = nil }
}

@MainActor private final class DelayedMemoryService: NotificationService {
  enum Failure: Error { case synthetic }
  var requests: [UNNotificationRequest] = []
  var removals: [String] = []
  var hold = false
  var fail = false
  var pending: CheckedContinuation<Void, Never>?
  let started = AsyncStream<Void>.makeStream()
  var holdAuthorization = false
  var status: UNAuthorizationStatus = .authorized
  var authorizationCalls = 0
  var authorizationPending: CheckedContinuation<Void, Never>?
  let authorizationStarted = AsyncStream<Void>.makeStream()
  func install(delegate: any UNUserNotificationCenterDelegate) {}
  func authorizationStatus() async -> UNAuthorizationStatus {
    authorizationCalls += 1
    authorizationStarted.continuation.yield(())
    if holdAuthorization { await withCheckedContinuation { authorizationPending = $0 } }
    return status
  }
  func requestAuthorization() async throws -> Bool { true }
  func post(_ request: UNNotificationRequest) async throws {
    started.continuation.yield(())
    if hold { await withCheckedContinuation { pending = $0 } }
    if fail { throw Failure.synthetic }
    requests.append(request)
  }
  func release() { hold = false; pending?.resume(); pending = nil }
  func releaseAuthorization() { holdAuthorization = false; authorizationPending?.resume(); authorizationPending = nil }
  func remove(identifiers: [String]) { removals.append(contentsOf: identifiers) }
  func requestIDs() async -> Set<String> { [] }
  func registerCategories() {}
}

@MainActor @Test(.timeLimit(.minutes(1))) func memoryNoticeInsideTheGapWaitsForItsEnd() async {
  for recover in [false, true] {
    let service = DelayedMemoryService()
    let notifier = UserNotifier(service: service)
    let gate = SleepGate()
    defer { gate.release(); service.release() }
    var waits = gate.events.stream.makeAsyncIterator()
    var posts = service.started.stream.makeAsyncIterator()
    var time = ContinuousClock.now
    var limit = 4
    let notices = MemoryNotices(notifier: notifier, now: { time }, sleep: { await gate.sleep($0) }, currentLimit: { limit })
    notices.changed(to: .slowed(since: Date()), limit: limit)
    _ = await posts.next()
    await notifier.drain()
    notices.changed(to: .normal, limit: limit)
    time = time.advanced(by: .seconds(100))
    service.status = .denied
    notices.changed(to: .slowed(since: Date()), limit: limit)
    #expect(await waits.next() == MemoryNotices.minimumGap - .seconds(100))
    let deferred = notices.deferred
    #expect(deferred != nil)
    await notifier.drain()
    #expect(service.requests.count == 1)
    #expect(service.authorizationCalls == 1)
    limit = 6
    if recover { notices.changed(to: .normal, limit: limit) }
    service.status = .authorized
    time = time.advanced(by: MemoryNotices.minimumGap - .seconds(100))
    gate.release()
    await deferred?.value
    if !recover { _ = await posts.next() }
    await notifier.drain()
    #expect(service.requests.count == (recover ? 1 : 2))
    if !recover { #expect(service.requests.last?.content.body == ActivityCopy.memoryNoticeBody(limit: 6)) }
    notices.changed(to: .normal, limit: limit)
    await notifier.drain()
  }
}

@MainActor @Test(.timeLimit(.minutes(1))) func staleInFlightPostStartsGapAtCompletion() async {
  let service = DelayedMemoryService()
  service.hold = true
  let notifier = UserNotifier(service: service)
  let gate = SleepGate()
  defer { gate.release(); service.release() }
  var posts = service.started.stream.makeAsyncIterator()
  var waits = gate.events.stream.makeAsyncIterator()
  var time = ContinuousClock.now
  var limit = 4
  let notices = MemoryNotices(notifier: notifier, now: { time }, sleep: { await gate.sleep($0) }, currentLimit: { limit })
  notices.changed(to: .slowed(since: Date()), limit: limit)
  _ = await posts.next()
  time = time.advanced(by: .seconds(7200))
  notices.changed(to: .normal, limit: limit)
  notices.changed(to: .slowed(since: Date()), limit: limit)
  service.status = .denied
  service.release()
  #expect(await waits.next() == MemoryNotices.minimumGap)
  #expect(service.requests.count == 1)
  service.status = .authorized
  limit = 7
  time = time.advanced(by: MemoryNotices.minimumGap)
  gate.release()
  _ = await posts.next()
  await notifier.drain()
  #expect(service.requests.count == 2)
  #expect(service.requests.last?.content.body == ActivityCopy.memoryNoticeBody(limit: 7))
  notices.changed(to: .normal, limit: limit)
  await notifier.drain()
}

@MainActor @Test(.timeLimit(.minutes(1))) func retryReadsCurrentLimitAndStartsGapWhenPosted() async {
  let service = DelayedMemoryService()
  service.fail = true
  let notifier = UserNotifier(service: service)
  let gate = SleepGate()
  defer { gate.release(); service.release() }
  var waits = gate.events.stream.makeAsyncIterator()
  var time = ContinuousClock.now
  var limit = 4
  let notices = MemoryNotices(notifier: notifier, now: { time }, sleep: { await gate.sleep($0) }, currentLimit: { limit })
  notices.changed(to: .slowed(since: Date()), limit: limit)
  await notifier.drain()
  #expect(service.requests.isEmpty)
  service.fail = false
  limit = 6
  time = time.advanced(by: .seconds(7200))
  await notifier.retry()
  #expect(service.requests.first?.content.body == ActivityCopy.memoryNoticeBody(limit: 6))
  notices.changed(to: .normal, limit: limit)
  notices.changed(to: .slowed(since: Date()), limit: limit)
  #expect(await waits.next() == MemoryNotices.minimumGap)
  let deferred = notices.deferred
  #expect(deferred != nil)
  notices.changed(to: .normal, limit: limit)
  gate.release()
  await deferred?.value
  await notifier.drain()
  #expect(service.requests.count == 1)
}

@MainActor @Test(.timeLimit(.minutes(1))) func delayedAuthorizationReadsCurrentLimit() async {
  for newLimit in [8, 1] {
    let service = DelayedMemoryService()
    service.holdAuthorization = true
    defer { service.releaseAuthorization() }
    let notifier = UserNotifier(service: service)
    var started = service.authorizationStarted.stream.makeAsyncIterator()
    var limit = 4
    let notices = MemoryNotices(notifier: notifier, currentLimit: { limit })
    notices.changed(to: .slowed(since: Date()), limit: limit)
    _ = await started.next()
    limit = newLimit
    service.releaseAuthorization()
    await notifier.drain()
    if newLimit == 1 { #expect(service.requests.isEmpty) }
    else { #expect(service.requests.first?.content.body == ActivityCopy.memoryNoticeBody(limit: 8)) }
    notices.changed(to: .normal, limit: limit)
    await notifier.drain()
  }
}
