import Foundation
import AppKit
import SQLite3
import SwiftUI
import Testing
import TripwireCore
@testable import Tripwire

@MainActor @Test func linkPickerTransportCannotAuthorizePreviewOrSaving() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-links-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  var draft = PageDraft(name: "Synthetic", address: "https://fixture.invalid/", mode: .newLinks,
    phrase: "", interval: nil, regions: .init(watch: "["), scrolling: .stayAtTop)
  let page = try draft.transport(at: Date())
  #expect(page.mode == .newLinks && page.phrase == nil && page.options.linkRule == nil)
  #expect(page.options.scrolling == .stayAtTop)
  #expect(try await draft.selectorError() == nil)
  #expect(throws: PageDraftError.links) { try draft.preview(at: Date()) }
  #expect(throws: PageDraftError.links) { try draft.save(store: store, pageID: nil, at: Date()) }
  draft.interval = -1
  #expect(throws: PageDraftError.interval) { try draft.transport(at: Date()) }
  draft.interval = nil
  draft.linkRule = try JSONDecoder().decode(LinkRule.self, from: Data("""
    {"version":1,"scope":["body"],"rows":"article","role":"first","origin":"https://fixture.invalid",
    "path":[""],"index":0,"kind":"slug","ignoreQuery":false}
    """.utf8))
  #expect(try draft.preview(at: Date()).options.linkRule == draft.linkRule)
  #expect(try draft.transport(at: Date()).options.linkRule == nil)
  let owner = UUID()
  let verified = try draft.preview(at: Date())
  let key = "https://fixture.invalid/example"
  let review = RegionProof.ReviewedLinks(examples: [key], preview: [key], production: [key])
  let proof = RegionProof(owner: owner, generation: 3, draft: verified, saved: nil, store: store, reviewed: review)
  func save(_ evidence: RegionProof?, _ generation: Int = 3, _ sheet: UUID? = nil) throws -> Int64 {
    try draft.save(store: store, pageID: nil, owner: sheet ?? owner, generation: generation, proof: evidence, at: Date())
  }
  #expect(throws: RegionValidationError.stale) { try save(nil) }
  #expect(throws: RegionValidationError.stale) { try save(proof, 4) }
  #expect(throws: RegionValidationError.stale) { try save(proof, 3, UUID()) }
  draft.scrolling = .selectedRegion
  #expect(throws: PageDraftError.linkScrolling) { try draft.transport(at: Date()) }
  draft.scrolling = .fullPage
  #expect(throws: RegionValidationError.stale) { try save(proof) }
  draft.scrolling = .stayAtTop
  draft.requiredText = "Synthetic"
  #expect(throws: RegionValidationError.stale) { try save(proof) }
  draft.requiredText = ""
  draft.regions = .init()
  #expect(throws: RegionValidationError.stale) { try save(nil) }
  draft.phrase = "dormant"
  #expect(throws: PageDraftError.links) { try draft.preview(at: Date()) }
  draft.mode = .any
  #expect(throws: PageDraftError.links) { try draft.validate() }
  #expect(try store.pages().isEmpty)

  let old = try store.addPage(name: draft.name, url: verified.url, mode: .any, phrase: nil,
    intervalSeconds: nil, at: Date())
  draft.mode = .newLinks
  draft.phrase = ""
  let conversion = RegionProof(owner: owner, generation: 3, draft: try draft.preview(at: Date()),
    saved: old, store: store, reviewed: review)
  func convert(_ confirm: Bool, _ proof: RegionProof?) throws -> Int64 {
    try draft.save(store: store, pageID: old.id, original: old, confirmLinkReset: confirm,
      owner: owner, generation: 3, proof: proof, at: Date())
  }
  #expect(throws: RegionValidationError.stale) { try convert(true, nil) }
  #expect(throws: StoreError.self) { try convert(false, conversion) }
  #expect(try store.page(old.id) == old)
  #expect(try convert(true, conversion) == old.id)
  let converted = try #require(try store.page(old.id))
  #expect(converted.options.linkRule == draft.linkRule && converted.linkInventory == nil)
  #expect(converted.baseline == nil && converted.pendingLinks.isEmpty)
  #expect(throws: RegionValidationError.conflict) { try convert(true, conversion) }
}

