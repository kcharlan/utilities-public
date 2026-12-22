import JavaScriptCore
import Testing

@testable import TripwireCore

@Test func similarLineLanguageIsLiteralAndBounded() throws {
  let key = "Fixed.* [Heading] Alpha Beta 99"
  let t = try #require(LineTemplate.words(key, range: 2...3))
  #expect(t.prefix == "Fixed.* [Heading] " && t.suffix == " 99")
  for field in ["Écho", "E\u{301}cho O’Zed", "Test-Alpha", "A.B", "D'Zed", String(repeating: "Z", count: 80)] {
    #expect(t.matches(t.prefix + field + t.suffix))
  }
  for field in ["", "Test2", "A..B", "A?", ".A", "A-", "A/B", "Alpha  Beta", String(repeating: "Z", count: 81)] {
    #expect(!t.matches(t.prefix + field + t.suffix))
  }
  #expect(!t.matches("FixedXYZ [Heading] Beta 99"))
  #expect(!t.matches("fixed.* [Heading] Beta 99"))
  #expect(!t.matches("Fixed.* [Heading] Beta 98"))
  #expect(LineTemplate.words("A B Example", range: 2...2) == nil)
  #expect(LineTemplate.words("Synthetic1 X2 Alpha", range: 2...2) == nil)
  #expect(LineTemplate.words("Synthetic [2Heading] Alpha", range: 2...2) == nil)
  #expect(LineTemplate.words("Synthetic 2X Heading Alpha", range: 3...3) != nil)
  #expect(LineTemplate.words("Fixed Heading ends in 01:23 Alpha", range: 5...5) == nil)
  #expect(LineTemplate.words("Fixed Heading " + String(repeating: "A", count: 486), range: 0...0) == nil)
  let digits = String(repeating: "0", count: 5)
  let delivery = try #require(LineTemplate.delivery("Delivering   to Alpha Beta " + digits))
  #expect(delivery.matches("Delivering to Delta " + digits))
  for bad in ["Deliver to Alpha", "Delivering to A1", "Delivering to A B C D E F G", "Delivering to A.",
              "Delivering to A/B", "Delivering to $A", "Delivering to " + String(repeating: "A", count: 75)] {
    #expect(!delivery.matches(bad + " " + digits))
  }
  #expect(!delivery.matches("Delivering to Alpha " + digits + " extra"))
  #expect(!delivery.matches("Delivering to Alpha " + String(repeating: "０", count: 5)))
}


@Test(arguments: ["...", "…"])
func deliveryEllipsisOnlyEndsTheLastLocationWord(marker: String) throws {
  let digits = String(repeating: "0", count: 5)
  let rule = try #require(LineTemplate.delivery("Delivering to Synthetic Alpha " + digits))
  let short = "Delivering to Synthetic Al" + marker + " " + digits
  #expect(LineTemplate.delivery(short) == rule)
  #expect(rule.matches(short))
  #expect(!rule.matches("Deliver to Synthetic Al" + marker + " " + digits))
  #expect(!rule.matches(short + "0"))
  #expect(LineTemplate.words(short, range: 2...3) == nil)
  for invalid in [marker, "Alpha " + marker, "Al" + marker + " Beta", "Al" + marker + "pha",
                  "Al." + marker, "Al" + marker + marker, "Al-" + marker, "A B C D E F G" + marker] {
    #expect(!rule.matches("Delivering to " + invalid + " " + digits))
  }
  let limit = String(repeating: "A", count: 74 - marker.count) + marker + " " + digits
  #expect(rule.matches("Delivering to " + limit))
  #expect(!rule.matches("Delivering to A" + limit))
}

