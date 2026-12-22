import Foundation
import TripwireTestSupport
import Testing

@testable import TripwireCore

@Test func deliveryHintsAreVerifiedBeforeFlatteningAndNeverStored() throws {
  let line = "Delivering  to Synthetic " + String(repeating: "0", count: 5)
  let body = "Intro\r\n\r\n" + line + "\n"
  let path = ["header:1:header", "a:2:"]
  func make(_ docs: [String], index: Int = 2, raw: String? = nil, route: [String]? = nil) -> Capture {
    .make(status: 200, finalURL: "https://example.invalid", documents: docs, rawImages: [],
          policy: .init(), deliveryHint: .init(line: raw ?? line, index: index, path: route ?? path))
  }
  let good = make([body])
  #expect(good.hasDeliveryProof)
  #expect(!make([body], index: 1).hasDeliveryProof)
  #expect(!make([body], raw: collapseWhitespace(line)).hasDeliveryProof)
  #expect(!make([body], route: ["button:1:"]).hasDeliveryProof)
  #expect(!make([body], route: Array(repeating: "nav:1:nav", count: 33)).hasDeliveryProof)
  #expect(make([body, "Deliver together"]).hasDeliveryProof)
  for other in [line, "Deliver to", "Delivering to Invalid!", "Deliver to Synthetic 1",
                "Deliver to: Synthetic", "Delivering to—Synthetic"] {
    #expect(!make([body, other]).hasDeliveryProof)
    #expect(!make([body + other]).hasDeliveryProof)
  }
  let restored = try JSONDecoder().decode(Capture.self, from: JSONEncoder().encode(good))
  #expect(good == restored && !restored.hasDeliveryProof)
  let full = body + String(repeating: "Item\n", count: Capture.maxLines - 2)
  #expect(make([full]).hasDeliveryProof)
  #expect(make([full + "Extra"]).quality == .incomplete)
  #expect(!make([full + "Extra"]).hasDeliveryProof)
}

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
  #expect(try StoreJSON.decode(WatchOptions.self, from: "{}") == WatchOptions())
  let a = try #require(PageAddress.validate(" http://EXAMPLE.invalid:80/path/?a=1#x "))
  let b = try #require(PageAddress.validate("https://example.invalid/path?a=1"))
  let c = try #require(PageAddress.validate("https://example.invalid/path?a=2"))
  #expect(PageAddress.locationKey(a) == PageAddress.locationKey(b))
  #expect(PageAddress.locationKey(b) != PageAddress.locationKey(c))
  #expect(PageAddress.validate("https://user@example.invalid/") == nil)
  #expect(PageAddress.validate("example.invalid") == nil)
  let policy = try #require(WatchOptions(ignoredPageQueryNames: ["v"], retainedImageQueryNames: [], requiredText: nil))
  func key(_ suffix: String) throws -> String {
    PageAddress.locationKey(try #require(PageAddress.validate("https://example.invalid/" + suffix)), options: policy)
  }
  #expect(try key("?v=1#/watch") == key("#/watch"))
  #expect(try key("#/watch") != key("#/login"))
  #expect(try key("#!watch") != key("#!login"))
  #expect(try key("?id=A&v=2&id=B") == key("?id=A&id=B"))
  #expect(try key("?id=A&id=B") != key("?id=B&id=A"))
  #expect(try key("?V=1") != key(""))
}
@Test func imageLimitsAndQueryLandings() throws {
  let prefix = "https://example.invalid/"
  let policy = try #require(WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: ["id"], requiredText: nil))
  let images = Capture.make(status: 200, finalURL: prefix, rawText: "",
    rawImages: ["i?id=A&v=x", "i?v=y&id=B#x"].map { prefix + $0 }, options: policy)
  #expect(images.imageURLs == [prefix + "i?id=A", prefix + "i?id=B"])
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

@Test func oldHashLandingRetiresStaleEvidenceOnRead() throws {
  try withScratchDirectory { home in
    let db = TripwirePaths(home: home).database
    let store = try Store.open(db, mode: .readWrite)
    let now = Date(timeIntervalSince1970: 1000)
    let url = try #require(URL(string: "https://example.invalid/#/watch"))
    let page = try store.addPage(name: "Synthetic", url: url, mode: .any, phrase: nil, intervalSeconds: nil, at: now)
    let load = LoadResult.loaded(.make(status: 200, finalURL: url.absoluteString, rawText: "Heading", rawImages: []))
    let decision = CheckEvaluator.evaluate(page.snapshot(noise: Noise(), userNoise: Noise()),
      first: load, second: load, beganAt: now, failuresBeforeAlert: 3)
    _ = try store.apply(decision, to: page.id, expectedRevision: page.revision, at: now)
    try store.run("UPDATE pages SET automatic_noise_location_key='web://example.invalid'")
    for source in ["auto", "user"] {
      try store.run("INSERT INTO noise(page_id,kind,value,source,added_at) VALUES(?,'text',?,?,?)",
        [.int(page.id), .text(source), .text(source), .date(now)])
    }
    let reopened = try Store.open(db, mode: .readWriteExisting)
    let repaired = try #require(try reopened.page(page.id))
    #expect(repaired.revision == page.revision + 1 && repaired.nextCheckAt == now)
    #expect(repaired.baseline?.finalURL == url.absoluteString && repaired.automaticNoiseLocationKey == nil)
    #expect(try store.noise(pageID: page.id).map(\.source) == [.user])
    #expect(try store.page(page.id) == repaired)
  }
}

@Test func overflowIsIncompleteAndSuffixIdentitySurvivesCoding() throws {
  let prefix = String(repeating: "x", count: Capture.maxLineLength)
  func capture(_ text: String, _ images: [String] = []) -> Capture {
    .make(status: 200, finalURL: "https://example.invalid", rawText: text, rawImages: images)
  }
  let clipped = capture(prefix + "A")
  #expect(clipped != capture(prefix + "B"))
  #expect(try StoreJSON.decode(Capture.self, from: StoreJSON.encode(clipped)) == clipped)
  #expect(capture(String(repeating: "x\n", count: Capture.maxLines + 1)).quality == .incomplete)
  #expect(capture("", ["https://example.invalid/" + String(repeating: "x", count: Capture.maxImageURLBytes)]).quality == .incomplete)
  #expect(capture("", Array(repeating: "https://example.invalid/i", count: Capture.maxLines + 1)).quality == .incomplete)
}

func regionOptions(_ rules: RegionRules = .init(scope: .selectedRegions,
    watches: [.init(selector: "#one"), .init(selector: "#two")]), required: String? = nil) -> WatchOptions {
  WatchOptions(ignoredPageQueryNames: [], retainedImageQueryNames: [], requiredText: required, regions: rules)!
}

func regions(_ one: String, _ two: String, images: [[String]] = [[], []], status: Int = 200) -> Capture {
  Capture.make(status: status, finalURL: "https://example.invalid", documents: [one, two],
    rawImages: images.flatMap { $0 }, policy: .init(options: regionOptions(), phrase: "Needle"),
    documentRegions: [0, 1], imageRegions: images.enumerated().flatMap { repeatElement($0, count: $1.count) })
}

@Test func legacyAndExtendedRegionDefinitions() throws {
  struct Old: Codable, Equatable {
    var watch: String?
    var frames, exclude: [String]
  }
  for old in [Old(frames: [], exclude: []), Old(frames: ["iframe"], exclude: []),
              Old(frames: [], exclude: [".ad"]), Old(watch: "main", frames: [], exclude: [".ad"])] {
    let rules = try StoreJSON.decode(RegionRules.self, from: StoreJSON.encode(old))
    #expect(rules.scope == (old == Old(frames: [], exclude: []) ? .entirePage : .selectedRegions))
    #expect(rules.exclusions.allSatisfy { $0.global })
    #expect(try StoreJSON.decode(Old.self, from: StoreJSON.encode(rules)) == old)
  }
  var rules = regionOptions().regions
  rules.exclusions = [.init(selector: ".ad", frames: ["iframe"], signatures: [
    .init(localName: "iframe", role: "absent"), .init(localName: "div", role: "group")])]
  for scope in [RegionRules.Scope.entirePage, .selectedRegions] {
    rules.scope = scope
    let json = try StoreJSON.encode(rules)
    #expect(try StoreJSON.decode(RegionRules.self, from: json) == rules)
    #expect(throws: (any Error).self) { try StoreJSON.decode(Old.self, from: json) }
    let options = regionOptions(rules)
    #expect(options != WatchOptions())
    #expect(options.sameEffectiveDefinition(as: WatchOptions()) == (scope == .entirePage))
    #expect(options.effectiveRegions.hasExplicitRoots == (scope == .selectedRegions))
  }
  for json in [#"{"version":2,"scope":"entirePage","watch":[],"exclude":[]}"#,
               #"{"version":1,"scope":"selectedRegions","watch":[],"exclude":[]}"#,
               #"{"frames":[" "],"exclude":[]}"#] {
    #expect(throws: (any Error).self) { try StoreJSON.decode(RegionRules.self, from: json) }
  }
}

@Test func aggregateFilteringAndSearchBoundaries() throws {
  let long = String(repeating: "X", count: 501)
  let sample = regions(" \nA\n\nB", long + " Needle", images: [["data:x"], ["https://example.invalid/a?q"]])
  #expect(sample.lineRegions == [0, 0, 1] && sample.imageRegions == [1])
  #expect(sample.match("Needle") == true)
  #expect(try StoreJSON.decode(Capture.self, from: StoreJSON.encode(sample)) == sample)
  #expect(regions(String(repeating: "a\n", count: Capture.maxLines), "b").quality == .incomplete)
  for indices: [Int]? in [nil, [0], [0, 2], [-1, 1], [1, 0], [0, 0]] {
    let invalid = Capture.make(status: 200, finalURL: sample.finalURL, documents: ["a", "b"], rawImages: [],
      policy: .init(options: regionOptions()), documentRegions: indices, imageRegions: [])
    #expect(invalid.quality == .incomplete)
  }
}
