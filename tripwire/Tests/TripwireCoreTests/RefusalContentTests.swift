import Foundation
import Testing
import TripwireTestSupport

@testable import TripwireCore

// Refusal responses keep their readable content (0.1.1). Synthetic block pages only.
private func refusal(_ text: String, status: Int = 403, path: String = "/") -> Capture {
  Capture.make(
    status: status, finalURL: "https://example.invalid\(path)", rawText: text, rawImages: [])
}
private func blank(_ c: Capture) -> Capture {
  Capture(status: c.status, finalURL: c.finalURL, textLines: [], imageURLs: [], recordedQuality: .statusOnly)
}
private func evaluate(
  _ page: PageSnapshot, _ a: Capture, _ b: Capture, at began: Date = .now
) -> CheckDecision {
  CheckEvaluator.evaluate(
    page, first: .loaded(a), second: .loaded(b), beganAt: began, failuresBeforeAlert: 1)
}

@Test func scopedRefusalsRequireCompleteExtraction() throws {
  let first = refusal("w\nx\ny\nz"), second = refusal("p\nq\nr\ns")
  for regions in [RegionRules(watch: "#scope"), RegionRules(frames: ["iframe"])] {
    var page = PageSnapshot(addressKey: first.locationKey, mode: .any)
    page.options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
      requiredText: nil, regions: regions))
    for baseline in [nil, first] {
      page.baseline = baseline
      page.consecutiveFailures = baseline == nil ? 0 : 2
      page.failureNotified = baseline != nil
      for (a, b) in [(blank(first), second), (first, blank(second)), (first, second)] {
        let check = evaluate(page, a, b)
        #expect(check.outcome == .failed(kind: .unstable, detail: "watched region unavailable"))
        #expect(!check.postRecoveryNotice)
      }
    }
  }
}

@Test func rotatingBlockPageComparesOnStatusOnly() {
  let first = refusal("w\nx\ny\nz")
  let second = refusal("p\nq\nr\ns")
  var page = PageSnapshot(addressKey: first.locationKey, mode: .any)
  let start = evaluate(page, first, second)
  #expect(start.outcome == .baselineCaptured(blank(second)))
  #expect(start.newNoise == Noise())
  page.baseline = first
  let check = evaluate(page, first, second)
  #expect(check.outcome == .refusalContinues(blank(second)))
  #expect(!check.postFailureAlert)
  // A readable page that rotates is still unstable.
  let readable = Capture.make(
    status: 200, finalURL: first.finalURL, rawText: "w\nx\ny\nz", rawImages: [])
  page.baseline = readable
  #expect(
    evaluate(
      page, readable,
      Capture.make(status: 200, finalURL: first.finalURL, rawText: "p\nq\nr\ns", rawImages: [])
    ).outcome == .failed(kind: .unstable, detail: ""))
}

@Test func rotatingBlockPageKeepsItsComparableBaseline() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let added = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid/")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    let baseline = refusal("w\nx\ny\nz")
    var page = try #require(
      try store.apply(
        evaluate(added.snapshot(noise: Noise(), userNoise: Noise()), baseline, baseline),
        to: added.id, expectedRevision: 0, at: now))
    #expect(page.baseline == baseline)
    let rotated = evaluate(
      page.snapshot(noise: Noise(), userNoise: Noise()), baseline, refusal("p\nq\nr\ns"))
    page = try #require(try store.apply(rotated, to: added.id, expectedRevision: 0, at: now))
    #expect(page.baseline == baseline)
    #expect(page.consecutiveFailures == 0 && page.openChange == nil && page.status == .refused)
    // The kept baseline still detects a real change in the block page's text.
    let edited = refusal("w\nx\ny\nchanged")
    #expect(evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), edited, edited).outcome == .pending)
  }
}

