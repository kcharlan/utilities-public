import Foundation
import Observation
import TripwireCore

/// The part of a check that is running. The two loads of a page overlap, the second starting a few seconds after the first.
enum CheckStage: Equatable, Sendable { case loading, comparing }

/// The runner reports each stage of a check, then that it ended, however it ended.
@MainActor protocol CheckActivityReporting: AnyObject {
  func checkStage(_ stage: CheckStage, page: PageRecord)
  func checkEnded(page: PageRecord)
}

/// What the window shows about checking: the check in progress and the last finished one.
@MainActor @Observable final class CheckActivity: CheckActivityReporting, CheckEffects {
  struct Current: Equatable {
    var pageID: Int64
    var name: String
    var stage: CheckStage
  }
  struct Finished: Equatable {
    var name: String
    var result: String
    var at: Date
  }
  typealias Queue = (_ excluding: Set<Int64>, _ now: Date) throws -> (queued: Int, next: Int64?)
  private(set) var checks: [Current] = []
  private(set) var queued = 0
  private(set) var nextPageID: Int64?
  private(set) var lastFinished: Finished?
  var checksPaused = false
  var sessionPaused = false
  let backoff: CheckBackoff
  private let queue: Queue
  private let now: () -> Date
  init(queue: @escaping Queue, now: @escaping () -> Date = Date.init, backoff: CheckBackoff = CheckBackoff()) {
    self.backoff = backoff
    self.queue = queue
    self.now = now
  }
  convenience init(store: Store, now: @escaping () -> Date = Date.init, backoff: CheckBackoff = CheckBackoff()) {
    self.init(
      queue: { ids, date in
        let exclusions = backoff.excluding(at: date).union(ids)
        let due = try store.dueOrder(at: date, excluding: exclusions)
        return (due.count, try due.first ?? store.nextFuturePageID(at: date, excluding: exclusions))
      }, now: now, backoff: backoff)
  }
  func checkStage(_ stage: CheckStage, page: PageRecord) {
    let current = Current(pageID: page.id, name: page.name, stage: stage)
    if let index = checks.firstIndex(where: { $0.pageID == page.id }) { checks[index] = current }
    else { checks.append(current) }
    refreshQueue()
  }
  /// Recounts the queue after requests made while checks run.
  func refreshQueue() {
    guard !checks.isEmpty else { queued = 0; nextPageID = nil; return }
    guard let (count, next) = try? queue(Set(checks.map(\.pageID)), now()) else { return }
    queued = count; nextPageID = next
  }
  func checkEnded(page: PageRecord) {
    checks.removeAll { $0.pageID == page.id }
    refreshQueue()
  }
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {
    lastFinished = Finished(name: after.name, result: Copy.checkResult(decision.outcome), at: now())
  }
  func visibilityRetry(for page: PageRecord, now: Date) -> Date? {
    guard !page.paused, !isChecking(page.id),
      let delay = backoff.delay(for: page.id, at: now), delay.reason == .obscured else { return nil }
    return delay.until
  }
  func interruption(for page: PageRecord, now: Date) -> String? {
    guard let date = visibilityRetry(for: page, now: now) else { return nil }
    let retry = ActivityCopy.nextCheck(page: page, now: now, checking: false, screenPaused: false,
                                      retryAt: date)
    let reason = "Check interrupted. The capture window was hidden."
    if let pause = pauseReason { return "\(reason) \(pause). Earliest retry at \(retry)." }
    return "\(reason) Retry at \(retry)."
  }
  private var pauseReason: String? {
    if sessionPaused { return ActivityCopy.signInPause }
    return checksPaused ? ActivityCopy.pausedLine : nil
  }
  func isChecking(_ pageID: Int64) -> Bool { checks.contains { $0.pageID == pageID } }
  func stage(for pageID: Int64) -> CheckStage? { checks.first { $0.pageID == pageID }?.stage }
}

