import Foundation
import Testing

@testable import TripwireCore

func syntheticLinkOptions() throws -> WatchOptions {
  let rule = try StoreJSON.decode(LinkRule.self, from: """
    {"version":1,"scope":["main","feed"],"rows":"children","role":"first","origin":"https://fixture.invalid",
    "path":["entry",""],"index":1,"kind":"digits","ignoreQuery":false}
    """)
  return try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [], requiredText: nil,
    scrolling: .stayAtTop, linkRule: rule))
}

func syntheticLinks(_ ids: [Int]) -> [String] { ids.map { "https://fixture.invalid/entry/\($0)" }.sorted() }

func syntheticLinkCapture(_ ids: [Int], _ options: WatchOptions) throws -> Capture {
  var sample = try #require(Capture.links(status: 200, finalURL: "https://fixture.invalid/feed",
    keys: syntheticLinks(ids), listText: nil, policy: .init(options: options)))
  sample.auth = AuthEvidence(form: false, control: .member)
  sample.auth.readable = true
  return sample
}

@Test func linkConfirmationRetainsOnlyContinuousAdditionsAndCapsOpenCards() throws {
  let now = Date(timeIntervalSince1970: 1000)
  var page = PageSnapshot(addressKey: "web://fixture.invalid/feed", mode: .newLinks)
  page.options = try syntheticLinkOptions()
  page.baseline = try syntheticLinkCapture([0], page.options)
  page.seenLinks = Set(syntheticLinks([0, 1]))
  func check(_ ids: [Int], _ elapsed: Double, other: [Int]? = nil) throws -> CheckDecision {
    let a = try syntheticLinkCapture(ids, page.options)
    let b = try syntheticLinkCapture(other ?? ids, page.options)
    return CheckEvaluator.evaluate(page, first: .loaded(a), second: .loaded(b),
      beganAt: now.addingTimeInterval(elapsed), failuresBeforeAlert: 2)
  }
  #expect(try check([1], 0).outcome == .unchanged(rebaseline: nil))
  page.confirmation = try check([1, 2, 3], 0).confirmation.stamped(at: now)
  let early = try check([2, 4], 59)
  #expect(early.outcome == .pending)
  page.confirmation = early.confirmation.stamped(at: now.addingTimeInterval(59))
  #expect(try check([2, 4], 59).outcome == .awaitingConfirmation)
  let result = try check([2, 3, 4], 60)
  guard case .changed(let capture, let diff) = result.outcome else { Issue.record("Missing card"); return }
  #expect(capture.linkKeys == syntheticLinks([2]) && diff.addedLinks == capture.linkKeys)
  #expect(!diff.isEmpty && diff.summary == "1 link added")
  #expect(result.confirmation.candidates.map(\.since) == [nil, now.addingTimeInterval(59)])
  #expect(result.disputed == nil && result.newNoise == .init() && result.diagnosticSample == nil)
  page.confirmation = result.confirmation.stamped(at: now.addingTimeInterval(60))
  page.openChange = diff
  page.openCapture = capture
  let mismatch = try check([3], 120, other: [4])
  guard case .failed = mismatch.outcome else { Issue.record("Disagreement accepted"); return }
  #expect(mismatch.linkInventory == nil && mismatch.confirmation == .init())
  #expect(try check([1], 120).outcome == .stillChanged(capture))
  let full = try syntheticLinkCapture(Array(10..<510), page.options)
  page.openChange?.addedLinks = full.linkKeys
  page.openCapture = full
  let overflow = try check([3], 120)
  #expect(overflow.linkInventory == syntheticLinks([3]))
  guard case .failed(_, let detail) = overflow.outcome else {
    Issue.record("Oversized card accepted"); return
  }
  #expect(detail.contains("Review the open change"))
}

func deliverySample(_ name: String, body: [String] = [], status: Int = 200,
                    url: String = "https://example.invalid", hint: Bool = true,
                    label: String = "Deliver to", path: String = "button:1:", policy: CapturePolicy = .init()) -> Capture {
  let line = label + " Synthetic" + name + " " + String(repeating: "0", count: 5)
  return .make(status: status, finalURL: url, documents: [([line] + body).joined(separator: "\n")],
    rawImages: [], policy: policy, deliveryHint: hint ? .init(line: line, index: 0, path: ["nav:1:nav", path]) : nil)
}

