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
  func load(_ url: URL) async -> LoadResult {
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

// MARK: Runner seam

@MainActor @Test func runnerReportsStagesInOrderAndSkipsSecondLoadAfterAFailure() async throws {
  try await withStore { _, store in
    let loadedPage = try add(store, "Loaded")
    let failedPage = try add(store, "Failed")
    for (page, results, expected) in [
      (
        loadedPage, [LoadResult.loaded(capture("synthetic")), .loaded(capture("synthetic"))],
        ["firstLoad", "secondLoad", "comparing", "finished", "ended"]
      ),
      (failedPage, [.failed(.timeout)], ["firstLoad", "comparing", "finished", "ended"]),
    ] {
      let recorder = Recorder()
      let runner = CheckRunner(
        store: store, loader: Loader(results), effects: recorder, now: { start },
        reportFailure: { _ in Issue.record("Unexpected store error") })
      runner.activity = recorder
      #expect(await runner.check(page))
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
    loader.onLoad = { if let current = activity.current { seen.append(current) } }
    let runner = CheckRunner(
      store: store, loader: loader, effects: activity, now: { start },
      reportFailure: { _ in Issue.record("Unexpected store error") })
    runner.activity = activity
    #expect(await runner.check(first))
    #expect(seen.map(\.stage) == [.firstLoad, .secondLoad])
    #expect(seen.allSatisfy { $0.pageID == first.id && $0.name == "First" })
    #expect(seen.allSatisfy { $0.queued == 2 && $0.nextPageID == second.id })
    #expect(activity.current == nil)
    #expect(activity.lastFinished == CheckActivity.Finished(name: "First", result: "started watching", at: start))
  }
}

@MainActor @Test func activityClearsAfterAStoreFailureWithoutAResult() async throws {
  try await withStore { paths, writer in
    let page = try add(writer, "Synthetic")
    let reader = try Store.open(paths.database, mode: .readOnly)
    let activity = CheckActivity(store: reader, now: { start })
    let loader = Loader([.failed(.timeout)])
    var during: CheckActivity.Current?
    loader.onLoad = { during = activity.current }
    var failures = 0
    let runner = CheckRunner(
      store: reader, loader: loader, effects: activity, now: { start },
      reportFailure: { _ in failures += 1 })
    runner.activity = activity
    #expect(await !runner.check(page))
    #expect(failures == 1)
    #expect(during?.stage == .firstLoad)
    #expect(activity.current == nil)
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
    #expect(await runner.check(page))
    #expect(try store.page(page.id)?.baseline == nil)
    #expect(activity.current == nil)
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
    #expect(activity.current?.queued == 1)
    #expect(activity.current?.nextPageID == due.id)
    try store.setPaused(true, pageID: due.id, at: start)
    activity.refreshQueue()
    #expect(activity.current?.queued == 0)
    #expect(activity.current?.nextPageID == later.id)
    #expect(activity.current?.stage == .comparing)
    activity.checkEnded(page: due)
    #expect(activity.current != nil, "Another page ending leaves the current check alone")
    activity.checkEnded(page: checked)
    #expect(activity.current == nil)
  }
}

@MainActor @Test func activityShowsTheCheckWhenTheQueueCannotBeRead() throws {
  struct Unreadable: Error {}
  let activity = CheckActivity(queue: { _, _ in throw Unreadable() })
  var page = PageRecordFixture.page
  page.name = "Synthetic"
  activity.checkStage(.firstLoad, page: page)
  #expect(activity.current == CheckActivity.Current(pageID: page.id, name: "Synthetic", stage: .firstLoad, queued: 0, nextPageID: nil))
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
      current: CheckActivity.Current(pageID: 1, name: "Synthetic", stage: stage, queued: queued, nextPageID: nil),
      nextWake: nil, hasScheduledPages: true, now: start, paused: false)
  }
  #expect(line(.firstLoad, 0) == "Checking Synthetic, first load of 2")
  #expect(line(.secondLoad, 1) == "Checking Synthetic, second load of 2, then 1 more page")
  #expect(line(.comparing, 3) == "Checking Synthetic, comparing, then 3 more pages")
  #expect(ActivityCopy.statusLine(current: nil, nextWake: start, hasScheduledPages: false, now: start, paused: false) == "Nothing scheduled")
  #expect(ActivityCopy.statusLine(current: nil, nextWake: nil, hasScheduledPages: true, now: start, paused: false) == "Nothing scheduled")
  #expect(ActivityCopy.statusLine(current: nil, nextWake: start.addingTimeInterval(-1), hasScheduledPages: true, now: start, paused: false) == "Check due")
  #expect(ActivityCopy.statusLine(current: nil, nextWake: start.addingTimeInterval(7200), hasScheduledPages: true, now: start, paused: false) == "Next check in 2 hours")
}

@Test func checkingSentencesNameEachStage() {
  #expect(ActivityCopy.checkingSentence(.firstLoad) == "Checking now. Loading the page.")
  #expect(ActivityCopy.checkingSentence(.secondLoad) == "Checking now. Reading the page a second time to rule out noise.")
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
  activity.checkStage(.secondLoad, page: checked)
  let base = PagePresentation(checked).accessibilityLabel
  #expect(
    ActivityCopy.accessibilityLabel(for: checked, activity: activity, now: start)
      == "\(base), Checking now. Reading the page a second time to rule out noise.")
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
  #expect(AppVersion.text(bundle: .main) == "Tripwire 0.1.4 (5)")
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
    #expect(AppVersion.text(bundle: other) == "Tripwire 0.1.4 (5)")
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
  #expect(ActivityCopy.statusLine(current: nil, nextWake: start, hasScheduledPages: true, now: start, paused: true) == ActivityCopy.pausedLine)
  #expect(ActivityCopy.pausedLine == "Paused while the screen is off or locked")
  let current = CheckActivity.Current(pageID: 1, name: "Synthetic", stage: .firstLoad, queued: 0, nextPageID: nil)
  #expect(ActivityCopy.statusLine(current: current, nextWake: nil, hasScheduledPages: true, now: start, paused: true) == "Checking Synthetic, first load of 2")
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
      if page.id == blocked.id { return false }
      entered = true
      await withCheckedContinuation { finish = $0 }
      return true
    })
    let activity = CheckActivity(store: store, now: { start }, excluded: { scheduler.effectiveBackoff(at: $0) })
    scheduler.start()
    for _ in 0..<1000 where !entered { await Task.yield() }
    #expect(entered)
    activity.checkStage(.firstLoad, page: current)
    #expect(activity.current?.queued == 2)
    #expect(activity.current?.nextPageID == first.id)
    try store.movePage(pageID: second.id, toIndex: 0)
    activity.refreshQueue()
    #expect(activity.current?.queued == 2)
    #expect(activity.current?.nextPageID == second.id)
    #expect(scheduler.effectiveBackoff(at: start.addingTimeInterval(300)).isEmpty)
    scheduler.stop()
    finish?.resume()
    await scheduler.stopAndDrain()
  }
}
