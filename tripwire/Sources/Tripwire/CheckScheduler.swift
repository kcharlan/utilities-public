import Foundation
import Observation
import TripwireCore

/// Shared by the scheduler and check activity. A persisted request is not a new user action.
@MainActor @Observable final class CheckBackoff {
  struct Delay: Equatable {
    let reason: CheckDeferral
    let until: Date
  }
  fileprivate var delays: [Int64: Delay] = [:]
  fileprivate var earliest: Date? { delays.values.map(\.until).min() }

  func excluding(at date: Date) -> Set<Int64> {
    Set(delays.compactMap { $0.value.until > date ? $0.key : nil })
  }
  func delay(for id: Int64, at date: Date) -> Delay? {
    guard let delay = delays[id], delay.until > date else { return nil }
    return delay
  }
  func retryIfObscured(_ id: Int64) {
    if delays[id]?.reason == .obscured { delays[id] = nil }
  }
  func deferCheck(_ id: Int64, reason: CheckDeferral, until date: Date) {
    delays[id] = Delay(reason: reason, until: date)
  }
}

@MainActor final class CheckScheduler {
  /// How long the screen must stay available before checks resume, so windows are visible again
  /// after a display wake or an unlock.
  static let defaultResumeDelay: Duration = .seconds(10)
  typealias DueQuery = (Date, Set<Int64>) throws -> PageRecord?
  typealias NextQuery = (Set<Int64>) throws -> Date?
  private let due: DueQuery
  private let next: NextQuery
  private let check: (PageRecord) async -> CheckDeferral?
  private let now: () -> Date
  private let reportFailure: (String) -> Void
  private let waitOverride: ((Date?) async -> Void)?
  private let resumeDelay: Duration
  private var loop: Task<Void, Never>?
  private var waiter: CheckedContinuation<Void, Never>?
  private var waiterID: UUID?
  private var timer: Task<Void, Never>?
  private var signal = false
  let backoff = CheckBackoff()
  private let retryInterval: TimeInterval = 300
  private var suspended = false
  private var running = false
  private var resumeTask: Task<Void, Never>?
  private let limit: () -> Int
  private let memoryLevel: () -> MemoryLevel
  private let memoryRecheck: TimeInterval
  static let defaultMemoryRecheck: TimeInterval = 60
  private(set) var memory = MemoryState.normal
  var memoryChanged: ((MemoryState) -> Void)?
  private var memoryReported = false
  private var tasks: [Int64: Task<Void, Never>] = [:]
  private(set) var checking: [PageRecord] = []
  private(set) var nextWake: Date?
  var stateChanged: (([PageRecord], Date?, Bool) -> Void)?
  var waitArmed: (() -> Void)?
  init(
    store: Store, runner: CheckRunner, now: @escaping () -> Date = Date.init,
    reportFailure: @escaping (String) -> Void,
    due: DueQuery? = nil, next: NextQuery? = nil, wait: ((Date?) async -> Void)? = nil,
    check: ((PageRecord) async -> CheckDeferral?)? = nil, resumeDelay: Duration = CheckScheduler.defaultResumeDelay,
    limit: (() -> Int)? = nil, memoryLevel: @escaping () -> MemoryLevel = { .normal },
    memoryRecheck: TimeInterval = CheckScheduler.defaultMemoryRecheck
  ) {
    self.memoryLevel = memoryLevel
    self.memoryRecheck = memoryRecheck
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
    let configured = min(max(limit(), range.lowerBound), range.upperBound)
    let level = memoryLevel()
    noteMemory(level, configured: configured)
    return level == .elevated ? 1 : configured
  }
  private func noteMemory(_ level: MemoryLevel, configured: Int) {
    let next: MemoryState
    switch level {
    case .unreadable: next = .unreadable
    case .elevated where configured > 1:
      if case .slowed = memory { return }
      next = .slowed(since: now())
    default: next = .normal
    }
    guard next != memory || !memoryReported else { return }
    memoryReported = true
    memory = next
    memoryChanged?(next)
  }
  private func recheck(_ date: Date?) -> Date? {
    guard memory != .normal else { return date }
    let soon = now().addingTimeInterval(memoryRecheck)
    return min(date ?? soon, soon)
  }
  private var unavailable: Set<Int64> { Set(backoff.delays.keys).union(checking.map(\.id)) }
  private func finished(_ page: PageRecord, deferral: CheckDeferral?) {
    tasks.removeValue(forKey: page.id)
    checking.removeAll { $0.id == page.id }
    if let deferral, !Task.isCancelled {
      backoff.deferCheck(page.id, reason: deferral, until: now().addingTimeInterval(retryInterval))
    }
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
      backoff.delays = backoff.delays.filter { $0.value.until > now() }
      do {
        while !Task.isCancelled, !suspended {
          let availableSlots = slots
          guard !Task.isCancelled, !suspended, checking.count < availableSlots,
            let page = try due(now(), unavailable), !checking.contains(where: { $0.id == page.id }) else { break }
          checking.append(page); nextWake = nil
          tasks[page.id] = Task { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled else { self.finished(page, deferral: nil); return }
            let deferral = await self.check(page)
            self.finished(page, deferral: deferral)
          }
          publish()
        }
        guard !Task.isCancelled else { break }
        if suspended { continue }
        if checking.isEmpty {
          let date = try next(Set(backoff.delays.keys))
          nextWake = [date, backoff.earliest].compactMap { $0 }.min()
          publish()
          await waitUntil(recheck(nextWake), idle: true)
        } else {
          var wake: Date?
          let availableSlots = slots
          guard !Task.isCancelled else { break }
          if suspended { continue }
          if checking.count < availableSlots {
            wake = [try next(unavailable), backoff.earliest].compactMap { $0 }.min()
          }
          await waitUntil(recheck(wake), idle: false)
        }
      } catch {
        reportFailure(error.localizedDescription)
        let retry = now().addingTimeInterval(retryInterval)
        if checking.isEmpty { nextWake = retry; publish() }
        await waitUntil(recheck(retry), idle: checking.isEmpty)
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
