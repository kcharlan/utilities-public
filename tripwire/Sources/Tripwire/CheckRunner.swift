import Foundation
import TripwireCore

@MainActor protocol CheckEffects: AnyObject {
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision)
}
@MainActor final class CheckEffectsGroup: CheckEffects {
  private var members: [any CheckEffects] = []
  func add(_ member: any CheckEffects) { members.append(member) }
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {
    for member in members { member.checkFinished(before: before, after: after, decision: decision) }
  }
}
@MainActor final class CheckRunner {
  private let store: Store
  private let loader: any PageLoading
  private let effects: any CheckEffects
  private let now: () -> Date
  private let reportFailure: (String) -> Void
  /// How long after the first load the app starts the second. A value that changes every second,
  /// such as a countdown, then differs between the two loads and is learned as noise.
  static let defaultSecondLoadDelay: Duration = .seconds(3)
  private let secondLoadDelay: Duration
  private let pause: @MainActor @Sendable (Duration) async throws -> Void
  /// Told each stage of a check and when it ends, however it ends.
  weak var activity: (any CheckActivityReporting)?
  /// The delay defaults to none for tests; the app passes `defaultSecondLoadDelay`.
  init(
    store: Store, loader: any PageLoading, effects: any CheckEffects,
    now: @escaping () -> Date, reportFailure: @escaping (String) -> Void,
    secondLoadDelay: Duration = .zero,
    pause: @escaping @MainActor @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.secondLoadDelay = secondLoadDelay
    self.pause = pause
    self.store = store
    self.loader = loader
    self.effects = effects
    self.now = now
    self.reportFailure = reportFailure
  }
  /// Loads the address twice, overlapping, the second load starting `secondLoadDelay` after the
  /// first. The first result is the load that started first. A check cancelled during the delay
  /// starts no second load.
  private func loadTwice(_ url: URL, policy: CapturePolicy) async -> (LoadResult, LoadResult) {
    let loader = loader
    let first = Task { await loader.load(url, policy: policy) }
    let delay = secondLoadDelay
    let pause = pause
    let second = Task { () -> LoadResult in
      if delay > .zero {
        do { try await pause(delay) } catch { return .failed(.timeout) }
        guard !Task.isCancelled else { return .failed(.timeout) }
      }
      return await loader.load(url, policy: policy)
    }
    return await withTaskCancellationHandler {
      (await first.value, await second.value)
    } onCancel: {
      first.cancel()
      second.cancel()
    }
  }
  func check(_ page: PageRecord) async -> Bool {
    defer { activity?.checkEnded(page: page) }
    do {
      let rows = try store.noise(pageID: page.id)
      let snapshot = page.snapshot(
        noise: Noise(rows: rows), userNoise: Noise(rows: rows, userOnly: true))
      let beganAt = now()
      activity?.checkStage(.loading, page: page)
      let (first, second) = await loadTwice(page.url, policy: CapturePolicy(snapshot))
      guard !Task.isCancelled else { return true }
      // Leave the page due for the scheduler's backoff, including any pending evidence.
      guard first != .obscured, second != .obscured else { return false }
      activity?.checkStage(.comparing, page: page)
      let threshold = try store.value(.failuresBeforeAlert)
      let decision = CheckEvaluator.evaluate(
        snapshot, first: first, second: second, beganAt: beganAt, failuresBeforeAlert: threshold)
      if let after = try store.apply(
        decision, to: page.id, expectedRevision: page.revision, at: now())
      {
        effects.checkFinished(before: page, after: after, decision: decision)
      }
      return true
    } catch {
      reportFailure(error.localizedDescription)
      return false
    }
  }
}
