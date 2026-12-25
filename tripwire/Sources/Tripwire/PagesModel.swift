import AppKit
import Foundation
import Observation
import TripwireCore

@MainActor @Observable final class PagesModel: CheckEffects {
  let store: Store
  let login: LoginItem?
  var notifier: UserNotifier?
  var recordChanged: ((PageRecord, PageRecord?) -> Void)?
  private let kick: () -> Void
  private let openURL: (URL) -> Void
  private let now: () -> Date
  private let setBadge: (String?) -> Void
  private(set) var openChangeCount = 0
  var pages: [PageRecord] = []
  private(set) var hasSnapshot = false
  var selection: Int64?
  var defaultInterval = 3600
  var failureThreshold = 3
  var checksAtOnce = SettingKey.checksAtOnce.defaultValue
  var appearance: Appearance = .system
  let activity: CheckActivity
  var nextWake: Date?
  var checksPaused: Bool {
    get { activity.checksPaused }
    set { activity.checksPaused = newValue }
  }
  var memory = MemoryState.normal
  var error: String?
  var showSettings = false
  var editing: PageRecord?
  var repairingLinks: PageRecord?
  var adding = false
  var sessionBusy = false
  var sessionPaused: Bool {
    get { activity.sessionPaused }
    set { activity.sessionPaused = newValue }
  }
  var closeBrowsers: (() -> Void)?
  var clearing = false
  var appearanceChanged: ((Appearance) -> Void)?
  var editRegions: ((RegionRequest) async -> Void)?
  var idleGeneration: () -> Int? = { nil }
  var openBrowser: ((PageRecord) async -> Void)?
  var openAuthBrowser: (@MainActor (Int64, String, String) async throws -> AuthOpenResult)?

  func canOpenAuth(_ page: PageRecord) -> Bool {
    !page.paused && !sessionBusy && !clearing && openAuthBrowser != nil && page.auth.episode != nil
  }

