import AppKit
import Foundation
import Testing
import TripwireCore
import SQLite3

import WebKit


@testable import Tripwire

@MainActor private final class NoLoad: PageLoading {
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult { .failed(.timeout) }
}
@MainActor @Test func delegateGateAndTermination() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-delegate-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  var quit = 0
  let make = {
    AppDelegate(
      paths: paths, makeLoader: { NoLoad() }, eventSources: [], beginActivity: { NSObject() },
      endActivity: { _ in }, quit: { quit += 1 },
      reportFailure: { _ in Issue.record("Unexpected failure") })
  }
  let first = make()
  let second = make()
  first.applicationDidFinishLaunching(Notification(name: .init("test")))
  #expect(FileManager.default.fileExists(atPath: paths.database.path))
  second.applicationDidFinishLaunching(Notification(name: .init("test")))
  #expect(quit == 1)
  first.applicationWillTerminate(Notification(name: .init("test")))
  let lease = try AppInstanceGate.acquire(at: paths.appLock)
  lease.release()
}

@MainActor @Test func gateRejectsUnsafeLockWithoutChangingIt() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-gate-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  try paths.prepareDirectory()
  FileManager.default.createFile(atPath: paths.appLock.path, contents: Data("synthetic".utf8))
  try FileManager.default.setAttributes(
    [.posixPermissions: 0o644], ofItemAtPath: paths.appLock.path)
  #expect(throws: (any Error).self) { try AppInstanceGate.acquire(at: paths.appLock) }
  let attributes = try FileManager.default.attributesOfItem(atPath: paths.appLock.path)
  #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o644)
  #expect(try Data(contentsOf: paths.appLock) == Data("synthetic".utf8))
}

@MainActor @Test func savedAppearanceUpdatesOpenConsoleAndBrowser() async throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-appearance-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let dataStore = WKWebsiteDataStore.nonPersistent()
  var browser: BrowserWindowController?
  var consolePresentations = 0
  let delegate = AppDelegate(paths: TripwirePaths(home: home), makeLoader: { NoLoad() }, dataStore: dataStore,
    makeBrowser: { page, data, appearance, closed in
      BrowserWindowController(page: page, dataStore: data, appearance: appearance, load: { _, _ in }, closed: closed)
    }, presentBrowser: { controller, _ in browser = controller }, presentConsoleWindow: { _ in consolePresentations += 1 }, eventSources: [], beginActivity: { NSObject() }, endActivity: { _ in }, quit: {}, reportFailure: { _ in Issue.record("Unexpected failure") })
  delegate.applicationDidFinishLaunching(Notification(name: .init("test")))
  defer { delegate.applicationWillTerminate(Notification(name: .init("test"))) }
  let store = try #require(delegate.store)
  let model = try #require(delegate.model)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  var capture = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "Synthetic", rawImages: [])
  capture.auth = AuthEvidence(form: false, control: .member)
  let decision = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
    first: .loaded(capture), second: .loaded(capture), beganAt: Date(), failuresBeforeAlert: 1)
  let key = try #require(CookieIdentity(name: "Synthetic", domain: "example.invalid", path: "/",
    secure: true, httpOnly: true, expires: nil, at: Date(), url: page.url))
  _ = try store.apply(decision, to: page.id, expectedRevision: page.revision, at: Date(), memberCookies: [key])
  try model.reload()
  await model.openBrowser?(page)
  #expect(model.sessionPaused && !model.sessionBusy)
  #expect(try store.page(page.id)?.revision == page.revision + 1)
  let openBrowser = try #require(browser)
  let console = try #require(delegate.console)
  console.show()
  #expect(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))
  #expect(consolePresentations == 2)
  model.saveSettings(interval: 3600, threshold: 3, appearance: .dark, checksAtOnce: SettingKey.checksAtOnce.defaultValue)
  #expect(console.window?.appearance?.name == .darkAqua)
  #expect(openBrowser.window.appearance?.name == .darkAqua)
  model.saveSettings(interval: 3600, threshold: 3, appearance: .system, checksAtOnce: SettingKey.checksAtOnce.defaultValue)
  #expect(console.window?.appearance == nil)
  #expect(openBrowser.window.appearance == nil)
  console.window?.close()
  await model.openBrowser?(page)
  let second = try #require(browser)
  #expect(second !== openBrowser)
  openBrowser.window.close()
  #expect(model.sessionPaused)
  #expect(try store.page(page.id)?.revision == page.revision + 1)
  model.closeBrowsers?()
  #expect(!model.sessionPaused)
  #expect(store.cookieCandidates[page.id] == [key])
  await model.clearSignInData()
  #expect(store.cookieCandidates.isEmpty)
}