@Test(arguments: [false, true])
func unverifiedEmptyRefusalAdoptsTextSilently(statusOnly: Bool) throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let added = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid/")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    // Model the actual pre-quality data shape. A newly extracted empty body is comparable.
    let legacy = try StoreJSON.decode(Capture.self, from:
      #"{"status":403,"finalURL":"https://example.invalid/","textLines":[],"imageURLs":[]}"#)
    let old = statusOnly ? blank(legacy) : legacy
    #expect(old.unverifiedEmptyRefusal)
    _ = try store.apply(
      evaluate(added.snapshot(noise: Noise(), userNoise: Noise()), old, old), to: added.id,
      expectedRevision: 0, at: now)
    let page = try #require(try store.page(added.id))
    let empty = refusal("")
    let verified = evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), empty, empty)
    #expect(verified.outcome == .unchanged(rebaseline: empty))
    let current = refusal("synthetic block page\nsynthetic reference")
    let decision = evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), current, current)
    #expect(decision.outcome == .rebased(current, .refusalText))
    #expect(!decision.postFailureAlert && !decision.postRecoveryNotice)
    let after = try #require(
      try store.apply(decision, to: added.id, expectedRevision: 0, at: now))
    #expect(after.baseline == current && after.openChange == nil && after.pendingSince == nil)
    #expect(after.status == .refused)
    #expect(try store.events(pageID: added.id).map(\.text).contains("Now reads the page's text"))
    // Another status is not an upgrade of the same refusal.
    #expect(
      evaluate(page.snapshot(noise: Noise(), userNoise: Noise()), refusal("x", status: 429), refusal("x", status: 429))
        .outcome == .refusalContinues(refusal("x", status: 429)))
  }
}

@Test func refusalTextChangeIsConfirmedLikeAnyPage() {
  let baseline = refusal("a\nb\nc\nd")
  let current = refusal("a\nb\nc\ne")
  let now = Date(timeIntervalSince1970: 1000)
  var page = PageSnapshot(addressKey: baseline.locationKey, mode: .any, baseline: baseline)
  #expect(evaluate(page, baseline, baseline).outcome == .unchanged(rebaseline: nil))
  #expect(evaluate(page, current, current, at: now).outcome == .pending)
  page.confirmation = evaluate(page, current, current, at: now).confirmation.stamped(at: now)
  let d = Comparison.difference(from: baseline, to: current, noise: Noise())
  #expect(!d.isEmpty)
  var projected = current
  projected.singleDocument = nil
  #expect(evaluate(page, current, current, at: now.addingTimeInterval(60)).outcome == .changed(projected, d))
}

@Test func textDisappearsOnRefusalPage() {
  let baseline = refusal("keep\nthe phrase here")
  let current = refusal("keep")
  let now = Date(timeIntervalSince1970: 1000)
  var page = PageSnapshot(
    addressKey: baseline.locationKey, mode: .textDisappears, phrase: "phrase", baseline: baseline)
  #expect(evaluate(page, current, current, at: now).outcome == .pending)
  page.confirmation = evaluate(page, current, current, at: now).confirmation.stamped(at: now)
  guard case .changed(let capture, let d) = evaluate(
    page, current, current, at: now.addingTimeInterval(60)
  ).outcome else {
    Issue.record("expected a confirmed change")
    return
  }
  #expect(capture == current && d.phrase == .disappeared && d.watchedText == "phrase")
}

@Test func refusalToReadableBehavesAsBefore() {
  let blocked = refusal("synthetic block page")
  let readable = Capture.make(
    status: 200, finalURL: blocked.finalURL, rawText: "synthetic block page", rawImages: [])
  var page = PageSnapshot(addressKey: blocked.locationKey, mode: .any, baseline: blocked)
  // Anything-change alerts when the page starts loading, even if its text matches the block page.
  #expect(evaluate(page, readable, readable).outcome == .pending)
  page.mode = .textAppears
  page.phrase = "block"
  #expect(evaluate(page, readable, readable).outcome == .rebased(readable, .firstReadableText))
  page.mode = .any
  page.baseline = readable
  #expect(evaluate(page, blocked, blocked).outcome == .failed(kind: .http, detail: "403"))
}