@Test func deliveryWindowAndEligibility() throws {
  let now = Date(timeIntervalSince1970: 1000)
  let base = deliverySample("One")
  var page = PageSnapshot(addressKey: base.locationKey, mode: .any, baseline: base)
  func check(_ a: Capture, _ b: Capture? = nil) -> CheckDecision {
    CheckEvaluator.evaluate(page, first: .loaded(a), second: .loaded(b ?? a), beganAt: now, failuresBeforeAlert: 3)
  }
  let other = deliverySample("Two")
  #expect(check(other).lineRules.delivery == nil)
  page.lineRules = check(base).lineRules
  #expect(page.lineRules.delivery?.checks == 1)
  page.lineRules = check(base, other).lineRules
  for _ in 0..<5 { page.lineRules = check(base).lineRules }
  page.lineRules = check(base, other).lineRules
  #expect(page.lineRules.delivery?.checks == 6 && page.lineRules.delivery?.activation == nil)
  let active = check(other, base)
  #expect(active.lineRules.delivery?.activation == .splits)
  #expect(active.newNoise.text.count == 2 && !active.retrySplit && active.disputed == Noise())
  page.lineRules = active.lineRules
  // A proven move invalidates the anchor even though the check still fails as redirected.
  let moved = deliverySample("Two", url: "https://elsewhere.invalid")
  let unverified = deliverySample("Two", url: moved.finalURL, hint: false)
  let redirect = check(moved)
  #expect(redirect.outcome == .failed(kind: .redirected, detail: moved.finalURL))
  #expect(redirect.lineRules.delivery == nil)
  let uncertain = check(moved, unverified)
  #expect(uncertain.outcome == redirect.outcome)
  #expect(uncertain.lineRules.delivery?.activation == .splits)
  #expect(uncertain.lineRules.delivery?.filtering == false && uncertain.lineRules.delivery?.checks == 0)
  for sample in [deliverySample("Two", hint: false), deliverySample("Two", status: 403),
                 Capture.make(status: 200, finalURL: base.finalURL, rawText: "Body", rawImages: [], quality: .incomplete)] {
    let result = check(sample)
    #expect(result.lineRules.delivery?.checks == 0)
    #expect(result.lineRules.delivery?.activation == .splits && result.lineRules.delivery?.filtering == false)
  }
  #expect(check(deliverySample("Two", label: "Delivering to")).lineRules.delivery == nil)
  #expect(check(deliverySample("Two", path: "button:2:")).lineRules.delivery == nil)
  page.openChange = Difference()
  #expect(check(other).lineRules.delivery?.filtering == false)
  page.openCapture = other
  #expect(check(other).lineRules.delivery?.filtering == false)
  page.openCapture = base
  page.openChange?.removedLines = base.textLines
  #expect(check(other).lineRules.delivery?.filtering == false)
  page.openChange = nil
  page.openCapture = nil
  page.lineRules.manual = [LineRule(id: UUID(), landing: base.locationKey,
    source: .card(key: base.textLines[0], id: 1, revision: 1),
    template: try #require(LineTemplate.delivery(base.textLines[0])))]
  #expect(check(other).lineRules.delivery?.filtering == false)
  page.lineRules = active.lineRules
  page.baseline = other
  #expect(check(other).lineRules.delivery == nil)
  page.baseline = base
  page.options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [], requiredText: "Required"))
  #expect(check(other).outcome == .failed(kind: .unstable, detail: "required text missing"))
  page.options = .init()
  page.mode = .textAppears
  page.phrase = "SyntheticTwo"
  page.lineRules = .init()
  #expect(check(other).lineRules.delivery == nil)
}

@Test func deliveryMovePrecedesFailedGuards() throws {
  let body = ["Required", "First", "Second", "Third"]
  let options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [], requiredText: "Required"))
  let policy = CapturePolicy(options: options)
  let base = deliverySample("One", body: body, policy: policy)
  for missing in [true, false] {
    var page = PageSnapshot(addressKey: base.locationKey, mode: .any, baseline: base)
    page.options = options
    var now = Date(timeIntervalSince1970: 1000)
    func check(_ a: Capture, _ b: Capture? = nil) -> CheckOutcome {
      now.addTimeInterval(61)
      let result = CheckEvaluator.evaluate(page, first: .loaded(a), second: .loaded(b ?? a),
                                           beganAt: now, failuresBeforeAlert: 3)
      page.lineRules = result.lineRules
      page.confirmation = result.confirmation.stamped(at: now)
      return result.outcome
    }
    for name in ["One", "Two", "Three"] { _ = check(deliverySample(name, body: body, policy: policy)) }
    #expect(page.lineRules.delivery?.filtering == true)
    if missing {
      let moved = deliverySample("One", path: "button:2:", policy: policy)
      #expect(check(moved) == .failed(kind: .unstable, detail: "required text missing"))
    } else {
      let first = deliverySample("One", body: body, label: "Delivering to", policy: policy)
      let second = deliverySample("One", body: ["Required"], label: "Delivering to", policy: policy)
      #expect(check(first, second) == .failed(kind: .unstable, detail: ""))
    }
    #expect(page.lineRules.delivery == nil)
    let replacement = deliverySample("Four", body: body, policy: policy)
    #expect(check(replacement) == .pending)
    guard case .changed(_, let difference) = check(replacement) else {
      Issue.record("Stable replacement did not confirm after a proven control change")
      continue
    }
    #expect(difference.addedLines == [replacement.textLines[0]])
    #expect(difference.removedLines == [base.textLines[0]])
  }
}

