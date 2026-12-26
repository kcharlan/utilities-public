import AppKit
import Foundation
import Testing
import TripwireTestSupport

@testable import Tripwire
@testable import TripwireCore

@MainActor private final class Recorder: CheckActivityReporting, CheckEffects {
  var events: [String] = []
  func checkStage(_ stage: CheckStage, page: PageRecord) { events.append("\(stage)") }
  func checkEnded(page: PageRecord) { events.append("ended") }
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {
    events.append("finished")
  }
}
@MainActor private final class Loader: PageLoading {
  var results: [LoadResult]
  var onLoad: (() -> Void)?
  init(_ results: [LoadResult]) { self.results = results }
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult {
    onLoad?()
    return results.removeFirst()
  }
}
private let start = Date(timeIntervalSince1970: 1000)
/// A page record built in memory, for presentation tests that need no store.
private enum PageRecordFixture {
  static var page: PageRecord {
    PageRecord(
      id: 1, name: "Synthetic", url: URL(string: "https://example.invalid/")!, mode: .any, phrase: nil,
      intervalSeconds: nil, paused: false, revision: 0, createdAt: start, lastCheckAt: nil,
      nextCheckAt: nil, pendingSince: nil, pendingLocationKey: nil, automaticNoiseLocationKey: nil,
      consecutiveFailures: 0, failureKind: nil, failureDetail: nil, failureEpisodeID: nil,
      failureAcknowledged: false, failureNotified: false, baseline: nil, baselineAt: nil,
      openChange: nil)
  }
}
private func capture(_ text: String) -> Capture {
  Capture.make(status: 200, finalURL: "https://example.invalid/", rawText: text, rawImages: [])
}
@MainActor private func withStore(_ body: @MainActor (TripwirePaths, Store) async throws -> Void) async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-activity-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  try await body(paths, try Store.open(paths.database, mode: .readWrite))
}
private func add(_ store: Store, _ name: String, at date: Date = start) throws -> PageRecord {
  try store.addPage(
    name: name, url: #require(URL(string: "https://example.invalid/\(name)")), mode: .any,
    phrase: nil, intervalSeconds: nil, at: date)
}

@MainActor @Test func visibilityRetryKeepsChangeAndFailureAboveTheSavedSchedule() async throws {
  try await withStore { _, store in
    var page = try add(store, "Synthetic")
    let model = try PagesModel(store: store, kick: {}, now: { start })
    let activity = model.activity
    let retry = start.addingTimeInterval(300)
    activity.backoff.deferCheck(page.id, reason: .obscured, until: retry)
    page.openChange = .init(id: 1, detectedAt: start, updatedAt: start, difference: .init())
    page.consecutiveFailures = 2
    page.failureKind = .timeout
    page.pendingSince = start.addingTimeInterval(-120)
    model.pages = [page]
    let overview = OverviewView(model: model, now: start)
    #expect(overview.changePages == [page])
    #expect(overview.warningPages.isEmpty)
    let label = ActivityCopy.accessibilityLabel(for: page, activity: activity, now: start)
    #expect(label.contains("timed out"))
    #expect(label.contains("Check interrupted"))
    #expect(!label.contains("Confirming now"))
    let detail = PageDetailView(model: model, page: page, now: start)
    #expect(detail.nextCheck.contains(retry.formatted(date: .omitted, time: .shortened)))
    #expect(label.contains(detail.nextCheck))
    #expect(!detail.nextCheck.contains("Due now"))
    let next = detail.nextCheck
    @MainActor func expectPause(_ reason: String) throws {
      let message = try #require(activity.interruption(for: page, now: start))
      #expect(message.contains("Check interrupted. The capture window was hidden."))
      #expect(message.contains(reason))
      #expect(message.contains("Earliest retry at \(next)"))
      #expect(!message.contains("Retry at "))
      let spoken = ActivityCopy.accessibilityLabel(for: page, activity: activity, now: start)
      #expect(spoken.contains(message))
      #expect(spoken.contains("timed out"))
    }
    model.checksPaused = true
    try expectPause(ActivityCopy.pausedLine)
    #expect(detail.nextCheck == "After the screen is back on")
    model.sessionPaused = true
    try expectPause("Paused for sign-in")
    #expect(detail.nextCheck == "Paused for sign-in")
    model.sessionPaused = false
    model.checksPaused = false
    #expect(ActivityCopy.accessibilityLabel(for: page, activity: activity, now: start) == label)
    activity.checkStage(.loading, page: page)
    #expect(detail.nextCheck == "Checking now")
    #expect(activity.interruption(for: page, now: start) == nil)
    activity.checkEnded(page: page)
    #expect(activity.interruption(for: page, now: retry) == nil)
    page.paused = true
    #expect(activity.interruption(for: page, now: start) == nil)
    #expect(PageDetailView(model: model, page: page, now: start).nextCheck == "Paused")
  }
}