@MainActor @Test func saveButtonPersistsStayAtTopWithoutOpeningTheRegionEditor() async throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-save-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let db = TripwirePaths(home: home).database
  let store = try Store.open(db, mode: .readWrite)
  let options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
    requiredText: nil, regions: .init(watch: "main")))
  let page = try store.addPage(name: "Synthetic feed", url: #require(URL(string: "https://fixture.invalid/feed")),
    mode: .any, phrase: nil, intervalSeconds: nil, options: options, at: Date())
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
  var opened = false
  model.editRegions = { request in opened = true; request.cancel() }
  let host = NSHostingView(rootView: PageEditorView(model: model, page: page,
    presentation: .init(scrolling: .stayAtTop, advanced: true)))
  let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 520, height: 510),
    styleMask: [.borderless], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = host
  window.orderFront(nil)
  defer { window.orderOut(nil); window.contentView = nil }
  host.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(100))
  // Exercise the sheet's default Save action, including selector validation.
  let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
    characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
  try #require(window.performKeyEquivalent(with: event))
  let deadline = ContinuousClock.now + .seconds(5)
  while !opened && model.pages.first?.options.scrolling != .stayAtTop && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(20))
  }
  #expect(!opened)
  #expect(model.error == nil)
  let saved = try #require(try Store.open(db, mode: .readWriteExisting).page(page.id))
  #expect(saved.options.scrolling == .stayAtTop && saved.options.regions == options.regions)
}

@MainActor @Test func scrollingIntentSurvivesRulesAndAddressesUntilReplaced() throws {
  let first = "https://fixture.invalid/first", other = "https://fixture.invalid/other"
  var drafts = RegionDrafts(nil)
  drafts[first] = .init(watch: "main")
  drafts[other] = .init(exclude: [".promo"])
  var draft = PageDraft(name: "Synthetic", address: first, mode: .any, phrase: "", interval: nil)
  #expect(try draft.validate().3.scrolling == .fullPage)
  draft.scrolling = .selectedRegion
  func visit(_ address: String) throws -> Scrolling {
    draft.address = address
    draft.regions = drafts[address]
    return try draft.validate().3.scrolling
  }
  #expect(try visit(first) == .selectedRegion)
  #expect(try draft.transport(at: Date()).options.scrolling == .fullPage)
  #expect(try visit(other) == .fullPage)
  #expect(try visit(first) == .selectedRegion)
  drafts[first].scope = .entirePage
  #expect(try visit(first) == .fullPage)
  drafts[first].scope = .selectedRegions
  #expect(try visit(first) == .selectedRegion)
  #expect(try visit(other) == .fullPage)
  let choices = draft.scrolling.choices(for: draft.regions)
  #expect(choices.map { $0.pickerLabel(for: draft.regions) } == ["Full page", "Stay at top", "Full page (temporary)"])
  #expect(choices.last == draft.scrolling)
  draft.scrolling = try #require(choices.first { $0.pickerLabel(for: draft.regions) == "Full page" })
  #expect(draft.scrolling.choices(for: draft.regions) == [.fullPage, .stayAtTop])
  #expect(try visit(first) == .fullPage)
  draft.scrolling = .stayAtTop
  #expect(try visit(other) == .stayAtTop)
}

@MainActor @Test func stayAtTopReusesOnlyAnUnchangedSavedSelection() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-feed-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let db = TripwirePaths(home: home).database
  let store = try Store.open(db, mode: .readWrite)
  let now = Date(), url = try #require(URL(string: "https://fixture.invalid/feed"))
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
  for rules in [RegionRules(watch: "main"), RegionRules(exclude: [".promo"])] {
    for start in [Scrolling.fullPage, .selectedRegion] where start.effective(for: rules) == start {
      let options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
        requiredText: nil, regions: rules, scrolling: start))
      let page = try store.addPage(name: "Synthetic feed", url: url, mode: .any, phrase: nil,
        intervalSeconds: nil, options: options, at: now)
      try model.reload()
      let draft = PageDraft(name: page.name, address: url.absoluteString, mode: .any, phrase: "",
        interval: nil, regions: rules, scrolling: .stayAtTop)
      #expect(throws: RegionValidationError.stale) { try draft.save(store: store, pageID: nil, at: now) }
      var changed = draft
      changed.address += "/other"
      #expect(throws: RegionValidationError.stale) { try changed.save(store: store, pageID: page.id, at: now) }
      changed = draft
      changed.regions = .init(watch: "article")
      #expect(throws: RegionValidationError.stale) { try changed.save(store: store, pageID: page.id, at: now) }
      #expect(try store.page(page.id) == page)
      try #require(PageEditorView(model: model, page: page).commit(draft))
      let saved = try #require(try Store.open(db, mode: .readWriteExisting).page(page.id))
      #expect(saved.options.scrolling == .stayAtTop && saved.options.regions == rules)
      #expect(saved.revision == page.revision + 1 && saved.nextCheckAt != nil)
      #expect(throws: RegionValidationError.conflict) {
        try draft.save(store: store, pageID: page.id, original: page, at: now)
      }
      for other in [Scrolling.fullPage, .selectedRegion] where other.effective(for: rules) == other {
        var reverse = draft
        reverse.scrolling = other
        #expect(throws: RegionValidationError.stale) { try reverse.save(store: store, pageID: page.id, at: now) }
      }
    }
  }
}