@Test func deliveryCannotMoveTheInstabilityGuard() {
  let now = Date(timeIntervalSince1970: 1000)
  for count in [2, 3] {
    let body = (0..<count).map { "Item \($0)" }
    let base = deliverySample("One", body: body)
    var page = PageSnapshot(addressKey: base.locationKey, mode: .any, baseline: base)
    func compare(_ a: Capture, _ b: Capture) -> CheckDecision {
      CheckEvaluator.evaluate(page, first: .loaded(a), second: .loaded(b), beganAt: now, failuresBeforeAlert: 3)
    }
    for name in ["One", "Two", "Three"] {
      let sample = deliverySample(name, body: body)
      page.lineRules = compare(sample, sample).lineRules
    }
    #expect(page.lineRules.delivery?.filtering == true)
    let result = compare(base, deliverySample("Two"))
    if count == 3 { #expect(result.outcome == .failed(kind: .unstable, detail: "")) }
    else { #expect(result.outcome == .unchanged(rebaseline: nil)) }
  }
}

@Test func errorBeforeReadable() {
  func capture(_ status: Int) -> Capture {
    Capture.make(status: status, finalURL: "https://example.invalid/", rawText: "Error", rawImages: [])
  }
  for baseline in [nil, capture(403), capture(200)] {
    for status in [404, 410] {
      let c = capture(status)
      let page = PageSnapshot(addressKey: c.locationKey, mode: .textDisappears, phrase: "Home", baseline: baseline)
      let result = CheckEvaluator.evaluate(page, first: .loaded(c), second: .loaded(c),
        beganAt: Date(timeIntervalSince1970: 1000), failuresBeforeAlert: 3)
      #expect(result.outcome == .failed(kind: .http, detail: String(status)))
    }
  }
}

@Test func confirmationIsLandingSpecificAndDueAtDeadline() {
  let base = Capture.make(
    status: 200, finalURL: "https://example.invalid/", rawText: "old", rawImages: [])
  let current = Capture.make(
    status: 200, finalURL: "https://example.invalid/", rawText: "new", rawImages: [])
  let now = Date(timeIntervalSince1970: 1000)
  var page = PageSnapshot(addressKey: base.locationKey, mode: .any, baseline: base)
  let pending = CheckEvaluator.evaluate(page, first: .loaded(current), second: .loaded(current),
    beganAt: now, failuresBeforeAlert: 3)
  page.confirmation = pending.confirmation.stamped(at: now)
  #expect(
    CheckEvaluator.evaluate(
      page, first: .loaded(current), second: .loaded(current), beganAt: now.addingTimeInterval(59),
      failuresBeforeAlert: 3
    ).outcome == .awaitingConfirmation)
  if case .changed = CheckEvaluator.evaluate(
    page, first: .loaded(current), second: .loaded(current), beganAt: now.addingTimeInterval(60),
    failuresBeforeAlert: 3
  ).outcome {
  } else {
    Issue.record("expected confirmed change")
  }
  page.confirmation.landing = "other"
  #expect(
    CheckEvaluator.evaluate(
      page, first: .loaded(current), second: .loaded(current), beganAt: now.addingTimeInterval(60),
      failuresBeforeAlert: 3
    ).outcome == .pending)
}
@Test func failureAndRecoveryBookkeeping() {
  let c = Capture.make(
    status: 200, finalURL: "https://example.invalid", rawText: "ok", rawImages: [])
  var p = PageSnapshot(addressKey: c.locationKey, mode: .any, baseline: c)
  p.consecutiveFailures = 2
  #expect(
    CheckEvaluator.evaluate(
      p, first: .failed(.timeout), second: nil, beganAt: .now, failuresBeforeAlert: 3
    ).postFailureAlert)
  p.failureNotified = true
  #expect(
    CheckEvaluator.evaluate(
      p, first: .loaded(c), second: .loaded(c), beganAt: .now, failuresBeforeAlert: 3
    ).postRecoveryNotice)
}
@Test func refusalRecoveryAndLandingNoise() {
  let entered = "https://example.invalid/"
  let redirect = "https://example.invalid/redirect"
  func capture(_ url: String, _ status: Int, _ text: String) -> Capture {
    Capture.make(status: status, finalURL: url, rawText: text, rawImages: [])
  }
  let readable = capture(redirect, 200, "a\nb\nc\nd")
  let refusal = capture(entered, 403, "")
  var page = PageSnapshot(
    addressKey: capture(entered, 200, "").locationKey, mode: .any, baseline: readable)
  #expect(
    CheckEvaluator.evaluate(
      page, first: .loaded(refusal), second: .loaded(refusal), beganAt: .now, failuresBeforeAlert: 3
    ).outcome == .failed(kind: .http, detail: "403"))
  page.baseline = capture(redirect, 403, "")
  #expect(
    CheckEvaluator.evaluate(
      page, first: .loaded(refusal), second: .loaded(refusal), beganAt: .now, failuresBeforeAlert: 3
    ).outcome == .refusalContinues(refusal))
  let recovered = capture(entered, 200, "a\nb\nc\nd")
  #expect(
    CheckEvaluator.evaluate(
      page, first: .loaded(recovered), second: .loaded(recovered), beganAt: .now,
      failuresBeforeAlert: 3
    ).outcome == .pending)
  page.mode = .textAppears
  page.phrase = "a"
  #expect(
    CheckEvaluator.evaluate(
      page, first: .loaded(recovered), second: .loaded(recovered), beganAt: .now,
      failuresBeforeAlert: 3
    ).outcome == .rebased(recovered, .firstReadableText))
  page.baseline = readable
  page.mode = .any
  let a = capture(entered, 200, "x\ny\nz\na")
  let b = capture(entered, 200, "p\nq\nr\na")
  #expect(
    CheckEvaluator.evaluate(
      page, first: .loaded(a), second: .loaded(b), beganAt: .now, failuresBeforeAlert: 3
    ).outcome == .failed(kind: .unstable, detail: ""))
  page.automaticNoiseLocationKey = readable.locationKey
  page.noise = Noise(text: ["x", "y", "z", "p", "q", "r"])
  #expect(
    CheckEvaluator.evaluate(
      page, first: .loaded(a), second: .loaded(b), beganAt: .now, failuresBeforeAlert: 3
    ).outcome == .failed(kind: .unstable, detail: ""))
}
@Test func newOnlyNoiseDoesNotTriggerGuard() {
  let baseline = Capture.make(
    status: 200, finalURL: "https://example.invalid", rawText: "a\nb\nc\nd", rawImages: [])
  let a = Capture.make(
    status: 200, finalURL: "https://example.invalid", rawText: "a\nb\nc\nd\nx\ny", rawImages: [])
  let b = Capture.make(
    status: 200, finalURL: "https://example.invalid", rawText: "a\nb\nc\nd\np\nq", rawImages: [])
  let page = PageSnapshot(addressKey: baseline.locationKey, mode: .any, baseline: baseline)
  let decision = CheckEvaluator.evaluate(
    page, first: .loaded(a), second: .loaded(b), beganAt: .now, failuresBeforeAlert: 3)
  #expect(decision.outcome == .unchanged(rebaseline: nil))
  #expect(decision.newNoise.text == ["x", "y", "p", "q"])
}
@Test func textModesRearmAndRecoverAfterRefusal() {
  func c(_ text: String, status: Int = 200) -> Capture {
    Capture.make(status: status, finalURL: "https://example.invalid", rawText: text, rawImages: [])
  }
  let present = c("the phrase")
  let absent = c("other")
  var page = PageSnapshot(
    addressKey: present.locationKey, mode: .textDisappears, phrase: "phrase", baseline: absent)
  // Rearming used to accept a single check. Require the same direction twice.
  let now = Date(timeIntervalSince1970: 1000)
  for (mode, base, next) in [(WatchMode.textDisappears, absent, present), (.textAppears, present, absent)] {
    page.mode = mode
    page.baseline = base
    let load = LoadResult.loaded(next)
    let first = CheckEvaluator.evaluate(page, first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
    #expect(first.outcome == .pending)
    page.confirmation = first.confirmation.stamped(at: now)
    #expect(CheckEvaluator.evaluate(page, first: load, second: load, beganAt: now.addingTimeInterval(60),
      failuresBeforeAlert: 3).outcome == .unchanged(rebaseline: next))
  }
  page.baseline = c("", status: 403)
  #expect(
    CheckEvaluator.evaluate(
      page, first: .loaded(present), second: .loaded(present), beganAt: .now, failuresBeforeAlert: 3
    ).outcome == .rebased(present, .firstReadableText))
  page.mode = .textDisappears
  #expect(
    CheckEvaluator.evaluate(
      page, first: .loaded(present), second: .loaded(present), beganAt: .now, failuresBeforeAlert: 3
    ).outcome == .rebased(present, .firstReadableText))
}
@Test func rebaseLearnsOnlyAfterNoiseGuard() {
  func c(_ path: String, _ text: String) -> Capture {
    Capture.make(
      status: 200, finalURL: "https://example.invalid\(path)", rawText: text, rawImages: [])
  }
  let baseline = c("/redirect", "baseline")
  let first = c("/", "a\nb\nc\nd\nrotating")
  let second = c("/", "a\nb\nc\nd\nreplacement")
  let page = PageSnapshot(addressKey: first.locationKey, mode: .any, baseline: baseline)
  let learned = CheckEvaluator.evaluate(
    page, first: .loaded(first), second: .loaded(second), beganAt: .now, failuresBeforeAlert: 3)
  // Only text seen in both samples seeds a new landing.
  guard case .rebased(let accepted, .returnedToAddress) = learned.outcome else {
    Issue.record("Expected rebase"); return
  }
  #expect(accepted.textLines == ["a", "b", "c", "d"])
  #expect(learned.diagnosticSample == second)
  #expect(learned.newNoise.text == ["rotating", "replacement"])
  let unstable = c("/", "other\nnew\ncontent\nelse")
  let rejected = CheckEvaluator.evaluate(
    page, first: .loaded(first), second: .loaded(unstable), beganAt: .now, failuresBeforeAlert: 3)
  #expect(rejected.outcome == .failed(kind: .unstable, detail: ""))
  #expect(rejected.newNoise == Noise())
}
@Test func evaluatorCoversLoadAndOpenChangeBranches() {
  func c(_ path: String = "/", _ status: Int = 200, _ text: String = "old") -> Capture {
    Capture.make(
      status: status, finalURL: "https://example.invalid\(path)", rawText: text, rawImages: [])
  }
  let old = c()
  let changed = c("/", 200, "new")
  let refused = c("/", 403)
  let now = Date(timeIntervalSince1970: 1000)
  var page = PageSnapshot(addressKey: old.locationKey, mode: .any)
  func evaluate(_ a: LoadResult, _ b: LoadResult?) -> CheckDecision {
    CheckEvaluator.evaluate(page, first: a, second: b, beganAt: now, failuresBeforeAlert: 1)
  }
  #expect(evaluate(.loaded(old), .loaded(old)).outcome == .baselineCaptured(old))
  #expect(evaluate(.loaded(refused), .loaded(refused)).outcome == .baselineCaptured(refused))
  #expect(
    evaluate(.loaded(old), .loaded(c("/", 201))).outcome == .failed(kind: .unstable, detail: ""))
  #expect(
    evaluate(.loaded(old), .loaded(c("/other"))).outcome == .failed(kind: .unstable, detail: ""))
  #expect(
    evaluate(.loaded(old), .failed(.network("synthetic failure"))).outcome
      == .failed(kind: .network, detail: "synthetic failure"))
  page.baseline = old
  let d = Comparison.difference(from: old, to: changed, noise: Noise())
  page.openChange = d
  page.openCapture = changed
  let reversal = evaluate(.loaded(old), .loaded(old))
  #expect(reversal.outcome == .pending)
  page.confirmation = reversal.confirmation.stamped(at: now.addingTimeInterval(-60))
  #expect(evaluate(.loaded(old), .loaded(old)).outcome == .reverted)
  #expect(evaluate(.loaded(changed), .loaded(changed)).outcome == .stillChanged(changed))
  let newer = c("/", 200, "newer")
  let update = evaluate(.loaded(newer), .loaded(newer))
  #expect(update.outcome == .pending)
  page.confirmation = update.confirmation.stamped(at: now.addingTimeInterval(-60))
  // Projected cards contain confirmed occurrences, potentially from several documents.
  var projected = newer
  projected.singleDocument = nil
  #expect(
    evaluate(.loaded(newer), .loaded(newer)).outcome
      == .changeUpdated(projected, Comparison.difference(from: old, to: newer, noise: Noise())))
  page.failureAcknowledged = true
  #expect(!evaluate(.failed(.timeout), nil).postFailureAlert)
  page.failureAcknowledged = false
  page.failureNotified = true
  #expect(!evaluate(.failed(.timeout), nil).postFailureAlert)
  page.openChange = nil
  page.openCapture = nil
  page.mode = .textDisappears
  page.phrase = "old"
  page.confirmation = evaluate(.loaded(changed), .loaded(changed)).confirmation.stamped(at: now.addingTimeInterval(-60))
  let flip = evaluate(.loaded(changed), .loaded(changed))
  if case .changed(_, let difference) = flip.outcome {
    #expect(difference.phrase == .disappeared && difference.watchedText == "old")
  } else {
    Issue.record("expected phrase flip")
  }
}