@MainActor @Test func internalErrorBackoffSurvivesActionsAndFailedWritesKeepVisibilityDelay() async throws {
  try await withStore { paths, store in
    let page = try add(store, "Synthetic")
    let reader = try Store.open(paths.database, mode: .readOnly)
    let failed = try PagesModel(store: reader, kick: {}, now: { start })
    let backoff = failed.activity.backoff
    let retry = start.addingTimeInterval(300)
    backoff.deferCheck(page.id, reason: .obscured, until: retry)
    failed.check(page.id)
    failed.checkAll()
    failed.startFresh(page.id)
    #expect(failed.error != nil)
    failed.pause(page)
    #expect(failed.error != nil)
    #expect(backoff.delay(for: page.id, at: start)?.reason == .obscured)
    let model = try PagesModel(store: store, kick: {}, now: { start }, backoff: backoff)
    model.pause(page)
    #expect(backoff.delay(for: page.id, at: start) == nil)
    let paused = try #require(try store.page(page.id))
    model.pause(paused)
    backoff.deferCheck(page.id, reason: .internalError, until: retry)
    model.pause(page)
    model.pause(paused)
    model.check(page.id)
    model.checkAll()
    model.startFresh(page.id)
    #expect(model.error == nil)
    #expect(model.activity.interruption(for: page, now: start) == nil)
    #expect(backoff.delay(for: page.id, at: start)?.until == retry)
    #expect(backoff.excluding(at: start) == [page.id])
    #expect(backoff.excluding(at: retry).isEmpty)
  }
}

// MARK: Runner seam

@MainActor @Test func runnerReportsStagesInOrder() async throws {
  try await withStore { _, store in
    let loadedPage = try add(store, "Loaded")
    let failedPage = try add(store, "Failed")
    for (page, results, expected) in [
      (
        loadedPage, [LoadResult.loaded(capture("synthetic")), .loaded(capture("synthetic"))],
        ["loading", "comparing", "finished", "ended"]
      ),
      (failedPage, [.failed(.timeout), .failed(.timeout)], ["loading", "comparing", "finished", "ended"]),
    ] {
      let recorder = Recorder()
      let runner = CheckRunner(
        store: store, loader: Loader(results), effects: recorder, now: { start },
        reportFailure: { _ in Issue.record("Unexpected store error") })
      runner.activity = recorder
      #expect(await runner.check(page) == nil)
      #expect(recorder.events == expected)
    }
  }
}

// MARK: Activity model

@MainActor @Test func activityFollowsACheckThenClearsAndRecordsTheResult() async throws {
  try await withStore { _, store in
    let first = try add(store, "First")
    let second = try add(store, "Second")
    _ = try add(store, "Third")
    let activity = CheckActivity(store: store, now: { start })
    let loader = Loader([.loaded(capture("synthetic")), .loaded(capture("synthetic"))])
    var seen: [CheckActivity.Current] = []
    var queues: [(Int, Int64?)] = []
    loader.onLoad = { if let current = activity.checks.first { seen.append(current); queues.append((activity.queued, activity.nextPageID)) } }
    let runner = CheckRunner(
      store: store, loader: loader, effects: activity, now: { start },
      reportFailure: { _ in Issue.record("Unexpected store error") })
    runner.activity = activity
    #expect(await runner.check(first) == nil)
    #expect(seen.map(\.stage) == [.loading, .loading])
    #expect(seen.allSatisfy { $0.pageID == first.id && $0.name == "First" })
    #expect(queues.allSatisfy { $0.0 == 2 && $0.1 == second.id })
    #expect(activity.checks.isEmpty)
    #expect(activity.lastFinished == CheckActivity.Finished(name: "First", result: "started watching", at: start))
  }
}

