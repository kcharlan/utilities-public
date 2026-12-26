import Foundation
import Testing
import TripwireCore

@testable import Tripwire

@MainActor private final class SchedulerLoader: PageLoading {
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult { .failed(.timeout) }
}
@MainActor private final class SchedulerEffects: CheckEffects {
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {}
}
@MainActor @Test func schedulerBacksOffFailedPageAndRunsOthers() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-scheduler-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let url = try #require(URL(string: "https://example.invalid"))
  let first = try store.addPage(
    name: "First", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: time)
  let second = try store.addPage(
    name: "Second", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: time)
  let runner = CheckRunner(
    store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { time },
    reportFailure: { _ in })
  var calls: [Int64] = []
  var waits: [Date?] = []
  var scheduler: CheckScheduler!
  scheduler = CheckScheduler(
    store: store, runner: runner, now: { time },
    reportFailure: { _ in Issue.record("Unexpected error") },
    wait: { date in
      waits.append(date)
      scheduler.stop()
    },
    check: { page in
      calls.append(page.id)
      if page.id == second.id { try? store.setPaused(true, pageID: page.id, at: time) }
      return page.id == first.id ? .internalError : nil
    })
  scheduler.start()
  for _ in 0..<100 where waits.isEmpty { await Task.yield() }
  #expect(calls == [first.id, second.id])
  #expect(waits.count == 1)
  #expect(waits.first! == time.addingTimeInterval(300))
  scheduler.stop()
}
@MainActor @Test func schedulerReportsQueryErrorAndWaits() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-scheduler-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let runner = CheckRunner(
    store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { time },
    reportFailure: { _ in })
  var failures = 0
  var waits: [Date?] = []
  var scheduler: CheckScheduler!
  scheduler = CheckScheduler(
    store: store, runner: runner, now: { time }, reportFailure: { _ in failures += 1 },
    due: { _, _ in throw StoreError.notInitialized },
    wait: { date in
      waits.append(date)
      scheduler.stop()
    })
  scheduler.start()
  for _ in 0..<100 where waits.isEmpty { await Task.yield() }
  #expect(failures == 1)
  #expect(waits.count == 1)
  #expect(waits.first! == time.addingTimeInterval(300))
  scheduler.stop()
}
@MainActor @Test func schedulerKickWakesWaitingLoop() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-scheduler-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let runner = CheckRunner(
    store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { time },
    reportFailure: { _ in })
  var queries = 0
  let scheduler = CheckScheduler(
    store: store, runner: runner, now: { time }, reportFailure: { _ in },
    due: { _, _ in
      queries += 1
      return nil
    }, next: { _ in nil })
  scheduler.kick()
  scheduler.start()
  for _ in 0..<100 where queries < 2 { await Task.yield() }
  #expect(queries == 2)
  scheduler.kick()
  for _ in 0..<100 where queries < 3 { await Task.yield() }
  #expect(queries == 3)
  scheduler.stop()
}
@MainActor @Test func schedulerReportsNextDateQueryError() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-scheduler-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let runner = CheckRunner(
    store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { time },
    reportFailure: { _ in })
  var failures = 0
  var waits: [Date?] = []
  var scheduler: CheckScheduler!
  scheduler = CheckScheduler(
    store: store, runner: runner, now: { time }, reportFailure: { _ in failures += 1 },
    due: { _, _ in nil }, next: { _ in throw StoreError.notInitialized },
    wait: { date in
      waits.append(date)
      scheduler.stop()
    })
  scheduler.start()
  for _ in 0..<100 where waits.isEmpty { await Task.yield() }
  #expect(failures == 1)
  #expect(waits.count == 1)
  #expect(waits.first! == time.addingTimeInterval(300))
  scheduler.stop()
}
@MainActor @Test func schedulerRestartWaitsForCancelledLoad() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-scheduler-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(
    name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
    phrase: nil, intervalSeconds: nil, at: time)
  let runner = CheckRunner(
    store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { time },
    reportFailure: { _ in })
  var calls = 0
  var active = 0
  var maximum = 0
  let scheduler = CheckScheduler(
    store: store, runner: runner, now: { time },
    reportFailure: { _ in Issue.record("Unexpected error") },
    check: { _ in
      calls += 1
      active += 1
      maximum = max(maximum, active)
      if calls == 1 {
        try? await Task.sleep(for: .seconds(30))
      } else {
        try? store.setPaused(true, pageID: page.id, at: time)
      }
      active -= 1
      return nil
    })
  scheduler.start()
  for _ in 0..<100 where calls < 1 { await Task.yield() }
  #expect(calls == 1)
  scheduler.stop()
  scheduler.start()
  for _ in 0..<100 where calls < 2 { await Task.yield() }
  #expect(calls == 2)
  #expect(maximum == 1)
  scheduler.stop()
}

