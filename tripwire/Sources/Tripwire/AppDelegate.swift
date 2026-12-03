import AppKit
import Foundation
import TripwireCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  private let paths: TripwirePaths
  private let makeLoader: () -> any PageLoading
  private let sources: [any SystemEventSource]?
  private let beginActivity: () -> any NSObjectProtocol
  private let endActivity: (any NSObjectProtocol) -> Void
  private let quit: () -> Void
  private let reportFailure: (String) -> Void
  private var lease: AppInstanceLease?
  private var events: SystemEvents?
  private var activity: (any NSObjectProtocol)?
  private(set) var store: Store?
  private(set) var runner: CheckRunner?
  private(set) var scheduler: CheckScheduler?
  private(set) var effects: CheckEffectsGroup?
  init(
    paths: TripwirePaths, makeLoader: @escaping () -> any PageLoading,
    eventSources: [any SystemEventSource]? = nil,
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
    self.makeLoader = makeLoader
    sources = eventSources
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
        reportFailure: reportFailure)
      let scheduler = CheckScheduler(store: store, runner: runner, reportFailure: reportFailure)
      let events =
        sources.map { SystemEvents(sources: $0) { [weak scheduler] in scheduler?.kick() } }
        ?? SystemEvents { [weak scheduler] in scheduler?.kick() }
      self.store = store
      self.effects = effects
      self.runner = runner
      self.scheduler = scheduler
      self.events = events
      events.start()
      activity = beginActivity()
      scheduler.start()
    } catch AppInstanceGateError.alreadyRunning { quit() } catch {
      lease?.release()
      lease = nil
      reportFailure(error.localizedDescription)
      quit()
    }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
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
