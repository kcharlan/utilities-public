import AppKit
import Foundation
import Observation
import TripwireCore

@MainActor @Observable final class PagesModel: CheckEffects {
  let store: Store
  private let kick: () -> Void
  private let openURL: (URL) -> Void
  private let now: () -> Date
  var pages: [PageRecord] = []
  private(set) var hasSnapshot = false
  var selection: Int64?
  var defaultInterval = 3600
  var failureThreshold = 3
  var appearance: Appearance = .system
  var checking: PageRecord?
  var nextWake: Date?
  var error: String?
  var showSettings = false
  var editing: PageRecord?
  var adding = false
  var clearing = false
  var appearanceChanged: ((Appearance) -> Void)?
  var openBrowser: ((PageRecord) -> Void)?
  var clearSignIn: (() async throws -> Void)?
  init(store: Store, kick: @escaping () -> Void, openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }, now: @escaping () -> Date = Date.init) throws {
    self.store = store; self.kick = kick; self.openURL = openURL; self.now = now
    do { try reload() } catch { self.error = error.localizedDescription }
    do { nextWake = try store.nextCheckDate() } catch { self.error = error.localizedDescription }
  }
  func reload() throws {
    let snapshot = try store.transaction {
      (try store.pages(), try store.value(.defaultIntervalSeconds),
       try store.value(.failuresBeforeAlert), try store.value(.appearance))
    }
    (pages, defaultInterval, failureThreshold, appearance) = snapshot
    hasSnapshot = true
  }
  func retryLoad() { do { try reload(); error = nil } catch { self.error = error.localizedDescription } }
  @discardableResult func perform(_ action: () throws -> Void, schedule: Bool = true) -> Bool {
    guard hasSnapshot else { return false }
    error = nil
    do { try action() } catch { self.error = error.localizedDescription; return false }
    if schedule { kick() }
    do { try reload() } catch { self.error = error.localizedDescription }
    return true
  }
  func delete(_ id: Int64) {
    perform { try store.deletePage(pageID: id); if selection == id { selection = nil } }
  }
  func pause(_ page: PageRecord) { perform { try store.setPaused(!page.paused, pageID: page.id, at: now()) } }
  func check(_ id: Int64) { perform { try store.requestCheck(pageID: id, at: now()) } }
  func checkAll() { perform { try store.requestCheckAll(at: now()) } }
  func seen(_ id: Int64) { perform { try store.markSeen(pageID: id, at: now()) } }
  func seenAll() { perform { try store.markAllSeen(at: now()) } }
  func acknowledge(_ id: Int64) { perform { try store.acknowledgeFailure(pageID: id, at: now()) } }
  func open(_ page: PageRecord) { openURL(page.url) }
  func clearSignInData() async {
    guard hasSnapshot, !clearing, let clearSignIn else { return }
    clearing = true
    defer { clearing = false }
    do { try await clearSignIn() } catch { self.error = error.localizedDescription }
  }
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {
    do { try reload() } catch { self.error = error.localizedDescription }
  }
  @discardableResult func saveSettings(interval: Int, threshold: Int, appearance: Appearance) -> Bool {
    perform {
      try store.transaction {
        try store.setDefaultInterval(interval, at: now())
        try store.set(.failuresBeforeAlert, threshold)
        try store.set(.appearance, appearance)
      }
      appearanceChanged?(appearance)
    }
  }
}
