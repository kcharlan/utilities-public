import Foundation
import Testing
import TripwireCore
@testable import Tripwire

@MainActor @Test func badgeIncludesPausedOpenChangesAtInitialLoad() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-badge-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(timeIntervalSince1970: 1000)
  var page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let old = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "old", rawImages: [])
  let new = Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: "new", rawImages: [])
  for (capture, at) in [(old, now), (new, now), (new, now.addingTimeInterval(61))] {
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(capture), second: .loaded(capture), beganAt: at, failuresBeforeAlert: 3)
    page = try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: at))
  }
  let failure = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
    first: .failed(.timeout), second: nil, beganAt: now.addingTimeInterval(120), failuresBeforeAlert: 1)
  page = try #require(try store.apply(failure, to: page.id, expectedRevision: page.revision, at: now.addingTimeInterval(120)))
  #expect(try store.noticeHeads().count == 2)
  try store.setPaused(true, pageID: page.id, at: now)
  var labels: [String?] = []
  let model = try PagesModel(store: store, kick: {}, setBadge: { labels.append($0) })
  #expect(model.openChangeCount == 1)
  #expect(labels.last! == "1")
  model.seen(page)
  #expect(try store.noticeHeads().map(\.kind) == [.failure])
  #expect(model.openChangeCount == 0)
  #expect(labels.last! == nil)
}