@MainActor @Test func schedulerRetriesAfterBackoffExpires() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-scheduler-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var time = Date(timeIntervalSince1970: 1000)
  let initial = time
  let page = try store.addPage(
    name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
    phrase: nil, intervalSeconds: nil, at: time)
  let runner = CheckRunner(
    store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { time },
    reportFailure: { _ in })
  var calls: [Date] = []
  var waits = 0
  var scheduler: CheckScheduler!
  scheduler = CheckScheduler(
    store: store, runner: runner, now: { time },
    reportFailure: { _ in Issue.record("Unexpected error") },
    wait: { date in
      waits += 1
      if waits == 1 { time = date! } else { scheduler.stop() }
    },
    check: { _ in
      calls.append(time)
      if calls.count == 2 { try? store.setPaused(true, pageID: page.id, at: time) }
      return calls.count == 1 ? .internalError : nil
    })
  scheduler.start()
  for _ in 0..<100 where waits < 2 { await Task.yield() }
  #expect(calls == [initial, initial.addingTimeInterval(300)])
  scheduler.stop()
}

@MainActor @Test func injectedWaitStillWakesOnKickAndStop() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-scheduler-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let runner = CheckRunner(
    store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { time },
    reportFailure: { _ in })
  var queries = 0
  var waits = 0
  var continuations: [CheckedContinuation<Void, Never>] = []
  let scheduler = CheckScheduler(
    store: store, runner: runner, now: { time }, reportFailure: { _ in },
    due: { _, _ in
      queries += 1
      return nil
    }, next: { _ in time.addingTimeInterval(100) },
    wait: { _ in
      waits += 1
      await withCheckedContinuation { continuations.append($0) }
    })
  defer {
    scheduler.stop()
    scheduler.waitArmed = nil
    for continuation in continuations { continuation.resume() }
  }
  scheduler.start()
  for _ in 0..<100 where waits < 1 { await Task.yield() }
  scheduler.kick()
  for _ in 0..<100 where waits < 2 { await Task.yield() }
  #expect(queries >= 2)
  var armed = 0
  scheduler.waitArmed = {
    armed += 1
    scheduler.stop()
  }
  scheduler.stop()
  scheduler.start()
  for _ in 0..<100 where armed == 0 { await Task.yield() }
  #expect(queries >= 3)
  #expect(armed == 1)
  for _ in 0..<20 { await Task.yield() }
  #expect(waits == 2)
  #expect(continuations.count == waits)
}

