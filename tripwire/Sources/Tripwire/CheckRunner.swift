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
  /// Told each stage of a check and when it ends, however it ends.
  weak var activity: (any CheckActivityReporting)?
  init(
    store: Store, loader: any PageLoading, effects: any CheckEffects,
    now: @escaping () -> Date, reportFailure: @escaping (String) -> Void
  ) {
    self.store = store
    self.loader = loader
    self.effects = effects
    self.now = now
    self.reportFailure = reportFailure
  }
  func check(_ page: PageRecord) async -> Bool {
    defer { activity?.checkEnded(page: page) }
    do {
      let rows = try store.noise(pageID: page.id)
      let snapshot = page.snapshot(
        noise: Noise(rows: rows), userNoise: Noise(rows: rows, userOnly: true))
      let beganAt = now()
      activity?.checkStage(.firstLoad, page: page)
      let first = await loader.load(page.url)
      guard !Task.isCancelled else { return true }
      let second: LoadResult?
      if case .loaded = first {
        activity?.checkStage(.secondLoad, page: page)
        second = await loader.load(page.url)
      } else {
        second = nil
      }
      guard !Task.isCancelled else { return true }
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
