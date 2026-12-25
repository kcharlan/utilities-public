import AppKit
import Foundation
import Testing
import TripwireCore

@testable import Tripwire

@MainActor @Test func linkRepairReleasesOnlyObscurationForActiveChanges() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-link-repair-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
  let now = Date(), until = now.addingTimeInterval(300)
  let url = try #require(URL(string: "https://fixture.invalid"))
  func options(_ scope: String, dormant: Bool = false) throws -> WatchOptions {
    let rule = try JSONDecoder().decode(LinkRule.self, from: Data("""
      {"version":1,"scope":["\(scope)"],"rows":"article","role":"first","origin":"https://fixture.invalid",
       "path":[""],"index":0,"kind":"digits","ignoreQuery":false}
      """.utf8))
    return try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: dormant ? ["example"] : [],
      requiredText: nil, regions: dormant ? .init(watch: "#inactive") : .init(), linkRule: rule))
  }
  for reason in [CheckDeferral.internalError, .obscured] {
    let page = try store.addPage(name: "Synthetic", url: url, mode: .newLinks, phrase: nil,
      intervalSeconds: nil, options: options("main"), at: now)
    try model.reload()
    model.activity.backoff.deferCheck(page.id, reason: reason, until: until)
    func edit(_ changed: WatchOptions, confirm: Bool = false) -> Bool {
      model.perform(pageIDs: [page.id]) {
        try store.updatePage(pageID: page.id, name: "Renamed", url: url, mode: .newLinks, phrase: nil,
          intervalSeconds: 120, options: changed, confirmLinkReset: confirm, at: now)
      }
    }
    #expect(edit(page.options))
    #expect(try edit(options("main", dormant: true)))
    #expect(try !edit(options("body")))
    #expect(try store.page(page.id)?.revision == page.revision)
    #expect(model.activity.backoff.delay(for: page.id, at: now)?.reason == reason)
    #expect(try edit(options("body"), confirm: true))
    #expect(model.activity.backoff.delay(for: page.id, at: now)?.reason == (reason == .obscured ? nil : reason))
  }
}

@MainActor private final class VisibilityLoader: PageLoading {
  var calls: [URL: Int] = [:]
  var hidden = true
  func load(_ url: URL, policy: CapturePolicy) async -> LoadResult {
    calls[url, default: 0] += 1
    if hidden { return .obscured }
    return .loaded(.make(status: 200, finalURL: url.absoluteString, rawText: "Synthetic", rawImages: []))
  }
}

@MainActor @Test func scopeChangesOnlyClearVisibilityBackoffAfterCommit() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-scope-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(), until = now.addingTimeInterval(300)
  let url = try #require(URL(string: "https://fixture.invalid"))
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
  let backoff = model.activity.backoff
  for mode in Scrolling.allCases {
    for reason in [CheckDeferral.internalError, .obscured] {
      let rules = RegionRules(watch: "main")
      let initial = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
        requiredText: nil, regions: rules))
      let updated = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
        requiredText: nil, regions: mode == .fullPage ? .init(watch: "article") : rules, scrolling: mode))
      let page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil,
        intervalSeconds: nil, options: initial, at: now)
      try model.reload()
      backoff.deferCheck(page.id, reason: reason, until: until)
      let delay = CheckBackoff.Delay(reason: reason, until: until)
      #expect(!model.perform(pageIDs: [page.id]) { throw RegionValidationError.stale })
      #expect(backoff.delay(for: page.id, at: now) == delay)
      for options in [initial, updated] {
        #expect(model.perform(pageIDs: [page.id]) {
          try store.updatePage(pageID: page.id, name: page.name, url: url, mode: .any,
            phrase: nil, intervalSeconds: nil, options: options, at: now)
        })
        let released = options == updated && reason == .obscured
        #expect(backoff.delay(for: page.id, at: now) == (released ? nil : delay))
      }
    }
  }
}

@MainActor @Test func hiddenCaptureExpiresOnceAndIgnoresObsoleteResults() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-expiry-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let start = Date(timeIntervalSince1970: 1000)
  var now = start
  let url = try #require(URL(string: "https://example.invalid/synthetic"))
  let page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil,
                               intervalSeconds: nil, at: now)
  try store.requestCheck(pageID: page.id, at: now)
  let capture = LoadResult.loaded(.make(status: 200, finalURL: url.absoluteString,
                                        rawText: "Synthetic", rawImages: []))
  // The obsolete first pair stops immediately. The current watch gets one
  // fresh pair before the five-minute delay and succeeds after it expires.
  let loader = ScriptedLoader([.obscured, .obscured, .obscured, capture, capture, .obscured, capture, capture])
  loader.onLoad = {
    if loader.calls == 1 {
      do { try store.resetBaseline(pageID: page.id, at: now) }
      catch { Issue.record("\(error)") }
    }
  }
  defer { loader.onLoad = nil }
  let effects = Effects()
  let runner = CheckRunner(store: store, loader: loader, effects: effects, now: { now },
                           reportFailure: { Issue.record("\($0)") })
  var waits = 0
  var scheduler: CheckScheduler!
  scheduler = CheckScheduler(store: store, runner: runner, now: { now },
    reportFailure: { Issue.record("\($0)") }, wait: { date in
      waits += 1
      if waits == 1 {
        #expect(loader.calls == 6)
        #expect(effects.decisions.isEmpty)
        #expect(date == start.addingTimeInterval(300))
        now = start.addingTimeInterval(300)
      } else { scheduler.stop() }
    })
  scheduler.start()
  for _ in 0..<2000 where waits < 2 { await Task.yield() }
  await scheduler.stopAndDrain()
  scheduler = nil
  #expect(waits == 2)
  #expect(loader.calls == 8)
  #expect(effects.decisions.count == 1)
  #expect(try store.page(page.id)?.lastCheckAt == now)
}