/// Sentences for check activity, shared by the header, rows, detail view and accessibility.
enum ActivityCopy {
  static func memoryChip(_ state: MemoryState) -> String? {
    switch state {
    case .normal: nil
    case .slowed(let since): "One page at a time since \(since.formatted(date: Calendar.current.isDateInToday(since) ? .omitted : .abbreviated, time: .shortened))"
    case .unreadable: "Memory check unavailable"
    }
  }
  static func memoryHeadline(_ state: MemoryState, limit: Int) -> String? {
    switch state {
    case .normal: nil
    case .slowed: "Memory is low, so Tripwire is checking one page at a time instead of \(limit)."
    case .unreadable: "Tripwire can't read memory pressure on this Mac."
    }
  }
  static func memoryDetail(_ state: MemoryState, limit: Int) -> String? {
    switch state {
    case .normal: nil
    case .slowed: "It goes back to \(limit) when macOS reports normal memory. Quitting other apps frees memory."
    case .unreadable: "It keeps checking \(limit) \(limit == 1 ? "page" : "pages") at once and won't slow down if memory runs low."
    }
  }
  static let memoryNoticeTitle = "Tripwire is checking one page at a time"
  static func memoryNoticeBody(limit: Int) -> String {
    "Memory is low. Checks go back to \(limit) at once when it recovers."
  }
  static func stagePhrase(_ stage: CheckStage) -> String {
    switch stage {
    case .loading: "loading twice"
    case .comparing: "comparing"
    }
  }
  static func stageSentence(_ stage: CheckStage) -> String {
    switch stage {
    case .loading: "Loading the page twice to rule out noise."
    case .comparing: "Comparing with what you last saw."
    }
  }
  static let signInPause = "Paused for sign-in"
  static let pausedLine = "Paused while the screen is off or locked"
  static func nextCheck(page: PageRecord, now: Date, checking: Bool, screenPaused: Bool, retryAt: Date? = nil, calendar: Calendar = .current) -> String {
    if page.paused { return "Paused" }
    if checking { return "Checking now" }
    if screenPaused { return "After the screen is back on" }
    guard let scheduled = page.nextCheckAt else { return "Not scheduled" }
    let date = max(scheduled, retryAt ?? scheduled)
    if date <= now { return "Due now" }
    var style: Date.FormatStyle = calendar.isDate(date, inSameDayAs: now)
      ? Date.FormatStyle(date: .omitted, time: .shortened)
      : .dateTime.month(.abbreviated).day().hour().minute()
    style.calendar = calendar
    style.timeZone = calendar.timeZone
    return "\(date.formatted(style)) (\(relative(date, now: now)))"
  }
  /// The always-visible status line.
  static func statusLine(
    checks: [CheckActivity.Current], queued: Int, nextWake: Date?, hasScheduledPages: Bool, now: Date, paused: Bool
  ) -> String {
    if !checks.isEmpty {
      var line = checks.count == 1 ? "Checking \(checks[0].name), \(stagePhrase(checks[0].stage))" : "Checking \(checks.count) pages"
      if queued > 0 { line += ", then \(queued) more \(queued == 1 ? "page" : "pages")" }
      return line
    }
    if paused { return pausedLine }
    guard hasScheduledPages, let nextWake else { return "Nothing scheduled" }
    if nextWake <= now { return "Check due" }
    return "Next check \(relative(nextWake, now: now))"
  }
  static func checkingSentence(_ stage: CheckStage) -> String { "Checking now. \(stageSentence(stage))" }
  static func lastResult(_ sentence: String) -> String { "Last result: \(sentence)" }
  /// For a page awaiting confirmation; nil when it is not confirming.
  static func confirming(_ page: PageRecord, now: Date) -> String? {
    guard page.pendingSince != nil, !page.paused, let due = page.nextCheckAt else { return nil }
    let seconds = Int(due.timeIntervalSince(now).rounded(.up))
    if seconds <= 0 { return "Looks different. Confirming now." }
    if seconds >= 90 {
      let minutes = Int((Double(seconds) / 60).rounded())
      return "Looks different. Confirming in \(minutes) \(minutes == 1 ? "minute" : "minutes")."
    }
    return "Looks different. Confirming in \(seconds) \(seconds == 1 ? "second" : "seconds")."
  }
  /// A page's accessibility label with the activity the window shows for it.
  @MainActor static func accessibilityLabel(
    for page: PageRecord, activity: CheckActivity, now: Date
  ) -> String {
    let base = PagePresentation(page).accessibilityLabel
    if let stage = activity.stage(for: page.id) {
      return "\(base), \(checkingSentence(stage))"
    }
    if let interruption = activity.interruption(for: page, now: now) { return "\(base), \(interruption)" }
    if let confirming = confirming(page, now: now) { return "\(base), \(confirming)" }
    return base
  }
  static func footerFinished(_ finished: CheckActivity.Finished?, now: Date) -> String {
    guard let finished else { return "" }
    return "Last finished: \(finished.name), \(finished.result), \(relative(finished.at, now: now))"
  }
  static func relative(_ date: Date, now: Date) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.dateTimeStyle = .named
    return formatter.localizedString(for: date, relativeTo: now)
  }
}

/// "Tripwire <version> (<build>)" from the running app bundle, or the source release identity
/// when the process is not Tripwire's bundle (tests and snapshots).
enum AppVersion {
  static func text(bundle: Bundle = .main) -> String {
    let info = bundle.infoDictionary ?? [:]
    guard bundle.bundleIdentifier == TripwireRelease.bundleIdentifier,
      let version = info["CFBundleShortVersionString"] as? String,
      let build = info["CFBundleVersion"] as? String
    else { return "\(TripwireRelease.displayName) \(TripwireRelease.version) (\(TripwireRelease.build))" }
    return "\(TripwireRelease.displayName) \(version) (\(build))"
  }
}