@Test func refusedSentenceUsesTextWhenTheBaselineHasIt() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    func refusedPage(_ mode: WatchMode, _ text: String) throws -> PageRecord {
      let added = try store.addPage(
        name: "Synthetic", url: #require(URL(string: "https://example.invalid/")), mode: mode,
        phrase: mode == .any ? nil : "phrase", intervalSeconds: nil, at: now)
      let c = refusal(text)
      return try #require(
        try store.apply(
          evaluate(added.snapshot(noise: Noise(), userNoise: Noise()), c, c), to: added.id,
          expectedRevision: 0, at: now))
    }
    func sentence(_ page: PageRecord) -> String {
      Copy.statusSentence(for: page, relativeTime: "just now")
    }
    #expect(
      sentence(try refusedPage(.textDisappears, "the phrase"))
        == "The site answers with an error page (HTTP 403). Still says “phrase”. Checked just now. The first normal response starts a new phrase baseline without an alert.")
    #expect(
      sentence(try refusedPage(.textAppears, "other text"))
        == "The site answers with an error page (HTTP 403). Doesn't say “phrase” yet. Checked just now. The first normal response starts a new phrase baseline without an alert.")
    #expect(
      sentence(try refusedPage(.any, "block text"))
        == "The site answers with an error page (HTTP 403). Tripwire reads it and alerts when it changes or the page loads normally.")
    let nothingToRead =
      "The site answers HTTP 403 with nothing to read. Tripwire alerts when that changes; a site that keeps refusing Tripwire will not."
    #expect(sentence(try refusedPage(.any, "")) == nothingToRead)
    for mode in [WatchMode.textAppears, .textDisappears] {
      #expect(sentence(try refusedPage(mode, "")) ==
        "The site answers HTTP 403 with nothing to read. The first normal response starts a new phrase baseline without an alert.")
    }
  }
}
@Test func checkResultNamesEveryOutcome() {
  let capture = refusal("synthetic")
  let cases: [(CheckOutcome, String)] = [
    (.unchanged(rebaseline: nil), "no change"), (.refusalContinues(capture), "no change"),
    (.changed(capture, Difference()), "changed"), (.changeUpdated(capture, Difference()), "changed"),
    (.stillChanged(capture), "changed"), (.pending, "looks different, confirming"),
    (.awaitingConfirmation, "looks different, confirming"),
    (.failed(kind: .timeout, detail: "synthetic"), "couldn't check"),
    (.baselineCaptured(capture), "started watching"),
    (.rebased(capture, .returnedToAddress), "started watching"), (.reverted, "changed back"),
  ]
  for (outcome, result) in cases { #expect(Copy.checkResult(outcome) == result) }
}

@Test(arguments: [true, false])
func recoveryProjectsOnlyRepeatedContentAndConfirmsRefusalReturn(seen: Bool) throws {
  try withScratchDirectory { home in
    let database = TripwirePaths(home: home).database
    let store = try Store.open(database, mode: .readWrite)
    var now = Date(timeIntervalSince1970: 1000)
    let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")),
      mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    @discardableResult func visit(_ text: String, _ status: Int = 403) throws -> PageRecord {
      now.addTimeInterval(60)
      let reopened = try Store.open(database, mode: .readWriteExisting)
      let p = try #require(try reopened.page(page.id))
      let c = refusal(text, status: status)
      let decision = evaluate(p.snapshot(noise: Noise(), userNoise: Noise()), c, c, at: now)
      return try #require(try reopened.apply(decision, to: p.id, expectedRevision: p.revision, at: now))
    }
    try visit("blocked")
    try visit("changed refusal")
    let first = try visit("changed refusal")
    #expect(first.openChange?.difference.addedLines == ["changed refusal"])
    #expect(try store.noticeHeads().first?.episode == first.openChange?.episode)
    #expect(try visit("blocked\nA", 201).openChange == first.openChange)
    #expect(try visit("blocked\nA", 200).openChange == first.openChange)
    let recovered = try visit("blocked\nB", 200)
    #expect(recovered.openChange?.difference.addedLines == ["blocked"])
    #expect(try store.noticeHeads().first?.episode == recovered.openChange?.episode)
    #expect(recovered.openChange?.capture?.textLines == ["blocked"])
    #expect(recovered.openChange?.difference.removedLines == [])
    if seen {
      try store.markAllSeen(at: now)
      #expect(try store.noticeHeads().isEmpty)
      let accepted = try #require(try store.page(page.id))
      #expect(accepted.baseline == recovered.openChange?.capture)
      #expect(accepted.pendingSince == nil && accepted.confirmation == ConfirmationState())
    } else {
      let updated = try visit("blocked\nB", 200)
      #expect(updated.openChange?.difference.addedLines == ["blocked", "B"])
      #expect(try visit("blocked").openChange == updated.openChange)
      #expect(try visit("blocked\nB", 200).pendingSince == nil)
      #expect(try visit("blocked", 429).failureKind == .unstable)
      #expect(try visit("other").openChange == updated.openChange)
      #expect(try visit("blocked").openChange == updated.openChange)
      #expect(try visit("blocked").openChange == nil)
    }
  }
}

@Test func extractionFailureCannotProveAbsence() throws {
  let baseline = refusal("Label\nTarget")
  let empty = refusal("")
  let fallback = blank(empty)
  var page = PageSnapshot(addressKey: baseline.locationKey, mode: .textDisappears, phrase: "Target", baseline: baseline)
  #expect(evaluate(page, empty, empty).outcome == .pending)
  for (a, b) in [(empty, fallback), (fallback, empty)] {
    #expect(evaluate(page, a, b).outcome == .refusalContinues(fallback))
    page.openChange = Difference()
    if case .failed(.unstable, _) = evaluate(page, a, b).outcome {} else { Issue.record("Card lost") }
    page.openChange = nil
  }
  page.options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [], requiredText: "Label"))
  if case .failed(.unstable, _) = evaluate(page, baseline, fallback).outcome {} else { Issue.record("Missing label") }
}

