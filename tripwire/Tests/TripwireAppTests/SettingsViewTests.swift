import Foundation
import Testing
import TripwireCore
@testable import Tripwire

@MainActor @Test func settingsSaveReschedulesDefaultsAndPersistsAtomically() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-settings-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: now.addingTimeInterval(900))
  var kicks = 0
  let model = try PagesModel(store: store, kick: { kicks += 1 }, openURL: { _ in }, now: { now })
  model.saveSettings(interval: 120, threshold: 5, appearance: .dark)
  #expect(try store.value(.defaultIntervalSeconds) == 120)
  #expect(try store.value(.failuresBeforeAlert) == 5)
  #expect(try store.value(.appearance) == .dark)
  #expect(try store.page(page.id)?.nextCheckAt == now.addingTimeInterval(120))
  #expect(kicks == 1)
  #expect(parseInterval("0", .minutes) == nil)
  #expect(parseInterval("366", .days) == nil)
  #expect(parseInterval("365", .days) == 31_536_000)
}

@MainActor @Test func clearFailureSurvivesDismissalAndResetsClearingState() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-settings-clear-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
  var finish: CheckedContinuation<Void, Never>?
  model.clearSignIn = { await withCheckedContinuation { finish = $0 }; throw StoreError.notInitialized }
  let clear = Task { await model.clearSignInData() }
  for _ in 0..<1000 where finish == nil { await Task.yield() }
  #expect(model.clearing)
  model.showSettings = false
  finish?.resume()
  await clear.value
  #expect(!model.clearing)
  #expect(model.error == "The Tripwire database hasn't been created yet.")
}
