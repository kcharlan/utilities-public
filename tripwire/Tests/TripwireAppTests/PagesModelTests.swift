import Foundation
import AppKit
import SwiftUI
import Testing
import TripwireCore
@testable import Tripwire

@MainActor @Test func modelLoadsSavedPagesAndClearsDeletedSelection() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-model-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  var kicks = 0
  let model = try PagesModel(store: store, kick: { kicks += 1 }, openURL: { _ in })
  #expect(model.pages.map(\.id) == [page.id])
  #expect(model.nextWake == page.nextCheckAt)
  model.selection = page.id
  model.delete(page.id)
  #expect(model.selection == nil)
  #expect(model.pages.isEmpty)
  #expect(kicks == 1)
}

@MainActor @Test(arguments: [true, false])
func overviewRetainsIndependentFailureForChangeAndPausedRows(dismiss: Bool) throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-overview-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let base = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "before", rawImages: [])
  let after = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "after", rawImages: [])
  let baseline = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(base), second: .loaded(base), beganAt: Date(), failuresBeforeAlert: 3)
  _ = try store.apply(baseline, to: page.id, expectedRevision: page.revision, at: Date())
  page = try #require(try store.page(page.id))
  let changed = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(after), second: .loaded(after), beganAt: Date(), failuresBeforeAlert: 3)
  _ = try store.apply(changed, to: page.id, expectedRevision: page.revision, at: Date())
  page = try #require(try store.page(page.id))
  let confirmed = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(after), second: .loaded(after), beganAt: Date().addingTimeInterval(61), failuresBeforeAlert: 3)
  _ = try store.apply(confirmed, to: page.id, expectedRevision: page.revision, at: Date().addingTimeInterval(61))
  page = try #require(try store.page(page.id))
  let failed = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .failed(.timeout), second: nil, beganAt: Date(), failuresBeforeAlert: 3)
  _ = try store.apply(failed, to: page.id, expectedRevision: page.revision, at: Date())
  page = try #require(try store.page(page.id))
  let presentation = PagePresentation(page)
  #expect(presentation.hasSecondaryFailure)
  #expect(presentation.accessibilityLabel.contains("timed out"))
  #expect(presentation.overviewKind == .change)
  var badge: String?
  var kicks = 0
  let model = try PagesModel(store: store, kick: { kicks += 1 }, openURL: { _ in }, setBadge: { badge = $0 })
  #expect(badge == "1")
  #expect(OverviewView(model: model, now: Date()).changePages.map(\.id) == [page.id])
  #expect(OverviewView(model: model, now: Date()).warningPages.isEmpty)
  var refused = page; refused.id = 2; refused.openChange = nil; refused.consecutiveFailures = 0
  refused.baseline = Capture.make(status: 403, finalURL: page.url.absoluteString, rawText: "", rawImages: [])
  var starting = page; starting.id = 3; starting.openChange = nil; starting.consecutiveFailures = 0; starting.baseline = nil
  var paused = page; paused.id = 4; paused.paused = true
  model.pages = [paused, starting, refused, page]
  #expect(WireStripView(model: model).ordered.map(\.id) == [4, 3, 2, page.id])
  #expect(SidebarView(model: model).rows.map(\.id) == [4, 3, 2, page.id])
  try expectIndependentMarks(model: model, page: page)
  PageDetailView(model: model, page: page, now: Date()).acknowledge()
  #expect(try store.page(page.id)?.failureAcknowledged == true)
  try store.setPaused(true, pageID: page.id, at: Date())
  page = try #require(try store.page(page.id))
  #expect(PagePresentation(page).overviewKind == .change)
  if dismiss {
    let previous = kicks
    model.dismissFalseAlert(page)
    #expect(model.error == nil && kicks == previous + 1)
    #expect(model.pages.first?.baseline == page.baseline)
    model.dismissFalseAlert(page)
    #expect(model.error != nil && model.selection == page.id && kicks == previous + 1)
  } else {
    PageDetailView(model: model, page: page, now: Date()).seen()
  }
  #expect(model.openChangeCount == 0 && badge == nil)
  #expect(model.pages.first?.openChange == nil)
  page = try #require(try store.page(page.id))
  #expect(page.openChange == nil)
  try model.reload()
  #expect(PagePresentation(page).overviewKind == .quiet)
  #expect(PagePresentation(page).hasSecondaryFailure)
  #expect(PagePresentation(page).accessibilityLabel.contains("timed out"))
  #expect(SidebarView(model: model).accessibilityLabel(for: page).contains("timed out"))
  #expect(WireStripView(model: model).accessibilityLabel(for: page).contains("timed out"))
  #expect(OverviewView(model: model, now: Date()).quietPages.map(\.id) == [page.id])
  try expectIndependentMarks(model: model, page: page)
  try expectQuietRowFailureMark(model: model, page: page)
}