@Test(arguments: ["...", "…"])
func existingDeliveryRuleFiltersTruncatedAdditionsAndRemovals(marker: String) throws {
  let full = deliverySample("Alpha", body: ["Stable"])
  let short = deliverySample("Be" + marker, body: ["Stable"])
  #expect(short.hasDeliveryProof)
  let key = full.textLines[0]
  let rule = LineRule(id: .init(), landing: full.locationKey, source: .card(key: key, id: 1, revision: 0),
                      template: try #require(LineTemplate.delivery(key)))
  for (baseline, current) in [(full, short), (short, full)] {
    var page = PageSnapshot(addressKey: full.locationKey, mode: .any, baseline: baseline)
    page.lineRules.manual = [rule]
    let check = CheckEvaluator.evaluate(page, first: .loaded(current), second: .loaded(current),
                                        beganAt: .init(timeIntervalSince1970: 1000), failuresBeforeAlert: 3)
    #expect(check.outcome == .unchanged(rebaseline: nil))
  }
}

@Test(arguments: [true, false])
func similarLineGuardAndScope(delivery: Bool) throws {
  let digits = String(repeating: "0", count: 5)
  func line(_ field: String) -> String {
    delivery ? "Deliver to \(field) \(digits)" : "Synthetic Heading \(field)"
  }
  let key = line("Alpha")
  let template = try #require(delivery ? LineTemplate.delivery(key) : LineTemplate.words(key, range: 2...2))
  func load(_ lines: [String], _ suffix: String = "") -> Capture {
    imageCapture([], text: lines.joined(separator: "\n"), url: "https://example.invalid/" + suffix)
  }
  let base = load([key, line("Beta"), line("Gamma"), "Same"])
  let rule = LineRule(id: .init(), landing: base.locationKey, source: .card(key: key, id: 1, revision: 0),
    template: template)
  var page = PageSnapshot(addressKey: base.locationKey, mode: .any, baseline: base)
  page.lineRules.manual = [rule]
  func evaluate(_ first: Capture, _ second: Capture) -> CheckDecision {
    CheckEvaluator.evaluate(page, first: .loaded(first), second: .loaded(second),
      beganAt: .init(timeIntervalSince1970: 1000), failuresBeforeAlert: 3)
  }
  #expect(evaluate(base, load(["Same"])).outcome == .failed(kind: .unstable, detail: ""))
  let stable = [key, line("Beta"), "Same"]
  let noisy = load(stable + ["A", "B", "C"])
  page.baseline = noisy
  #expect(evaluate(noisy, load(stable)).retrySplit)
  let small = load([key, "Same"])
  let changed = load([line("Delta"), "Same"])
  page.baseline = small
  let split = evaluate(small, changed)
  #expect(split.newNoise.text == [key, line("Delta")] && !split.retrySplit)
  #expect(evaluate(changed, changed).outcome == .unchanged(rebaseline: nil))
  page.lineRules.manual = []
  #expect(evaluate(changed, changed).outcome == .pending)
  page.lineRules.manual = [rule]
  page.openCapture = load([key, "Same"], "elsewhere")
  #expect(evaluate(changed, changed).outcome == .pending)
  page.openCapture = nil
  page.mode = .textAppears
  page.phrase = "Delta"
  #expect(evaluate(changed, changed).outcome == .pending)
}

@Test func comparisonUsesBagsAndReportsCounts() {
  let a = Capture.make(
    status: 200, finalURL: "https://example.invalid", rawText: "one\none\ntwo", rawImages: [])
  let b = Capture.make(
    status: 201, finalURL: "https://example.invalid", rawText: "two\nthree\none", rawImages: [])
  let d = Comparison.difference(from: a, to: b, noise: Noise())
  #expect(d.addedLines == ["three"])
  #expect(d.removedLines == ["one"])
  #expect(d.summary == "1 line added, 1 removed, status changed from 200 to 201")
  #expect(Comparison.noise(between: a, and: b).text == ["one", "three"])
  #expect(Comparison.contains(b, phrase: "TWO  THREE"))
}

private func imageCapture(
  _ images: [String], text: String = "t", status: Int = 200, url: String = "https://example.invalid/"
) -> Capture {
  Capture.make(
    status: status, finalURL: url, rawText: text,
    rawImages: images.map { "https://example.invalid/\($0).jpg" })
}
private func imageURL(_ name: String) -> String { "https://example.invalid/\(name).jpg" }

@Test func omissionInOneLoadLearnsNoImageNoise() {
  let full = imageCapture(["a", "b", "c"])
  let short = imageCapture(["a"])
  #expect(Comparison.noise(between: full, and: short).images.isEmpty)
  #expect(Comparison.noise(between: short, and: full).images.isEmpty)
  #expect(Comparison.noise(between: imageCapture([]), and: full).images.isEmpty)
}
@Test func swappedImagesAreLearnedAsNoise() {
  let a = imageCapture(["a", "b"])
  let b = imageCapture(["a", "c"])
  #expect(Comparison.noise(between: a, and: b).images == [imageURL("b"), imageURL("c")])
}
@Test func textNoiseIsUnchangedByImageOmission() {
  let a = imageCapture(["a", "b"], text: "one\ntwo")
  let b = imageCapture(["a"], text: "one\nthree")
  #expect(Comparison.noise(between: a, and: b).text == ["two", "three"])
  #expect(Comparison.noise(between: a, and: b).images.isEmpty)
  let c = imageCapture(["a", "c"], text: "one\nthree")
  #expect(Comparison.noise(between: a, and: c).text == ["two", "three"])
}
@Test func restoringOmittedImagesAppendsFirstLoadsExtras() {
  let a = imageCapture(["a", "b", "c"], text: "first")
  let b = imageCapture(["a"], text: "second", status: 201, url: "https://example.invalid/b")
  let restored = Comparison.restoringOmittedImages(from: a, into: b)
  #expect(restored.imageURLs == [imageURL("a"), imageURL("b"), imageURL("c")])
  #expect(restored.textLines == b.textLines)
  #expect(restored.status == 201)
  #expect(restored.finalURL == "https://example.invalid/b")
}
@Test func restoringOmittedImagesLeavesOtherCasesAlone() {
  let swap = imageCapture(["a", "c"])
  #expect(Comparison.restoringOmittedImages(from: imageCapture(["a", "b"]), into: swap) == swap)
  let same = imageCapture(["a", "b"])
  #expect(Comparison.restoringOmittedImages(from: same, into: same) == same)
  let superset = imageCapture(["a", "b", "c"])
  #expect(Comparison.restoringOmittedImages(from: imageCapture(["a"]), into: superset) == superset)
}

@Test func matchingUsesWholeDocumentsAndLegacyIgnoresRemainBroad() throws {
  let preview = String(repeating: "x", count: Capture.maxLineLength)
  let options = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [],
    requiredText: "Other label"))
  func capture(_ docs: [String]) -> Capture {
    .make(status: 200, finalURL: "https://example.invalid", documents: docs, rawImages: [],
      policy: .init(options: options, phrase: "find me"))
  }
  let wrapped = capture([preview + " find\nME", "Other\nlabel"])
  let frames = capture([preview + " find", "ME", "Other", "label"])
  #expect(wrapped.textLines == frames.textLines)
  #expect(wrapped.match("find me") == true && wrapped.match("Other label") == true)
  #expect(frames.match("find me") == false && frames.match("Other label") == false)
  #expect(frames.match("other definition") == nil)
  let change = capture([preview + " lost\nME", "Other\nlabel"])
  let diff = Comparison.difference(from: wrapped, to: change, noise: Noise())
  #expect(diff.addedLines == [preview] && diff.removedLines == [preview])
  #expect(Set(diff.keys(.text)).count == 2)
  #expect(Comparison.difference(from: wrapped, to: change, noise: Noise(text: [preview])).isEmpty)
}