@MainActor @Test func malformedFuturePageDoesNotPreventHealthyDueCheck() async throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-malformed-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  let store = try Store.open(paths.database, mode: .readWrite)
  let now = Date()
  let url = try #require(URL(string: "https://example.invalid"))
  let due = try store.addPage(name: "Due synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now.addingTimeInterval(-60))
  let later = try store.addPage(name: "Later synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now.addingTimeInterval(3600))
  var handle: OpaquePointer?
  #expect(sqlite3_open(paths.database.path, &handle) == SQLITE_OK)
  defer { sqlite3_close(handle) }
  let sql = "INSERT INTO baselines(page_id,captured_at,capture) VALUES(\(later.id),0,'invalid synthetic JSON')"
  #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
  var quit = 0
  let delegate = AppDelegate(paths: paths, makeLoader: { NoLoad() }, presentConsoleWindow: { _ in }, eventSources: [], secondLoadDelay: .zero, beginActivity: { NSObject() }, endActivity: { _ in }, quit: { quit += 1 }, reportFailure: { _ in })
  delegate.applicationDidFinishLaunching(Notification(name: .init("test")))
  defer { delegate.applicationWillTerminate(Notification(name: .init("test"))) }
  #expect(quit == 0)
  #expect(delegate.model?.error != nil)
  #expect(delegate.model?.hasSnapshot == false)
  var actionRan = false
  #expect(delegate.model?.perform { actionRan = true } == false)
  #expect(!actionRan)
  let model = try #require(delegate.model)
  model.error = nil
  delegate.showSettings(nil)
  #expect(!model.showSettings)
  #expect(!SettingsView(model: model).commit(interval: 120, threshold: 5, appearance: .dark, checksAtOnce: SettingKey.checksAtOnce.defaultValue))
  #expect(try store.value(.defaultIntervalSeconds) == 3600)
  var cleared = false
  model.clearSignIn = { cleared = true }
  await model.clearSignInData()
  #expect(!cleared)
  for _ in 0..<2000 where (try? store.page(due.id)?.lastCheckAt) == nil { await Task.yield() }
  #expect(try store.page(due.id)?.lastCheckAt != nil)
  #expect(sqlite3_exec(handle, "DELETE FROM baselines WHERE page_id=\(later.id)", nil, nil, nil) == SQLITE_OK)
  delegate.model?.retryLoad()
  #expect(delegate.model?.hasSnapshot == true)
  #expect(delegate.model?.pages.count == 2)
  #expect(delegate.model?.error == nil)
  delegate.showSettings(nil)
  #expect(model.showSettings)
  #expect(SettingsView(model: model).commit(interval: 120, threshold: 5, appearance: .dark, checksAtOnce: SettingKey.checksAtOnce.defaultValue))
  #expect(try store.value(.defaultIntervalSeconds) == 120)
  delegate.console?.window?.close()
}

@MainActor private final class GatedDelegateLoader: PageLoading {
  var entered = false
  var continuations: [CheckedContinuation<Void, Never>] = []
  var open = false
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult {
    entered = true
    if !open { await withCheckedContinuation { continuations.append($0) } }
    return .failed(.timeout)
  }
}

@MainActor @Test func delegateActivityExcludesFailedRunnerBackoff() async throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-backoff-delegate-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  let store = try Store.open(paths.database, mode: .readWrite)
  try store.set(.checksAtOnce, 1)
  let now = Date().addingTimeInterval(-30)
  let url = try #require(URL(string: "https://example.invalid"))
  let blocked = try store.addPage(name: "Blocked", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let current = try store.addPage(name: "Current", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let next = try store.addPage(name: "Next", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  var db: OpaquePointer?
  #expect(sqlite3_open(paths.database.path, &db) == SQLITE_OK)
  #expect(sqlite3_exec(db, "INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(\(blocked.id),'text','synthetic','invalid',0)", nil, nil, nil) == SQLITE_OK)
  sqlite3_close(db)
  let loader = GatedDelegateLoader()
  var failures = 0
  let delegate = AppDelegate(paths: paths, makeLoader: { loader }, presentConsoleWindow: { _ in }, eventSources: [], secondLoadDelay: .zero, beginActivity: { NSObject() }, endActivity: { _ in }, quit: { Issue.record("Unexpected quit") }, reportFailure: { _ in failures += 1 })
  delegate.applicationDidFinishLaunching(Notification(name: .init("test")))
  for _ in 0..<2000 where loader.continuations.count < 2 { await Task.yield() }
  #expect(loader.entered)
  #expect(failures == 1)
  let activity = try #require(delegate.model?.activity)
  #expect(activity.checks.map(\.pageID) == [current.id])
  #expect(activity.queued == 1)
  #expect(activity.nextPageID == next.id)
  delegate.scheduler?.stop()
  #expect(loader.continuations.count == 2)
  loader.open = true
  for continuation in loader.continuations { continuation.resume() }
  await delegate.scheduler?.stopAndDrain()
  delegate.applicationWillTerminate(Notification(name: .init("test")))
}

@MainActor @Test func moveMenuValidationTracksSelectionAndSheets() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-menu-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let delegate = AppDelegate(paths: TripwirePaths(home: home), makeLoader: { NoLoad() }, eventSources: [], beginActivity: { NSObject() }, endActivity: { _ in }, quit: {}, reportFailure: { _ in Issue.record("Unexpected failure") })
  let event = Notification(name: .init("test"))
  delegate.applicationDidFinishLaunching(event)
  defer { delegate.applicationWillTerminate(event) }
  let model = try #require(delegate.model)
  let first = try model.store.addPage(name: "Synthetic A", url: #require(URL(string: "https://example.invalid/a")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let second = try model.store.addPage(name: "Synthetic B", url: #require(URL(string: "https://example.invalid/b")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  try model.reload()
  let menu = try #require(ApplicationMenu.make().item(withTitle: "Page")?.submenu)
  let up = try #require(menu.item(withTitle: "Move Up"))
  let down = try #require(menu.item(withTitle: "Move Down"))
  #expect(!delegate.validateMenuItem(up))
  #expect(!delegate.validateMenuItem(down))
  model.selection = first.id
  #expect(!delegate.validateMenuItem(up))
  #expect(delegate.validateMenuItem(down))
  model.adding = true
  #expect(!delegate.validateMenuItem(down))
  model.adding = false
  model.editing = first
  #expect(!delegate.validateMenuItem(down))
  model.editing = nil
  model.showSettings = true
  #expect(!delegate.validateMenuItem(down))
  model.showSettings = false
  model.selection = second.id
  #expect(delegate.validateMenuItem(up))
  #expect(!delegate.validateMenuItem(down))
  delegate.moveUp(nil)
  #expect(model.pages.map(\.id) == [second.id, first.id])
}

@MainActor private final class TwoPageGate: PageLoading {
  var open = false
  var gates: [String: [CheckedContinuation<Void, Never>]] = [:]
  var released: Set<String> = []
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult {
    let key = url.lastPathComponent
    if !open && !released.contains(key) { await withCheckedContinuation { gates[key, default: []].append($0) } }
    return .failed(.timeout)
  }
  func release(_ key: String) {
    released.insert(key)
    let pending = gates.removeValue(forKey: key) ?? []
    for gate in pending { gate.resume() }
  }
  func releaseAll() {
    open = true
    for key in Array(gates.keys) { release(key) }
  }
}

@MainActor @Test func delegateRefreshesQueueAfterConcurrentRunnerFailure() async throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-delegate-parallel-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  let store = try Store.open(paths.database, mode: .readWrite)
  let now = Date().addingTimeInterval(-30)
  let failed = try store.addPage(name: "Failed", url: #require(URL(string: "https://example.invalid/failed")), mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let running = try store.addPage(name: "Running", url: #require(URL(string: "https://example.invalid/running")), mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  var db: OpaquePointer?
  #expect(sqlite3_open(paths.database.path, &db) == SQLITE_OK)
  #expect(sqlite3_exec(db, "CREATE TRIGGER synthetic_failure BEFORE UPDATE ON pages WHEN OLD.id = \(failed.id) BEGIN SELECT RAISE(FAIL, 'synthetic failure'); END", nil, nil, nil) == SQLITE_OK)
  sqlite3_close(db)
  let loader = TwoPageGate()
  var failures = 0
  let delegate = AppDelegate(paths: paths, makeLoader: { loader }, presentConsoleWindow: { _ in }, eventSources: [], secondLoadDelay: .zero, beginActivity: { NSObject() }, endActivity: { _ in }, quit: { Issue.record("Unexpected quit") }, reportFailure: { _ in failures += 1 })
  delegate.applicationDidFinishLaunching(Notification(name: .init("test")))
  for _ in 0..<2000 where (loader.gates["failed"]?.count ?? 0) < 2 || (loader.gates["running"]?.count ?? 0) < 2 { await Task.yield() }
  #expect(loader.gates["failed"]?.count == 2)
  #expect(loader.gates["running"]?.count == 2)
  loader.release("failed")
  for _ in 0..<2000 where failures == 0 { await Task.yield() }
  #expect(failures == 1)
  #expect(delegate.model?.activity.checks.map(\.pageID) == [running.id])
  #expect(delegate.model?.activity.queued == 0)
  #expect(delegate.model?.activity.nextPageID == nil)
  delegate.scheduler?.stop()
  loader.releaseAll()
  await delegate.scheduler?.stopAndDrain()
  delegate.applicationWillTerminate(Notification(name: .init("test")))
}

@MainActor @Test func delegateUsesTheInjectedMemoryLevel() async throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-memory-delegate-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  let store = try Store.open(paths.database, mode: .readWrite)
  _ = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date().addingTimeInterval(-30))
  let delegate = AppDelegate(paths: paths, makeLoader: { NoLoad() }, eventSources: [], memoryLevel: { .unreadable }, beginActivity: { NSObject() }, endActivity: { _ in }, quit: { Issue.record("Unexpected quit") }, reportFailure: { _ in Issue.record("Unexpected failure") })
  let event = Notification(name: .init("test"))
  delegate.applicationDidFinishLaunching(event)
  for _ in 0..<2000 where delegate.scheduler?.memory != .unreadable { await Task.yield() }
  #expect(delegate.scheduler?.memory == .unreadable)
  await delegate.scheduler?.stopAndDrain()
  delegate.applicationWillTerminate(event)
}

@MainActor @Test func delegateShowsAndNotifiesMemoryStateFromTheScheduler() async throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-memory-notice-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  let store = try Store.open(paths.database, mode: .readWrite)
  _ = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date().addingTimeInterval(-30))
  let service = MemoryNotificationService()
  let delegate = AppDelegate(paths: paths, makeLoader: { NoLoad() }, notificationService: service, eventSources: [], memoryLevel: { .normal }, beginActivity: { NSObject() }, endActivity: { _ in }, quit: { Issue.record("Unexpected quit") }, reportFailure: { _ in Issue.record("Unexpected failure") })
  let event = Notification(name: .init("test"))
  delegate.applicationDidFinishLaunching(event)
  for _ in 0..<2000 where !service.removals.contains(MemoryNotices.id) { await Task.yield() }
  await delegate.model?.notifier?.drain()
  #expect(service.removals.contains(MemoryNotices.id))
  let state = MemoryState.slowed(since: Date())
  delegate.scheduler?.memoryChanged?(state)
  #expect(delegate.model?.memory == state)
  await delegate.model?.notifier?.drain()
  #expect(service.requests.map(\.identifier) == [MemoryNotices.id])
  await delegate.scheduler?.stopAndDrain()
  delegate.applicationWillTerminate(event)
}