@Test(arguments: [WatchMode.textAppears, .textDisappears])
func verifiedEmptyRefusalSupportsBothPhraseDirections(mode: WatchMode) throws {
  try withScratchDirectory { home in
    let db = TripwirePaths(home: home).database
    var now = Date(timeIntervalSince1970: 1000)
    let store = try Store.open(db, mode: .readWrite)
    let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid/")),
      mode: mode, phrase: "Target", intervalSeconds: nil, at: now)
    func visit(_ text: String) throws -> PageRecord {
      let reopened = try Store.open(db, mode: .readWriteExisting)
      let watch = try #require(try reopened.page(page.id))
      now = try #require(watch.nextCheckAt)
      let c = refusal(text)
      let check = evaluate(watch.snapshot(noise: Noise(), userNoise: Noise()), c, c, at: now)
      return try #require(try reopened.apply(check, to: page.id, expectedRevision: watch.revision, at: now))
    }
    let initial = mode == .textAppears ? "" : "Target"
    let next = mode == .textAppears ? "Target" : ""
    let start = try visit(initial)
    #expect(start.baseline == refusal(initial))
    let pending = try visit(next)
    #expect(pending.pendingSince == now && pending.baseline == start.baseline)
    let card = try #require(try visit(next).openChange)
    #expect(card.difference.phrase == (mode == .textAppears ? .appeared : .disappeared))
    #expect(try visit(initial).openChange == card)
    #expect(try visit(initial).openChange == nil)
  }
}