@MainActor private final class RecordingSchedulerLoader: PageLoading {
  var paths: [String] = []
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult {
    paths.append(url.path)
    return .loaded(
      Capture.make(status: 200, finalURL: url.absoluteString, rawText: "synthetic", rawImages: []))
  }
}
@MainActor private final class RecordingSchedulerEffects: CheckEffects {
  var ids: [Int64] = []
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {
    ids.append(after.id)
  }
}
@MainActor @Test(arguments: [1, 4])
func schedulerUsesRealStoreOrderAndRunsNewlyDueOnKick(limit: Int) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-scheduler-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  func add(_ path: String, _ date: Date) throws -> PageRecord {
    try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid/\(path)")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: date)
  }
  let later = try add("later", time.addingTimeInterval(-10))
  let earlier = try add("earlier", time.addingTimeInterval(-20))
  let paused = try add("paused", time.addingTimeInterval(-30))
  try store.setPaused(true, pageID: paused.id, at: time)
  let loader = RecordingSchedulerLoader()
  let effects = RecordingSchedulerEffects()
  let runner = CheckRunner(
    store: store, loader: loader, effects: effects, now: { time },
    reportFailure: { _ in Issue.record("Runner failure") })
  let scheduler = CheckScheduler(
    store: store, runner: runner, now: { time },
    reportFailure: { _ in Issue.record("Scheduler failure") }, limit: { limit })
  // Sidebar order governs dispatch. Concurrent checks can finish in either
  // order, so record each addition to the in-flight list synchronously.
  var dispatched: [Int64] = []
  var active = Set<Int64>()
  scheduler.stateChanged = { pages, _, _ in
    let ids = pages.map(\.id)
    dispatched += ids.filter { !active.contains($0) }
    active = Set(ids)
  }
  scheduler.start()
  for _ in 0..<1000 where effects.ids.count < 2 { await Task.yield() }
  // Due pages follow sidebar position even when the lower page became due first.
  #expect(dispatched == [later.id, earlier.id])
  if limit == 1 {
    #expect(effects.ids == [later.id, earlier.id])
    #expect(loader.paths == ["/later", "/later", "/earlier", "/earlier"])
  } else {
    #expect(effects.ids.sorted() == [later.id, earlier.id].sorted())
    #expect(loader.paths.sorted() == ["/earlier", "/earlier", "/later", "/later"])
  }
  let completed = effects.ids
  #expect(try store.page(paused.id)?.lastCheckAt == nil)
  #expect(try store.page(earlier.id)?.baseline != nil)
  #expect(try store.page(later.id)?.baseline != nil)
  let newlyDue = try add("new", time)
  scheduler.kick()
  for _ in 0..<1000 where effects.ids.count < 3 { await Task.yield() }
  #expect(dispatched == [later.id, earlier.id, newlyDue.id])
  #expect(effects.ids == completed + [newlyDue.id])
  #expect(loader.paths.suffix(2) == ["/new", "/new"])
  #expect(try store.page(newlyDue.id)?.baseline != nil)
  scheduler.stop()
}

@MainActor @Test func drainWaitsForCancelledCheckToFinish() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-drain-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  _ = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let runner = CheckRunner(store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { now }, reportFailure: { _ in })
  var started = false
  var finish: CheckedContinuation<Void, Never>?
  var drained = false
  let scheduler = CheckScheduler(store: store, runner: runner, now: { now }, reportFailure: { _ in }, check: { _ in
    started = true
    await withCheckedContinuation { finish = $0 }
    return nil
  })
  scheduler.start()
  for _ in 0..<1000 where !started { await Task.yield() }
  #expect(started)
  let task = Task { await scheduler.stopAndDrain(); drained = true }
  for _ in 0..<100 { await Task.yield() }
  #expect(!drained)
  finish?.resume()
  await task.value
  #expect(drained)
  #expect(try store.noticeHeads().isEmpty)
  #expect(try store.pages().allSatisfy { $0.lastCheckAt == nil })
  #expect(scheduler.checking.isEmpty)
}

@MainActor @Test func clearingSignInWaitsForLoadAndResumesAfterFailure() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-clearing-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let runner = CheckRunner(store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { now }, reportFailure: { _ in })
  var calls = 0
  var finish: CheckedContinuation<Void, Never>?
  let scheduler = CheckScheduler(store: store, runner: runner, now: { now }, reportFailure: { _ in }, check: { _ in
    calls += 1
    if calls == 1 { await withCheckedContinuation { finish = $0 } }
    else { try? store.setPaused(true, pageID: page.id, at: now) }
    return nil
  })
  var closed = false
  var cleared = false
  let cleaner = SignInCleaner(scheduler: scheduler, closeWindows: { closed = true }, clearData: {
    cleared = true
    throw StoreError.notInitialized
  }, preflight: {})
  scheduler.start()
  for _ in 0..<1000 where calls == 0 { await Task.yield() }
  let task = Task { try await cleaner.clear() }
  for _ in 0..<100 { await Task.yield() }
  #expect(!closed && !cleared)
  finish?.resume()
  do { try await task.value; Issue.record("Expected clearing error") } catch {}
  #expect(closed && cleared)
  for _ in 0..<1000 where calls < 2 { await Task.yield() }
  #expect(calls == 2)
  scheduler.stop()
}

