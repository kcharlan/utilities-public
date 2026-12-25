import AppKit
import SwiftUI
import Testing
@testable import TripwireCore
import UserNotifications
@testable import Tripwire

private func exampleRule() throws -> LinkRule {
  try JSONDecoder().decode(LinkRule.self, from: Data("""
    {"version":1,"scope":["main"],"rows":"article","role":"timestamp","origin":"https://fixture.invalid",
     "path":["post%2F%5Bfoo%5D%7C100%25",""],"index":1,"kind":"digits","ignoreQuery":false}
    """.utf8))
}
private let feed = "https://fixture.invalid/feed"
private let post = "https://fixture.invalid/post%2F%5Bfoo%5D%7C100%25/"

@MainActor @Test func nativeLinkAddAndConversion() async throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-link-editor-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  for (converting, selector) in [(false, "["), (true, ""), (true, "[")] {
    let options = try #require(WatchOptions(ignoredPageQueryNames: ["page"], retainedImageQueryNames: ["image"],
      requiredText: "Synthetic", regions: .init(watch: "main"), scrolling: .stayAtTop))
    let original = converting ? try store.addPage(name: "Synthetic", url: #require(URL(string: feed)),
      mode: .textAppears, phrase: "original", intervalSeconds: 600, options: options, at: Date()) : nil
    let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
    model.idleGeneration = { 4 }
    var returned = false
    model.editRegions = { [unowned model] request in
      do {
        var draft = request.draft
        let generation = try #require(model.idleGeneration())
        #expect(draft.mode == .newLinks && draft.phrase.isEmpty)
        if generation == 4 { #expect(draft.linkRule == nil) }
        else { #expect(try draft.linkRule == exampleRule()) }
        let transport = try draft.transport(at: Date())
        #expect(transport.options.linkRule == nil && transport.options.scrolling == .stayAtTop)
        #expect(transport.options.retainedImageQueryNames == (converting ? ["image"] : []))
        #expect(transport.options.regions == (original?.options.regions ?? .init()))
        #expect(draft.regions.exclusions.first?.selector == selector)
        var moved = draft
        moved.address = "https://fixture.invalid/other"
        #expect(try moved.transport(at: Date()).options.regions == .init())
        #expect(transport.options.requiredText == original?.options.requiredText)
        #expect(transport.options.ignoredPageQueryNames == (original?.options.ignoredPageQueryNames ?? []))
        #expect(draft.interval == original?.intervalSeconds)
        draft.linkRule = try exampleRule()
        let proof = RegionProof(owner: request.owner, generation: generation, draft: try draft.preview(at: Date()),
          saved: request.original, store: store, reviewed: .init(examples: [post+"1"], preview: [post+"1"], production: [post+"1"]))
        request.finish(.init(rules: draft.regions, proof: proof, linkRule: draft.linkRule))
        returned = true
      } catch { Issue.record(error); request.cancel() }
    }
    let host = NSHostingView(rootView: PageEditorView(model: model, page: original, presentation: .init(
      name: "Synthetic", address: feed, mode: .newLinks, retainedNames: "broken,,image",
      regions: .init(scope: .selectedRegions, exclusions: [.init(selector: selector, global: true)]))))
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 520, height: 620),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.orderOut(nil); window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    func press(_ key: String, _ code: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
      let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
        characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
      try #require(window.performKeyEquivalent(with: event))
    }
    try press("l", 37, modifiers: .command)
    for _ in 0..<100 where !returned { try await Task.sleep(for: .milliseconds(20)) }
    try #require(returned)
    try await Task.sleep(for: .milliseconds(100))
    if let original {
      model.idleGeneration = { 5 }
      try press("\r", 36)
      try await Task.sleep(for: .milliseconds(100))
      #expect(window.attachedSheet == nil)
      #expect(try store.page(original.id) == original)
      returned = false
      try press("l", 37, modifiers: .command)
      for _ in 0..<100 where !returned { try await Task.sleep(for: .milliseconds(20)) }
      try #require(returned)
      try await Task.sleep(for: .milliseconds(100))
    }
    try press("\r", 36)
    if let original {
      for _ in 0..<100 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(20)) }
      #expect(try store.page(original.id) == original)
      let sheet = try #require(window.attachedSheet)
      func resetButton(_ view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == "Reset and save changes" { return button }
        for child in view.subviews { if let button = resetButton(child) { return button } }
        return nil
      }
      let button = try #require(sheet.contentView.flatMap(resetButton))
      button.performClick(nil)
    }
    for _ in 0..<100 where model.pages.last?.mode != .newLinks { try await Task.sleep(for: .milliseconds(20)) }
    let saved = try #require(try store.pages().last)
    #expect(saved.mode == .newLinks)
    #expect(try saved.options.linkRule == exampleRule())
    #expect(saved.intervalSeconds == original?.intervalSeconds && saved.options.scrolling == .stayAtTop)
    #expect(saved.options.retainedImageQueryNames == (converting ? ["image"] : []))
    #expect(saved.options.regions == (original?.options.regions ?? .init()))
    #expect(saved.baseline == nil && saved.linkInventory == nil)
    #expect(model.error == nil)
    var repaired = false
    model.editRegions = { request in
      #expect(request.original == saved && request.savedLinkRule == saved.options.linkRule)
      repaired = true
      request.cancel()
    }
    window.contentView = NSHostingView(rootView: PageEditorView(model: model, page: saved,
      presentation: .init(repairLinks: true)))
    for _ in 0..<100 where !repaired { try await Task.sleep(for: .milliseconds(20)) }
    #expect(repaired)
    #expect(try store.page(saved.id) == saved)
    try store.deletePage(pageID: saved.id)
  }
}