@MainActor @Test func sessionPreflightFailureAndQuitKeepSchedulingSafe() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-session-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let runner = CheckRunner(store: store, loader: NoLoad(), effects: Effects(), now: Date.init,
    reportFailure: { Issue.record("\($0)") })
  let scheduler = CheckScheduler(store: store, runner: runner, reportFailure: { Issue.record("\($0)") })
  var windows = 0
  var fail = true
  var paused = false
  var cleared = false
  var resume: CheckedContinuation<Void, Never>?
  let session = SignInCleaner(scheduler: scheduler, closeWindows: { windows = 0 },
    clearData: {
      cleared = true
      await withCheckedContinuation { resume = $0 }
      throw StoreError.notInitialized
    }, preflight: {
      if fail { throw StoreError.notInitialized }
      try store.sessionBoundary(at: Date(timeIntervalSince1970: 1000))
    }, hasWindows: { windows > 0 }, stateChanged: { _, held in paused = held })
  scheduler.start()
  defer { scheduler.stop() }
  do { try await session.open { windows += 1 }; Issue.record("Expected preflight error") } catch {}
  #expect(windows == 0 && !paused)
  fail = false
  try await session.open { windows += 1 }
  fail = true
  do { try await session.clear(); Issue.record("Expected preflight error") } catch {}
  #expect(windows == 1 && paused && !cleared)
  fail = false
  let task = Task { try await session.clear() }
  for _ in 0..<1000 where resume == nil { await Task.yield() }
  try await session.open { windows += 1 }
  #expect(windows == 0 && paused && cleared)
  session.terminate()
  resume?.resume()
  do { try await task.value; Issue.record("Expected removal error") } catch {}
  try await session.open { windows += 1 }
  #expect(windows == 0 && paused)
}

