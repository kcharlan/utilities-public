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