@MainActor @Test func activityClearsAfterAStoreFailureWithoutAResult() async throws {
  try await withStore { paths, writer in
    let page = try add(writer, "Synthetic")
    let reader = try Store.open(paths.database, mode: .readOnly)
    let activity = CheckActivity(store: reader, now: { start })
    let loader = Loader([.failed(.timeout), .failed(.timeout)])
    var during: CheckActivity.Current?
    loader.onLoad = { during = activity.checks.first }
    var failures = 0
    let runner = CheckRunner(
      store: reader, loader: loader, effects: activity, now: { start },
      reportFailure: { _ in failures += 1 })
    runner.activity = activity
    #expect(await runner.check(page) == .internalError)
    #expect(failures == 1)
    #expect(during?.stage == .loading)
    #expect(activity.checks.isEmpty)
    #expect(activity.lastFinished == nil)
  }
}

@MainActor @Test func activityClearsAfterADiscardedResult() async throws {
  try await withStore { _, store in
    let page = try add(store, "Synthetic")
    let activity = CheckActivity(store: store, now: { start })
    let loader = Loader([.loaded(capture("synthetic")), .loaded(capture("synthetic"))])
    loader.onLoad = { try? store.setPaused(true, pageID: page.id, at: start) }
    let runner = CheckRunner(
      store: store, loader: loader, effects: activity, now: { start },
      reportFailure: { _ in Issue.record("Unexpected store error") })
    runner.activity = activity
    #expect(await runner.check(page) == nil)
    #expect(try store.page(page.id)?.baseline == nil)
    #expect(activity.checks.isEmpty)
    #expect(activity.lastFinished == nil)
  }
}

@MainActor @Test func activityQueueCountsOnlyOtherDuePagesAndNamesTheNextOne() async throws {
  try await withStore { _, store in
    let checked = try add(store, "Checked")
    let due = try add(store, "Due")
    let later = try add(store, "Later", at: start.addingTimeInterval(600))
    let paused = try add(store, "Paused")
    try store.setPaused(true, pageID: paused.id, at: start)
    let activity = CheckActivity(store: store, now: { start })
    activity.checkStage(.comparing, page: checked)
    #expect(activity.queued == 1)
    #expect(activity.nextPageID == due.id)
    try store.setPaused(true, pageID: due.id, at: start)
    activity.refreshQueue()
    #expect(activity.queued == 0)
    #expect(activity.nextPageID == later.id)
    #expect(activity.checks.first?.stage == .comparing)
    activity.checkEnded(page: due)
    #expect(!activity.checks.isEmpty, "Another page ending leaves the current check alone")
    activity.checkEnded(page: checked)
    #expect(activity.checks.isEmpty)
  }
}

@MainActor @Test func activityShowsTheCheckWhenTheQueueCannotBeRead() throws {
  struct Unreadable: Error {}
  let activity = CheckActivity(queue: { _, _ in throw Unreadable() })
  var page = PageRecordFixture.page
  page.name = "Synthetic"
  activity.checkStage(.loading, page: page)
  #expect(activity.checks.first == CheckActivity.Current(pageID: page.id, name: "Synthetic", stage: .loading))
}

// MARK: Presentation

@Test func nextCheckHonorsStatePrecedenceAndDueBoundary() {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(secondsFromGMT: 0)!
  var page = PageRecordFixture.page
  page.nextCheckAt = start
  page.paused = true
  #expect(ActivityCopy.nextCheck(page: page, now: start, checking: true, screenPaused: true, calendar: calendar) == "Paused")
  page.paused = false
  #expect(ActivityCopy.nextCheck(page: page, now: start, checking: true, screenPaused: true, calendar: calendar) == "Checking now")
  #expect(ActivityCopy.nextCheck(page: page, now: start, checking: false, screenPaused: true, calendar: calendar) == "After the screen is back on")
  page.nextCheckAt = nil
  #expect(ActivityCopy.nextCheck(page: page, now: start, checking: false, screenPaused: false, calendar: calendar) == "Not scheduled")
  page.nextCheckAt = start
  #expect(ActivityCopy.nextCheck(page: page, now: start, checking: false, screenPaused: false, calendar: calendar) == "Due now")
  page.nextCheckAt = start.addingTimeInterval(-1)
  #expect(ActivityCopy.nextCheck(page: page, now: start, checking: false, screenPaused: false, calendar: calendar) == "Due now")
}