@MainActor @Test func launchReconcilesBeforeAnyScheduledCheck() async throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-launch-notice-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  let now = Date(timeIntervalSince1970: 1000)
  let store = try Store.open(paths.database, mode: .readWrite)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
    mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
    first: .failed(.timeout), second: nil, beganAt: now, failuresBeforeAlert: 1)
  _ = try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now)
  try store.setPaused(true, pageID: page.id, at: now)
  let service = EffectsNotificationService()
  service.scheduled = ["change-999", "test"]
  let delegate = AppDelegate(paths: paths, makeLoader: { NoLoad() }, notificationService: service,
    eventSources: [], beginActivity: { NSObject() }, endActivity: { _ in },
    quit: { Issue.record("Unexpected quit") }, reportFailure: { Issue.record("\($0)") })
  let event = Notification(name: .init("synthetic"))
  delegate.applicationDidFinishLaunching(event)
  defer { delegate.applicationWillTerminate(event) }
  for _ in 0..<2000 where service.requests.isEmpty { await Task.yield() }
  await delegate.model?.notifier?.drain()
  #expect(service.scheduled == ["test"])
  #expect(service.requests.map(\.content.title) == ["Couldn't check Synthetic"])
  #expect(try store.noticeHeads().first?.accepted == true)
}

