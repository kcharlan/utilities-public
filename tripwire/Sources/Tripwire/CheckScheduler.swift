import Foundation
import TripwireCore

@MainActor final class CheckScheduler {
  typealias DueQuery = (Date, Set<Int64>) throws -> PageRecord?
  typealias NextQuery = (Set<Int64>) throws -> Date?
  private let due: DueQuery
  private let next: NextQuery
  private let check: (PageRecord) async -> Bool
  private let now: () -> Date
  private let reportFailure: (String) -> Void
  private let waitOverride: ((Date?) async -> Void)?
  private var loop: Task<Void, Never>?
  private var waiter: CheckedContinuation<Void, Never>?
  private var waiterID: UUID?
  private var timer: Task<Void, Never>?
  private var signal = false
  private var backedOff: [Int64: Date] = [:]
  private let backoff: TimeInterval = 300
  private(set) var checking: PageRecord?
  private(set) var nextWake: Date?
  var stateChanged: ((PageRecord?, Date?) -> Void)?
  var waitArmed: (() -> Void)?
  init(
    store: Store, runner: CheckRunner, now: @escaping () -> Date = Date.init,
    reportFailure: @escaping (String) -> Void,
    due: DueQuery? = nil, next: NextQuery? = nil, wait: ((Date?) async -> Void)? = nil,
    check: ((PageRecord) async -> Bool)? = nil
  ) {
    self.due = due ?? { try store.nextDuePage(at: $0, excluding: $1) }
    self.next = next ?? { try store.nextCheckDate(excluding: $0) }
    self.check = check ?? { await runner.check($0) }
    self.now = now
    self.reportFailure = reportFailure
    waitOverride = wait
  }
  func start() {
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
    loop?.cancel()
    wakeWaiter()
  }
  func stopAndDrain() async {
    let current = loop
    stop()
    await current?.value
  }
  func kick() { if waiter != nil { wakeWaiter() } else { signal = true } }
  private func wakeWaiter(_ expectedID: UUID? = nil) {
    guard expectedID == nil || expectedID == waiterID else { return }
    timer?.cancel()
    timer = nil
    let waiting = waiter
    waiter = nil
    waiterID = nil
    waiting?.resume()
  }
  private func publish() { stateChanged?(checking, nextWake) }
  private func run() async {
    defer {
      checking = nil
      nextWake = nil
      publish()
    }
    while !Task.isCancelled {
      backedOff = backedOff.filter { $0.value > now() }
      do {
        while !Task.isCancelled, let page = try due(now(), Set(backedOff.keys)) {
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
