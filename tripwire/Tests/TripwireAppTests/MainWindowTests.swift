import AppKit
import Foundation
import Testing
import TripwireCore
import WebKit

@testable import Tripwire

@MainActor @Test func consoleReusesWindowAndUpdatesAppearance() throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-window-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
  var presentations = 0
  let controller = MainWindowController(model: model, present: { _ in presentations += 1 })
  controller.show()
  let first = try #require(controller.window)
  #expect(first.contentLayoutRect.size == NSSize(width: 1060, height: 700))
  #expect(first.contentMinSize == NSSize(width: 820, height: 560))
  controller.showSettings()
  #expect(controller.window === first)
  #expect(presentations == 2)
  #expect(model.showSettings)
  controller.updateAppearance(.dark)
  #expect(first.appearance?.name == .darkAqua)
  controller.updateAppearance(.system)
  #expect(first.appearance == nil)
  first.close()
}

@MainActor @Test func statusLineReportsSchedulerAndCheckState() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-overview-state-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in }, now: { now })
  func line() -> String { CheckStatusLine(model: model, now: now).text }
  model.nextWake = nil
  #expect(line() == "Nothing scheduled")
  model.nextWake = now
  #expect(line() == "Check due")
  model.nextWake = now.addingTimeInterval(600)
  #expect(line() == "Next check in 10 minutes")
  model.activity.checkStage(.firstLoad, page: page)
  #expect(line() == "Checking Synthetic, first load of 2")
  model.activity.checkEnded(page: page)
  #expect(line() == "Next check \(ActivityCopy.relative(now.addingTimeInterval(600), now: now))")
  model.pause(page)
  #expect(line() == "Nothing scheduled")
  model.checksPaused = true
  #expect(line() == ActivityCopy.pausedLine)
}

@MainActor @Test func browserUsesInjectedStoreAndCloseRequestsOnlyOnce() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-browser-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let dataStore = WKWebsiteDataStore.nonPersistent()
  var requested: [Int64] = []
  var loaded: URL?
  let browser = BrowserWindowController(page: page, dataStore: dataStore, appearance: .dark, load: { _, request in loaded = request.url }, closed: { requested.append($0.page.id) })
  #expect(loaded == page.url)
  #expect(browser.webView.configuration.websiteDataStore === dataStore)
  #expect(browser.window.appearance?.name == .darkAqua)
  browser.window.contentView?.layoutSubtreeIfNeeded()
  #expect(browser.webView.frame.height > 400)
  browser.windowWillClose(Notification(name: NSWindow.willCloseNotification))
  #expect(requested == [page.id])
  let clearingBrowser = BrowserWindowController(page: page, dataStore: dataStore, appearance: .system, load: { _, _ in }, closed: { requested.append($0.page.id) })
  clearingBrowser.closeWithoutCheck()
  #expect(requested == [page.id])
}