@MainActor @Test(arguments: ["reset", "delete", "pause", "recover", "open"])
func authActionsValidateAfterDrain(_ mutation: String) async throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-auth-session-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  let store = try Store.open(paths.database, mode: .readWrite)
  let now = Date().addingTimeInterval(-60)
  let watch = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid/watched")),
                                mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let other = try store.addPage(name: "Other", url: #require(URL(string: "http://example.invalid/other")),
                                mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  func check(_ status: Int) throws {
    let page = try #require(try store.page(watch.id))
    var capture = Capture.make(status: status, finalURL: page.url.absoluteString, rawText: "Synthetic", rawImages: [])
    capture.auth = AuthEvidence(form: false, control: .member)
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
      first: .loaded(capture), second: .loaded(capture), beganAt: now, failuresBeforeAlert: 1)
    _ = try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now)
  }
  try check(401)
  let head = try #require(try store.noticeHead(watch.id, channel: "auth"))
  let loader = TwoPageGate()
  var shown = 0
  let delegate = AppDelegate(paths: paths, makeLoader: { loader }, dataStore: .nonPersistent(),
    makeBrowser: { page, data, appearance, closed in
      BrowserWindowController(page: page, dataStore: data, appearance: appearance, load: { _, _ in }, closed: closed)
    }, presentBrowser: { _, _ in shown += 1 }, eventSources: [], secondLoadDelay: .zero,
    beginActivity: { NSObject() }, endActivity: { _ in }, quit: {}, reportFailure: { _ in Issue.record("Unexpected failure") })
  delegate.applicationDidFinishLaunching(Notification(name: .init("test")))
  defer { loader.releaseAll(); delegate.applicationWillTerminate(Notification(name: .init("test"))) }
  let model = try #require(delegate.model)
  let open = try #require(model.openAuthBrowser)
  for _ in 0..<3000 where loader.gates["other"]?.count != 2 { await Task.yield() }
  try #require(loader.gates["other"]?.count == 2)
  let opening = Task { try await open(watch.id, head.id, head.episode) }
  for _ in 0..<3000 where !model.sessionBusy { await Task.yield() }
  try #require(model.sessionBusy)
  let busy = try await open(watch.id, head.id, head.episode)
  #expect(busy == .rejected)
  switch mutation {
  case "reset": try store.resetBaseline(pageID: watch.id, at: now)
  case "delete": try store.deletePage(pageID: watch.id)
  case "pause": try store.setPaused(true, pageID: watch.id, at: now)
  case "recover": try check(200)
  default: break
  }
  loader.releaseAll()
  let result = try await opening.value
  if mutation == "open" {
    #expect(result == .opened && shown == 1)
    let stale = try await open(watch.id, head.id, "obsolete")
    #expect(stale == .rejected && shown == 1)
    let second = try await open(watch.id, head.id, head.episode)
    #expect(second == .opened && shown == 2)
    #expect(try store.page(other.id)?.revision == other.revision + 1)
  } else {
    #expect(result == .rejected && shown == 0)
    #expect(try store.page(other.id)?.revision == other.revision)
  }
  #expect(!model.sessionBusy)
}