@MainActor @Test func restoringTheSweepRequiresFreshProofAndExplicitSave() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-scroll-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let db = TripwirePaths(home: home).database
  let store = try Store.open(db, mode: .readWrite)
  let now = Date(), owner = UUID()
  var draft = PageDraft(name: "Synthetic", address: "https://fixture.invalid", mode: .any,
    phrase: "", interval: nil, regions: .init(exclude: [".promo"]), scrolling: .stayAtTop)
  func proof(_ page: PageRecord?) throws -> RegionProof {
    RegionProof(owner: owner, generation: 7, draft: try draft.preview(at: now), saved: page, store: store)
  }
  func save(_ page: PageRecord?, _ evidence: RegionProof?) throws -> Int64 {
    try draft.save(store: store, pageID: page?.id, original: page, owner: owner, generation: 7, proof: evidence, at: now)
  }
  let id = try save(nil, proof(nil))
  let original = try #require(try store.page(id))
  #expect(original.options.scrolling == .stayAtTop)
  let old = try proof(original)
  draft.scrolling = .fullPage
  #expect(throws: RegionValidationError.stale) { try save(original, old) }
  var cancelled = false
  let request = RegionRequest(draft: draft, owner: owner, original: original) { edit, _ in cancelled = edit == nil }
  request.cancel()
  #expect(cancelled)
  let verified = try proof(original)
  #expect(try store.page(id) == original)
  var handle: OpaquePointer?
  try #require(sqlite3_open(db.path, &handle) == SQLITE_OK)
  defer { sqlite3_close(handle) }
  let abort = "CREATE TRIGGER reject_scroll BEFORE UPDATE OF revision ON pages BEGIN SELECT RAISE(ABORT,'synthetic rollback'); END"
  try #require(sqlite3_exec(handle, abort, nil, nil, nil) == SQLITE_OK)
  #expect(throws: StoreError.self) { try save(original, verified) }
  #expect(try store.page(id) == original)
  try #require(sqlite3_exec(handle, "DROP TRIGGER reject_scroll", nil, nil, nil) == SQLITE_OK)
  _ = try save(original, verified)
  let reopened = try #require(try Store.open(db, mode: .readWriteExisting).page(id))
  #expect(reopened.options.scrolling == .fullPage)
  #expect(throws: RegionValidationError.conflict) { try save(original, old) }
  _ = try save(reopened, nil)
  draft.regions = .init(watch: "main")
  let wrong = try proof(reopened)
  draft.scrolling = .selectedRegion
  #expect(throws: RegionValidationError.stale) { try save(reopened, wrong) }
  _ = try save(reopened, proof(reopened))
  #expect(try store.page(id)?.options.scrolling == .selectedRegion)
}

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
    interval: nil, regions: .init(watch: #"[data-label="quoted ' row"]"#, frames: ["iframe", "#inner"], exclude: [".slot", ".slot p"]))
  #expect(try await draft.selectorError() == nil)
  let record = try draft.preview(at: Date(timeIntervalSince1970: 10))
  #expect(record.id == -1 && record.options.regions.frames == ["iframe", "#inner"])
  #expect(record.options.regions.exclude == [".slot", ".slot p"])
  draft.regions.exclusions[0].selector = "body"
  #expect(try await draft.selectorError() != nil)
  draft.regions.exclusions[0].selector = ".slot"
  draft.regions.watches[0].selector = "]; throw new Error('invalid')"
  #expect(try await draft.selectorError() != nil)
}