private func omissionCapture(_ images: [String]) -> Capture {
  Capture.make(
    status: 200, finalURL: "https://example.invalid/", rawText: "same",
    rawImages: images.map { "https://example.invalid/\($0).jpg" })
}
private let omissionAll = ["a", "b", "c"]
private let omissionSome = ["a"]

@Test func evaluatorTreatsImageOmittedByOneLoadAsPresent() {
  let full = omissionCapture(omissionAll)
  let short = omissionCapture(omissionSome)
  let page = PageSnapshot(addressKey: full.locationKey, mode: .any, baseline: full)
  for (first, second) in [(short, full), (full, short)] {
    let decision = CheckEvaluator.evaluate(
      page, first: .loaded(first), second: .loaded(second), beganAt: .now, failuresBeforeAlert: 3)
    #expect(decision.outcome == .unchanged(rebaseline: nil))
    #expect(decision.newNoise.images.isEmpty)
  }
}
@Test func evaluatorDoesNotLearnImagesMissingFromBaselineAndOneLoad() {
  let full = omissionCapture(omissionAll)
  let short = omissionCapture(omissionSome)
  let now = Date(timeIntervalSince1970: 1000)
  for (first, second) in [(short, full), (full, short)] {
    var page = PageSnapshot(addressKey: short.locationKey, mode: .any, baseline: short)
    let initial = CheckEvaluator.evaluate(
      page, first: .loaded(first), second: .loaded(second), beganAt: now, failuresBeforeAlert: 3)
    #expect(initial.outcome == .pending)
    #expect(initial.newNoise.images.isEmpty)
    page.confirmation = initial.confirmation.stamped(at: now.addingTimeInterval(-CheckEvaluator.confirmationDelay - 1))
    let confirmed = CheckEvaluator.evaluate(
      page, first: .loaded(first), second: .loaded(second), beganAt: now, failuresBeforeAlert: 3)
    guard case .changed(_, let difference) = confirmed.outcome else {
      Issue.record("expected confirmed change")
      continue
    }
    #expect(
      Set(difference.addedImages)
        == [
          "https://example.invalid/b.jpg", "https://example.invalid/c.jpg",
        ])
    #expect(confirmed.newNoise.images.isEmpty)
  }
}
@Test func evaluatorBaselinesUnionOfImagesFromBothLoads() {
  let full = omissionCapture(omissionAll)
  let short = omissionCapture(omissionSome)
  let page = PageSnapshot(addressKey: full.locationKey, mode: .any)
  for (left, right, accepted) in [(["a","a"], ["a"], ["a","a"]),
                                 (["a","a","b"], ["a","c"], ["a"])] {
    for (a, b) in [(left, right), (right, left)] {
      let decision = CheckEvaluator.evaluate(page, first: .loaded(omissionCapture(a)),
        second: .loaded(omissionCapture(b)), beganAt: Date(timeIntervalSince1970: 0), failuresBeforeAlert: 3)
      guard case .baselineCaptured(let result) = decision.outcome else {
        Issue.record("Expected baseline"); continue
      }
      #expect(result.imageURLs == omissionCapture(accepted).imageURLs)
    }
  }
  for (first, second) in [(short, full), (full, short)] {
    let decision = CheckEvaluator.evaluate(
      page, first: .loaded(first), second: .loaded(second), beganAt: .now, failuresBeforeAlert: 3)
    guard case .baselineCaptured(let captured) = decision.outcome else {
      Issue.record("expected baseline")
      continue
    }
    #expect(captured.imageURLs.sorted() == full.imageURLs.sorted())
    #expect(decision.newNoise.images.isEmpty)
  }
}