@Test func pairedSignInEvidencePrecedesRefusalAndComparison() throws {
  let url = "https://example.invalid"
  var page = PageSnapshot(addressKey: "web://example.invalid", mode: .any)
  func capture(_ control: AccountControl?, form: Bool? = false, path: String = "", status: Int = 200,
               quality: Capture.Quality = .complete, text: String = "Synthetic") -> Capture {
    var c = Capture.make(status: status, finalURL: url + path, rawText: text, rawImages: [], quality: quality)
    c.auth = AuthEvidence(form: form, control: control)
    return c
  }
  func evaluate(_ a: Capture, _ b: Capture? = nil) -> CheckDecision {
    CheckEvaluator.evaluate(page, first: .loaded(a), second: .loaded(b ?? a), beganAt: Date(), failuresBeforeAlert: 1)
  }
  let denied = capture(nil, form: nil, status: 401, quality: .statusOnly)
  #expect(evaluate(denied).outcome == .signInRequired(.unauthorized))
  let guest = capture(.guest)
  let member = capture(.member)
  let absent = capture(.absent)
  let login = capture(.absent, form: true)
  let challenge = capture(nil, form: true, path: "/synthetic")
  #expect(evaluate(challenge).outcome == .signInRequired(.form))
  #expect(evaluate(login).outcome == .baselineCaptured(login))
  #expect(evaluate(guest).outcome == .baselineCaptured(guest))
  #expect(evaluate(login, challenge).outcome == .failed(kind: .unstable, detail: ""))
  #expect(evaluate(denied, member).outcome == .failed(kind: .unstable, detail: ""))
  #expect(evaluate(capture(nil, form: true, path: "/test", status: 0)).outcome == .failed(kind: .unstable, detail: ""))
  #expect(member == guest)
  #expect(try StoreJSON.decode(Capture.self, from: StoreJSON.encode(member)).auth.control == nil)
  page.baseline = member
  page.auth.learned = .member
  #expect(evaluate(guest).outcome == .signInRequired(.guest))
  #expect(evaluate(login).outcome == .signInRequired(.form))
  #expect(evaluate(guest, member).outcome == .unchanged(rebaseline: nil))
  #expect(evaluate(capture(.member, form: true)).outcome == .unchanged(rebaseline: nil))
  page.cookieLoss = true
  #expect(evaluate(absent).auth.possible)
  #expect(!evaluate(capture(nil)).auth.possible)
  #expect(!evaluate(capture(.absent, form: nil)).auth.possible)
  #expect(!evaluate(capture(.absent, text: "")).auth.possible)
  #expect(!evaluate(capture(.absent, path: "/other")).auth.possible)
  #expect(evaluate(capture(.member, form: true)).outcome == .signInRequired(.form))
  var missing = capture(nil, form: true, quality: .incomplete)
  #expect(evaluate(missing).outcome == .failed(kind: .unstable, detail: "incomplete page"))
  missing.auth.missingTarget = true
  #expect(evaluate(missing, login).outcome == .signInRequired(.form))
  page.auth.episode = .init(.form)
  page.cookieLoss = false
  for c in [absent, capture(nil), capture(.member, text: ""), capture(.member, path: "/third"), missing,
            capture(.member, status: 403), capture(.member, form: nil)] {
    #expect(evaluate(c).outcome == .signInRequired(.unverified))
  }
  #expect(evaluate(member, denied).outcome == .signInRequired(.unverified))
  #expect(evaluate(member).outcome == .unchanged(rebaseline: nil))
  page.baseline = capture(.member, path: "/old")
  #expect(evaluate(member).outcome == .rebased(member, .returnedToAddress))
  page.openChange = Difference()
  guard case .failed(.unstable, let detail) = evaluate(member).outcome else { Issue.record("Open card must survive"); return }
  #expect(detail == "the destination or response changed. Choose “Dismiss false alert” to keep the baseline. You can also mark the change as seen or start fresh")
  page.options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [], requiredText: "Required"))
  #expect(evaluate(capture(.member, text: "Required"), member).outcome == .signInRequired(.unverified))
}

@Test func imageOnlyRecoveryRequiresEvidenceBeforeOmissionRepair() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let url = try #require(URL(string: "https://example.invalid"))
    var now = Date(timeIntervalSince1970: 2000)
    for rules in [RegionRules(watch: "img"), RegionRules(exclude: ["header"]), RegionRules(frames: ["iframe"])] {
      var page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil,
        options: regionOptions(rules), at: now)
      let denied = refusal("", status: 401, path: "")
      func snapshot() -> PageSnapshot { page.snapshot(noise: .init(), userNoise: .init()) }
      func apply(_ sample: Capture) throws {
        now.addTimeInterval(61)
        let check = evaluate(snapshot(), sample, sample, at: now)
        page = try #require(try store.apply(check, to: page.id, expectedRevision: page.revision, at: now))
      }
      try apply(denied)
      #expect(page.auth.episode?.latest == .unauthorized)
      var good = Capture.make(status: 200, finalURL: url.absoluteString, rawText: "",
        rawImages: ["https://example.invalid/asset"])
      good.auth = .init(form: false, control: .absent)
      good.auth.readable = true
      for variant in 0...3 {
        var bad = good
        switch variant {
        case 0: bad.auth.readable = false
        case 1: bad.imageURLs = []
        case 2: bad.auth.form = true
        default: bad.auth.control = .guest
        }
        #expect(evaluate(snapshot(), bad, good).outcome == .signInRequired(.unverified))
        #expect(evaluate(snapshot(), good, bad).outcome == .signInRequired(.unverified))
        try apply(bad)
        #expect(page.auth.episode != nil && page.baseline == nil)
      }
      var control = snapshot()
      control.mode = .textAppears
      #expect(evaluate(control, good, good).outcome == .signInRequired(.unverified))
      control = snapshot()
      control.options = .init()
      #expect(evaluate(control, good, good).outcome == .signInRequired(.unverified))
      control.options = regionOptions(rules, required: "Missing")
      #expect(evaluate(control, good, good).outcome == .signInRequired(.unverified))
      try apply(good)
      #expect(page.auth.episode == nil && page.baseline == good)
      #expect(page.baseline?.auth.readable == false)
    }
  }
}
