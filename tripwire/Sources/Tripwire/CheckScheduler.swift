import Foundation
import TripwireCore

@MainActor final class CheckScheduler {
  /// How long the screen must stay available before checks resume, so windows are visible again
  /// after a display wake or an unlock.
  static let defaultResumeDelay: Duration = .seconds(10)
  typealias DueQuery = (Date, Set<Int64>) throws -> PageRecord?
  typealias NextQuery = (Set<Int64>) throws -> Date?
  private let due: DueQuery
  private let next: NextQuery
  private let check: (PageRecord) async -> Bool
  private let now: () -> Date
  private let reportFailure: (String) -> Void
  private let waitOverride: ((Date?) async -> Void)?
  private let resumeDelay: Duration
  private var loop: Task<Void, Never>?
  private var waiter: CheckedContinuation<Void, Never>?
  private var waiterID: UUID?
  private var timer: Task<Void, Never>?
  private var signal = false
  private var backedOff: [Int64: Date] = [:]
  func effectiveBackoff(at date: Date) -> Set<Int64> {
    Set(backedOff.compactMap { $0.value > date ? $0.key : nil })
  }
  private let backoff: TimeInterval = 300
  private var suspended = false
  private var running = false
  private var resumeTask: Task<Void, Never>?
  private(set) var checking: PageRecord?
  private(set) var nextWake: Date?
  var stateChanged: ((PageRecord?, Date?, Bool) -> Void)?
  var waitArmed: (() -> Void)?
  init(
    store: Store, runner: CheckRunner, now: @escaping () -> Date = Date.init,
    reportFailure: @escaping (String) -> Void,
    due: DueQuery? = nil, next: NextQuery? = nil, wait: ((Date?) async -> Void)? = nil,
    check: ((PageRecord) async -> Bool)? = nil, resumeDelay: Duration = CheckScheduler.defaultResumeDelay
  ) {
    self.due = due ?? { try store.nextDuePage(at: $0, excluding: $1) }
    self.next = next ?? { try store.nextCheckDate(excluding: $0) }
    self.check = check ?? { await runner.check($0) }
    self.now = now
    self.reportFailure = reportFailure
    waitOverride = wait
    self.resumeDelay = resumeDelay
  }
  func start() {
    running = true
    let previous = loop
    previous?.cancel()
    wakeWaiter()
    loop = Task { [weak self] in
      await previous?.value
      guard !Task.isCancelled else { return }
      await self?.run()
    }
  }
  func stop() {
    running = false
    loop?.cancel()
    wakeWaiter()
  }
  func stopAndDrain() async {
    let current = loop
    stop()
    await current?.value
  }
  func kick() { if waiter != nil { wakeWaiter() } else { signal = true } }
  /// Suspends checks at once while the screen is unavailable, cancelling one in progress, and
  /// resumes them once it has been available for `resumeDelay`.
  func setAvailable(_ available: Bool) {
    resumeTask?.cancel()
    resumeTask = nil
    if !available {
      guard !suspended else { return }
      suspended = true
      if running && checking != nil {
        start()
      } else {
        wakeWaiter()
        publish()
      }
    } else {
      guard suspended else { return }
      let delay = resumeDelay
      resumeTask = Task { [weak self] in
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled, let self else { return }
        self.suspended = false
        self.resumeTask = nil
        self.kick()
        self.publish()
      }
    }
  }
  private func wakeWaiter(_ expectedID: UUID? = nil) {
    guard expectedID == nil || expectedID == waiterID else { return }
    timer?.cancel()
    timer = nil
    let waiting = waiter
    waiter = nil
    waiterID = nil
    waiting?.resume()
  }
  private func publish() { stateChanged?(checking, nextWake, suspended) }
  private func run() async {
    defer {
      checking = nil
      nextWake = nil
      publish()
    }
    while !Task.isCancelled {
      if suspended {
        nextWake = nil
        publish()
        await waitUntil(nil)
        continue
      }
      backedOff = backedOff.filter { $0.value > now() }
      do {
        while !Task.isCancelled, !suspended, let page = try due(now(), Set(backedOff.keys)) {
          checking = page
          nextWake = nil
          publish()
          let success = await check(page)
          checking = nil
          publish()
          guard !Task.isCancelled else { return }
          if !success { backedOff[page.id] = now().addingTimeInterval(backoff) }
          backedOff = backedOff.filter { $0.value > now() }
        }
        guard !Task.isCancelled else { return }
        if suspended { continue }
        let date = try next(Set(backedOff.keys))
        nextWake = [date, backedOff.values.min()].compactMap { $0 }.min()
        publish()
        await waitUntil(nextWake)
      } catch {
        reportFailure(error.localizedDescription)
        nextWake = now().addingTimeInterval(backoff)
        publish()
        await waitUntil(nextWake)
      }
    }
  }
  private func waitUntil(_ date: Date?) async {
    if signal {
      signal = false
      return
    }
    let id = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          continuation.resume()
          return
        }
        waiter = continuation
        waiterID = id
        if let waitOverride {
          timer = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await waitOverride(date)
            guard !Task.isCancelled else { return }
            self?.wakeWaiter(id)
          }
        } else if let date {
          let delay = max(0, date.timeIntervalSince(now()))
          timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.wakeWaiter(id)
          }
        }
        waitArmed?()
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.wakeWaiter(id) }
    }
  }
}
