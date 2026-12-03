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
