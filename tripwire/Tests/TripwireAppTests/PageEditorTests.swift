import Foundation
import SQLite3
import Testing
import TripwireCore
@testable import Tripwire

@MainActor @Test func pageDraftValidatesAndWritesTrimmedValues() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-editor-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var draft = PageDraft(name: " ", address: "https://example.invalid", mode: .any, phrase: "", interval: nil)
  #expect(throws: PageDraftError.name) { try draft.save(store: store, pageID: nil, at: Date()) }
  draft.name = " Synthetic "
  draft.address = "https://synthetic-user:synthetic-password@example.invalid"
  #expect(throws: PageDraftError.address) { try draft.save(store: store, pageID: nil, at: Date()) }
  draft.address = "https://example.invalid"
  draft.mode = .textAppears
  #expect(throws: PageDraftError.phrase) { try draft.save(store: store, pageID: nil, at: Date()) }
  draft.phrase = " sample "
  draft.interval = 30
  #expect(throws: PageDraftError.interval) { try draft.save(store: store, pageID: nil, at: Date()) }
  draft.interval = 120
  let id = try draft.save(store: store, pageID: nil, at: Date())
  let saved = try #require(try store.page(id))
  #expect(saved.name == "Synthetic")
  #expect(saved.phrase == "sample")
  #expect(saved.intervalSeconds == 120)
  try store.setDeliveryLearning(false, pageID: id, expectedRevision: saved.revision, at: Date())
  draft.name = "Renamed"
  _ = try draft.save(store: store, pageID: id, at: Date())
  #expect(try store.page(id)?.lineRules.deliveryStopped == true)
  draft.mode = .any
  _ = try draft.save(store: store, pageID: id, at: Date())
  #expect(try store.page(id)?.lineRules.deliveryStopped == nil)
  #expect(!PageDraftError.phrase.isRelevant(mode: .any, custom: true))
  #expect(PageDraftError.phrase.isRelevant(mode: .textAppears, custom: true))
  #expect(!PageDraftError.interval.isRelevant(mode: .any, custom: false))
  #expect(PageDraftError.interval.isRelevant(mode: .any, custom: true))
  #expect(PageDraftError.address.isRelevant(mode: .any, custom: false))
}

@MainActor @Test func committedAddSucceedsWhenRefreshFails() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-add-refresh-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let paths = TripwirePaths(home: home)
  let store = try Store.open(paths.database, mode: .readWrite)
  let old = try store.addPage(name: "Existing synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
  var handle: OpaquePointer?
  #expect(sqlite3_open(paths.database.path, &handle) == SQLITE_OK)
  defer { sqlite3_close(handle) }
  #expect(sqlite3_exec(handle, "INSERT INTO baselines(page_id,captured_at,capture) VALUES(\(old.id),0,'invalid synthetic JSON')", nil, nil, nil) == SQLITE_OK)
  let draft = PageDraft(name: "New synthetic", address: "https://example.invalid/new", mode: .any, phrase: "", interval: nil)
  #expect(PageEditorView(model: model, page: nil).commit(draft))
  #expect(model.error != nil)
  #expect(model.pages.map(\.id) == [old.id])
  let added = try #require(model.selection)
  #expect(try store.page(added)?.name == "New synthetic")
}

@MainActor @Test func advancedOptionsPersistAndResetOnlyPolicyChanges() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-policy-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let db = TripwirePaths(home: home).database
  let store = try Store.open(db, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  var draft = PageDraft(name: "Synthetic", address: "https://example.invalid/?v=1", mode: .any,
    phrase: "", interval: nil, ignoredNames: "v, ,V", retainedNames: " id, id ", requiredText: " Label ")
  #expect(throws: PageDraftError.queryNames) { try draft.validate() }
  draft.ignoredNames = " v, V "
  let id = try draft.save(store: store, pageID: nil, at: now)
  let saved = try #require(try Store.open(db, mode: .readWriteExisting).page(id))
  #expect(saved.options.requiredText == "Label")
  #expect(saved.url.absoluteString == draft.address)
  #expect(saved.options.ignoredPageQueryNames == ["v", "V"])
  #expect(saved.options.retainedImageQueryNames == ["id"])
  let load = LoadResult.loaded(.make(status: 200, finalURL: draft.address, rawText: "Label", rawImages: []))
  let decision = CheckEvaluator.evaluate(saved.snapshot(noise: Noise(), userNoise: Noise()),
    first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
  _ = try store.apply(decision, to: id, expectedRevision: saved.revision, at: now)
  draft.interval = 120
  draft.name = "Renamed"
  _ = try draft.save(store: store, pageID: id, at: now)
  #expect(try store.page(id)?.baseline != nil)
  try store.setPaused(true, pageID: id, at: now)
  draft.requiredText = "New label"
  _ = try draft.save(store: store, pageID: id, at: now)
  let reset = try #require(try store.page(id))
  #expect(reset.baseline == nil && reset.nextCheckAt == nil && reset.paused)
  #expect(reset.options.requiredText == "New label")
  try store.sessionBoundary(at: now)
  let paused = try #require(try store.page(id))
  #expect(paused.nextCheckAt == nil && paused.revision == reset.revision + 1)
}

@Test func regionRulesSurviveOptionDecoding() throws {
  let data = Data(##"{"regions":{"watch":"#row","frames":["iframe"],"exclude":[".slot"]}}"##.utf8)
  #expect(try JSONDecoder().decode(WatchOptions.self, from: data) != WatchOptions())
  #expect(try JSONDecoder().decode(WatchOptions.self, from: Data("{}".utf8)) == WatchOptions())
}

@MainActor @Test func previewValidatesCSSWithoutSavingDraft() async throws {
  var draft = PageDraft(name: "Synthetic", address: "https://example.invalid", mode: .any, phrase: "",
    interval: nil, watch: #"[data-label="quoted ' row"]"#, frames: "iframe\n #inner ", exclusions: ".slot\n.slot p")
  #expect(try await draft.selectorError() == nil)
  let record = try draft.preview(at: Date(timeIntervalSince1970: 10))
  #expect(record.id == -1 && record.options.regions.frames == ["iframe", "#inner"])
  #expect(record.options.regions.exclude == [".slot", ".slot p"])
  draft.exclusions = "body"
  #expect(try await draft.selectorError() != nil)
  draft.exclusions = ".slot"
  draft.watch = "]; throw new Error('invalid')"
  #expect(try await draft.selectorError() != nil)
}