@Test(arguments: [false, true])
func confirmedAdditionStillAccompaniesPendingRemoval(images: Bool) throws {
  func capture(_ symbols: String) -> Capture {
    Capture.make(status: 200, finalURL: "https://example.invalid",
      rawText: images ? "Heading" : "Heading\n" + symbols.map(String.init).joined(separator: "\n"),
      rawImages: images ? symbols.map { "https://example.invalid/\($0)" } : [])
  }
  let base = capture("X")
  var page = PageSnapshot(addressKey: base.locationKey, mode: .any, baseline: base)
  var now = Date(timeIntervalSince1970: 1000)
  func visit(_ symbols: String) throws -> CheckOutcome {
    now.addTimeInterval(60)
    let load = LoadResult.loaded(capture(symbols))
    let decision = CheckEvaluator.evaluate(page, first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
    let saved = try StoreJSON.encode(decision.confirmation.stamped(at: now))
    page.confirmation = try StoreJSON.decode(ConfirmationState.self, from: saved)
    if case .changed(let projection, let difference) = decision.outcome {
      page.openCapture = projection
      page.openChange = difference
    }
    return decision.outcome
  }
  #expect(try visit("AX") == .pending)
  _ = try visit("A")
  var combined = capture("XA")
  combined.singleDocument = nil
  #expect(page.openCapture == combined)
  // The last observation added A even though that addition is no longer pending.
  #expect(try visit("") == .pending)
  var empty = capture("")
  empty.singleDocument = nil
  #expect(try visit("") == .changeUpdated(empty, Comparison.difference(
    from: base, to: capture(""), noise: Noise())))
}

