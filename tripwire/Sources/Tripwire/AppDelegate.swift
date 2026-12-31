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
  private let presentBrowser: (BrowserWindowController, NSScreen?) -> Void
  private let presentConsoleWindow: (NSWindow) -> Void
  private let presentConsole: Bool
  private let login: LoginItem?
  private let setBadge: (String?) -> Void
  private let notificationService: (any NotificationService)?
  private var session: SignInCleaner?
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
    presentBrowser: @escaping (BrowserWindowController, NSScreen?) -> Void = { $0.show(on: $1) },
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
  private func showBrowser(_ page: PageRecord, _ dataStore: WKWebsiteDataStore, _ appearance: Appearance,
                           editor: RegionEditor? = nil) {
    let closed: (BrowserWindowController) -> Void = { [weak self] browser in
      self?.browsers.removeAll { $0 === browser }
      self?.session?.windowsChanged()
    }
    let browser: BrowserWindowController
    if let editor {
      browser = BrowserWindowController(page: page, dataStore: dataStore, appearance: appearance, editor: editor, closed: closed)
      editor.runner = runner
      editor.store = store
      editor.exclusiveGeneration = { [weak self, weak browser] in
        guard let self, browsers.count == 1, browsers.first === browser, session?.idle == true else { return nil }
        return session?.generation
      }
    } else { browser = makeBrowser(page, dataStore, appearance, closed) }
    if editor == nil && page.id == PageRecord.previewID { browser.enablePreview() }
    browsers.append(browser)
    presentBrowser(browser, console?.window?.screen)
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
      let model = try PagesModel(store: store, kick: { [weak scheduler] in scheduler?.kick() }, login: login, setBadge: setBadge, backoff: scheduler.backoff)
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
        // Reconciliation may post immediately, so install the foreground delegate first.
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
      if let dataStore {
        runner.readCookies = { url, finish in
          dataStore.httpCookieStore.getAllCookies { cookies in
            let now = Date()
            finish(Set(cookies.compactMap {
              CookieIdentity(name: $0.name, domain: $0.domain, path: $0.path,
                secure: $0.isSecure, httpOnly: $0.isHTTPOnly, expires: $0.expiresDate, at: now, url: url)
            }))
          }
        }
        let session = SignInCleaner(scheduler: scheduler, closeWindows: { [weak self] in
          self?.browsers.forEach { $0.closeWithoutCheck() }
          self?.browsers.removeAll()
        }, clearData: {
          store.forgetCookies()
          await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        }, preflight: { [weak model] in
          try store.sessionBoundary(at: Date())
          try model?.reload()
        }, hasWindows: { [weak self] in self?.browsers.isEmpty == false },
        stateChanged: { [weak model] busy, paused in
          model?.sessionBusy = busy
          model?.sessionPaused = paused
        })
        self.session = session
        model.idleGeneration = { session.idle ? session.generation : nil }
        model.editRegions = { [weak self, weak model] request in
          guard let self, let model, !model.clearing, !model.sessionBusy, request.active else {
            request.finish(error: "Browser busy. Try again.")
            return
          }
          do {
            let result = try await session.open(validate: {
              guard request.active, !model.clearing,
                !self.browsers.contains(where: { $0.editor?.request.owner == request.owner }) else { return nil }
              return try request.draft.transport(at: Date())
            }, present: { page in
              self.showBrowser(page, dataStore, model.appearance,
                editor: RegionEditor(request: request, loader: PageLoader(dataStore: dataStore)))
            })
            if case .opened = result { return }
            request.finish(error: "Browser unavailable. Wait and try again.")
          } catch { request.finish(error: error.localizedDescription) }
        }
        model.openBrowser = { [weak self, weak model] page in
          guard let self, let model else { return }
          do { try await session.open { self.showBrowser(page, dataStore, model.appearance) } }
          catch { model.error = error.localizedDescription }
        }
        model.openAuthBrowser = { [weak self, weak model] id, request, episode in
          guard let self, let model else { return .cancelled }
          guard !model.clearing, !model.sessionBusy else { return .rejected }
          return try await session.open(validate: {
            guard let page = try store.page(id), !page.paused,
                  let head = try store.noticeHead(id, channel: "auth"),
                  head.id == request, head.episode == episode else { return nil }
            return page
          }, present: { self.showBrowser($0, dataStore, model.appearance) })
        }
        model.closeBrowsers = { session.closeAll() }
        model.clearSignIn = { try await session.clear() }
      }
      let wake: @MainActor () async -> Void = { [weak scheduler] in scheduler?.kick() }
      let availability: @MainActor (Bool) -> Void = { [weak scheduler, weak self] available in
        scheduler?.setAvailable(available)
        if !available { self?.browsers.forEach { $0.editor?.screenUnavailable() } }
      }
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
    session?.terminate()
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
