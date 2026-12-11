import AppKit
import Foundation
import TripwireCore
import WebKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
  private let paths: TripwirePaths
  private let makeLoader: () -> any PageLoading
  private let sources: [any SystemEventSource]?
  private let checkResumeDelay: Duration
  private let secondLoadDelay: Duration
  private let memoryLevel: (() -> MemoryLevel)?
  private let beginActivity: () -> any NSObjectProtocol
  private let endActivity: (any NSObjectProtocol) -> Void
  private let quit: () -> Void
  private let reportFailure: (String) -> Void
  private let dataStore: WKWebsiteDataStore?
  private let makeBrowser: (PageRecord, WKWebsiteDataStore, Appearance, @escaping (BrowserWindowController) -> Void) -> BrowserWindowController
  private let presentBrowser: (BrowserWindowController) -> Void
  private let presentConsoleWindow: (NSWindow) -> Void
  private let presentConsole: Bool
  private let login: LoginItem?
  private let setBadge: (String?) -> Void
  private let notificationService: (any NotificationService)?
  private var browsers: [BrowserWindowController] = []
  private(set) var model: PagesModel?
  private(set) var console: MainWindowController?
  private var lease: AppInstanceLease?
  private var events: SystemEvents?
  private var activity: (any NSObjectProtocol)?
  private(set) var store: Store?
  private(set) var runner: CheckRunner?
  private(set) var scheduler: CheckScheduler?
  private(set) var effects: CheckEffectsGroup?
  private(set) var notificationEffects: NotificationEffects?
  private(set) var memoryNotices: MemoryNotices?
  init(
    paths: TripwirePaths, makeLoader: @escaping () -> any PageLoading,
    dataStore: WKWebsiteDataStore? = nil, presentConsole: Bool = false, login: LoginItem? = nil, setBadge: @escaping (String?) -> Void = { _ in }, notificationService: (any NotificationService)? = nil,
    makeBrowser: @escaping (PageRecord, WKWebsiteDataStore, Appearance, @escaping (BrowserWindowController) -> Void) -> BrowserWindowController = { BrowserWindowController(page: $0, dataStore: $1, appearance: $2, closed: $3) },
    presentBrowser: @escaping (BrowserWindowController) -> Void = { $0.show() },
    presentConsoleWindow: @escaping (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil); NSApp.activate() },
    eventSources: [any SystemEventSource]? = nil,
    checkResumeDelay: Duration = CheckScheduler.defaultResumeDelay,
    secondLoadDelay: Duration = CheckRunner.defaultSecondLoadDelay,
    memoryLevel: (() -> MemoryLevel)? = nil,
    beginActivity: @escaping () -> any NSObjectProtocol = {
      ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep, reason: "Check watched pages")
    },
    endActivity: @escaping (any NSObjectProtocol) -> Void = {
      ProcessInfo.processInfo.endActivity($0)
    },
    quit: @escaping () -> Void = { NSApp.terminate(nil) },
    reportFailure: @escaping (String) -> Void = {
      FileHandle.standardError.write(Data("\($0)\n".utf8))
    }
  ) {
    self.paths = paths
    self.login = login
    self.setBadge = setBadge
    self.notificationService = notificationService
    self.dataStore = dataStore
    self.makeBrowser = makeBrowser
    self.presentBrowser = presentBrowser
    self.presentConsoleWindow = presentConsoleWindow
    self.presentConsole = presentConsole
    self.makeLoader = makeLoader
    sources = eventSources
    self.checkResumeDelay = checkResumeDelay
    self.secondLoadDelay = secondLoadDelay
    self.memoryLevel = memoryLevel
    self.beginActivity = beginActivity
    self.endActivity = endActivity
    self.quit = quit
    self.reportFailure = reportFailure
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    do {
      lease = try AppInstanceGate.acquire(at: paths.appLock)
      let store = try Store.open(paths.database, mode: .readWrite)
      let effects = CheckEffectsGroup()
      let runner = CheckRunner(
        store: store, loader: makeLoader(), effects: effects, now: Date.init,
        reportFailure: reportFailure, secondLoadDelay: secondLoadDelay)
      let scheduler = CheckScheduler(
        store: store, runner: runner, reportFailure: reportFailure, resumeDelay: checkResumeDelay,
        memoryLevel: memoryLevel ?? { .normal })
      let model = try PagesModel(store: store, kick: { [weak scheduler] in scheduler?.kick() }, login: login, setBadge: setBadge, excluded: { [weak scheduler] date in scheduler?.effectiveBackoff(at: date) ?? [] })
      let console = MainWindowController(model: model, present: presentConsoleWindow)
      effects.add(model)
      if let notificationService {
        let notifier = UserNotifier(service: notificationService)
        let notificationEffects = NotificationEffects(store: store, notifier: notifier)
        notificationEffects.model = model
        notificationEffects.showConsole = { [weak console] in console?.show() }
        model.notifier = notifier
        model.recordChanged = { [weak notificationEffects] before, after in notificationEffects?.changed(before: before, after: after) }
        effects.add(notificationEffects)
        self.notificationEffects = notificationEffects
        notificationService.install(delegate: notifier)
        notifier.start()
        memoryNotices = MemoryNotices(notifier: notifier, currentLimit: { [weak model] in model?.checksAtOnce ?? 1 })
      }
      scheduler.stateChanged = { [weak model] _, next, paused in
        model?.nextWake = next
        model?.checksPaused = paused
        model?.activity.refreshQueue()
      }
      scheduler.memoryChanged = { [weak self, weak model] state in
        model?.memory = state
        self?.memoryNotices?.changed(to: state, limit: model?.checksAtOnce ?? 1)
      }
      runner.activity = model.activity
      effects.add(model.activity)
      model.appearanceChanged = { [weak self, weak console] value in
        console?.updateAppearance(value)
        self?.browsers.forEach { $0.window.appearance = Theme.appearance(value) }
      }
      model.openBrowser = { [weak self, weak model] page in
        guard let self, let model, !model.clearing, let dataStore = self.dataStore else { return }
        let browser = self.makeBrowser(page, dataStore, model.appearance) { [weak self, weak model] browser in
          guard let self, let model else { return }
          model.perform { try model.store.requestCheckAfterSignIn(pageID: browser.page.id, at: Date()) }
          self.browsers.removeAll { $0 === browser }
        }
        self.browsers.append(browser); self.presentBrowser(browser)
      }
      model.clearSignIn = { [weak self, weak model, weak scheduler] in
        guard let self, let model, let scheduler, let dataStore = self.dataStore else { return }
        let cleaner = SignInCleaner(scheduler: scheduler, closeWindows: {
          self.browsers.forEach { $0.closeWithoutCheck() }; self.browsers.removeAll()
        }, clearData: {
          await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        }, requestChecks: {
          try model.store.requestCheckAll(at: Date())
          try model.reload()
        })
        try await cleaner.clear()
      }
      let wake: @MainActor () async -> Void = { [weak scheduler] in scheduler?.kick() }
      let availability: @MainActor (Bool) -> Void = { [weak scheduler] in scheduler?.setAvailable($0) }
      let events =
        sources.map { SystemEvents(sources: $0, wake: wake, availability: availability) }
        ?? SystemEvents(wake: wake, availability: availability)
      self.store = store
      self.effects = effects
      self.runner = runner
      self.scheduler = scheduler
      self.model = model
      self.console = console
      self.events = events
      events.start()
      activity = beginActivity()
      scheduler.start()
      if presentConsole { console.show() }
    } catch AppInstanceGateError.alreadyRunning { quit() } catch {
      lease?.release()
      lease = nil
      reportFailure(error.localizedDescription)
      quit()
    }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationDidBecomeActive(_ notification: Notification) {
    login?.refresh()
    events?.userActive()
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { console?.show(); return true }
  @objc func showTripwire(_ sender: Any?) { console?.show() }
  @objc func showSettings(_ sender: Any?) { console?.showSettings() }
  @objc func moveUp(_ sender: Any?) { if let model, let id = model.selection { model.move(id, by: -1) } }
  @objc func moveDown(_ sender: Any?) { if let model, let id = model.selection { model.move(id, by: 1) } }
  @objc func moveToTop(_ sender: Any?) { if let model, let id = model.selection { model.moveToTop(id) } }
  @objc func moveToBottom(_ sender: Any?) { if let model, let id = model.selection { model.moveToBottom(id) } }
  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    let action = menuItem.action
    guard action == #selector(moveUp(_:)) || action == #selector(moveDown(_:)) || action == #selector(moveToTop(_:)) || action == #selector(moveToBottom(_:)) else { return true }
    guard let model, let id = model.selection, model.editing == nil, !model.adding, !model.showSettings else { return false }
    switch action {
    case #selector(moveUp(_:)), #selector(moveToTop(_:)): return model.canMove(id, by: -1)
    case #selector(moveDown(_:)), #selector(moveToBottom(_:)): return model.canMove(id, by: 1)
    default: return true
    }
  }
  func applicationWillTerminate(_ notification: Notification) {
    scheduler?.stop()
    events?.stop()
    if let activity {
      endActivity(activity)
      self.activity = nil
    }
    lease?.release()
    lease = nil
  }
}