@MainActor @Test func successfulSignInClearRequestsNormalChecksAndRestarts() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-clear-success-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: now.addingTimeInterval(500))
  let runner = CheckRunner(store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { now }, reportFailure: { _ in })
  var checked = false
  var steps: [String] = []
  let scheduler = CheckScheduler(store: store, runner: runner, now: { now }, reportFailure: { _ in }, check: { candidate in
    checked = candidate.id == page.id
    try? store.setPaused(true, pageID: candidate.id, at: now)
    return nil
  })
  let cleaner = SignInCleaner(scheduler: scheduler, closeWindows: { steps.append("closed") }, clearData: { steps.append("cleared") }, preflight: {
    steps.append("requested")
    try store.sessionBoundary(at: now)
  })
  scheduler.start()
  try await cleaner.clear()
  for _ in 0..<1000 where !checked { await Task.yield() }
  #expect(steps == ["requested", "closed", "cleared"])
  #expect(checked)
  scheduler.stop()
}

// MARK: Screen availability

/// A scheduler over a synthetic store whose waits suspend until the test releases them.
@MainActor private final class SuspendFixture {
  struct State: Equatable {
    var page: Int64?
    var next: Date?
    var paused: Bool
  }
  let home: URL
  let store: Store
  let page: PageRecord
  let time = Date(timeIntervalSince1970: 1000)
  var waits: [Date?] = []
  var states: [State] = []
  private var releases: [CheckedContinuation<Void, Never>] = []
  init() throws {
    home = FileManager.default.temporaryDirectory.appending(path: "tripwire-suspend-\(UUID())")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    page = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: time)
  }
  func scheduler(
    resumeDelay: Duration = .zero, due: @escaping CheckScheduler.DueQuery,
    check: @escaping (PageRecord) async -> CheckDeferral?
  ) -> CheckScheduler {
    let time = time
    let runner = CheckRunner(
      store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { time },
      reportFailure: { _ in })
    let scheduler = CheckScheduler(
      store: store, runner: runner, now: { time },
      reportFailure: { _ in Issue.record("Unexpected error") }, due: due, next: { _ in nil },
      wait: { [weak self] date in await self?.wait(date) }, check: check, resumeDelay: resumeDelay)
    scheduler.stateChanged = { [weak self] page, next, paused in
      self?.states.append(State(page: page.first?.id, next: next, paused: paused))
    }
    return scheduler
  }
  private func wait(_ date: Date?) async {
    waits.append(date)
    await withCheckedContinuation { releases.append($0) }
  }
  func finish(_ scheduler: CheckScheduler) {
    scheduler.stop()
    let pending = releases
    releases = []
    for release in pending { release.resume() }
    try? FileManager.default.removeItem(at: home)
  }
}
private func settle() async { for _ in 0..<50 { await Task.yield() } }

@MainActor @Test func suspendedSchedulerParksUntilAvailable() async throws {
  let fixture = try SuspendFixture()
  var calls = 0
  let scheduler = fixture.scheduler(due: { _, _ in calls == 0 ? fixture.page : nil }) { _ in
    calls += 1
    return nil
  }
  defer { fixture.finish(scheduler) }
  scheduler.setAvailable(false)
  scheduler.start()
  for _ in 0..<100 where fixture.waits.isEmpty { await Task.yield() }
  await settle()
  #expect(calls == 0)
  #expect(fixture.waits == [nil])
  #expect(fixture.states.last == SuspendFixture.State(page: nil, next: nil, paused: true))
  scheduler.setAvailable(true)
  for _ in 0..<100 where calls < 1 { await Task.yield() }
  await settle()
  #expect(calls == 1)
  #expect(fixture.states.contains(SuspendFixture.State(page: fixture.page.id, next: nil, paused: false)))
  #expect(fixture.states.last?.paused == false)
}

@MainActor @Test func becomingUnavailableCancelsCheckInProgress() async throws {
  let fixture = try SuspendFixture()
  var calls = 0
  var sawCancellation = false
  let scheduler = fixture.scheduler(due: { _, _ in calls < 2 ? fixture.page : nil }) { _ in
    calls += 1
    if calls == 1 {
      try? await Task.sleep(for: .seconds(60))
      sawCancellation = Task.isCancelled
    }
    return nil
  }
  defer { fixture.finish(scheduler) }
  scheduler.start()
  for _ in 0..<100 where calls < 1 { await Task.yield() }
  #expect(calls == 1)
  scheduler.setAvailable(false)
  for _ in 0..<100 where fixture.waits.isEmpty { await Task.yield() }
  await settle()
  #expect(sawCancellation)
  #expect(calls == 1)
  #expect(fixture.waits == [nil])
  #expect(fixture.states.last == SuspendFixture.State(page: nil, next: nil, paused: true))
  scheduler.setAvailable(true)
  for _ in 0..<100 where calls < 2 { await Task.yield() }
  #expect(calls == 2)
}

