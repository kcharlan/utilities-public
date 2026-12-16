import Foundation
import Testing
import TripwireCore
@testable import Tripwire

@MainActor @Test func confirmationKeepsDeletionTargetAfterBindingClears() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-delete-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
  #expect(PageDetailView(model: model, page: page, now: Date()).modeDescription == "Anything changes")
  #expect(PageDetailView(model: model, page: page, now: Date()).intervalDescription == "Default (every hour)")
  var textPage = page; textPage.mode = .textAppears; textPage.phrase = "synthetic phrase"; textPage.intervalSeconds = 120
  #expect(PageDetailView(model: model, page: textPage, now: Date()).modeDescription == "“synthetic phrase” appears")
  #expect(PageDetailView(model: model, page: textPage, now: Date()).intervalDescription == "Custom (every 2 minutes)")
  model.selection = page.id
  var presented: PageDeletion? = PageDeletion(page: page, model: model)
  let target = try #require(presented)
  presented = nil
  #expect(presented == nil)
  target.confirm()
  #expect(try store.page(page.id) == nil)
  #expect(model.selection == nil)
}

@MainActor @Test func staleRowsAndLegacyClippedRowsCannotIgnoreCurrentContent() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-detail-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 1000)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
    mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let model = try PagesModel(store: store, kick: {})
  func visit(_ text: String) throws {
    now.addTimeInterval(60)
    let load = LoadResult.loaded(.make(status: 200, finalURL: page.url.absoluteString,
      rawText: text, rawImages: []))
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
      first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
    page = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now))
  }
  try visit("Heading")
  try visit("Heading\nA\nA")
  try visit("Heading\nA\nA")
  let stale = page
  let row = try #require(stale.openChange?.difference.rows.first)
  try visit("Heading\nA\nA\nB")
  try visit("Heading\nA\nA\nB")
  #expect(stale.openChange?.id == page.openChange?.id && page.openChange?.revision == 1)
  model.ignore(row, on: stale)
  #expect(model.error != nil && model.pages.first == page)
  model.seen(stale)
  #expect(model.error != nil && model.pages.first == page)
  var legacy = Difference()
  legacy.addedLines = [String(repeating: "X", count: Capture.maxLineLength)]
  model.ignore(try #require(legacy.rows.first), on: page)
  #expect(model.error != nil)
  #expect(try store.noise(pageID: page.id).isEmpty)
  model.ignore(row, on: page)
  let edited = try #require(try store.page(page.id))
  #expect(edited.openChange?.revision == 2 && edited.openChange?.difference.addedLines == ["B"])
  model.seen(edited)
  model.ignore(try #require(edited.openChange?.difference.rows.first), on: edited)
  #expect(model.error != nil)
  #expect(try store.noise(pageID: page.id).map(\.value) == ["A"])
}
