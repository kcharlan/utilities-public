import Foundation
import Testing
import TripwireCore

@testable import Tripwire

@MainActor private final class IdleLoader: PageLoading {
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult { .failed(.timeout) }
}
@MainActor private final class IdleEffects: CheckEffects {
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {}
}
/// Checks that wait until released, recording start order and how many run at once.
@MainActor private final class GatedChecks {
  let home: URL
  let store: Store
  let time = Date(timeIntervalSince1970: 1000)
  var pages: [PageRecord] = []
  var started: [Int64] = []
  var cancelled: [Int64] = []
  var active = 0
  var maximum = 0
  private var gates: [Int64: CheckedContinuation<Void, Never>] = [:]
  init(pages count: Int) throws {
    home = FileManager.default.temporaryDirectory.appending(path: "tripwire-parallel-\(UUID())")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    for index in 0..<count { try add("page-\(index)") }
  }
  @discardableResult func add(_ name: String) throws -> PageRecord {
    let page = try store.addPage(
      name: name, url: #require(URL(string: "https://example.invalid/\(name)")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: time)
    pages.append(page)
    return page
  }
  func scheduler(limit: @escaping () -> Int, memory: @escaping () -> MemoryLevel = { .normal }, recheck: TimeInterval = CheckScheduler.defaultMemoryRecheck, resumeDelay: Duration = CheckScheduler.defaultResumeDelay) -> CheckScheduler {
    let time = time
    let runner = CheckRunner(
      store: store, loader: IdleLoader(), effects: IdleEffects(), now: { time },
      reportFailure: { _ in })
    return CheckScheduler(
      store: store, runner: runner, now: { time },
      reportFailure: { _ in Issue.record("Unexpected error") },
      check: { [unowned self] page in
        started.append(page.id)
        active += 1
        maximum = max(maximum, active)
        await withTaskCancellationHandler {
          await withCheckedContinuation { gates[page.id] = $0 }
        } onCancel: {
          Task { @MainActor in self.release(page.id) }
        }
        if Task.isCancelled { cancelled.append(page.id) }
        active -= 1
        try? store.setPaused(true, pageID: page.id, at: time)
        return true
      }, resumeDelay: resumeDelay, limit: limit, memoryLevel: memory, memoryRecheck: recheck)
  }
  func release(_ id: Int64) { gates.removeValue(forKey: id)?.resume() }
  func waitForStarts(_ count: Int) async {
    for _ in 0..<2000 where started.count < count { await Task.yield() }
    for _ in 0..<50 { await Task.yield() }
  }
  func finish(_ scheduler: CheckScheduler) async {
    scheduler.stop()
    for id in Array(gates.keys) { release(id) }
    await scheduler.stopAndDrain()
    try? FileManager.default.removeItem(at: home)
  }
}

@MainActor @Test func schedulerRunsUpToTheLimitInSidebarOrder() async throws {
  let checks = try GatedChecks(pages: 5)
  let ids = checks.pages.map(\.id)
  let scheduler = checks.scheduler(limit: { 3 })
  scheduler.start()
  await checks.waitForStarts(3)
  #expect(checks.started == Array(ids[0..<3]))
  #expect(scheduler.checking.map(\.id) == Array(ids[0..<3]))
  checks.release(ids[1])
  await checks.waitForStarts(4)
  #expect(checks.started == Array(ids[0..<4]))
  #expect(scheduler.checking.map(\.id) == [ids[0], ids[2], ids[3]])
  checks.release(ids[0])
  checks.release(ids[2])
  await checks.waitForStarts(5)
  #expect(checks.started == ids)
  #expect(checks.maximum == 3)
  await checks.finish(scheduler)
  #expect(scheduler.checking.isEmpty)
}

@MainActor @Test func kickStartsANewlyDuePageWhileAnotherCheckRuns() async throws {
  let checks = try GatedChecks(pages: 1)
  let scheduler = checks.scheduler(limit: { 2 })
  scheduler.start()
  await checks.waitForStarts(1)
  let late = try checks.add("late")
  scheduler.kick()
  await checks.waitForStarts(2)
  #expect(checks.started == [checks.pages[0].id, late.id])
  #expect(checks.maximum == 2)
  await checks.finish(scheduler)
}

@MainActor @Test func limitIsReadAgainForEachStartAndClampedToItsRange() async throws {
  let checks = try GatedChecks(pages: 12)
  let ids = checks.pages.map(\.id)
  var limit = 0
  let scheduler = checks.scheduler(limit: { limit })
  scheduler.start()
  await checks.waitForStarts(1)
  #expect(checks.started.count == 1, "A limit below the range runs one check")
  limit = 100
  scheduler.kick()
  await checks.waitForStarts(8)
  #expect(checks.started == Array(ids[0..<8]), "A limit above the range runs eight checks")
  await checks.finish(scheduler)
}

@MainActor @Test func becomingUnavailableCancelsEveryRunningCheck() async throws {
  let checks = try GatedChecks(pages: 3)
  let scheduler = checks.scheduler(limit: { 3 })
  scheduler.start()
  await checks.waitForStarts(3)
  scheduler.setAvailable(false)
  for _ in 0..<2000 where checks.active > 0 { await Task.yield() }
  #expect(Set(checks.cancelled) == Set(checks.pages.map(\.id)))
  #expect(scheduler.checking.isEmpty)
  await checks.finish(scheduler)
}

@MainActor @Test func stopDuringPublicationCancelsChildBeforeItStarts() async throws {
  let checks = try GatedChecks(pages: 1)
  let scheduler = checks.scheduler(limit: { 1 })
  scheduler.stateChanged = { pages, _, _ in
    if !pages.isEmpty { scheduler.stop() }
  }
  scheduler.start()
  for _ in 0..<1000 where scheduler.checking.isEmpty { await Task.yield() }
  await scheduler.stopAndDrain()
  scheduler.stateChanged = nil
  #expect(checks.started.isEmpty)
  #expect(scheduler.checking.isEmpty)
  try? FileManager.default.removeItem(at: checks.home)
}

@MainActor @Test func pageDueDuringNextQueryStartsWhileAnotherRuns() async throws {
  let checks = try GatedChecks(pages: 2)
  let first = checks.pages[0]
  let second = checks.pages[1]
  var time = checks.time
  let dueTime = time.addingTimeInterval(1)
  var starts: [Int64] = []
  var gates: [Int64: CheckedContinuation<Void, Never>] = [:]
  var open = false
  let runner = CheckRunner(store: checks.store, loader: IdleLoader(), effects: IdleEffects(), now: { time }, reportFailure: { _ in })
  let scheduler = CheckScheduler(store: checks.store, runner: runner, now: { time }, reportFailure: { _ in Issue.record("Unexpected error") }, due: { date, excluded in
    if !excluded.contains(first.id) { return first }
    if date >= dueTime && !excluded.contains(second.id) { return second }
    return nil
  }, next: { excluded in
    if !excluded.contains(second.id) { time = dueTime; return dueTime }
    return nil
  }, check: { page in
    starts.append(page.id)
    if !open { await withCheckedContinuation { gates[page.id] = $0 } }
    return true
  }, limit: { 2 })
  scheduler.start()
  for _ in 0..<2000 where starts.count < 2 { await Task.yield() }
  #expect(starts == [first.id, second.id])
  scheduler.stop()
  open = true
  for gate in gates.values { gate.resume() }
  await scheduler.stopAndDrain()
  try? FileManager.default.removeItem(at: checks.home)
}

@MainActor @Test func memoryPressureRunsOneCheckAtATimeUntilItClears() async throws {
  let checks = try GatedChecks(pages: 4)
  let ids = checks.pages.map(\.id)
  var level = MemoryLevel.elevated
  let scheduler = checks.scheduler(limit: { 4 }, memory: { level })
  var states: [MemoryState] = []
  scheduler.memoryChanged = { states.append($0) }
  scheduler.start()
  await checks.waitForStarts(1)
  #expect(checks.started == [ids[0]])
  #expect(scheduler.memory == .slowed(since: checks.time))
  checks.release(ids[0])
  await checks.waitForStarts(2)
  #expect(checks.started == [ids[0], ids[1]])
  #expect(checks.maximum == 1)
  level = .normal
  checks.release(ids[1])
  await checks.waitForStarts(4)
  #expect(checks.started == ids)
  #expect(checks.maximum == 2)
  #expect(states == [.slowed(since: checks.time), .normal])
  await checks.finish(scheduler)
}

@MainActor @Test func memoryPressureArrivingMidRoundStopsFurtherStarts() async throws {
  let checks = try GatedChecks(pages: 4)
  let ids = checks.pages.map(\.id)
  var level = MemoryLevel.normal
  let scheduler = checks.scheduler(limit: { 2 }, memory: { level })
  scheduler.start()
  await checks.waitForStarts(2)
  level = .elevated
  checks.release(ids[0])
  for _ in 0..<2000 where checks.active != 1 { await Task.yield() }
  for _ in 0..<50 { await Task.yield() }
  #expect(checks.started == [ids[0], ids[1]])
  checks.release(ids[1])
  await checks.waitForStarts(3)
  #expect(checks.started == [ids[0], ids[1], ids[2]])
  await checks.finish(scheduler)
}

@MainActor @Test func unreadableMemoryLevelKeepsTheLimitAndIsRecorded() async throws {
  let checks = try GatedChecks(pages: 3)
  let scheduler = checks.scheduler(limit: { 3 }, memory: { .unreadable })
  scheduler.start()
  await checks.waitForStarts(3)
  #expect(checks.maximum == 3)
  #expect(scheduler.memory == .unreadable)
  await checks.finish(scheduler)
}

@MainActor @Test func pressureIsNotRecordedAsSlowingWhenTheLimitIsOne() async throws {
  let checks = try GatedChecks(pages: 2)
  let scheduler = checks.scheduler(limit: { 1 }, memory: { .elevated })
  scheduler.start()
  await checks.waitForStarts(1)
  #expect(scheduler.memory == .normal)
  await checks.finish(scheduler)
}

@MainActor @Test func memoryIsReadAgainWhileNotNormal() async throws {
  let checks = try GatedChecks(pages: 1)
  var reads = 0
  let scheduler = checks.scheduler(limit: { 4 }, memory: { reads += 1; return .elevated }, recheck: 0.05)
  scheduler.start()
  await checks.waitForStarts(1)
  let initial = reads
  try await Task.sleep(for: .milliseconds(500))
  #expect(reads > initial)
  await checks.finish(scheduler)
}

@MainActor @Test func memoryObserverCanSuspendBeforeTheFirstCheck() async throws {
  let checks = try GatedChecks(pages: 1)
  var reads = 0
  let scheduler = checks.scheduler(limit: { 4 }, memory: { reads += 1; return .elevated }, resumeDelay: .zero)
  var armed = false
  scheduler.waitArmed = { armed = true }
  scheduler.memoryChanged = { _ in scheduler.setAvailable(false) }
  scheduler.start()
  for _ in 0..<2000 where !armed { await Task.yield() }
  #expect(armed)
  #expect(checks.started.isEmpty)
  #expect(scheduler.checking.isEmpty)
  let heldReads = reads
  scheduler.kick()
  armed = false
  for _ in 0..<2000 where !armed { await Task.yield() }
  #expect(armed)
  #expect(reads == heldReads)
  #expect(checks.started.isEmpty)
  scheduler.memoryChanged = nil
  scheduler.setAvailable(true)
  await checks.waitForStarts(1)
  #expect(checks.started == [checks.pages[0].id])
  await checks.finish(scheduler)
}

@MainActor @Test func firstMemoryReadIsReportedEvenWhenNormal() async throws {
  let checks = try GatedChecks(pages: 1)
  let scheduler = checks.scheduler(limit: { 4 })
  var states: [MemoryState] = []
  scheduler.memoryChanged = { states.append($0) }
  scheduler.start()
  await checks.waitForStarts(1)
  #expect(states == [.normal])
  await checks.finish(scheduler)
}

@MainActor @Test func lockingDuringPairedLoadsPreservesEveryRecord() async throws {
  let checks = try GatedChecks(pages: 4)
  defer { try? FileManager.default.removeItem(at: checks.home) }
  let loader = CancellableLoader()
  let effects = Effects()
  let runner = CheckRunner(store: checks.store, loader: loader, effects: effects, now: { checks.time },
    reportFailure: { Issue.record("\($0)") })
  let scheduler = CheckScheduler(store: checks.store, runner: runner, now: { checks.time },
    reportFailure: { Issue.record("\($0)") })
  let source = RecordingSource()
  let events = SystemEvents(sources: [source], initial: { ScreenState() }, wake: {},
    availability: { scheduler.setAvailable($0) })
  events.start()
  scheduler.start()
  for _ in 0..<2000 where loader.started < 8 { await Task.yield() }
  #expect(loader.started == 8)
  await source.send(.screenLocked)
  for _ in 0..<2000 where loader.cancelled < 8 { await Task.yield() }
  #expect(loader.cancelled == 8)
  events.stop()
  await scheduler.stopAndDrain()
  #expect(try checks.store.pages() == checks.pages)
  #expect(try checks.store.noticeHeads().isEmpty)
  #expect(effects.decisions.isEmpty)
}