@MainActor @Test func editorLifecycleAndSessionGeneration() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-region-session-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  var windows = [BrowserWindowController]()
  let source = RecordingSource()
  let delegate = AppDelegate(paths: TripwirePaths(home: home), makeLoader: { NoLoad() }, dataStore: .nonPersistent(),
    makeBrowser: { page, data, appearance, closed in
      BrowserWindowController(page: page, dataStore: data, appearance: appearance, load: { _, _ in }, closed: closed)
    }, presentBrowser: { controller, _ in windows.append(controller) }, eventSources: [source],
    beginActivity: { NSObject() }, endActivity: { _ in }, quit: {}, reportFailure: { _ in Issue.record("Launch failed") })
  let event = Notification(name: .init("test"))
  delegate.applicationDidFinishLaunching(event)
  let model = try #require(delegate.model)
  let draft = PageDraft(name: "Synthetic", address: "https://fixture.invalid", mode: .any, phrase: "",
    interval: nil, regions: .init(scope: .selectedRegions))
  let owner = UUID()
  var completions = 0
  func request() -> RegionRequest {
    RegionRequest(draft: draft, owner: owner, original: nil) { edit, _ in
      #expect(edit == nil)
      completions += 1
    }
  }
  for exit in 0..<6 {
    let pending = request()
    let old = model.idleGeneration()
    await model.editRegions?(pending)
    let window = try #require(windows.last)
    let editor = try #require(window.editor)
    let generation = try #require(model.idleGeneration())
    #expect(generation != old && editor.exclusiveGeneration() == generation)
    #expect(window.page.options.regions == RegionRules() && window.webView.url == nil)
    editor.locked = true
    await source.send(.screensSlept)
    #expect(!editor.locked && editor.message == "Screen turned off or locked. Verify again.")
    await source.send(.screensWoke)
    switch exit {
    case 0: editor.cancel()
    case 1: window.window.close()
    case 2: pending.cancel()
    case 3:
      await model.openBrowser?(window.page)
      #expect(model.idleGeneration() != generation && editor.exclusiveGeneration() == nil)
      model.closeBrowsers?()
    case 4:
      await model.clearSignInData()
      #expect(model.idleGeneration() != generation)
    default: delegate.applicationWillTerminate(event)
    }
    if exit < 3 { #expect(model.idleGeneration() == generation) }
    pending.cancel()
    #expect(completions == exit + 1)
  }
}