@Test(arguments: [false, true])
func phraseEligibilityRequiresBothLoads(reverse: Bool) throws {
  let now = Date(timeIntervalSince1970: 1000)
  func capture(_ text: String, status: Int = 200, path: String = "/") -> Capture {
    .make(status: status, finalURL: "https://example.invalid" + path, rawText: text, rawImages: [])
  }
  let present = capture("Label\nHome")
  let absent = capture("Label\na\nb\nc\nd")
  let churn = capture("Label\nw\nx\ny\nz")
  var page = PageSnapshot(addressKey: present.locationKey, mode: .textDisappears, phrase: "Home")
  page.options = try #require(WatchOptions(ignoredPageQueryNames: ["v"], retainedImageQueryNames: [], requiredText: "label"))
  func check(_ a: Capture, _ b: Capture) -> CheckDecision {
    CheckEvaluator.evaluate(page, first: .loaded(reverse ? b : a), second: .loaded(reverse ? a : b),
      beganAt: now, failuresBeforeAlert: 3)
  }
  func unstable(_ a: Capture, _ b: Capture) -> Bool {
    if case .failed(.unstable, _) = check(a, b).outcome { return true }
    return false
  }
  #expect(unstable(present, capture("Sign in")))
  #expect(unstable(capture("Label", status: 0), capture("Label", status: 0)))
  #expect(check(present, absent).outcome == .pending)
  page.baseline = present
  let flip = check(absent, churn)
  #expect(flip.outcome == .pending && flip.newNoise == Noise())
  page.confirmation = flip.confirmation.stamped(at: now.addingTimeInterval(-60))
  let disagreement = check(present, absent)
  #expect(disagreement.outcome == .pending && disagreement.confirmation.candidates.isEmpty)
  guard case .changed(let card, let difference) = check(absent, churn).outcome else {
    Issue.record("Missing disappearance amid unrelated churn")
    return
  }
  page.openCapture = card
  page.openChange = difference
  #expect(check(present, absent).outcome == .pending)
  page.confirmation = disagreement.confirmation
  #expect(unstable(present, absent))
  page.baseline = capture("Label", path: "/other")
  #expect(unstable(present, present))
  page.openChange = nil
  page.openCapture = nil
  #expect(check(present, present).outcome == .rebased(present, .returnedToAddress))
  page.baseline = capture("Label\nHome", path: "/?v=1#/watch")
  let other = capture("Label", path: "/?v=2#/login")
  #expect(check(other, other).outcome == .failed(kind: .redirected, detail: other.finalURL))
  let same = capture("Label\nHome", path: "/?v=2#/watch")
  #expect(check(same, same).outcome == .unchanged(rebaseline: nil))
  page.options = .init()
  page.baseline = present
  #expect(unstable(capture(""), absent))
}