@MainActor @Test func scopeProofChecksStoredAccessAfterConflictAndBeforeWrites() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-proof-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let db = TripwirePaths(home: home).database
  let store = try Store.open(db, mode: .readWrite)
  let now = Date()
  let owner = UUID()
  var draft = PageDraft(name: "Synthetic", address: "https://fixture.invalid", mode: .any,
    phrase: "", interval: nil, regions: .init(scope: .selectedRegions))
  #expect(throws: PageDraftError.regions) { try draft.validate() }
  #expect(try draft.transport(at: now).options.regions == RegionRules())
  draft.regions.exclusions = [.init(selector: ".promo,.slot")]
  #expect(throws: RegionValidationError.stale) { try draft.save(store: store, pageID: nil, at: now) }
  let proof = RegionProof(owner: owner, generation: 7, draft: try draft.preview(at: now), saved: nil, store: store)
  func save(_ original: PageRecord?, _ proof: RegionProof?, _ generation: Int = 7) throws -> Int64 {
    try draft.save(store: store, pageID: original?.id, original: original, owner: owner,
      generation: generation, proof: proof, at: now)
  }
  #expect(throws: RegionValidationError.stale) { try save(nil, proof, 8) }
  draft.address += "/other"
  #expect(throws: RegionValidationError.stale) { try save(nil, proof) }
  draft.address = "https://fixture.invalid"
  let id = try save(nil, proof)
  let original = try #require(try store.page(id))
  draft.regions.scope = .entirePage
  _ = try save(original, nil)
  var dormant = try #require(try Store.open(db, mode: .readWriteExisting).page(id))
  #expect(dormant.options.regions == draft.regions)
  draft.regions.scope = .selectedRegions
  #expect(throws: RegionValidationError.stale) { try save(dormant, nil) }
  let second = RegionProof(owner: owner, generation: 7, draft: try draft.preview(at: now), saved: dormant, store: store)
  try store.requestCheck(pageID: id, at: now.addingTimeInterval(100))
  var handle: OpaquePointer?
  try #require(sqlite3_open(db.path, &handle) == SQLITE_OK)
  defer { sqlite3_close(handle) }
  let abort = "CREATE TRIGGER reject_scope BEFORE UPDATE OF revision ON pages BEGIN SELECT RAISE(ABORT,'synthetic rollback'); END"
  try #require(sqlite3_exec(handle, abort, nil, nil, nil) == SQLITE_OK)
  #expect(throws: StoreError.self) { try save(dormant, second) }
  #expect(try store.page(id)?.options == dormant.options)
  try #require(sqlite3_exec(handle, "DROP TRIGGER reject_scope", nil, nil, nil) == SQLITE_OK)
  _ = try save(dormant, second)
  #expect(throws: RegionValidationError.conflict) { try save(dormant, nil, 10) }
  let selected = try #require(try store.page(id))
  draft.regions = .init()
  _ = try save(selected, nil)
  dormant = try #require(try Store.open(db, mode: .readWriteExisting).page(id))
  #expect(dormant.options.regions.empty)
  draft.regions = .init(watch: "main")
  let third = RegionProof(owner: owner, generation: 7, draft: try draft.preview(at: now), saved: dormant, store: store)
  let sample = Capture.make(status: 200, finalURL: draft.address + "/redirect", rawText: "Synthetic", rawImages: [])
  let decision = CheckEvaluator.evaluate(dormant.snapshot(noise: .init(), userNoise: .init()),
    first: .loaded(sample), second: .loaded(sample), beganAt: now, failuresBeforeAlert: 3)
  _ = try store.apply(decision, to: id, expectedRevision: dormant.revision, at: now)
  #expect(throws: RegionValidationError.stale) { try save(dormant, third) }
  #expect(try store.page(id)?.baseline != nil)
  try store.deletePage(pageID: id)
  #expect(throws: RegionValidationError.conflict) { try save(dormant, third) }
}

@Test func selectionModesAndInactiveExclusionMultiplicity() throws {
  for mode in [WatchMode.any, .textAppears, .textDisappears] {
    var draft = PageDraft(name: "Synthetic", address: "https://fixture.invalid", mode: mode,
      phrase: "needle", interval: nil)
    for global in [true, false] {
      let row = RegionRules.Entry(selector: ".one, .two", global: global)
      draft.regions = .init(scope: .selectedRegions, exclusions: [row])
      let rules = try draft.validate().3.effectiveRegions
      #expect(rules == draft.regions)
      let map = RegionEvidence(watches: ["body"], exclusions: ["empty"], active: [false])
      #expect(try map.compare(map, rules: rules, saved: rules) == [1])
      #expect(throws: RegionValidationError.self) { try map.compare(map, rules: rules, saved: nil) }
      let two = RegionEvidence(watches: ["body"], exclusions: ["empty","empty"], active: [false,false])
      draft.regions.exclusions.append(row)
      #expect(throws: RegionValidationError.self) { try two.compare(two, rules: draft.regions, saved: rules) }
      draft.regions.scope = .entirePage
      #expect(try draft.validate().3.effectiveRegions == RegionRules())
      #expect(try draft.validate().3.regions.exclusions == [row,row])
    }
  }
}

