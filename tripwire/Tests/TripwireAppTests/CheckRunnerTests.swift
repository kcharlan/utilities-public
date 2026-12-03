import Foundation
import Testing
import TripwireTestSupport

@testable import Tripwire
@testable import TripwireCore

@MainActor private final class ScriptedLoader: PageLoading {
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
@MainActor private final class Effects: CheckEffects {
  var decisions: [CheckDecision] = []
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {
    decisions.append(decision)
  }
}
@MainActor @Test func runnerAppliesAndSkipsSecondFailure() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-runner-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let time = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(
    name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any,
    phrase: nil, intervalSeconds: nil, at: time)
  let loader = ScriptedLoader([.failed(.network("synthetic"))])
  let effects = Effects()
  let runner = CheckRunner(
    store: store, loader: loader, effects: effects, now: { time },
    reportFailure: { _ in Issue.record("Unexpected store error") })
  #expect(await runner.check(page))
  #expect(loader.calls == 1)
  #expect(try store.page(page.id)?.consecutiveFailures == 1)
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
  var started = false
  func load(_ url: URL) async -> LoadResult {
    started = true
    try? await Task.sleep(for: .seconds(30))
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
  for _ in 0..<100 where !loader.started { await Task.yield() }
  #expect(loader.started)
  task.cancel()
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
        try? store.ignore(value: "synthetic", kind: .text, pageID: page.id, at: time)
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
  let loader = ScriptedLoader([.failed(.timeout)])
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
    .loaded(changed), .loaded(newer), .loaded(newer),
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
  guard case .changeUpdated = effects.decisions.last?.outcome else {
    Issue.record("Expected existing change update")
    return
  }
  #expect(try store.page(page.id)?.openChange != nil)
}
