import AppKit
import Foundation
import Testing
import TripwireCore
import UserNotifications
@testable import Tripwire

@MainActor private struct CompositionLoader: PageLoading {
  func load(_ url: URL) async -> LoadResult { .failed(.timeout) }
}
@MainActor private final class CompositionNotifications: NotificationService {
  var categories = 0
  var events: [String] = []
  func install(delegate: any UNUserNotificationCenterDelegate) { events.append("delegate") }
  func authorizationStatus() async -> UNAuthorizationStatus { events.append("authorization"); return .authorized }
  func requestAuthorization() async throws -> Bool { true }
  func post(_ request: UNNotificationRequest) async throws {}
  func remove(identifiers: [String]) {}
  func registerCategories() { categories += 1; events.append("categories") }
}
@MainActor @Test func appCompositionConnectsInjectedNotificationAndBadgeServices() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-composition-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let service = CompositionNotifications()
  var badges: [String?] = []
  let delegate = AppDelegate(paths: TripwirePaths(home: home), makeLoader: { CompositionLoader() }, setBadge: { badges.append($0) }, notificationService: service, eventSources: [], beginActivity: { NSObject() }, endActivity: { _ in }, quit: {}, reportFailure: { _ in Issue.record("Unexpected failure") })
  delegate.applicationDidFinishLaunching(Notification(name: .init("synthetic")))
  defer { delegate.applicationWillTerminate(Notification(name: .init("synthetic"))) }
  #expect(service.categories == 1)
  for _ in 0..<1000 where service.events.count < 3 { await Task.yield() }
  #expect(service.events == ["delegate", "categories", "authorization"])
  #expect(delegate.model?.notifier != nil)
  #expect(delegate.notificationEffects != nil)
  #expect(badges.last! == nil)
}

@MainActor private final class CompositionLogin: LoginService {
  var status: LoginStatus = .notRegistered
  func register() throws {}
  func unregister() throws {}
  func openSettings() {}
}
@MainActor @Test func appAndConsoleActivationRefreshLoginStatus() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-activation-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let service = CompositionLogin()
  let item = LoginItem(service: service)
  let delegate = AppDelegate(paths: TripwirePaths(home: home), makeLoader: { CompositionLoader() }, login: item, eventSources: [], beginActivity: { NSObject() }, endActivity: { _ in }, quit: {}, reportFailure: { _ in Issue.record("Unexpected failure") })
  let event = Notification(name: .init("synthetic"))
  delegate.applicationDidFinishLaunching(event)
  defer { delegate.applicationWillTerminate(event) }
  service.status = .requiresApproval
  delegate.applicationDidBecomeActive(event)
  #expect(item.requiresApproval)
  service.status = .notRegistered
  delegate.console?.windowDidBecomeKey(event)
  #expect(!item.enabled)
}
