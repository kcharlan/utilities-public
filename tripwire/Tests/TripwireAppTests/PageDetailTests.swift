import Foundation
import Testing
@testable import TripwireCore
@testable import Tripwire

@Test func scrollingLabelsDescribeTheSavedOption() {
  #expect(Scrolling.allCases.map(\.label) == ["Full page", "Stay at top", "Scroll to selected region"])
  #expect(Scrolling.selectedRegion.explanation.contains("first watched region"))
  #expect(Scrolling.stayAtTop.explanation.contains("initial position"))
}

@MainActor @Test func deliveryStatusDistinguishesProgressFromSuspensionAndVeto() {
  var rules = LineRuleState()
  var slot = DeliveryLearning(landing: "web://example.invalid", label: "Deliver to ", path: "Synthetic", accepted: nil)
  rules.delivery = slot
  #expect(DeliveryControls.status(rules).contains("Learning"))
  slot.activation = .splits
  slot.suspend("Synthetic pause")
  rules.delivery = slot
  #expect(DeliveryControls.status(rules).contains("two pairs"))
  #expect(DeliveryControls.status(rules).contains("Synthetic pause"))
  rules.stopDelivery()
  #expect(DeliveryControls.status(rules).contains("Stopped"))
}

@Test func similarLineUndoCountsOverlapFoundOnlyInAutomaticHistory() throws {
  let now = Date(timeIntervalSince1970: 1000)
  let url = try #require(URL(string: "https://example.invalid"))
  let key = "Synthetic Heading Alpha", other = "Different Heading Beta"
  var page = PageRecord.preview(name: "Synthetic", url: url, mode: .any, phrase: nil,
    interval: nil, options: .init(), at: now)
  let base = Capture.make(status: 200, finalURL: url.absoluteString, rawText: key, rawImages: [])
  page.baseline = base
  let existing = LineRule(id: UUID(), landing: base.locationKey, source: .card(key: other, id: 1, revision: 0),
    template: try #require(LineTemplate.words(other, range: 0...0)))
  page.lineRules.manual = [existing]
  let noise = [NoiseRecord(kind: .text, value: key, source: .user, addedAt: now),
               NoiseRecord(kind: .text, value: "Synthetic Heading Beta", source: .auto, addedAt: now)]
  let source = LineRuleSource.exact(key: key, source: .user, addedAt: now)
  let template = try #require(LineTemplate.words(key, range: 2...2))
  let preview = try LineRulePreview(page: page, noise: noise, source: source, template: template)
  #expect(preview.overlaps == [existing])
  let added = LineRule(id: UUID(), landing: base.locationKey, source: source, template: template)
  page.lineRules.manual.append(added)
  let message = SimilarLinesDraft.remaining(after: added, page: page, noise: noise)
  #expect(message.contains("Matching exact ignores remaining: 1."))
  #expect(message.contains("Other rules covering these examples: 1."))
}

@MainActor @Test func similarLinesPreviewRequiresACompleteSharedDestination() throws {
  let now = Date(timeIntervalSince1970: 1000)
  let url = try #require(URL(string: "https://example.invalid"))
  let key = "Synthetic Heading Alpha"
  var page = PageRecord.preview(name: "Synthetic", url: url, mode: .any, phrase: nil,
    interval: nil, options: .init(), at: now)
  func denied() -> Bool { LineRulePreview.unavailable(page, key: key) != nil }
  #expect(denied())
  for base in [
    Capture.make(status: 403, finalURL: url.absoluteString, rawText: key, rawImages: []),
    .make(status: 200, finalURL: url.absoluteString, rawText: key, rawImages: [], quality: .incomplete),
    .make(status: 200, finalURL: "invalid", rawText: key, rawImages: []),
    .make(status: 200, finalURL: url.absoluteString, rawText: "", rawImages: [])
  ] {
    page.baseline = base
    #expect(denied())
  }
  page.baseline = .make(status: 200, finalURL: url.absoluteString, rawText: key, rawImages: [])
  page.observedURL = url.absoluteString + "/different"
  #expect(denied())
  page.observedURL = url.absoluteString + "#anchor"
  #expect(!denied())
  page.mode = .textAppears
  #expect(denied())
  page.mode = .any
  for bad in ["", String(repeating: "X", count: Capture.maxLineLength), "Synthetic Heading countdown 01:23"] {
    #expect(LineRulePreview.unavailable(page, key: bad) != nil)
  }
}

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

@Test func regionalSuffixLabelsRequireDistinctIdentitiesInOneRegion() {
  let prefix = String(repeating: "X", count: Capture.maxLineLength)
  func capture(_ first: String, _ second: String) -> Capture {
    .joining([first, second].map {
      .make(status: 200, finalURL: "https://example.invalid", rawText: $0, rawImages: [])
    })
  }
  let base = capture(prefix + "A", "")
  for suffix in ["A", "B"] {
    let move = Comparison.difference(from: base, to: capture("", prefix + suffix), noise: .init())
    #expect(move.rows.map(\.label) == ["Region 2 · Added", "Region 1 · Removed"])
  }
  let edit = Comparison.difference(from: base, to: capture(prefix + "B\n" + prefix + "B", ""), noise: .init())
  #expect(edit.rows.map(\.label) == ["Region 1 · Changed beyond preview", "Region 1 · Added", "Region 1 · Removed"])
  var legacy = edit
  legacy.lineKeys = nil
  #expect(legacy.rows.first?.label == "Region 1 · Added")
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
    phrase: "", interval: nil, regions: .init(watch: "#row", frames: ["#outer", "#inner"], exclude: [".sponsor"]))
  let now = Date(timeIntervalSince1970: 10)
  let owner = UUID()
  let proof = RegionProof(owner: owner, generation: 1, draft: try draft.preview(at: now), saved: nil, store: store)
  let id = try draft.save(store: store, pageID: nil, owner: owner, generation: 1, proof: proof, at: now)
  let model = try PagesModel(store: store, kick: {})
  let view = PageDetailView(model: model, page: try #require(try store.page(id)), now: now)
  #expect(view.regionDescription == "Selected regions · 1 watched, 1 ignored\n#outer → #inner → #row\nExclude everywhere .sponsor")
}
