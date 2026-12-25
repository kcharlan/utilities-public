import Foundation
import UserNotifications

struct Notice: Sendable {
  let id: String
  let category: EventType
  var count = 1

  // Adapted from Telltale's NativeNotificationPoster. A refusal consumes the durable claim.
  func submit() {
    guard Bundle.main.bundleIdentifier == "local.diskwear.app" else { return }
    let content = UNMutableNotificationContent()
    content.title = "Disk Wear"
    content.body =
      category == .gap
      ? "\(count.groupedNumber) missed collection slots."
      : "New \(category.rawValue) event. Open Disk Wear for details."
    content.sound = .default
    let done = DispatchSemaphore(value: 0)
    UNUserNotificationCenter.current().add(
      UNNotificationRequest(identifier: id, content: content, trigger: nil)
    ) { _ in done.signal() }
    _ = done.wait(timeout: .now() + 3)
  }
}

extension Collector {
  public func requestNotifications() async {
    guard access.root == Access.live.root, Bundle.main.bundleIdentifier == "local.diskwear.app"
    else { return }
    let center = UNUserNotificationCenter.current()
    if await center.notificationSettings().authorizationStatus == .notDetermined {
      _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }
  }
}

extension Store {
  func claim(_ id: String, _ category: EventType, _ policy: MaintenanceSettings) throws -> Notice? {
    guard policy["notifications." + category.rawValue] == "true",
      try scalar("SELECT id FROM events WHERE id=? AND disposition IS NULL", [id]) != nil
    else { return nil }
    try execute("UPDATE events SET disposition='claimed' WHERE id=?", [id])
    return Notice(id: id, category: category)
  }

  func liveNotices(_ result: CaptureResult, previous: Decision?, policy: MaintenanceSettings) throws
    -> [Notice]
  {
    let inserted = try refreshEvents(policy: policy)
    switch result {
    case .pending(let decision):
      guard decision.event != previous?.event, let type = EventType(rawValue: decision.cause),
        let notice = try claim(decision.event, type, policy)
      else { return [] }
      return [notice]
    case .recorded:
      let reading = try scalar("SELECT max(id) FROM readings")
      return try inserted.compactMap { event in
        guard event.liveChange, event.source == reading,
          let physical = try scalar(
            "SELECT id FROM events WHERE id GLOB ? AND supersededBy IS NULL", [event.id + "/*"])
        else { return nil }
        if event.category == .anomaly,
          try scalar(
            "SELECT id FROM events WHERE id GLOB ? AND id<>? LIMIT 1", [event.id + "/*", physical])
            != nil
        {
          return nil
        }
        return try claim(physical, event.category, policy)
      }
    }
  }
}
