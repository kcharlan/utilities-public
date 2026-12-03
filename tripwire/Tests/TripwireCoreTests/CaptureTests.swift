import Testing

@testable import TripwireCore

@Test func capturesNormalizeContentAndRefusals() {
  let c = Capture.make(
    status: 200, finalURL: "https://example.invalid/a",
    rawText: "  alpha \t beta\n\n" + String(repeating: "x", count: 501),
    rawImages: ["https://example.invalid/i?q=1#f", "data:x"])
  #expect(c.textLines == ["alpha beta", String(repeating: "x", count: 500)])
  #expect(c.imageURLs == ["https://example.invalid/i"])
  // A refusal keeps its readable content (changed in 0.1.1; refusals were captured empty).
  let refusal = Capture.make(
    status: 403, finalURL: "https://example.invalid/", rawText: " block \n page ",
    rawImages: ["https://example.invalid/b.png?x=1"])
  #expect(refusal.isRefusal)
  #expect(refusal.textLines == ["block", "page"])
  #expect(refusal.imageURLs == ["https://example.invalid/b.png"])
  #expect(
    Capture.make(
      status: 200, finalURL: "https://example.invalid/",
      rawText: Array(repeating: "x", count: 20001).joined(separator: "\n"), rawImages: []
    ).textLines.count == 20000)
}
@Test func pageAddressNormalizesLandings() throws {
  let a = try #require(PageAddress.validate(" http://EXAMPLE.invalid:80/path/?a=1#x "))
  let b = try #require(PageAddress.validate("https://example.invalid/path?a=1"))
  let c = try #require(PageAddress.validate("https://example.invalid/path?a=2"))
  #expect(PageAddress.locationKey(a) == PageAddress.locationKey(b))
  #expect(PageAddress.locationKey(b) != PageAddress.locationKey(c))
  #expect(PageAddress.validate("https://user@example.invalid/") == nil)
  #expect(PageAddress.validate("example.invalid") == nil)
}
@Test func imageLimitsAndQueryLandings() throws {
  let prefix = "https://example.invalid/"
  let valid = prefix + String(repeating: "x", count: Capture.maxImageURLBytes - prefix.utf8.count)
  let long = valid + "x"
  let c = Capture.make(
    status: 200, finalURL: "https://example.invalid", rawText: "",
    rawImages: [valid, long] + Array(repeating: "https://example.invalid/i?rotates=1", count: 20001)
  )
  #expect(c.imageURLs.count == Capture.maxLines)
  #expect(c.imageURLs.first == valid)
  #expect(!c.imageURLs.contains(long))
  #expect(c.imageURLs.last == "https://example.invalid/i")
  let a = try #require(PageAddress.validate("https://example.invalid:444/a?b=1&c=2"))
  let b = try #require(PageAddress.validate("https://example.invalid:444/a?c=2&b=1"))
  #expect(PageAddress.locationKey(a) != PageAddress.locationKey(b))
}