@MainActor @Test func sidebarKeepsStoredOrderAcrossDifferentStatuses() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-sidebar-status-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  func add(_ name: String) throws -> PageRecord {
    try store.addPage(name: name, url: #require(URL(string: "https://example.invalid/\(name)")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  }
  var changed = try add("alpha")
  let paused = try add("beta")
  var watching = try add("gamma")
  let old = Capture.make(status: 200, finalURL: changed.url.absoluteString, rawText: "old", rawImages: [])
  let new = Capture.make(status: 200, finalURL: changed.url.absoluteString, rawText: "new", rawImages: [])
  func apply(_ page: PageRecord, _ capture: Capture, _ at: Date) throws -> PageRecord {
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(capture), second: .loaded(capture), beganAt: at, failuresBeforeAlert: 3)
    return try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: at))
  }
  let now = Date()
  changed = try apply(changed, old, now)
  changed = try apply(changed, new, now.addingTimeInterval(1))
  changed = try apply(changed, new, now.addingTimeInterval(62))
  watching = try apply(watching, old, now)
  try store.setPaused(true, pageID: paused.id, at: now)
  try store.movePage(pageID: watching.id, toIndex: 0)
  let model = try PagesModel(store: store, kick: {})
  #expect(model.pages.map(\.status) == [.watching, .changed, .paused])
  #expect(SidebarView(model: model).rows.map(\.id) == [watching.id, changed.id, paused.id])
}

@MainActor private func expectQuietRowFailureMark(model: PagesModel, page: PageRecord) throws {
  func amberPixels(_ page: PageRecord) throws -> Int {
    let hosting = NSHostingView(rootView: QuietPageRow(model: model, page: page, relativeTime: "never", now: Date()).background(Color.white))
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 800, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = hosting
    hosting.frame = NSRect(x: 0, y: 0, width: 800, height: 60)
    hosting.layoutSubtreeIfNeeded(); window.displayIfNeeded(); hosting.display()
    let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    var count = 0
    for y in 0..<bitmap.pixelsHigh {
      for x in 0..<min(bitmap.pixelsWide, 80) {
        if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.redComponent > 0.55, c.greenComponent > 0.2, c.greenComponent < 0.65, c.blueComponent < 0.2 { count += 1 }
      }
    }
    window.contentView = nil
    return count
  }
  var clear = page
  clear.consecutiveFailures = 0; clear.failureKind = nil; clear.failureDetail = nil
  #expect(try amberPixels(page) > 0)
  #expect(try amberPixels(clear) == 0)
}

@MainActor private func expectIndependentMarks(model: PagesModel, page: PageRecord) throws {
  _ = NSApplication.shared
  func render(_ root: AnyView, size: NSSize) throws -> Data {
    let hosting = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    hosting.frame = NSRect(origin: .zero, size: size)
    hosting.layoutSubtreeIfNeeded()
    window.displayIfNeeded(); hosting.display()
    let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    window.contentView = nil
    return data
  }
  model.pages = [page]
  let sidebarWithFailure = try render(AnyView(SidebarView(model: model)), size: NSSize(width: 210, height: 300))
  let wireWithFailure = try render(AnyView(WireStripView(model: model).background(Theme.paper)), size: NSSize(width: 500, height: 90))
  let overviewWithFailure = try render(AnyView(OverviewView(model: model, now: Date()).background(Theme.paper)), size: NSSize(width: 800, height: 600))
  #expect(Copy.failureDetail(for: page)?.contains("timed out") == true)
  #expect(PagePresentation(page).accessibilityLabel.contains("timed out"))
  var anotherFailure = page
  anotherFailure.consecutiveFailures += 1
  model.pages = [anotherFailure]
  let overviewWithDifferentReason = try render(AnyView(OverviewView(model: model, now: Date()).background(Theme.paper)), size: NSSize(width: 800, height: 600))
  #expect(overviewWithFailure != overviewWithDifferentReason)
  var clear = page
  clear.consecutiveFailures = 0; clear.failureKind = nil; clear.failureDetail = nil
  model.pages = [clear]
  let sidebarWithoutFailure = try render(AnyView(SidebarView(model: model)), size: NSSize(width: 210, height: 300))
  let wireWithoutFailure = try render(AnyView(WireStripView(model: model).background(Theme.paper)), size: NSSize(width: 500, height: 90))
  let overviewWithoutFailure = try render(AnyView(OverviewView(model: model, now: Date()).background(Theme.paper)), size: NSSize(width: 800, height: 600))
  #expect(sidebarWithFailure != sidebarWithoutFailure)
  #expect(wireWithFailure != wireWithoutFailure)
  #expect(overviewWithFailure != overviewWithoutFailure)
}

@MainActor @Test func regionRequestResolvesOnceEvenWithLateCompletion() {
  let draft = PageDraft(name: "Synthetic", address: "https://fixture.invalid", mode: .any, phrase: "", interval: nil)
  var returned = 0
  var closed = 0
  let pending = RegionRequest(draft: draft, owner: UUID(), original: nil) { edit, _ in
    #expect(edit == nil)
    returned += 1
  }
  pending.close = { closed += 1 }
  pending.cancel()
  pending.finish(.init(rules: .init(watch: "main"), proof: nil))
  pending.cancel()
  #expect(returned == 1 && closed == 1 && !pending.active)
}
