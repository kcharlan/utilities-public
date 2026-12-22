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
  model.activity.checkStage(.loading, page: page)
  #expect(line() == "Checking Synthetic, loading twice")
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

@MainActor @Test func browserFitsOuterFrameAcrossDisplays() {
  let preferred = NSRect(x: 0, y: 0, width: 900, height: 680)
  let small = NSRect(x: -640, y: 40, width: 640, height: 450)
  let large = NSRect(x: 100, y: -900, width: 1200, height: 800)
  let fit = BrowserWindowController.fitted
  #expect(fit(preferred, nil, true) == preferred)
  #expect(fit(preferred, small, true) == small)
  let centered = NSRect(x: 250, y: -840, width: 900, height: 680)
  #expect(fit(preferred, large, true) == centered)
  #expect(fit(centered, large, false) == centered)
  #expect(fit(centered, small, false) == small)
  #expect(fit(small, large, false) == NSRect(x: 100, y: -550, width: 640, height: 450))
  let stranded = NSRect(x: 1000, y: -960, width: 540, height: 500)
  #expect(fit(stranded, large, false) == NSRect(x: 760, y: -900, width: 540, height: 500))
}

@MainActor @Test(arguments: [false, true]) func browserTextDoesNotResizeWindow(preview: Bool) throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-browser-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let base = "https://example.invalid/"
  let initial = try #require(URL(string: base + String(repeating: "x", count: 4000)))
  let page = try store.addPage(name: "Synthetic", url: initial, mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let browser = BrowserWindowController(page: page, dataStore: .nonPersistent(), appearance: .system,
    load: { _, request in #expect(request.url == initial) }, closed: { _ in })
  defer { browser.closeWithoutCheck() }
  if preview { browser.enablePreview() }
  let window = browser.window
  let stack = try #require(window.contentView as? NSStackView)
  let rows = stack.arrangedSubviews.compactMap { $0 as? NSStackView }
  let buttons = rows.flatMap { $0.arrangedSubviews }.compactMap { $0 as? NSButton }
  let labels = rows.flatMap { $0.arrangedSubviews }.compactMap { $0 as? NSTextField }
  let address = try #require(labels.first)
  #expect(address.stringValue == initial.absoluteString)
  #expect(address.lineBreakMode == .byTruncatingMiddle)
  #expect(buttons.count == (preview ? 4 : 3))
  func check(_ expected: NSSize) {
    stack.layoutSubtreeIfNeeded()
    #expect(window.frame.size == expected)
    #expect(browser.webView.frame.width > 0 && browser.webView.frame.height > 0)
    for button in buttons {
      #expect(button.window === window && !button.isHiddenOrHasHiddenAncestor)
      #expect(button.frame.width >= button.intrinsicContentSize.width)
      #expect(button.frame.height > 0)
    }
    for label in labels {
      #expect(label.frame.width > 100)
      #expect(label.intrinsicContentSize.width == NSView.noIntrinsicMetric)
    }
  }
  let preferred = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 900, height: 650))
  check(preferred.size)
  let screen = NSScreen.main ?? NSScreen.screens.first
  browser.show(on: screen)
  let shown = BrowserWindowController.fitted(preferred, to: screen?.visibleFrame, center: true).size
  check(shown)
  let redirect = try #require(URL(string: base + String(repeating: "y", count: 15000)))
  browser.setAddress(redirect)
  #expect(address.stringValue == redirect.absoluteString)
  if preview {
    let status = try #require(labels.dropFirst().first)
    status.stringValue = String(repeating: "Synthetic preview error. ", count: 500)
    check(shown)
    #expect(status.frame.height > address.frame.height)
  }
  check(shown)
  window.setContentSize(NSSize(width: 550, height: 380))
  let resized = window.frame.size
  #expect(resized.width == 550)
  check(resized)
  browser.setAddress(URL(string: base))
  #expect(address.stringValue == base)
  check(resized)
}