@MainActor @Test func linkNotificationsAndActionsFollowTheCurrentCard() async throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-link-alerts-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
    requiredText: nil, scrolling: .stayAtTop, linkRule: exampleRule()))
  var now = Date(timeIntervalSince1970: 1000)
  var page = try store.addPage(name: feed, url: #require(URL(string: feed)), mode: .newLinks,
    phrase: nil, intervalSeconds: nil, options: options, at: now)
  let service = EffectsNotificationService()
  service.status = .denied
  var notifier = UserNotifier(service: service)
  var effects = NotificationEffects(store: store, notifier: notifier)
  var opened = [URL](), badge: String?
  let model = try PagesModel(store: store, kick: {}, openURL: { opened.append($0) }, setBadge: { badge = $0 })
  func visit(_ ids: [String]) async throws {
    let keys = ids.map { post + $0 }
    var sample = try #require(Capture.links(status: 200, finalURL: feed, keys: keys, listText: nil, policy: .init(options: options)))
    sample.auth = AuthEvidence(form: false, control: .absent)
    sample.auth.readable = true
    var snapshot = page.snapshot(noise: .init(), userNoise: .init())
    snapshot.seenLinks = try store.seenLinks(pageID: page.id, among: keys)
    now.addTimeInterval(61)
    let decision = CheckEvaluator.evaluate(snapshot, first: .loaded(sample), second: .loaded(sample), beganAt: now, failuresBeforeAlert: 3)
    let before = page
    page = try #require(try store.apply(decision, to: page.id, expectedRevision: before.revision, at: now))
    effects.checkFinished(before: before, after: page, decision: decision)
    model.checkFinished(before: before, after: page, decision: decision)
    await notifier.drain()
  }
  try await visit(["1"])
  try await visit(["2"])
  #expect(PagePresentation(page).accessibilityLabel.contains("1 link awaiting confirmation"))
  try await visit(["2", "3"])
  let first = page
  let head = try #require(try store.noticeHead(page.id, channel: "change"))
  #expect(!head.accepted && notifier.lastError != nil && service.requests.isEmpty)
  #expect(badge == "1" && model.openChangeCount == 1)
  #expect(OverviewView(model: model, now: now).changePages == [page])
  let detail = PageDetailView(model: model, page: page, now: now)
  #expect(detail.regionDescription == nil && detail.modeDescription == "New links appear")
  #expect(PagePresentation(page).accessibilityLabel.contains("1 new link"))
  #expect(PagePresentation.openLinkLabel(post+"2") == "Open link, " + post+"2")
  service.status = .authorized
  notifier = UserNotifier(service: service)
  effects = NotificationEffects(store: store, notifier: notifier)
  effects.model = model
  model.recordChanged = effects.changed
  var shows = 0
  effects.showConsole = { shows += 1 }
  notifier.reconcile?([])
  await notifier.drain()
  #expect(service.requests.map(\.identifier) == [head.id])
  let content = try #require(service.requests.first?.content)
  #expect(!content.title.contains("://") && !content.body.contains("://") && content.categoryIdentifier == "tripwire.links")
  effects.route(page: page.id, episode: head.episode, id: head.id, action: UNNotificationDefaultActionIdentifier)
  #expect(model.selection == page.id && shows == 1 && opened.isEmpty)
  try await visit(["3"])
  let replacement = try #require(try store.noticeHead(page.id, channel: "change"))
  #expect(replacement.id != head.id && replacement.accepted)
  #expect(service.removed == [head.id] && service.requests.map(\.identifier) == [head.id, replacement.id])
  #expect(page.openChange?.difference.addedLinks == [post+"2",post+"3"])
  model.openLink(post+"2", on: first)
  model.openLink(post+"1", on: page)
  model.openLink("javascript:bad", on: page)
  #expect(opened.isEmpty)
  model.openLink(post+"3", on: page)
  #expect(opened.map(\.absoluteString) == [post+"3"])
  for kind in [NoiseKind.image, .text] {
    model.ignore(.init(id: 0, label: "Synthetic", value: post+"2", kind: kind, key: post+"2"), on: page)
  }
  #expect(try store.noise(pageID: page.id).isEmpty)
  effects.route(page: page.id, episode: head.episode, id: head.id, action: "seen")
  #expect(shows == 2 && badge == "1")
  #expect(try store.page(page.id) == page)
  // Page and notice lookups still work when the rest of the console cannot refresh.
  model.pages = [first]
  try store.exec("ALTER TABLE settings RENAME TO unavailable_settings")
  #expect(try store.page(page.id) == page)
  #expect(try store.noticeHead(page.id, channel: "change") == replacement)
  for banner in [replacement, head] {
    model.error = nil
    model.selection = nil
    effects.route(page: page.id, episode: banner.episode, id: banner.id, action: "open")
    #expect(model.selection == page.id && model.pages == [first])
    #expect(model.error?.contains("no such table: settings") == true)
  }
  #expect(shows == 4 && opened.count == 1)
  try store.exec("ALTER TABLE unavailable_settings RENAME TO settings")
  effects.route(page: page.id, episode: replacement.episode, id: replacement.id, action: "open")
  #expect(model.error == nil && model.pages == [page] && shows == 5)
  effects.route(page: page.id, episode: replacement.episode, id: replacement.id, action: "seen")
  await notifier.drain()
  #expect(model.openChangeCount == 0 && badge == nil)
  #expect(service.removed.last == replacement.id)
  model.openLink(post+"3", on: page)
  #expect(opened.count == 1)
}
