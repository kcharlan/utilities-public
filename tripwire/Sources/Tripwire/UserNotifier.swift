import TripwireCore
// Port: telltale/Sources/Telltale/UserNotifier.swift, authorization and foreground presentation.
import Foundation
import Observation
import UserNotifications

@MainActor protocol NotificationService {
  func install(delegate: any UNUserNotificationCenterDelegate)
  func authorizationStatus() async -> UNAuthorizationStatus
  func requestAuthorization() async throws -> Bool
  func post(_ request: UNNotificationRequest) async throws
  func remove(identifiers: [String])
  func requestIDs() async -> Set<String>
  func registerCategories()
}
@MainActor final class NativeNotificationService: NotificationService {
  let center = UNUserNotificationCenter.current()
  func install(delegate: any UNUserNotificationCenterDelegate) { center.delegate = delegate }
  func authorizationStatus() async -> UNAuthorizationStatus { await center.notificationSettings().authorizationStatus }
  func requestAuthorization() async throws -> Bool { try await center.requestAuthorization(options: [.alert, .sound]) }
  func post(_ request: UNNotificationRequest) async throws { try await center.add(request) }
  func remove(identifiers: [String]) {
    center.removePendingNotificationRequests(withIdentifiers: identifiers)
    center.removeDeliveredNotifications(withIdentifiers: identifiers)
  }
  func requestIDs() async -> Set<String> {
    let pending = await center.pendingNotificationRequests()
    let delivered = await center.deliveredNotifications()
    return Set(pending.map(\.identifier)).union(delivered.map(\.request.identifier))
  }
  func registerCategories() {
    let open = UNNotificationAction(identifier: "open", title: "Open page", options: [.foreground])
    let details = UNNotificationAction(identifier: "open", title: "Show details", options: [.foreground])
    let seen = UNNotificationAction(identifier: "seen", title: "Mark as seen")
    let acknowledge = UNNotificationAction(identifier: "acknowledge", title: "Acknowledge")
    let browser = UNNotificationAction(identifier: "browser", title: "Open Tripwire Browser", options: [.foreground])
    center.setNotificationCategories([
      UNNotificationCategory(identifier: "tripwire.auth", actions: [browser], intentIdentifiers: []),
      UNNotificationCategory(identifier: "tripwire.links", actions: [details, seen], intentIdentifiers: []),
      UNNotificationCategory(identifier: "tripwire.change", actions: [open, seen], intentIdentifiers: []),
      UNNotificationCategory(identifier: "tripwire.failure", actions: [acknowledge], intentIdentifiers: [])
    ])
  }
}
struct Notice {
  let id: String
  let pageID: Int64?
  let episode: String
  let title: String
  let body: String
  let category: String
  // A prior same-ID delivery may still exist, including from an earlier process.
  var removeObsoleteOnFailure = false
  var bodyForPost: (@MainActor () -> String?)? = nil
  var didPost: (@MainActor () -> Void)? = nil
  func request(body: String) -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = title; content.body = body; content.categoryIdentifier = category; content.sound = .default
    if let pageID { content.threadIdentifier = "page-\(pageID)"; content.userInfo = ["pageID": pageID, "episode": episode] }
    return UNNotificationRequest(identifier: id, content: content, trigger: nil)
  }
}
@MainActor @Observable final class UserNotifier: NSObject, UNUserNotificationCenterDelegate {
  private let service: any NotificationService
  private var generations: [String: UUID] = [:]
  private var queues: [String: Task<Void, Never>] = [:]
  private var tails: [String: UUID] = [:]
  private var failures: [String: Notice] = [:]
  private var postingErrors: [String: String] = [:]
  private var authorizationError: String?
  private var authorizationProbe: (id: UUID, task: Task<String?, Never>)?
  var lastError: String? {
    authorizationError ?? deliveryError ?? postingErrors.sorted { $0.key < $1.key }.first?.value
      ?? (failures.isEmpty ? nil : "A notification is waiting to be retried.")
  }
  var isCurrent: (Notice) -> Bool = { _ in true }
  var respond: ((Int64, String, String, String) -> Void)?
  init(service: any NotificationService) { self.service = service; super.init() }
  var reconcile: ((Set<String>) -> Void)?
  var deliveryError: String?
  var canPresent: (String) -> Bool = { _ in true }
  func start() {
    service.registerCategories()
    Task {
      await requestAuthorization()
      if let reconcile { reconcile(await service.requestIDs()) }
    }
  }
  func requestAuthorization() async {
    let probe: (id: UUID, task: Task<String?, Never>)
    if let current = authorizationProbe { probe = current }
    else {
      let service = service
      let task = Task { @MainActor () -> String? in
        do {
          var status = await service.authorizationStatus()
          if status == .notDetermined { status = try await service.requestAuthorization() ? .authorized : .denied }
          return status == .denied ? "Notifications are disabled in System Settings." : nil
        } catch { return error.localizedDescription }
      }
      probe = (UUID(), task); authorizationProbe = probe
    }
    let result = await probe.task.value
    if authorizationProbe?.id == probe.id { authorizationError = result; authorizationProbe = nil }
  }
  private func append(_ id: String, _ action: @escaping @MainActor () async -> Void) {
    let previous = queues[id]
    let tail = UUID(); tails[id] = tail
    queues[id] = Task { [weak self] in
      await previous?.value; await action()
      if let self, self.tails[id] == tail {
        self.queues[id] = nil; self.tails[id] = nil; self.generations[id] = nil
      }
    }
  }
  func enqueue(_ notice: Notice) {
    let generation = UUID(); generations[notice.id] = generation; failures[notice.id] = nil; postingErrors[notice.id] = nil
    append(notice.id) { [weak self] in
      guard let self, self.generations[notice.id] == generation, self.isCurrent(notice) else { return }
      await self.requestAuthorization()
      guard self.generations[notice.id] == generation, self.isCurrent(notice) else { return }
      let body: String
      if let bodyForPost = notice.bodyForPost {
        guard let prepared = bodyForPost() else { return }
        body = prepared
      } else { body = notice.body }
      guard self.authorizationError == nil else { self.retainFailure(notice, error: nil); return }
      do {
        try await self.service.post(notice.request(body: body))
        notice.didPost?()
        if self.generations[notice.id] == generation && self.isCurrent(notice) { self.failures[notice.id] = nil; self.postingErrors[notice.id] = nil }
        else { self.service.remove(identifiers: [notice.id]) }
      } catch {
        if self.generations[notice.id] == generation && self.isCurrent(notice) { self.retainFailure(notice, error: error.localizedDescription) }
      }
    }
  }
  private func retainFailure(_ notice: Notice, error: String?) {
    failures[notice.id] = notice
    postingErrors[notice.id] = error
    if notice.removeObsoleteOnFailure { service.remove(identifiers: [notice.id]) }
  }
  func invalidate(_ id: String) {
    generations[id] = nil; failures[id] = nil; postingErrors[id] = nil
    append(id) { [weak self] in self?.service.remove(identifiers: [id]) }
  }
  func retry() async {
    await requestAuthorization()
    if let reconcile { reconcile(await service.requestIDs()) }
    let pending = Array(failures.values)
    for notice in pending {
      if isCurrent(notice) { enqueue(notice) }
      else { failures[notice.id] = nil; postingErrors[notice.id] = nil }
    }
    await drain()
  }
  func drain() async { for task in Array(queues.values) { await task.value } }
  func sendTestNotification() { enqueue(Notice(id: "test", pageID: nil, episode: "", title: "Tripwire test notification", body: "Notifications are working.", category: "")) }
  // A channel orders replacements even though every revision has a different system ID.
  private var queued: Set<String> = []
  func deliver(_ head: NoticeHead, current: @escaping @MainActor () throws -> NoticeHead?,
    prepare: @escaping @MainActor () throws -> Notice, accept: @escaping @MainActor () throws -> Void) {
    guard !head.accepted, queued.insert(head.id).inserted else { return }
    append(head.queue) { [weak self] in
      guard let self else { return }
      defer { self.queued.remove(head.id) }
      do {
        guard try current() == head else { return }
        await self.requestAuthorization()
        guard try current() == head else { return }
        guard self.authorizationError == nil else {
          self.postingErrors[head.id] = "A notification is waiting to be retried."
          return
        }
        let notice = try prepare()
        try await self.service.post(notice.request(body: notice.body))
        guard try current()?.id == head.id else {
          self.service.remove(identifiers: [head.id])
          return
        }
        try accept()
        self.postingErrors[head.id] = nil
      } catch {
        do {
          if try current() == head { self.postingErrors[head.id] = error.localizedDescription }
        } catch { self.deliveryError = error.localizedDescription }
      }
    }
  }
  func withdraw(_ id: String, queue: String) {
    postingErrors[id] = nil
    append(queue) { [weak self] in self?.service.remove(identifiers: [id]) }
  }
  func matched(_ id: String) { postingErrors[id] = nil }
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
    let id = notification.request.identifier
    return await MainActor.run { self.canPresent(id) ? [.banner, .sound, .list] : [] }
  }
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let info = response.notification.request.content.userInfo
    guard let pageID = info["pageID"] as? Int64 else { return }
    let episode = info["episode"] as? String ?? ""
    let id = response.notification.request.identifier, action = response.actionIdentifier
    await MainActor.run { self.respond?(pageID, episode, id, action) }
  }
}
