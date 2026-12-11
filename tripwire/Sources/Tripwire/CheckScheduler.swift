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
  private let limit: () -> Int
  private var tasks: [Int64: Task<Void, Never>] = [:]
  private(set) var checking: [PageRecord] = []
  private(set) var nextWake: Date?
  var stateChanged: (([PageRecord], Date?, Bool) -> Void)?
  var waitArmed: (() -> Void)?
  init(
    store: Store, runner: CheckRunner, now: @escaping () -> Date = Date.init,
    reportFailure: @escaping (String) -> Void,
    due: DueQuery? = nil, next: NextQuery? = nil, wait: ((Date?) async -> Void)? = nil,
    check: ((PageRecord) async -> Bool)? = nil, resumeDelay: Duration = CheckScheduler.defaultResumeDelay,
    limit: (() -> Int)? = nil
  ) {
    self.limit = limit ?? { (try? store.value(.checksAtOnce)) ?? SettingKey.checksAtOnce.defaultValue }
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
    for task in tasks.values { task.cancel() }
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
    for task in tasks.values { task.cancel() }
    wakeWaiter()
  }
  func stopAndDrain() async {
    let current = loop
    stop()
    await current?.value
  }
  func kick() { if waiter != nil { wakeWaiter() } else { signal = true } }
  /// Suspends checks at once while the screen is unavailable, cancelling any in progress, and
  /// resumes them once it has been available for `resumeDelay`.
  func setAvailable(_ available: Bool) {
    resumeTask?.cancel()
    resumeTask = nil
    if !available {
      guard !suspended else { return }
      suspended = true
      if running && !checking.isEmpty {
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
  private var slots: Int {
    let range = SettingKey.checksAtOnceRange
    return min(max(limit(), range.lowerBound), range.upperBound)
  }
  private var unavailable: Set<Int64> { Set(backedOff.keys).union(checking.map(\.id)) }
  private func finished(_ page: PageRecord, success: Bool) {
    tasks.removeValue(forKey: page.id)
    checking.removeAll { $0.id == page.id }
    if !success, !Task.isCancelled { backedOff[page.id] = now().addingTimeInterval(backoff) }
    publish()
    kick()
  }
  private func run() async {
    defer { checking = []; nextWake = nil; publish() }
    while !Task.isCancelled {
      if suspended {
        nextWake = nil; publish()
        await waitUntil(nil, idle: true)
        continue
      }
      backedOff = backedOff.filter { $0.value > now() }
      do {
        while !Task.isCancelled, !suspended, checking.count < slots,
          let page = try due(now(), unavailable), !checking.contains(where: { $0.id == page.id }) {
          checking.append(page); nextWake = nil
          tasks[page.id] = Task { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled else { self.finished(page, success: true); return }
            let success = await self.check(page)
            self.finished(page, success: success)
          }
          publish()
        }
        guard !Task.isCancelled else { break }
        if suspended { continue }
        if checking.isEmpty {
          let date = try next(Set(backedOff.keys))
          nextWake = [date, backedOff.values.min()].compactMap { $0 }.min()
          publish()
          await waitUntil(nextWake, idle: true)
        } else {
          var wake: Date?
          if checking.count < slots {
            wake = [try next(unavailable), backedOff.values.min()].compactMap { $0 }.min()
          }
          await waitUntil(wake, idle: false)
        }
      } catch {
        reportFailure(error.localizedDescription)
        let retry = now().addingTimeInterval(backoff)
        if checking.isEmpty { nextWake = retry; publish() }
        await waitUntil(retry, idle: checking.isEmpty)
      }
    }
    let draining = Array(tasks.values)
    for task in draining { task.cancel() }
    for task in draining { await task.value }
  }
  private func waitUntil(_ date: Date?, idle: Bool) async {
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
        if idle, let waitOverride {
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