@Test func timerAndQuantity() throws {
  let start = Date(timeIntervalSince1970: 1000)
  for padding in ["", String(repeating: "X", count: 510)] {
    func sample(_ clock: String, _ quantity: Int) -> Capture {
      .make(status: 200, finalURL: "https://example.invalid/", rawText:
        "Ends in \(clock) \(padding) Qty \(quantity)", rawImages: [])
    }
    let base = sample("00:59", 2)
    var page = PageSnapshot(addressKey: base.locationKey, mode: .any, baseline: base)
    func pair(_ a: String, _ b: String, _ count: Int, _ offset: Double) -> CheckDecision {
      CheckEvaluator.evaluate(page, first: .loaded(sample(a, count)), second: .loaded(sample(b, count)),
        beganAt: start.addingTimeInterval(offset), failuresBeforeAlert: 3)
    }
    #expect(pair("3 min", "3 min", 2, 0).outcome == .unchanged(rebaseline: nil))
    let first = pair("00:55", "00:52", 1, 0)
    #expect(first.outcome == .pending)
    page.confirmation = first.confirmation.stamped(at: start)
    guard case .changed(let c, let d) = pair("02:00", "01:57", 1, 61).outcome else {
      Issue.record("Quantity must confirm across a reset"); continue
    }
    #expect(d.addedLines == sample("01:57", 1).textLines)
    #expect(c.identities == sample("01:57", 1).identities)
    page.baseline = c
    #expect(pair("01:30", "01:20", 1, 130).outcome == .unchanged(rebaseline: nil))
  }
}

