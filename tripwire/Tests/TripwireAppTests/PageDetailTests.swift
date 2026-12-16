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

@MainActor @Test func suffixOnlyCardsUseDistinctIgnoreKeys() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-suffix-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var now = Date(timeIntervalSince1970: 1000)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
    mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let model = try PagesModel(store: store, kick: {})
  let preview = String(repeating: "X", count: Capture.maxLineLength)
  func visit(_ suffix: String, reason: String? = nil) throws {
    now.addTimeInterval(61)
    let load = LoadResult.loaded(.make(status: 200, finalURL: page.url.absoluteString,
      documents: [preview + suffix], rawImages: [], policy: .init(), reason: reason))
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
      first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
    page = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now))
  }
  try visit("A")
  try visit("B")
  try visit("C")
  #expect(page.openChange == nil)
  try visit("C")
  let stale = page
  let oldRow = try #require(page.openChange?.difference.rows.first)
  #expect(oldRow.label == "Changed beyond preview" && oldRow.value == preview)
  try visit("D")
  try visit("D")
  let current = try #require(page.openChange)
  let row = try #require(current.difference.rows.first)
  #expect(row.key != oldRow.key && row.value == oldRow.value)
  model.ignore(oldRow, on: stale)
  #expect(model.error != nil && model.pages.first == page)
  #expect(throws: StoreError.self) {
    try store.ignore(value: oldRow.key!, kind: .text, pageID: page.id,
      changeID: current.id, revision: current.revision, at: now)
  }
  #expect(try store.noise(pageID: page.id).isEmpty)
  model.ignore(row, on: page)
  page = try #require(try store.page(page.id))
  #expect(try store.noise(pageID: page.id).map(\.value) == [row.key!])
  #expect(page.openChange?.difference.rows.map(\.key) == [current.difference.rows.last?.key])
  try visit("D", reason: "image did not load")
  #expect(Copy.failureDetail(for: page)?.contains("image did not load") == true)
  #expect(PageDetailView(model: model, page: page, now: now).coverage?.contains("Incomplete") == true)
}

@MainActor @Test func detailShowsFramePathAndExclusions() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-region-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let draft = PageDraft(name: "Synthetic", address: "https://example.invalid", mode: .any,
    phrase: "", interval: nil, watch: "#row", frames: "#outer\n#inner", exclusions: ".sponsor")
  let now = Date(timeIntervalSince1970: 10)
  let id = try draft.save(store: store, pageID: nil, at: now)
  let model = try PagesModel(store: store, kick: {})
  let view = PageDetailView(model: model, page: try #require(try store.page(id)), now: now)
  #expect(view.regionDescription == "#outer → #inner → #row\nExclude .sponsor")
}