@MainActor @Test func sheetRestoresRulesByURLAndAdvancedEditsOnlyOneGeneratedRow() throws {
  let first = "https://fixture.invalid/first"
  let second = "https://fixture.invalid/second"
  let row = RegionRules.Entry(selector: "#list", frames: ["iframe"],
    signatures: [.init(localName: "iframe", role: "absent"), .init(localName: "main", role: "main")])
  let original = RegionRules(scope: .selectedRegions, watches: [row], exclusions: [row])
  var drafts = RegionDrafts(nil)
  drafts[first] = original
  drafts["https://"] = original
  #expect(drafts["https://"].empty && drafts[second].scope == .entirePage)
  drafts[second] = .init(exclude: [".banner"])
  #expect(drafts[" \(first) "] == original)
  let watched = Binding(get: { drafts[first].watches }, set: { drafts[first].watches = $0 })
  let excluded = Binding(get: { drafts[first].exclusions }, set: { drafts[first].exclusions = $0 })
  AdvancedRegions.editing(watched, at: 0).wrappedValue.selector = ".first, .second"
  #expect(drafts[first].watches.first == .init(selector: ".first, .second", frames: ["iframe"]))
  #expect(drafts[first].exclusions == [row])
  AdvancedRegions.editing(excluded, at: 0).wrappedValue.frames = ["#new"]
  #expect(drafts[first].exclusions.first == .init(selector: "#list", frames: ["#new"]))
  #expect(drafts[second] == .init(exclude: [".banner"]))
}

@MainActor @Test func previewDistinguishesTextAndImageAtSameIndex() {
  let capture = Capture.make(status: 200, finalURL: "https://fixture.invalid",
    rawText: "Synthetic", rawImages: ["https://fixture.invalid/placeholder"])
  let preview = RegionPreview(capture: capture, policy: .init(), close: {})
  let rows = preview.rows(in: 0)
  #expect(rows == [.line(0), .image(0)] && Set(rows).count == 2)
  #expect(RegionPreview.counts(rows) == "1 line · 1 image")
  #expect(RegionPreview.counts([]) == "0 lines · 0 images")
}

@MainActor @Test func liveProofExpiresIndependentlyForCookieLossAndNewEpisode() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-proof-access-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let now = Date(), owner = UUID()
  let url = try #require(URL(string: "https://fixture.invalid/"))
  var page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
  let draft = PageDraft(name: page.name, address: url.absoluteString, mode: .any,
    phrase: "", interval: nil, regions: .init(watch: "#list"))
  let key = try #require(CookieIdentity(name: "synthetic", domain: "fixture.invalid", path: "/",
    secure: true, httpOnly: true, expires: nil, at: now, url: url))
  func observe(_ status: Int) throws -> PageRecord {
    var sample = Capture.make(status: status, finalURL: url.absoluteString, rawText: "Synthetic", rawImages: [])
    sample.auth = AuthEvidence(form: false, control: .member)
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
      first: .loaded(sample), second: .loaded(sample), beganAt: now, failuresBeforeAlert: 3)
    return try #require(try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now, memberCookies: [key]))
  }
  page = try observe(200)
  let record = try draft.preview(at: now)
  let before = RegionProof(owner: owner, generation: 1, draft: record, saved: page, store: store)
  #expect(before.access?.cookies == [key])
  store.forgetCookies()
  #expect(throws: RegionValidationError.stale) {
    try draft.save(store: store, pageID: page.id, original: page, owner: owner, generation: 1, proof: before, at: now)
  }
  let after = RegionProof(owner: owner, generation: 1, draft: record, saved: page, store: store)
  let blocked = try observe(401)
  #expect(blocked.auth.episode != nil && blocked.auth.learned == page.auth.learned && blocked.baseline == page.baseline)
  #expect(store.cookieCandidates[page.id] == nil)
  #expect(throws: RegionValidationError.stale) {
    try draft.save(store: store, pageID: page.id, original: page, owner: owner, generation: 1, proof: after, at: now)
  }
}