@Test func nextCheckUsesSuppliedCalendarAcrossMidnight() {
  let now = Date(timeIntervalSince1970: 1704151800) // Jan 1, 23:30 UTC
  var page = PageRecordFixture.page
  page.nextCheckAt = now.addingTimeInterval(3600)
  var utc = Calendar(identifier: .gregorian)
  utc.timeZone = TimeZone(secondsFromGMT: 0)!
  var pacific = utc
  pacific.timeZone = TimeZone(secondsFromGMT: -8 * 3600)!
  var nextDay = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
  nextDay.calendar = utc
  nextDay.timeZone = utc.timeZone
  var sameDay = Date.FormatStyle(date: .omitted, time: .shortened)
  sameDay.calendar = pacific
  sameDay.timeZone = pacific.timeZone
  let due = page.nextCheckAt!
  #expect(ActivityCopy.nextCheck(page: page, now: now, checking: false, screenPaused: false, calendar: utc) == "\(due.formatted(nextDay)) (in 1 hour)")
  #expect(ActivityCopy.nextCheck(page: page, now: now, checking: false, screenPaused: false, calendar: pacific) == "\(due.formatted(sameDay)) (in 1 hour)")
}

@Test func statusLineNamesTheStageAndQueue() {
  func line(_ stage: CheckStage, _ queued: Int) -> String {
    ActivityCopy.statusLine(
      checks: [CheckActivity.Current(pageID: 1, name: "Synthetic", stage: stage)], queued: queued,
      nextWake: nil, hasScheduledPages: true, now: start, paused: false)
  }
  #expect(line(.loading, 0) == "Checking Synthetic, loading twice")
  #expect(line(.loading, 1) == "Checking Synthetic, loading twice, then 1 more page")
  #expect(line(.comparing, 3) == "Checking Synthetic, comparing, then 3 more pages")
  #expect(ActivityCopy.statusLine(checks: [], queued: 0, nextWake: start, hasScheduledPages: false, now: start, paused: false) == "Nothing scheduled")
  #expect(ActivityCopy.statusLine(checks: [], queued: 0, nextWake: nil, hasScheduledPages: true, now: start, paused: false) == "Nothing scheduled")
  #expect(ActivityCopy.statusLine(checks: [], queued: 0, nextWake: start.addingTimeInterval(-1), hasScheduledPages: true, now: start, paused: false) == "Check due")
  #expect(ActivityCopy.statusLine(checks: [], queued: 0, nextWake: start.addingTimeInterval(7200), hasScheduledPages: true, now: start, paused: false) == "Next check in 2 hours")
}

@Test func checkingSentencesNameEachStage() {
  #expect(ActivityCopy.checkingSentence(.loading) == "Checking now. Loading the page twice to rule out noise.")
  #expect(ActivityCopy.checkingSentence(.comparing) == "Checking now. Comparing with what you last saw.")
  #expect(ActivityCopy.lastResult("No change. Checked just now") == "Last result: No change. Checked just now")
}

@Test func confirmingCountdownUsesSecondsThenMinutes() {
  var page = PageRecordFixture.page
  page.pendingSince = start.addingTimeInterval(-10)
  func countdown(_ seconds: TimeInterval) -> String? {
    page.nextCheckAt = start.addingTimeInterval(seconds)
    return ActivityCopy.confirming(page, now: start)
  }
  #expect(countdown(1) == "Looks different. Confirming in 1 second.")
  #expect(countdown(29.2) == "Looks different. Confirming in 30 seconds.")
  #expect(countdown(89) == "Looks different. Confirming in 89 seconds.")
  #expect(countdown(90) == "Looks different. Confirming in 2 minutes.")
  #expect(countdown(300) == "Looks different. Confirming in 5 minutes.")
  #expect(countdown(0) == "Looks different. Confirming now.")
  #expect(countdown(-5) == "Looks different. Confirming now.")
  page.nextCheckAt = start.addingTimeInterval(30)
  page.paused = true
  #expect(ActivityCopy.confirming(page, now: start) == nil)
  page.paused = false
  page.pendingSince = nil
  #expect(ActivityCopy.confirming(page, now: start) == nil)
}

@MainActor @Test func accessibilityLabelsDescribeActivityInWords() {
  var checked = PageRecordFixture.page
  checked.id = 1
  var confirming = PageRecordFixture.page
  confirming.id = 2
  confirming.pendingSince = start
  confirming.nextCheckAt = start.addingTimeInterval(45)
  let activity = CheckActivity(queue: { _, _ in (0, nil) })
  activity.checkStage(.loading, page: checked)
  let base = PagePresentation(checked).accessibilityLabel
  #expect(
    ActivityCopy.accessibilityLabel(for: checked, activity: activity, now: start)
      == "\(base), Checking now. Loading the page twice to rule out noise.")
  #expect(
    ActivityCopy.accessibilityLabel(for: confirming, activity: activity, now: start)
      == "\(PagePresentation(confirming).accessibilityLabel), Looks different. Confirming in 45 seconds.")
}

