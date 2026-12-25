import Foundation
import TripwireCore
import UserNotifications

@MainActor final class NotificationEffects: CheckEffects {
  private let store: Store
  private let notifier: UserNotifier
  private var known: [String: NoticeHead] = [:]
  var model: PagesModel?
  var showConsole: (() -> Void)?
  init(store: Store, notifier: UserNotifier) {
    self.store = store; self.notifier = notifier
    notifier.respond = { [weak self] page, episode, id, action in self?.route(page: page, episode: episode, id: id, action: action) }
    notifier.canPresent = { [store] id in
      guard let channel = Self.channel(id) else { return true }
      return (try? store.noticeHead(channel.page, channel: channel.name))?.id == id
    }
    notifier.reconcile = { [weak self] ids in self?.refresh(requests: ids) }
    do { for head in try store.noticeHeads() { known[head.id] = head } }
    catch { notifier.deliveryError = error.localizedDescription }
  }
  // Both legacy and versioned request IDs begin with the page channel and number.
  private static func channel(_ id: String) -> (name: String, page: Int64)? {
    let fields = id.split(separator: "-", maxSplits: 2)
    guard fields.count >= 2, fields[0] == "failure" || fields[0] == "change" || fields[0] == "auth",
      let page = Int64(fields[1]) else { return nil }
    return (String(fields[0]), page)
  }
  func changed(before: PageRecord, after: PageRecord?) { refresh(page: before.id) }
  func checkFinished(before: PageRecord, after: PageRecord, decision: CheckDecision) {
    changed(before: before, after: after)
  }

  // Normal checks enqueue only new intent. Startup and explicit Retry also revisit pending heads.
  private func refresh(page: Int64? = nil, requests: Set<String>? = nil) {
    do {
      let heads: [NoticeHead]
      if let page {
        heads = try ["change", "failure", "auth"].compactMap { try store.noticeHead(page, channel: $0) }
      } else { heads = try store.noticeHeads() }
      let current = Set(heads.map(\.id))
      var obsolete: Set<String> = requests ?? []
      for old in known.values where (page == nil || old.pageID == page) && !current.contains(old.id) {
        obsolete.insert(old.id)
        known[old.id] = nil
      }
      for id in obsolete.subtracting(current) {
        guard let channel = Self.channel(id) else { continue }
        notifier.withdraw(id, queue: "\(channel.name)-\(channel.page)")
      }
      if requests != nil { notifier.deliveryError = nil }
      for head in heads {
        let fresh = known.updateValue(head, forKey: head.id) == nil
        if requests?.contains(head.id) == true {
          do {
            if !head.accepted { try store.acceptNotice(head) }
            notifier.matched(head.id)
          } catch { notifier.deliveryError = error.localizedDescription }
        } else if fresh || requests != nil {
          notifier.deliver(head, current: { [store] in try store.noticeHead(head.pageID, channel: head.channel) },
            prepare: { [store] in try Self.notice(head, store: store) },
            accept: { [store] in try store.acceptNotice(head) })
        }
      }
    } catch { notifier.deliveryError = error.localizedDescription }
  }

  private static func notice(_ head: NoticeHead, store: Store) throws -> Notice {
    guard let page = try store.page(head.pageID) else { throw StoreError.invalidData("Missing notification page") }
    let title: String, body: String, category: String
    let links = page.mode == .newLinks
    let name = links && page.name.contains("://") ? "Link watch" : page.name
    switch head.kind {
    case .auth:
      title = "Sign-in required"
      body = name
      category = "tripwire.auth"
    case .change:
      guard let card = page.openChange else { throw StoreError.invalidData("Missing change") }
      title = "\(name) changed"
      let action = links ? "Click to review in Tripwire." : "Click to open the page."
      body = "\(card.difference.summary). \(action)" + (page.auth.possible ? " Possible sign-in required." : "")
      category = links ? "tripwire.links" : "tripwire.change"
    case .failure:
      guard let kind = page.failureKind else { throw StoreError.invalidData("Missing failure") }
      title = "Couldn't check \(name)"
      let reason = links ? "Review the link selection in Tripwire." : Copy.failureSentence(kind: kind, detail: page.failureDetail ?? "")
      body = "\(page.consecutiveFailures) checks in a row failed: \(reason)"
      category = "tripwire.failure"
    case .recovery:
      title = "\(name) can be checked again"
      body = ""
      category = ""
    }
    return Notice(id: head.id, pageID: head.pageID, episode: head.episode, title: title, body: body, category: category)
  }
  func route(page id: Int64, episode: String, id request: String, action: String) {
    guard let model else { return }
    let page: PageRecord
    do {
      guard let current = try store.page(id) else { return }
      page = current
    } catch {
      model.error = error.localizedDescription
      return
    }
    if request.hasPrefix("auth-") {
      if action == "browser" || action == UNNotificationDefaultActionIdentifier {
        model.dispatchAuth(page, request: request, episode: episode, show: showConsole)
      }
    } else if request.hasPrefix("change-") {
      func showDetail() {
        model.retryLoad()
        model.selection = id
        showConsole?()
      }
      guard (try? store.noticeHead(id, channel: "change"))?.id == request, page.openChange?.episode == episode else {
        showDetail()
        return
      }
      if action == "seen" { model.seen(page) }
      else if action == "open" || action == UNNotificationDefaultActionIdentifier {
        if page.mode == .newLinks { showDetail() } else { model.open(page) }
      }
    } else if request.hasPrefix("failure-") {
      if action == "acknowledge" {
        guard (try? store.noticeHead(id, channel: "failure"))?.id == request, page.failureEpisodeID?.uuidString == episode, !page.failureAcknowledged else { return }
        model.acknowledge(id)
      } else if action == UNNotificationDefaultActionIdentifier { model.selection = id; showConsole?() }
    }
  }
}
