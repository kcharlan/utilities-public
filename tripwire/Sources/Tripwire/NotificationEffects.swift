import Foundation
import TripwireCore
import UserNotifications

@MainActor final class NotificationEffects: CheckEffects {
  private let store: Store
  private let notifier: UserNotifier
  private var recoveries: [Int64: String] = [:]
  var model: PagesModel?
  var showConsole: (() -> Void)?
  init(store: Store, notifier: UserNotifier) {
    self.store = store; self.notifier = notifier
    notifier.isCurrent = { [weak self] notice in self?.isCurrent(notice) ?? false }
    notifier.respond = { [weak self] page, episode, id, action in self?.route(page: page, episode: episode, id: id, action: action) }
  }
  private func isCurrent(_ notice: Notice) -> Bool {
    guard let id = notice.pageID else { return true }
    guard let page = try? store.page(id) else { return false }
    if notice.id.hasPrefix("change-") { return page.openChange.map { $0.episode == notice.episode } ?? false }
    if notice.category == "tripwire.failure" { return page.failureEpisodeID?.uuidString == notice.episode && !page.failureAcknowledged }
    return page.consecutiveFailures == 0 && recoveries[id] == notice.episode
  }
  func changed(before: PageRecord, after: PageRecord?, replacingFailure: Bool = false, replacingChange: Bool = false) {
    let id = before.id
    if !replacingChange && before.openChange != nil && before.openChange?.episode != after?.openChange?.episode { notifier.invalidate("change-\(id)") }
    if after == nil || before.url != after?.url || (before.failureEpisodeID != nil && (before.failureEpisodeID != after?.failureEpisodeID || after?.failureAcknowledged == true)) {
      recoveries[id] = nil
      if !replacingFailure { notifier.invalidate("failure-\(id)") }
    }
    if let after, before.consecutiveFailures == 0 && after.consecutiveFailures > 0 {
      recoveries[id] = nil
      if !replacingFailure { notifier.invalidate("failure-\(id)") }
    }
  }
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {
    changed(before: before, after: after, replacingFailure: decision.postFailureAlert || decision.postRecoveryNotice, replacingChange: after.openChange != nil)
    if let change = after.openChange, change.episode != before.openChange?.episode {
      notifier.enqueue(Notice(id: "change-\(after.id)", pageID: after.id, episode: change.episode, title: "\(after.name) changed", body: "\(change.difference.summary). Click to open the page.", category: "tripwire.change", removeObsoleteOnFailure: true))
    }
    if decision.postFailureAlert, let episode = after.failureEpisodeID, let kind = after.failureKind {
      let reason = Copy.failureSentence(kind: kind, detail: after.failureDetail ?? "")
      notifier.enqueue(Notice(id: "failure-\(after.id)", pageID: after.id, episode: episode.uuidString, title: "Couldn't check \(after.name)", body: "\(after.consecutiveFailures) checks in a row failed: \(reason)", category: "tripwire.failure", removeObsoleteOnFailure: true))
    }
    if decision.postRecoveryNotice, let episode = before.failureEpisodeID {
      recoveries[after.id] = episode.uuidString
      notifier.enqueue(Notice(id: "failure-\(after.id)", pageID: after.id, episode: episode.uuidString, title: "\(after.name) can be checked again", body: "", category: "", removeObsoleteOnFailure: true))
    }
  }
  func route(page id: Int64, episode: String, id request: String, action: String) {
    guard let page = try? store.page(id), let model else { return }
    if request.hasPrefix("change-") {
      guard page.openChange?.episode == episode else {
        try? model.reload()
        model.selection = id
        showConsole?()
        return
      }
      if action == "seen" { model.seen(page) }
      else if action == "open" || action == UNNotificationDefaultActionIdentifier { model.open(page) }
    } else if request.hasPrefix("failure-") {
      if action == "acknowledge" {
        guard page.failureEpisodeID?.uuidString == episode, !page.failureAcknowledged else { return }
        model.acknowledge(id)
      } else if action == UNNotificationDefaultActionIdentifier { model.selection = id; showConsole?() }
    }
  }
}
