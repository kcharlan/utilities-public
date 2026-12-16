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
  Capture(status: c.status, finalURL: c.finalURL, textLines: [], imageURLs: [])
}
private func evaluate(
  _ page: PageSnapshot, _ a: Capture, _ b: Capture, at began: Date = .now
) -> CheckDecision {
  CheckEvaluator.evaluate(
    page, first: .loaded(a), second: .loaded(b), beganAt: began, failuresBeforeAlert: 1)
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

@Test func emptyRefusalBaselineAdoptsTextSilently() throws {
  try withScratchDirectory { home in
    let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let added = try store.addPage(
      name: "Synthetic", url: #require(URL(string: "https://example.invalid/")), mode: .any,
      phrase: nil, intervalSeconds: nil, at: now)
    let old = refusal("")
    _ = try store.apply(
      evaluate(added.snapshot(noise: Noise(), userNoise: Noise()), old, old), to: added.id,
      expectedRevision: 0, at: now)
    let page = try #require(try store.page(added.id))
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
  #expect(evaluate(page, current, current, at: now.addingTimeInterval(60)).outcome == .changed(current, d))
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
        == "The site answers with an error page (HTTP 403). Still says “phrase”. Checked just now")
    #expect(
      sentence(try refusedPage(.textAppears, "other text"))
        == "The site answers with an error page (HTTP 403). Doesn't say “phrase” yet. Checked just now")
    #expect(
      sentence(try refusedPage(.any, "block text"))
        == "The site answers with an error page (HTTP 403). Tripwire reads it and alerts when it changes or the page loads normally.")
    let nothingToRead =
      "The site answers HTTP 403 with nothing to read. Tripwire alerts when that changes; a site that keeps refusing Tripwire will not."
    for mode in [WatchMode.any, .textAppears, .textDisappears] {
      #expect(sentence(try refusedPage(mode, "")) == nothingToRead)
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
    #expect(try visit("blocked\nA", 201).openChange == first.openChange)
    #expect(try visit("blocked\nA", 200).openChange == first.openChange)
    let recovered = try visit("blocked\nB", 200)
    #expect(recovered.openChange?.difference.addedLines == ["blocked"])
    #expect(recovered.openChange?.capture?.textLines == ["blocked"])
    #expect(recovered.openChange?.difference.removedLines == [])
    if seen {
      try store.markAllSeen(at: now)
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
