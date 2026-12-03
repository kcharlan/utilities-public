import Foundation
import Testing
import TripwireCore

@testable import Tripwire

@MainActor private final class FakeLoginService: LoginService {
  var status: LoginStatus = .notRegistered
  var fail = false
  var opens = 0
  func register() throws { if fail { throw LoginFailure.failed }; status = .enabled }
  func unregister() throws { if fail { throw LoginFailure.failed }; status = .notRegistered }
  func openSettings() { opens += 1 }
}
private enum LoginFailure: Error { case failed }

@MainActor @Test func loginTracksServiceStatusAndFailures() {
  let service = FakeLoginService()
  let item = LoginItem(service: service)
  #expect(!item.enabled)
  item.setEnabled(true)
  #expect(item.enabled && service.status == .enabled && item.error == nil)
  service.status = .requiresApproval; item.refresh()
  #expect(item.enabled && item.requiresApproval)
  item.openSettings(); #expect(service.opens == 1)
  service.fail = true; item.setEnabled(false)
  #expect(item.enabled && item.error != nil)
  service.fail = false; item.setEnabled(false)
  #expect(!item.enabled && item.error == nil)
}

@MainActor @Test func settingsUsesInjectedLoginService() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-login-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let service = FakeLoginService()
  let model = try PagesModel(store: store, kick: {}, login: LoginItem(service: service))
  let settings = SettingsView(model: model)
  settings.setLoginEnabled(true)
  #expect(service.status == .enabled)
}