@Test func footerNamesTheLastFinishedCheck() {
  #expect(ActivityCopy.footerFinished(nil, now: start) == "")
  let finished = CheckActivity.Finished(name: "Synthetic", result: "no change", at: start.addingTimeInterval(-120))
  #expect(ActivityCopy.footerFinished(finished, now: start) == "Last finished: Synthetic, no change, 2 minutes ago")
}

@Test func versionTextReadsTripwiresBundleAndFallsBackToTheRelease() throws {
  #expect(AppVersion.text(bundle: .main) == "Tripwire 0.1.21 (22)")
  #expect(AppVersion.text(bundle: .main) == "Tripwire \(TripwireRelease.version) (\(TripwireRelease.build))")
  try withScratchDirectory { directory in
    func bundle(_ name: String, identifier: String) throws -> Bundle {
      let contents = directory.appending(path: "\(name).app/Contents")
      try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
      let info: [String: Any] = [
        "CFBundleIdentifier": identifier, "CFBundleShortVersionString": "9.8.7", "CFBundleVersion": "65",
        "CFBundlePackageType": "APPL",
      ]
      try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: contents.appending(path: "Info.plist"))
      return try #require(Bundle(url: directory.appending(path: "\(name).app")))
    }
    let tripwire = try bundle("Synthetic", identifier: TripwireRelease.bundleIdentifier)
    let other = try bundle("Other", identifier: "com.example.other")
    #expect(AppVersion.text(bundle: tripwire) == "Tripwire 9.8.7 (65)")
    #expect(AppVersion.text(bundle: other) == "Tripwire 0.1.21 (22)")
  }
}

// MARK: Split view

@MainActor private func plainController() -> NSViewController {
  let controller = NSViewController()
  controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
  return controller
}
@MainActor private func split(_ store: Store, width: CGFloat = 1000) -> (NSWindow, MainSplitController) {
  let controller = MainSplitController(store: store, sidebar: plainController(), content: plainController())
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled, .resizable],
    backing: .buffered, defer: true)
  window.isReleasedWhenClosed = false
  window.contentViewController = controller
  window.setContentSize(NSSize(width: width, height: 600))
  window.layoutIfNeeded()
  return (window, controller)
}

@MainActor @Test func splitEnforcesSidebarAndContentLimits() async throws {
  try await withStore { _, store in
    let (window, controller) = split(store)
    defer { window.close() }
    let side = controller.splitViewItems[0]
    let main = controller.splitViewItems[1]
    #expect(side.minimumThickness == 180)
    #expect(side.maximumThickness == 420)
    #expect(main.minimumThickness == 480)
    #expect(!side.canCollapse && !main.canCollapse)
    #expect(controller.sidebarWidth == 210, "Default width before anything is saved")
    controller.setSidebarWidth(100)
    #expect(controller.sidebarWidth == 180)
    controller.setSidebarWidth(900)
    #expect(controller.sidebarWidth == 420)
    #expect(controller.splitViewItems[1].viewController.view.frame.width >= 480)
  }
}

@MainActor @Test func splitWidthIsSavedAndRestoredByANewController() async throws {
  try await withStore { _, store in
    let (window, controller) = split(store)
    controller.setSidebarWidth(300)
    let saved = try store.value(.sidebarWidth)
    #expect(saved == 300)
    window.close()
    let (again, restored) = split(store)
    defer { again.close() }
    #expect(restored.sidebarWidth == 300)
  }
}

@MainActor @Test func splitClampsAnOutOfRangeSavedWidth() async throws {
  try await withStore { _, store in
    for (saved, expected) in [(1000.0, 420.0), (20.0, 180.0)] {
      try store.set(.sidebarWidth, saved)
      let (window, controller) = split(store)
      #expect(controller.sidebarWidth == CGFloat(expected))
      window.close()
    }
    #expect(MainSplitController.clamp(.nan) == 210)
  }
}

