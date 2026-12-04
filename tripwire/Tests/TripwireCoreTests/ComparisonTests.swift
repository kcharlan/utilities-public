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
