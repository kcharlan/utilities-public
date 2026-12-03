import Foundation
import Testing
import TripwireCore

@testable import Tripwire

@MainActor private final class SchedulerLoader: PageLoading {
  func load(_ url: URL) async -> LoadResult { .failed(.timeout) }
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
      return page.id != first.id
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
      return true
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
      return calls.count > 1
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
  func load(_ url: URL) async -> LoadResult {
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
@MainActor @Test func schedulerUsesRealStoreOrderAndRunsNewlyDueOnKick() async throws {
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
    reportFailure: { _ in Issue.record("Scheduler failure") })
  scheduler.start()
  for _ in 0..<1000 where effects.ids.count < 2 { await Task.yield() }
  #expect(effects.ids == [earlier.id, later.id])
  #expect(loader.paths == ["/earlier", "/earlier", "/later", "/later"])
  #expect(try store.page(paused.id)?.lastCheckAt == nil)
  #expect(try store.page(earlier.id)?.baseline != nil)
  #expect(try store.page(later.id)?.baseline != nil)
  let newlyDue = try add("new", time)
  scheduler.kick()
  for _ in 0..<1000 where effects.ids.count < 3 { await Task.yield() }
  #expect(effects.ids == [earlier.id, later.id, newlyDue.id])
  #expect(try store.page(newlyDue.id)?.baseline != nil)
  scheduler.stop()
}