@MainActor @Test func hiddenCaptureRetriesThroughAppActions() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-retry-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let loader = VisibilityLoader()
  let delegate = AppDelegate(paths: TripwirePaths(home: home), makeLoader: { loader },
    eventSources: [], secondLoadDelay: .zero, beginActivity: { NSObject() }, endActivity: { _ in },
    quit: {}, reportFailure: { Issue.record("\($0)") })
  let event = Notification(name: .init("synthetic"))
  delegate.applicationDidFinishLaunching(event)
  defer { delegate.applicationWillTerminate(event) }
  let scheduler = try #require(delegate.scheduler)
  let model = try #require(delegate.model)
  func add(_ name: String, options: WatchOptions = .init()) throws -> PageRecord {
    try model.store.addPage(name: name, url: #require(URL(string: "https://example.invalid/\(name)")),
      mode: .any, phrase: nil, intervalSeconds: nil, options: options, at: Date())
  }
  let rules = RegionRules(scope: .selectedRegions, watches: [.init(selector: "#synthetic")])
  let first = try add("First", options: #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [], requiredText: nil, regions: rules)))
  let second = try add("Second")
  let paused = try add("Paused")
  try model.store.setPaused(true, pageID: paused.id, at: Date())
  try model.reload()

  // Wait for the scheduler to park again, even if a broken action starts no loads.
  var idle = false
  scheduler.waitArmed = { if scheduler.checking.isEmpty { idle = true } }
  defer { scheduler.waitArmed = nil }
  func run(_ action: () -> Void, firstLoads: Int, secondLoads: Int) async {
    idle = false
    action()
    for _ in 0..<2000 where !idle { await Task.yield() }
    #expect(idle)
    #expect(loader.calls[first.url] == firstLoads)
    #expect(loader.calls[second.url] == secondLoads)
    #expect(loader.calls[paused.url] == nil)
  }
  // Each hidden check exhausts two pairs. A visible check needs just one.
  await run(scheduler.kick, firstLoads: 4, secondLoads: 4)
  let interrupted = try #require(model.activity.interruption(for: first, now: Date()))
  #expect(interrupted.contains("Check interrupted"))
  #expect(interrupted.contains("capture window was hidden"))
  let overview = OverviewView(model: model, now: Date())
  #expect(overview.warningPages.map(\.id) == [first.id, second.id])
  #expect(overview.noChangeHeadline == "No confirmed changes")
  #expect(overview.quietPages.map(\.id) == [paused.id])
  await run({ model.check(first.id) }, firstLoads: 8, secondLoads: 4)
  await run(scheduler.kick, firstLoads: 8, secondLoads: 4)
  await run(model.checkAll, firstLoads: 12, secondLoads: 8)
  let editor = PageEditorView(model: model, page: first)
  var draft = PageDraft(name: "Renamed", address: first.url.absoluteString, mode: .any,
                        phrase: "", interval: nil, regions: rules)
  await run({ #expect(editor.commit(draft)) }, firstLoads: 12, secondLoads: 8)
  draft.regions = .init()
  // A stale editor cannot release the delay.
  #expect(!editor.commit(draft))
  await run(scheduler.kick, firstLoads: 12, secondLoads: 8)
  let renamed = try #require(try model.store.page(first.id))
  await run({ #expect(PageEditorView(model: model, page: renamed).commit(draft)) },
            firstLoads: 16, secondLoads: 8)
  await run({ model.startFresh(second.id) }, firstLoads: 16, secondLoads: 12)
  loader.hidden = false
  await run(model.checkAll, firstLoads: 18, secondLoads: 14)
  #expect(model.activity.interruption(for: first, now: Date()) == nil)
  #expect(OverviewView(model: model, now: Date()).warningPages.isEmpty)
  #expect(try model.store.page(first.id)?.baseline != nil)
  #expect(try model.store.page(second.id)?.baseline != nil)

  // The remaining active watch is due at the next hourly boundary.
  let later = try #require(try model.store.page(second.id)?.nextCheckAt)
  loader.hidden = true
  await run({ model.check(first.id) }, firstLoads: 22, secondLoads: 14)
  let retry = try #require(model.activity.visibilityRetry(for: first, now: Date()))
  #expect(retry < later)
  #expect(model.nextWake == retry)
  await run({ model.pause(first) }, firstLoads: 22, secondLoads: 14)
  #expect(model.nextWake == later)
  let now = Date()
  #expect(CheckStatusLine(model: model, now: now).text == "Next check \(ActivityCopy.relative(later, now: now))")
  loader.hidden = false
  let suspended = try #require(try model.store.page(first.id))
  await run({ model.pause(suspended) }, firstLoads: 24, secondLoads: 14)
  #expect(try model.store.page(first.id)?.paused == false)
  await scheduler.stopAndDrain()
}
