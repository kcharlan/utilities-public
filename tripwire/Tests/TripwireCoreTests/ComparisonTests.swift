import Testing

@testable import TripwireCore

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