@Test func timerGuardUsesNormalizedIdentitiesAndRawDiagnostics() {
  func sample(_ tick: Int, omitting: Int) -> Capture {
    .make(status: 200, finalURL: "https://example.invalid",
      rawText: (omitting..<4).map { "Row \($0) Ends in \(tick) seconds" }.joined(separator: "\n"), rawImages: [])
  }
  let base = sample(9, omitting: 0)
  let p = PageSnapshot(addressKey: base.locationKey, mode: .any, baseline: base)
  func check(_ absent: Int) -> CheckDecision {
    CheckEvaluator.evaluate(p, first: .loaded(sample(8, omitting: 0)), second: .loaded(sample(7, omitting: absent)),
      beganAt: Date(timeIntervalSince1970: 1), failuresBeforeAlert: 3)
  }
  #expect(check(0).newNoise.text.count == 8)
  #expect(check(0).disputed == Noise())
  #expect(check(2).outcome == .unchanged(rebaseline: nil))
  #expect(check(2).retrySplit)
  #expect(check(3).outcome == .failed(kind: .unstable, detail: ""))
}

@Test func onlyDisputedCopiesLoseContinuity() {
  let now = Date(timeIntervalSince1970: 1000)
  func load(_ count: Int) -> Capture {
    .make(status: 200, finalURL: "https://example.invalid", rawText:
      "Home" + String(repeating: "\nA", count: count), rawImages: [])
  }
  var page = PageSnapshot(addressKey: load(0).locationKey, mode: .any, baseline: load(0))
  func check(_ a: Int, _ b: Int, _ seconds: Double) -> CheckDecision {
    CheckEvaluator.evaluate(page, first: .loaded(load(a)), second: .loaded(load(b)),
      beganAt: now.addingTimeInterval(seconds), failuresBeforeAlert: 3)
  }
  page.confirmation = check(2, 2, 0).confirmation.stamped(at: now)
  guard case .changed(let c, let d) = check(1, 2, 60).outcome else {
    Issue.record("First copy lost"); return
  }
  #expect(d.addedLines == ["A"])
  page.openCapture = c
  page.openChange = d
  page.confirmation = check(1, 2, 60).confirmation.stamped(at: now.addingTimeInterval(60))
  #expect(check(2, 2, 120).outcome == .pending)
}

@Test(arguments: [false, true])
func recoveryIntentSurvivesAcknowledgement(notified: Bool) {
  let now = Date(timeIntervalSince1970: 1000)
  let c = Capture.make(status: 200, finalURL: "https://example.invalid", rawText: "Intro", rawImages: [])
  let page = PageSnapshot(addressKey: c.locationKey, mode: .any, baseline: c, consecutiveFailures: 1,
    failureAcknowledged: true, failureNotified: notified)
  #expect(!CheckEvaluator.evaluate(page, first: .failed(.timeout), second: nil,
    beganAt: now, failuresBeforeAlert: 1).postFailureAlert)
  #expect(CheckEvaluator.evaluate(page, first: .loaded(c), second: .loaded(c),
    beganAt: now, failuresBeforeAlert: 1).postRecoveryNotice)
}

@Test func regionalConfirmationKeepsIndependentRemovalCompanionsAndGuards() throws {
  let start = Date(timeIntervalSince1970: 2000)
  let baseline = regions("Old", "")
  var page = PageSnapshot(addressKey: baseline.locationKey, mode: .any, baseline: baseline)
  page.options = regionOptions()
  func check(_ a: Capture, _ b: Capture? = nil) -> CheckDecision {
    CheckEvaluator.evaluate(page, first: .loaded(a), second: .loaded(b ?? a), beganAt: start, failuresBeforeAlert: 3)
  }
  let first = check(regions("Rotating", "Stable"))
  page.confirmation = first.confirmation.stamped(at: start.addingTimeInterval(-61))
  let next = check(regions("Replacement", "Stable"))
  guard case .changed(let projection, let diff) = next.outcome else { Issue.record("Expected independent addition"); return }
  #expect(diff.addedLines == ["Stable"] && diff.removedLines.isEmpty && diff.rowRegions == [1])
  #expect(projection.textLines == ["Old", "Stable"] && projection.lineRegions == [0, 1])
  #expect(next.confirmation.candidates.count == 2)
  page.baseline = nil
  let stable = String(repeating: "Stable\n", count: 12)
  #expect(check(regions("A\nB\nC\nD", stable), regions("X\nY\nZ\nW", stable)).outcome ==
    .failed(kind: .unstable, detail: "region 1 did not settle"))
  let a = "https://example.invalid/a", b = "https://example.invalid/b"
  guard case .baselineCaptured(let initial) = check(regions("Common", "", images: [[a, a], [a]]),
    regions("Common", "", images: [[a], [b]])).outcome else { Issue.record("Expected baseline"); return }
  #expect(initial.imageURLs == [a, a] && initial.imageRegions == [0, 0])
  page.mode = .textAppears
  page.phrase = "Needle"
  page.baseline = regions("Needle", "Second")
  page.confirmation = .init()
  #expect(check(regions("First", "Needle")).outcome == .unchanged(rebaseline: nil))
}
