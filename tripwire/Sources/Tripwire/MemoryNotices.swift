import Foundation

/// Announces slowed checks at most once per hour within this app run.
@MainActor final class MemoryNotices {
  static let id = "memory"
  static let minimumGap: Duration = .seconds(3600)
  private let notifier: UserNotifier
  private let now: () -> ContinuousClock.Instant
  private let sleep: (Duration) async -> Void
  private let currentLimit: (() -> Int)?
  private var lastSent: ContinuousClock.Instant?
  private var slowed = false
  private var limit = 1
  private(set) var deferred: Task<Void, Never>?
  init(notifier: UserNotifier, now: @escaping () -> ContinuousClock.Instant = { .now },
    sleep: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) },
    currentLimit: (() -> Int)? = nil) {
    self.notifier = notifier; self.now = now; self.sleep = sleep; self.currentLimit = currentLimit
  }
  func changed(to state: MemoryState, limit: Int) {
    self.limit = limit
    if case .slowed = state { slowed = true } else { slowed = false }
    deferred?.cancel(); deferred = nil
    guard slowed else { notifier.invalidate(Self.id); return }
    if !deferIfNeeded() { enqueue() }
  }
  private func enqueue() {
    notifier.enqueue(Notice(id: Self.id, pageID: nil, episode: "", title: ActivityCopy.memoryNoticeTitle,
      body: "", category: "", bodyForPost: { [weak self] in self?.bodyForPost() },
      didPost: { [weak self] in self?.lastSent = self?.now() }))
  }
  private func bodyForPost() -> String? {
    guard slowed else { return nil }
    let limit = currentLimit?() ?? limit
    guard limit > 1 else { return nil }
    guard !deferIfNeeded() else { return nil }
    return ActivityCopy.memoryNoticeBody(limit: limit)
  }
  private func deferIfNeeded() -> Bool {
    let wait = lastSent.map { $0.advanced(by: Self.minimumGap) - now() } ?? .zero
    if wait > .zero {
      deferred?.cancel()
      let sleep = sleep
      deferred = Task { [weak self] in
        await sleep(wait)
        guard !Task.isCancelled, let self, self.slowed else { return }
        self.enqueue()
      }
      return true
    }
    return false
  }
}
