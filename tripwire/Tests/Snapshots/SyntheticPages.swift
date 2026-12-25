import Foundation
import TripwireCore

@MainActor enum SyntheticPages {
  static func linkPage(_ scene: String, model: PagesModel) throws -> PageRecord {
    let rule = try JSONDecoder().decode(LinkRule.self, from: Data("""
      {"version":1,"scope":["main"],"rows":"article","role":"timestamp","origin":"https://fixture.invalid",
      "path":["post",""],"index":1,"kind":"digits","ignoreQuery":false}
      """.utf8))
    let options = WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [], requiredText: nil,
      scrolling: .stayAtTop, linkRule: rule)!
    var date = Date().addingTimeInterval(scene == "links-pending" ? -70 : -135)
    let store = model.store
    for page in model.pages { try store.deletePage(pageID: page.id) }
    var page = try store.addPage(name: "Synthetic updates", url: URL(string: "https://fixture.invalid/feed")!,
      mode: .newLinks, phrase: nil, intervalSeconds: nil, options: options, at: date)
    func check(_ ids: [Int]) throws {
      let keys = ids.map { "https://fixture.invalid/post/\($0)" }
      var snapshot = page.snapshot(noise: .init(), userNoise: .init())
      snapshot.seenLinks = try store.seenLinks(pageID: page.id, among: keys)
      let result: LoadResult
      if keys.isEmpty { result = .failed(.network("No matching links. Check sign-in or repair selection.")) }
      else {
        var capture = Capture.links(status: 200, finalURL: page.url.absoluteString, keys: keys, listText: nil,
          policy: .init(options: options))!
        capture.auth = AuthEvidence(form: false, control: .absent)
        capture.auth.readable = true
        result = .loaded(capture)
      }
      let decision = CheckEvaluator.evaluate(snapshot, first: result, second: result, beganAt: date, failuresBeforeAlert: 3)
      page = try store.apply(decision, to: page.id, expectedRevision: page.revision, at: date)!
      date.addTimeInterval(61)
    }
    try check([1, 2])
    if scene == "links-repair" {
      try check([])
      precondition(page.consecutiveFailures == 1 && page.linkInventory?.keys.count == 2)
    } else if scene != "links-preview" {
      try check([1, 2, 3])
      precondition(PagePresentation(page).accessibilityLabel.contains("1 link awaiting confirmation"))
      if scene != "links-pending" {
        try check([1, 3])
        precondition(page.openChange?.difference.addedLinks == ["https://fixture.invalid/post/3"])
        precondition(PagePresentation(page).accessibilityLabel.contains("1 new link"))
      }
    }
    try model.reload()
    return page
  }

  static func delivery(_ scene: String, model: PagesModel) throws -> PageRecord {
    let store = model.store
    var date = Date().addingTimeInterval(-300)
    var page = try store.addPage(name: "Synthetic delivery", url: URL(string: "https://example.invalid/navigation")!,
      mode: .any, phrase: nil, intervalSeconds: nil, at: date)
    let tokens = scene == "preview" ? ["Alpha", "Be...", "Be..."] : ["Alpha", "Beta", "Gamma"]
    for token in tokens + (scene == "suspended" ? ["Missing"] : []) {
      let key = "Deliver to Synthetic" + token + " " + String(repeating: "0", count: 5)
      let hint = DeliveryHint(line: key, index: 0, path: ["nav:1:nav", "button:1:"])
      let result = LoadResult.loaded(.make(status: 200, finalURL: page.url.absoluteString, documents: [key],
        rawImages: [], policy: .init(), deliveryHint: token == "Missing" ? nil : hint))
      let check = CheckEvaluator.evaluate(page.snapshot(noise: .init(), userNoise: .init()),
        first: result, second: result, beganAt: date, failuresBeforeAlert: 3)
      page = try store.apply(check, to: page.id, expectedRevision: page.revision, at: date)!
      date.addTimeInterval(61)
    }
    if scene == "stopped" {
      try store.setDeliveryLearning(false, pageID: page.id, expectedRevision: page.revision, at: date)
      page = try store.page(page.id)!
    }
    try model.reload()
    precondition(scene != "learned" || page.lineRules.delivery?.filtering == true)
    precondition(scene != "suspended" || page.lineRules.delivery?.suspension != nil)
    precondition(scene != "stopped" || page.lineRules.deliveryStopped == true)
    return page
  }

  static func make(home: URL) throws -> PagesModel {
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date().addingTimeInterval(-7200)
    func add(_ name: String, mode: WatchMode = .any, phrase: String? = nil) throws -> PageRecord {
      try store.addPage(name: name, url: URL(string: "https://example.invalid/\(name.lowercased())")!, mode: mode, phrase: phrase, intervalSeconds: nil, at: now)
    }
    func apply(_ page: PageRecord, _ first: LoadResult, _ second: LoadResult?, at date: Date) throws -> PageRecord {
      let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: first, second: second, beganAt: date, failuresBeforeAlert: 3)
      return try store.apply(decision, to: page.id, expectedRevision: page.revision, at: date)!
    }
    func capture(_ page: PageRecord, _ text: String, status: Int = 200) -> Capture {
      Capture.make(status: status, finalURL: page.url.absoluteString, rawText: text, rawImages: [])
    }
    var change = try add("Synthetic change")
    let old = capture(change, "Original synthetic line\nAnother line")
    let new = capture(change, "New synthetic line\nAnother line")
    change = try apply(change, .loaded(old), .loaded(old), at: now)
    change = try apply(change, .loaded(new), .loaded(new), at: now.addingTimeInterval(3600))
    change = try apply(change, .loaded(new), .loaded(new), at: now.addingTimeInterval(3661))
    _ = try apply(change, .failed(.timeout), nil, at: now.addingTimeInterval(3700))
    var paused = try add("Synthetic pause")
    paused = try apply(paused, .failed(.timeout), nil, at: now)
    try store.setPaused(true, pageID: paused.id, at: now)
    let failing = try add("Failing")
    let incomplete = LoadResult.loaded(.make(status: 200, finalURL: failing.url.absoluteString,
      documents: ["Partial"], rawImages: [], policy: .init(), reason: "image did not load"))
    _ = try apply(failing, incomplete, incomplete, at: now)
    var refused = try add("Refused")
    let refusal = capture(refused, "", status: 403)
    refused = try apply(refused, .loaded(refusal), .loaded(refusal), at: now)
    var text = try add("Text", mode: .textAppears, phrase: "synthetic phrase")
    let textCapture = capture(text, "Waiting for something")
    text = try apply(text, .loaded(textCapture), .loaded(textCapture), at: now)
    _ = (refused, text)
    try store.movePage(pageID: text.id, toIndex: 0)
    let model = try PagesModel(store: store, kick: {}, openURL: { _ in }, login: LoginItem(service: SnapshotLoginService()))
    model.notifier = UserNotifier(service: SnapshotNotificationService())
    return model
  }
  /// A check in progress on `checked`, a page confirming a difference seen just now, and a
  /// finished check for the footer. Timed from the real clock so the countdown reads true.
  static func startCheck(on names: [String], stage: CheckStage, in model: PagesModel) throws {
    let store = model.store
    let now = Date()
    func capture(_ page: PageRecord, _ text: String) -> Capture {
      Capture.make(status: 200, finalURL: page.url.absoluteString, rawText: text, rawImages: [])
    }
    func apply(_ page: PageRecord, _ result: Capture, at date: Date) throws -> (PageRecord, CheckDecision) {
      let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), first: .loaded(result), second: .loaded(result), beganAt: date, failuresBeforeAlert: 3)
      return (try store.apply(decision, to: page.id, expectedRevision: page.revision, at: date)!, decision)
    }
    var confirming = try store.addPage(name: "Confirming", url: URL(string: "https://example.invalid/confirming")!, mode: .any, phrase: nil, intervalSeconds: nil, at: now.addingTimeInterval(-7200))
    (confirming, _) = try apply(confirming, capture(confirming, "Synthetic opening hours"), at: now.addingTimeInterval(-7200))
    let before = confirming
    let (after, decision) = try apply(confirming, capture(confirming, "Synthetic closing hours"), at: now.addingTimeInterval(-15))
    guard after.pendingSince != nil else { fatalError("Confirming fixture is not pending") }
    try model.reload()
    model.activity.checkFinished(before: before, after: after, decision: decision)
    for name in names {
      guard let checked = model.pages.first(where: { $0.name == name }) else { fatalError("Missing fixture \(name)") }
      model.activity.checkStage(stage, page: checked)
    }
  }
}

import UserNotifications
@MainActor private struct SnapshotLoginService: LoginService {
  var status: LoginStatus { .notRegistered }
  func register() throws {}
  func unregister() throws {}
  func openSettings() {}
}
@MainActor private struct SnapshotNotificationService: NotificationService {
  func install(delegate: any UNUserNotificationCenterDelegate) {}
  func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
  func requestAuthorization() async throws -> Bool { true }
  func post(_ request: UNNotificationRequest) async throws {}
  func remove(identifiers: [String]) {}
  func requestIDs() async -> Set<String> { [] }
  func registerCategories() {}
}
