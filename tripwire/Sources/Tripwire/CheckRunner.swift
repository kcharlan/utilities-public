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
/// Only an interrupted capture can be retried early by a user action.
enum CheckDeferral { case obscured, internalError }

@MainActor final class CheckRunner {
  typealias CookieReader = @MainActor (URL, @escaping @MainActor (Set<CookieIdentity>?) -> Void) -> Void
  var readCookies: CookieReader?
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
  func loadTwice(_ url: URL, policy: CapturePolicy) async -> (LoadResult, LoadResult) {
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
  func sample(_ url: URL) async -> Set<CookieIdentity>? {
    guard url.scheme?.lowercased() == "https", let readCookies, !Task.isCancelled else { return nil }
    let (stream, sink) = AsyncStream<Set<CookieIdentity>>.makeStream()
    let deadline = ContinuousClock.now + .seconds(1)
    let timeout = Task {
      try? await Task.sleep(until: deadline, clock: .continuous)
      sink.finish()
    }
    defer { timeout.cancel(); sink.finish() }
    readCookies(url) { identities in
      if ContinuousClock.now < deadline, let identities { sink.yield(identities) }
      sink.finish()
    }
    var iterator = stream.makeAsyncIterator()
    return await iterator.next()
  }

  func check(_ page: PageRecord) async -> CheckDeferral? {
    defer { activity?.checkEnded(page: page) }
    guard (page.mode == .newLinks) == (page.options.linkRule != nil),
          page.mode != .newLinks || page.phrase == nil else {
      reportFailure("Choose links before running a link check.")
      return .internalError
    }
    return await attempt(page, canRetry: true)
  }

  // A hidden document and a changing post list share one retry. Discard
  // both samples and start over with fresh timestamps and cookie evidence.
  private func retry(_ page: PageRecord) async -> CheckDeferral? {
    do {
      if secondLoadDelay > .zero { try await pause(secondLoadDelay) }
      guard !Task.isCancelled, try store.page(page.id)?.revision == page.revision else { return nil }
    } catch is CancellationError {
      return nil
    } catch {
      reportFailure(error.localizedDescription)
      return .internalError
    }
    return await attempt(page, canRetry: false)
  }

  private func attempt(_ page: PageRecord, canRetry: Bool) async -> CheckDeferral? {
    do {
      let rows = page.mode == .newLinks ? [] : try store.noise(pageID: page.id)
      var snapshot = page.snapshot(
        noise: Noise(rows: rows), userNoise: Noise(rows: rows, userOnly: true))
      let beganAt = now()
      activity?.checkStage(.loading, page: page)
      let before = await sample(page.url)
      guard !Task.isCancelled else { return nil }
      let (first, second) = await loadTwice(page.url, policy: CapturePolicy(snapshot))
      guard !Task.isCancelled else { return nil }
      // Leave the page due for the scheduler's backoff, including any pending evidence.
      if first == .obscured || second == .obscured {
        // As with Store.apply, never act on a result from an obsolete watch definition.
        guard try store.page(page.id)?.revision == page.revision else { return nil }
        return canRetry ? await retry(page) : .obscured
      }
      let post = await sample(page.url)
      guard !Task.isCancelled else { return nil }
      if let before, let post, let prior = store.cookieCandidates[page.id] {
        snapshot.cookieLoss = !prior.isSubset(of: before.union(post))
      }
      activity?.checkStage(.comparing, page: page)
      if page.mode == .newLinks, case .loaded(let sample) = second,
         let keys = sample.linkKeys, page.options.linkRule?.validInventory(keys) == true {
        snapshot.seenLinks = try store.seenLinks(pageID: page.id, among: keys)
      }
      let threshold = try store.value(.failuresBeforeAlert)
      let decision = CheckEvaluator.evaluate(
        snapshot, first: first, second: second, beganAt: beganAt, failuresBeforeAlert: threshold)
      guard !Task.isCancelled else { return nil }
      if canRetry && decision.retryPostMismatch { return await retry(page) }
      if let after = try store.apply(
        decision, to: page.id, expectedRevision: page.revision, at: now(), memberCookies: before == nil ? nil : post)
      {
        effects.checkFinished(before: page, after: after, decision: decision)
      }
      return nil
    } catch {
      reportFailure(error.localizedDescription)
      return .internalError
    }
  }
}