  func dispatchAuth(_ page: PageRecord, request: String, episode: String, show: (() -> Void)? = nil) {
    func fallback() {
      do {
        try reload()
        guard pages.contains(where: { $0.id == page.id }) else { return }
        selection = page.id
        show?()
      } catch { self.error = error.localizedDescription }
    }
    guard canOpenAuth(page) else { fallback(); return }
    Task {
      guard !Task.isCancelled else { return }
      guard canOpenAuth(page), let openAuthBrowser else { fallback(); return }
      do {
        if try await openAuthBrowser(page.id, request, episode) == .rejected { fallback() }
      } catch is CancellationError {
        return
      } catch {
        self.error = error.localizedDescription
        fallback()
      }
    }
  }
  var clearSignIn: (() async throws -> Void)?
  init(store: Store, kick: @escaping () -> Void, openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }, now: @escaping () -> Date = Date.init, login: LoginItem? = nil, setBadge: @escaping (String?) -> Void = { _ in }, backoff: CheckBackoff = CheckBackoff()) throws {
    self.store = store; self.kick = kick; self.openURL = openURL; self.now = now; self.login = login; self.setBadge = setBadge
    activity = CheckActivity(store: store, now: now, backoff: backoff)
    do { try updateBadge(); try reload() } catch { self.error = error.localizedDescription }
    do { nextWake = try store.nextCheckDate() } catch { self.error = error.localizedDescription }
  }
  func reload() throws {
    let snapshot = try store.transaction {
      (try store.pages(), try store.value(.defaultIntervalSeconds),
       try store.value(.failuresBeforeAlert), try store.value(.appearance), try store.openChangeCount(), try store.value(.checksAtOnce))
    }
    (pages, defaultInterval, failureThreshold, appearance, openChangeCount) = (snapshot.0, snapshot.1, snapshot.2, snapshot.3, snapshot.4)
    checksAtOnce = min(max(snapshot.5, SettingKey.checksAtOnceRange.lowerBound), SettingKey.checksAtOnceRange.upperBound)
    setBadge(openChangeCount == 0 ? nil : String(openChangeCount))
    hasSnapshot = true
    activity.refreshQueue()
  }
  private func updateBadge() throws {
    openChangeCount = try store.openChangeCount()
    setBadge(openChangeCount == 0 ? nil : String(openChangeCount))
  }
  func retryLoad() { do { try reload(); error = nil } catch { self.error = error.localizedDescription } }
  @discardableResult func perform(pageIDs: [Int64] = [], _ action: () throws -> Void, schedule: Bool = true) -> Bool {
    guard hasSnapshot else { return false }
    error = nil
    let before = pageIDs.compactMap { try? store.page($0) }
    do { try action() } catch { self.error = error.localizedDescription; return false }
    for page in before {
      do {
        let updated = try store.page(page.id)
        if updated?.options.sameCaptureScope(as: page.options) != true {
          activity.backoff.retryIfObscured(page.id)
        }
        recordChanged?(page, updated)
      } catch { self.error = error.localizedDescription }
    }
    if schedule { kick() }
    do { try updateBadge(); try reload() } catch { self.error = error.localizedDescription }
    return true
  }
  func move(_ id: Int64, to index: Int) {
    guard let before = pages.firstIndex(where: { $0.id == id }), pages.indices.contains(index), before != index else { return }
    perform({ try store.movePage(pageID: id, toIndex: index) }, schedule: false)
    if let position = pages.firstIndex(where: { $0.id == id }), position != before {
      AccessibilityNotification.Announcement("Moved to \(position + 1) of \(pages.count)").post()
    }
  }
  func canMove(_ id: Int64, by offset: Int) -> Bool {
    guard let index = pages.firstIndex(where: { $0.id == id }) else { return false }
    return pages.indices.contains(index + offset)
  }
  func move(_ id: Int64, by offset: Int) {
    guard let index = pages.firstIndex(where: { $0.id == id }), canMove(id, by: offset) else { return }
    move(id, to: index + offset)
  }
  func moveToTop(_ id: Int64) { move(id, to: 0) }
  func moveToBottom(_ id: Int64) { move(id, to: pages.count - 1) }
  func delete(_ id: Int64) {
    perform(pageIDs: [id]) { try store.deletePage(pageID: id); if selection == id { selection = nil } }
  }
  func pause(_ page: PageRecord) {
    perform {
      try store.setPaused(!page.paused, pageID: page.id, at: now())
      // A paused watch has no next check. Resuming requests a fresh one.
      if !page.paused { activity.backoff.retryIfObscured(page.id) }
    }
  }
  func check(_ id: Int64) {
    perform {
      try store.requestCheck(pageID: id, at: now())
      activity.backoff.retryIfObscured(id)
    }
  }
  func checkAll() {
    perform {
      try store.requestCheckAll(at: now())
      for page in pages where !page.paused { activity.backoff.retryIfObscured(page.id) }
    }
  }
  func startFresh(_ id: Int64, confirmedLinkRevision: Int? = nil) {
    perform(pageIDs: [id]) {
      try store.resetBaseline(pageID: id, confirmedLinkRevision: confirmedLinkRevision, at: now())
      activity.backoff.retryIfObscured(id)
    }
  }
  func seen(_ page: PageRecord) {
    resolve(page, using: store.markSeen)
  }
  func dismissFalseAlert(_ page: PageRecord) {
    resolve(page, using: store.dismissFalseAlert)
  }
  private func resolve(_ page: PageRecord, using action: (Int64, Int64, Int, Date) throws -> Void) {
    guard let card = page.openChange else { return }
    if !perform(pageIDs: [page.id], {
      try action(page.id, card.id, card.revision, now())
    }) { selection = page.id; try? reload() }
  }
  func ignore(_ row: DifferenceRow, on page: PageRecord) {
    guard page.mode != .newLinks, let card = page.openChange, let kind = row.kind else { return }
    if !perform(pageIDs: [page.id], {
      guard let key = row.key, !key.isEmpty else {
        throw StoreError.invalidData("The original value is ambiguous. Review the latest page.")
      }
      try store.ignore(value: key, kind: kind, pageID: page.id,
                       changeID: card.id, revision: card.revision, at: now())
    }) { selection = page.id; try? reload() }
  }
  @discardableResult func ignoreSimilar(_ preview: LineRulePreview) -> Bool {
    let page = preview.page
    let saved = perform(pageIDs: [page.id]) {
      try store.ignoreSimilar(pageID: page.id, expectedRevision: page.revision, source: preview.source,
        template: preview.template, preview: preview, at: now())
    }
    if !saved { try? reload() }
    return saved
  }
  func stopIgnoringSimilar(_ rule: LineRule, on page: PageRecord) -> Bool {
    perform(pageIDs: [page.id]) {
      try store.stopIgnoringSimilar(pageID: page.id, expectedRevision: page.revision, ruleID: rule.id, at: now())
    }
  }
  func seenAll() {
    do { let ids = try store.openChangePageIDs(); perform(pageIDs: ids) { try store.markAllSeen(at: now()) } }
    catch { self.error = error.localizedDescription }
  }
  func acknowledge(_ id: Int64) { perform(pageIDs: [id]) { try store.acknowledgeFailure(pageID: id, at: now()) } }
  func open(_ page: PageRecord) { openURL(page.url) }
  func openLink(_ key: String, on page: PageRecord) {
    do {
      guard let expected = page.openChange, let current = try store.page(page.id),
            current.mode == .newLinks, let card = current.openChange,
            card.id == expected.id, card.revision == expected.revision,
            card.difference.addedLinks?.contains(key) == true,
            let url = current.options.linkRule?.destination(key) else {
        try reload()
        error = "This link is no longer on the current change. Review the latest page."
        return
      }
      openURL(url)
    } catch { self.error = error.localizedDescription }
  }
  func clearSignInData() async {
    guard hasSnapshot, !clearing, !sessionBusy, let clearSignIn else { return }
    clearing = true
    defer { clearing = false }
    do { try await clearSignIn() } catch { self.error = error.localizedDescription }
  }
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {
    do { try updateBadge(); try reload() } catch { self.error = error.localizedDescription }
  }
  @discardableResult func saveSettings(interval: Int, threshold: Int, appearance: Appearance, checksAtOnce: Int) -> Bool {
    perform {
      try store.transaction {
        try store.setDefaultInterval(interval, at: now())
        try store.set(.failuresBeforeAlert, threshold)
        try store.set(.appearance, appearance)
        try store.set(.checksAtOnce, min(max(checksAtOnce, SettingKey.checksAtOnceRange.lowerBound), SettingKey.checksAtOnceRange.upperBound))
      }
      appearanceChanged?(appearance)
    }
  }
}