@Test func statusLineReportsPausedChecksUnlessOneIsRunning() {
  #expect(ActivityCopy.statusLine(checks: [], queued: 0, nextWake: start, hasScheduledPages: true, now: start, paused: true) == ActivityCopy.pausedLine)
  #expect(ActivityCopy.pausedLine == "Paused while the screen is off or locked")
  let current = CheckActivity.Current(pageID: 1, name: "Synthetic", stage: .loading)
  #expect(ActivityCopy.statusLine(checks: [current], queued: 0, nextWake: nil, hasScheduledPages: true, now: start, paused: true) == "Checking Synthetic, loading twice")
}

@MainActor @Test func activityExcludesSchedulerBackoffAndTracksReorderDuringCheck() async throws {
  try await withStore { _, store in
    let blocked = try add(store, "Blocked")
    let current = try add(store, "Current")
    let first = try add(store, "First")
    let second = try add(store, "Second")
    let runner = CheckRunner(store: store, loader: Loader([]), effects: Recorder(), now: { start }, reportFailure: { _ in })
    var entered = false
    var finish: CheckedContinuation<Void, Never>?
    let scheduler = CheckScheduler(store: store, runner: runner, now: { start }, reportFailure: { _ in }, check: { page in
      if page.id == blocked.id { return .internalError }
      entered = true
      await withCheckedContinuation { finish = $0 }
      return nil
    }, limit: { 1 })
    let activity = CheckActivity(store: store, now: { start }, backoff: scheduler.backoff)
    scheduler.start()
    for _ in 0..<1000 where !entered { await Task.yield() }
    #expect(entered)
    activity.checkStage(.loading, page: current)
    #expect(activity.queued == 2)
    #expect(activity.nextPageID == first.id)
    try store.movePage(pageID: second.id, toIndex: 0)
    activity.refreshQueue()
    #expect(activity.queued == 2)
    #expect(activity.nextPageID == second.id)
    #expect(scheduler.backoff.excluding(at: start.addingTimeInterval(300)).isEmpty)
    scheduler.stop()
    finish?.resume()
    await scheduler.stopAndDrain()
  }
}

@MainActor @Test func activityTracksSeveralChecksAndNamesTheNextWaitingPage() async throws {
  try await withStore { _, store in
    let pages = try ["One", "Two", "Three", "Four"].map { try add(store, $0) }
    let activity = CheckActivity(store: store, now: { start })
    activity.checkStage(.loading, page: pages[0])
    activity.checkStage(.comparing, page: pages[1])
    #expect(activity.checks.map(\.pageID) == Array(pages.prefix(2)).map(\.id))
    #expect(activity.queued == 2)
    #expect(activity.nextPageID == pages[2].id)
    activity.checkEnded(page: pages[0])
    #expect(activity.checks.map(\.pageID) == [pages[1].id])
    #expect(activity.queued == 3)
    #expect(activity.nextPageID == pages[0].id)
  }
}

@Test func statusLineCountsPagesWhenSeveralAreChecked() {
  let checks = (1...3).map { CheckActivity.Current(pageID: Int64($0), name: "Synthetic", stage: .loading) }
  func line(_ count: Int, _ queued: Int) -> String {
    ActivityCopy.statusLine(checks: Array(checks.prefix(count)), queued: queued, nextWake: nil, hasScheduledPages: true, now: start, paused: false)
  }
  #expect(line(2, 0) == "Checking 2 pages")
  #expect(line(3, 1) == "Checking 3 pages, then 1 more page")
  #expect(line(3, 2) == "Checking 3 pages, then 2 more pages")
}

@MainActor @Test func footerSeparatesPendingIncompleteAndConfirmedChecks() async throws {
  try await withStore { _, store in
    var page = try add(store, "Synthetic")
    let activity = CheckActivity(store: store)
    var time = start
    let loader = ScriptedLoader([])
    let runner = CheckRunner(store: store, loader: loader, effects: activity, now: { time },
      reportFailure: { Issue.record("\($0)") })
    runner.activity = activity
    for (text, result) in [("A", "started watching"), ("B", "looks different, confirming"),
      ("", "couldn't check"), ("B", "looks different, confirming"), ("B", "changed")] {
      time = try #require(page.nextCheckAt)
      let capture = Capture.make(status: 200, finalURL: page.url.absoluteString,
        documents: [text], rawImages: [], policy: .init(), reason: text.isEmpty ? "incomplete" : nil)
      loader.results = [.loaded(capture), .loaded(capture)]
      #expect(await runner.check(page) == nil)
      page = try #require(try store.page(page.id))
      #expect(activity.checks.isEmpty && activity.lastFinished?.result == result)
    }
  }
}