@MainActor @Test func unavailableAgainBeforeResumeDelayRunsNoCheck() async throws {
  let fixture = try SuspendFixture()
  var calls = 0
  let scheduler = fixture.scheduler(resumeDelay: .milliseconds(100), due: { _, _ in calls == 0 ? fixture.page : nil }) { _ in
    calls += 1
    return nil
  }
  defer { fixture.finish(scheduler) }
  scheduler.setAvailable(false)
  scheduler.start()
  for _ in 0..<100 where fixture.waits.isEmpty { await Task.yield() }
  scheduler.setAvailable(true)
  await settle()
  scheduler.setAvailable(false)
  try await Task.sleep(for: .milliseconds(300))
  await settle()
  #expect(calls == 0)
  #expect(fixture.states.last?.paused == true)
}

@MainActor @Test func unavailableWhileDrainingDoesNotRestart() async throws {
  let fixture = try SuspendFixture()
  var calls = 0
  var release: CheckedContinuation<Void, Never>?
  let scheduler = fixture.scheduler(due: { _, _ in calls < 2 ? fixture.page : nil }) { _ in
    calls += 1
    if calls == 1 { await withCheckedContinuation { release = $0 } }
    return nil
  }
  defer { fixture.finish(scheduler) }
  scheduler.start()
  for _ in 0..<100 where calls < 1 { await Task.yield() }
  let drain = Task { await scheduler.stopAndDrain() }
  await settle()
  scheduler.setAvailable(false)
  await settle()
  release?.resume()
  await drain.value
  let drained = fixture.states.count
  await settle()
  #expect(calls == 1)
  #expect(fixture.waits.isEmpty)
  #expect(scheduler.checking.isEmpty)
  #expect(!fixture.states[drained...].contains { $0.page != nil })
  #expect(fixture.states.last == SuspendFixture.State(page: nil, next: nil, paused: true))
  scheduler.start()
  for _ in 0..<100 where fixture.waits.isEmpty { await Task.yield() }
  await settle()
  #expect(calls == 1)
  #expect(fixture.waits == [nil])
  #expect(fixture.states.last == SuspendFixture.State(page: nil, next: nil, paused: true))
}

@MainActor @Test func kickWhileSuspendedRunsNoCheck() async throws {
  let fixture = try SuspendFixture()
  var calls = 0
  let scheduler = fixture.scheduler(due: { _, _ in calls == 0 ? fixture.page : nil }) { _ in
    calls += 1
    return nil
  }
  defer { fixture.finish(scheduler) }
  scheduler.setAvailable(false)
  scheduler.start()
  for _ in 0..<100 where fixture.waits.isEmpty { await Task.yield() }
  scheduler.kick()
  for _ in 0..<100 where fixture.waits.count < 2 { await Task.yield() }
  await settle()
  #expect(calls == 0)
  #expect(fixture.waits == [nil, nil])
}

@MainActor @Test func schedulerHonorsMoveBeforeStarting() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-scheduler-move-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let t = Date(timeIntervalSince1970: 1000)
  let url = try #require(URL(string: "https://example.invalid"))
  let first = try store.addPage(name: "First", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: t)
  let second = try store.addPage(name: "Second", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: t)
  try store.movePage(pageID: second.id, toIndex: 0)
  let runner = CheckRunner(store: store, loader: SchedulerLoader(), effects: SchedulerEffects(), now: { t }, reportFailure: { _ in Issue.record("Runner failure") })
  var seen: [Int64] = []
  let scheduler = CheckScheduler(store: store, runner: runner, now: { t }, reportFailure: { _ in Issue.record("Scheduler failure") }, check: { page in
    seen.append(page.id)
    try? store.setPaused(true, pageID: page.id, at: t)
    return nil
  })
  scheduler.start()
  for _ in 0..<1000 where seen.count < 2 { await Task.yield() }
  await scheduler.stopAndDrain()
  #expect(seen == [second.id, first.id])
}
