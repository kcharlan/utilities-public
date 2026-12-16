import Foundation
import Testing
import TripwireTestSupport

@testable import Tripwire
@testable import TripwireCore

@MainActor final class ScriptedLoader: PageLoading {
  var results: [LoadResult]
  var calls = 0
  var onLoad: (() -> Void)?
  init(_ results: [LoadResult]) { self.results = results }
  func load(_ url: URL) async -> LoadResult {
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
  func load(_ url: URL) async -> LoadResult {
    started += 1
    let index = started
    if !released { await withCheckedContinuation { waiting.append($0) } }
    finished.append(index)
    return .loaded(
      Capture.make(status: 200, finalURL: url.absoluteString, rawText: "synthetic \(index)", rawImages: []))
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
  let runner = CheckRunner(
    store: store, loader: loader, effects: Effects(), now: { time },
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
  #expect(await task.value)
  #expect(try store.page(page.id)?.baseline?.textLines == ["synthetic 2"])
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
  #expect(await runner.check(page))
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
  #expect(await runner.check(page))
  #expect(try store.page(page.id)?.baseline == nil)
  #expect(effects.decisions.isEmpty)
}
@MainActor private final class CancellableLoader: PageLoading {
  var started = 0
  var cancelled = 0
  func load(_ url: URL) async -> LoadResult {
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
  let task = Task { await runner.check(page) }
  let clock = ContinuousClock()
  let startDeadline = clock.now + .seconds(1)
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
  _ = await task.value
  #expect(try store.page(page.id)?.lastCheckAt == nil)
  #expect(effects.decisions.isEmpty)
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
    #expect(await runner.check(page))
    #expect(try store.page(page.id)?.baseline == page.baseline)
    #expect(effects.decisions.isEmpty)
  }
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
  #expect(await !runner.check(page))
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
  #expect(await runner.check(page))
  try store.requestCheckAfterSignIn(pageID: page.id, at: time)
  #expect(await runner.check(try #require(try store.page(page.id))))
  #expect(effects.decisions.last?.outcome == .pending)
  time.addTimeInterval(60)
  #expect(await runner.check(try #require(try store.page(page.id))))
  guard case .changed = effects.decisions.last?.outcome else {
    Issue.record("Expected confirmed change")
    return
  }
  try store.requestCheckAfterSignIn(pageID: page.id, at: time)
  #expect(await runner.check(try #require(try store.page(page.id))))
  #expect(effects.decisions.last?.outcome == .pending)
  #expect(try store.page(page.id)?.openChange?.capture == changed)
  time.addTimeInterval(60)
  #expect(await runner.check(try #require(try store.page(page.id))))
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
  func load(_ url: URL) async -> LoadResult {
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
  #expect(await runner.check(page))
  #expect(pauses == [.seconds(3)])
  #expect(startedBeforePause == [1])
  #expect(loader.started == 2)
  #expect(effects.decisions.first?.newNoise.text == ["00:00:00", "00:00:03"])
  #expect(try store.page(page.id)?.baseline?.textLines == ["synthetic", "00:00:03"])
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