@Test func legacyPreviewAdoptionKeepsOtherValues() throws {
  let preview = String(repeating: "x", count: Capture.maxLineLength)
  let old = try StoreJSON.decode(Capture.self, from:
    #"{"status":200,"finalURL":"https://example.invalid","textLines":["\#(preview)","Original"],"imageURLs":[]}"#)
  #expect(old.recordedQuality == nil && old.match("Original") == nil)
  func current(_ suffix: String) -> Capture {
    .make(status: 200, finalURL: old.finalURL, rawText: preview + suffix + "\nNew", rawImages: [])
  }
  #expect(old.seedingPreviews(current("A"), current("B")) == nil)
  let adopted = try #require(old.seedingPreviews(current("A"), current("A")))
  #expect(adopted.textLines == old.textLines && adopted.digests == current("A").digests)
  #expect(adopted.recordedQuality == nil && current("A").recordedQuality == .complete)
  let duplicate = Capture(status: 200, finalURL: old.finalURL, textLines: [preview, preview], imageURLs: [])
  let one = try #require(duplicate.seedingPreviews(current("A"), current("A")))
  #expect(one.seedingPreviews(current("A"), current("A")) == one)
  let removal = Comparison.difference(from: one, to: current("A"), noise: Noise())
  #expect(removal.keys(.text).last == "")
}

@Test func projectionCannotAssertSingleDocumentProvenance() throws {
  let frames = Capture.make(status: 200, finalURL: "https://example.invalid",
    documents: ["first", "second"], rawImages: [], policy: .init(phrase: "first second"))
  #expect(frames.match("first second") == false)
  let projection = Capture.projected(status: frames.status, finalURL: frames.finalURL,
    identities: frames.identities, images: [])
  #expect(projection.match("first second") == nil)
  let reopened = try StoreJSON.decode(Capture.self, from: StoreJSON.encode(projection))
  #expect(reopened.match("first second") == nil)
}

@Test func timerGrammarMatchesJavaScriptAndKeepsRawSearch() throws {
  let js = try #require(JSContext())
  js.evaluateScript(Countdown.settlingScript)
  let settle = try #require(js.objectForKeyedSubscript("settledText"))
  for label in ["Ends in ", "TIME LEFT: ", "remaining:", "Countdown : "] {
    for duration in ["01:59", "123:45:56", "1 hr 23 min 4 sec", "5 seconds", "3H 2m 1s",
                     "1 hour 2 minutes 3 seconds", "3 hours 1 minute 1 second"] {
      let line = "Qty 4 " + label + duration + " price 23.50"
      let expected = "Qty 4 " + label + "⟨timer⟩ price 23.50"
      #expect(Countdown.normalized(line) == expected)
      #expect(settle.call(withArguments: [line])?.toString() == expected)
      let c = Capture.make(status: 200, finalURL: "https://example.invalid", rawText: line, rawImages: [])
      #expect(Comparison.contains(c, phrase: duration))
      #expect(!Comparison.contains(c, phrase: "⟨timer⟩"))
    }
  }
  for line in ["Ends in 60:00", "Remaining 12:60", "remaining 2 miles", "Ends in 12:10:99",
               "Ends in 2030-01-02", "Remaining stock 2 min", "Duration 23 seconds",
               "Pretime left 2 hr", "Remaining 2.5 hours", "Countdown expired"] {
    #expect(Countdown.normalized(line) == line)
    #expect(settle.call(withArguments: [line])?.toString() == line)
  }
  #expect(settle.call(withArguments: ["Show at 14:00"])?.toString() == "Show at ⟨clock⟩")
  for (text, expected) in [("Clock:12:34", "Clock:⟨clock⟩"), ("Updated:01:02:03", "Updated:⟨clock⟩"),
                           ("Broken:1:2:12:34", "Broken:1:2:12:34"), ("11:12:13:14", "11:12:13:14")] {
    #expect(Countdown.normalized(text) == text)
    #expect(settle.call(withArguments: [text])?.toString() == expected)
  }
  for prefix in ["", String(repeating: "Z", count: 501) + " "] {
    func c(_ text: String) -> Capture {
      .make(status: 200, finalURL: "https://example.invalid", rawText: prefix + text, rawImages: [])
    }
    for (a,b) in [("Show at 14:00", "Show at 15:00"), ("Duration 2 min", "Duration 3 min"),
                  ("Ends in 00:01", "Expired"), ("Ends in 1 min price 5", "Ends in 2 min price 6"),
                  ("Ends in 3 sec 2030-01-01", "Ends in 2 sec 2030-01-02")] {
      #expect(!Comparison.difference(from: c(a), to: c(b), noise: Noise()).isEmpty)
    }
  }
}

@Test func duplicateMovesAndOmissionsAreRegional() {
  let url = "https://example.invalid/a", other = "https://example.invalid/b"
  let long = String(repeating: "X", count: 501)
  let base = regions("A\nA\nEnds in 01:23\n" + long, "A", images: [[url, url], [url]])
  let moved = regions("A\nEnds in 01:22", "A\nA\n" + long, images: [[url], [url, url]])
  let d = Comparison.difference(from: base, to: moved, noise: .init())
  #expect(d.rowRegions == [1, 1, 0, 0, 1, 0])
  #expect(d.keys(.text) == [base.identities[0], base.identities[3], base.identities[0], base.identities[3]])
  #expect(d.keys(.image) == [url, url])
  let ignored = Noise(text: ["A", base.identities[3]], images: [url])
  #expect(Comparison.difference(from: base, to: moved, noise: ignored).isEmpty)
  // Exact ignores apply before countdown grouping. Ignoring the old reading exposes the new one.
  let exact = Comparison.difference(from: base, to: moved, noise: .init(text: Set(base.identities), images: [url]))
  #expect(exact.addedLines == ["Ends in 01:22"] && exact.rowRegions == [0])
  let mixed = regions("", "", images: [[url], [other]])
  let repaired = Comparison.restoringOmittedImages(from: base, into: mixed)
  #expect(repaired.imageURLs == [url, url, other] && repaired.imageRegions == [0, 0, 1])
  #expect(Comparison.noise(between: base, and: mixed).images == [url, other])
}
