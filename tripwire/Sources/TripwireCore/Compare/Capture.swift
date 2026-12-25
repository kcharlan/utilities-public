import CryptoKit
import Foundation

public enum WatchMode: String, Codable, Sendable {
  case any, textDisappears, textAppears, newLinks
  public var isPhrase: Bool { self == .textAppears || self == .textDisappears }
}
public enum PageAddress {
  public static func validate(_ text: String) -> URL? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let c = URLComponents(string: trimmed), let scheme = c.scheme?.lowercased(),
      ["http", "https"].contains(scheme), let host = c.host, !host.isEmpty,
      c.user == nil, c.password == nil, let url = c.url
    else { return nil }
    return url
  }
  public static func locationKey(_ url: URL, options: WatchOptions = .init()) -> String {
    guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let host = c.host?.lowercased(), let scheme = c.scheme?.lowercased()
    else { return url.absoluteString }
    let port = c.port
    let authority =
      (port == nil || (scheme == "http" && port == 80) || (scheme == "https" && port == 443))
      ? "web://\(host)" : "\(scheme)://\(host):\(port!)"
    var path = c.percentEncodedPath
    if path.hasSuffix("/") { path.removeLast() }
    if !options.ignoredPageQueryNames.isEmpty {
      c.filterQuery { !options.ignoredPageQueryNames.contains($0) }
    }
    let fragment = c.percentEncodedFragment ?? ""
    let route = fragment.hasPrefix("/") || fragment.hasPrefix("!") ? "#" + fragment : ""
    return authority + path + (c.percentEncodedQuery.map { "?" + $0 } ?? "") + route
  }
}
public struct Capture: Codable, Equatable, Sendable {
  enum CodingKeys: CodingKey {
    case lineRegions, imageRegions, regionCount, linkKeys
    case status, finalURL, textLines, imageURLs, incompleteReason, matches, singleDocument, digests, timerKeys, recordedQuality
  }
  public internal(set) var linkKeys: [String]?

  public static func links(status: Int, finalURL: String, keys: [String], listText: String?,
                           policy: CapturePolicy, reason: String? = nil) -> Capture? {
    guard let rule = policy.options.linkRule, rule.validInventory(keys),
      PageAddress.validate(finalURL) != nil, !policy.needsSearch || listText != nil else { return nil }
    var result = make(status: status, finalURL: finalURL, documents: [], rawImages: [],
      policy: policy, searchSegments: listText.map { [$0] }, reason: reason)
    result.linkKeys = keys
    return result
  }
  public internal(set) var lineRegions: [Int]?
  public internal(set) var imageRegions: [Int]?
  public internal(set) var regionCount: Int?

  static func validIndices(_ indices: [Int]?, length: Int, count: Int) -> Bool {
    if count == 1 { return indices == nil }
    guard let indices, indices.count == length else { return false }
    return indices.allSatisfy { (0..<count).contains($0) } &&
      zip(indices, indices.dropFirst()).allSatisfy { $0 <= $1 }
  }

  func validRegions(_ count: Int) -> Bool {
    regionCount == (count > 1 ? count : nil) &&
      Self.validIndices(lineRegions, length: textLines.count, count: count) &&
      Self.validIndices(imageRegions, length: imageURLs.count, count: count)
  }

  // Partition once per operation. Preserve empty roots so later indices never shift.
  var slices: [Capture] {
    guard let count = regionCount, let lineRegions, let imageRegions else { return [self] }
    var lines = Array(repeating: [String](), count: count), images = lines
    for (i, key) in zip(lineRegions, identities) { lines[i].append(key) }
    for (i, url) in zip(imageRegions, imageURLs) { images[i].append(url) }
    return (0..<count).map { i in
      Self.projected(status: status, finalURL: finalURL, identities: lines[i], images: images[i], sources: [self])
    }
  }

  static func joining(_ slices: [Capture]) -> Capture {
    if slices.count == 1 { return slices[0] }
    var result = projected(status: slices[0].status, finalURL: slices[0].finalURL,
      identities: slices.flatMap(\.identities), images: slices.flatMap(\.imageURLs), sources: slices)
    result.regionCount = slices.count
    result.lineRegions = slices.enumerated().flatMap { repeatElement($0, count: $1.textLines.count) }
    result.imageRegions = slices.enumerated().flatMap { repeatElement($0, count: $1.imageURLs.count) }
    return result
  }

  var transient = TransientDelivery()
  public var hasDeliveryProof: Bool { transient.proof != nil }
  public static let maxLines = 20_000
  public static let maxLineLength = 500
  public static let maxImageURLBytes = 8_192
  public let status: Int
  public let finalURL: String
  public let textLines: [String]
  public internal(set) var imageURLs: [String]
  public internal(set) var incompleteReason: String?
  var matches: [String: Bool]?
  // Only the single-document convenience constructor can assert this provenance.
  var singleDocument: Bool?
  var digests: [Int: String]?
  // Raw identities still drive display, exact ignores and diagnostic pair variation.
  var timerKeys: [String: String]?
  var comparisonLines: [String] { comparisonLines(excluding: []) }

  // Manual ignores name raw occurrences. Several distinct values can share a timer key.
  func comparisonLines(excluding ignored: Set<String>) -> [String] {
    identities.compactMap { key in
      guard !ignored.contains(key) else { return nil }
      if let timer = timerKeys?[key] { return timer }
      return key.count < Self.maxLineLength ? Self.timerKey(key) ?? key : key
    }
  }
  static let timerPrefix = String(repeating: "#", count: maxLineLength + 1)
  static func timerKey(_ line: String) -> String? {
    guard line.utf8.contains(where: { (48...57).contains($0) }) else { return nil }
    let normalized = Countdown.normalized(line)
    guard line != normalized else { return nil }
    // Longer than any raw preview+digest, so literal page text cannot forge a timer key.
    return timerPrefix +
      Data(SHA256.hash(data: Data(normalized.precomposedStringWithCanonicalMapping.utf8))).base64EncodedString()
  }

  var identities: [String] {
    guard let digests else { return textLines }
    return textLines.enumerated().map { $1 + (digests[$0] ?? "") }
  }
  public static func preview(_ key: String) -> String { String(key.prefix(maxLineLength)) }

  static func projected(status: Int, finalURL: String, identities: [String], images: [String], sources: [Capture] = []) -> Capture {
    var digests: [Int: String] = [:]
    var lines: [String] = []
    for (index, key) in identities.enumerated() {
      let preview = preview(key)
      lines.append(preview)
      if preview != key { digests[index] = String(key.dropFirst(maxLineLength)) }
    }
    let retained = Set(identities)
    var timers: [String: String] = [:]
    for source in sources {
      guard let available = source.timerKeys else { continue }
      if retained.count < available.count {
        for key in retained where available[key] != nil { timers[key] = available[key] }
      } else {
        for (key, timer) in available where retained.contains(key) { timers[key] = timer }
      }
    }
    return Capture(status: status, finalURL: finalURL, textLines: lines, imageURLs: images,
      digests: digests.isEmpty ? nil : digests, timerKeys: timers.isEmpty ? nil : timers)
  }

  var hasUnknownPreviews: Bool {
    textLines.indices.contains { digests?[$0] == nil && textLines[$0].count == Self.maxLineLength }
  }

  func seedingPreviews(_ first: Capture, _ second: Capture) -> Capture? {
    if regionCount != nil {
      var seeded: [Capture] = []
      for (old, pair) in zip(slices, zip(first.slices, second.slices)) {
        guard let part = old.seedingPreviews(pair.0, pair.1) else { return nil }
        seeded.append(part)
      }
      return .joining(seeded)
    }
    var copy = self
    var known = digests ?? [:]
    func grouped(_ capture: Capture) -> [String: [String]] {
      Dictionary(grouping: capture.identities.filter { $0.count > Self.maxLineLength }, by: Self.preview)
    }
    let a = grouped(first)
    var b = grouped(second)
    for preview in Set(textLines) where preview.count == Self.maxLineLength {
      guard (a[preview] ?? []).sorted() == (b[preview] ?? []).sorted() else { return nil }
    }
    // A previously seeded occurrence consumes one matching observation. Otherwise
    // repeated checks could assign the same surviving line to two old duplicates.
    var consumed = Comparison.counts(identities.filter { $0.count > Self.maxLineLength })
    for preview in b.keys {
      b[preview]?.removeAll { key in
        guard consumed[key, default: 0] > 0 else { return false }
        consumed[key, default: 0] -= 1
        return true
      }
    }
    for i in textLines.indices where known[i] == nil {
      if let key = b[textLines[i]]?.popLast() {
        known[i] = String(key.dropFirst(Self.maxLineLength))
        if let timer = second.timerKeys?[key] {
          if copy.timerKeys == nil { copy.timerKeys = [:] }
          copy.timerKeys?[key] = timer
        }
      }
    }
    copy.digests = known.isEmpty ? nil : known
    return copy
  }

  func match(_ phrase: String) -> Bool? {
    let needle = collapseWhitespace(phrase)
    if let matches { return matches[needle] }
    guard singleDocument == true, digests == nil else { return nil }
    return textLines.joined(separator: " ").localizedCaseInsensitiveContains(needle)
  }
  public enum Quality: String, Codable, Sendable { case complete, statusOnly, incomplete }
  // Missing on legacy captures, where an empty refusal may mean extraction was skipped.
  var recordedQuality: Quality? = .complete
  var unverifiedEmptyRefusal: Bool {
    isRefusal && textLines.isEmpty && imageURLs.isEmpty &&
      (recordedQuality == nil || recordedQuality == .statusOnly)
  }
  public var quality: Quality { recordedQuality ?? .complete }
  public var locationKey: String { locationKey(options: .init()) }
  public func locationKey(options: WatchOptions) -> String {
    PageAddress.validate(finalURL).map { PageAddress.locationKey($0, options: options) } ?? finalURL
  }
  public var isRefusal: Bool { CheckEvaluator.refusalStatuses.contains(status) }
  public static func make(status: Int, finalURL: String, rawText: String, rawImages: [String],
                          options: WatchOptions = .init(), quality: Quality = .complete)
    -> Capture
  {
    var capture = make(status: status, finalURL: finalURL, documents: [rawText],
      rawImages: rawImages, policy: .init(options: options), quality: quality)
    capture.singleDocument = capture.quality == .complete ? true : nil
    capture.matches = nil
    return capture
  }

  public static func make(status: Int, finalURL: String, documents: [String], rawImages: [String],
                          policy: CapturePolicy, documentRegions: [Int]? = nil, imageRegions: [Int]? = nil,
                          searchSegments: [String]? = nil,
                          deliveryHint: DeliveryHint? = nil, quality: Quality = .complete, reason: String? = nil) -> Capture {
    let options = policy.options
    let proof = deliveryHint?.verify(documents, regions: options.effectiveRegions)
    let matches = policy.matches(in: searchSegments ?? documents)
    let count = options.effectiveRegions.regionCount
    guard validIndices(documentRegions, length: documents.count, count: count),
          validIndices(imageRegions, length: rawImages.count, count: count),
          count == 1 || Set(documentRegions ?? []).count == count else {
      return Capture(status: status, finalURL: finalURL, textLines: [], imageURLs: [],
        incompleteReason: reason ?? "invalid region indices", recordedQuality: .incomplete)
    }
    var lineIndices: [Int]? = count > 1 ? [] : nil
    var imageIndices: [Int]? = count > 1 ? [] : nil
    var issue = reason
    var lines: [String] = []
    var digests: [Int: String] = [:]
    var timers: [String: String] = [:]
    outer: for (index, document) in documents.enumerated() {
      for raw in document.split(whereSeparator: \.isNewline) {
        let line = collapseWhitespace(String(raw))
        guard !line.isEmpty else { continue }
        guard lines.count < maxLines else { issue = "more than 20,000 lines"; break outer }
        let preview = preview(line)
        if preview.count == maxLineLength {
          // Include exact-limit lines to distinguish them from ambiguous legacy previews.
          let bytes = Data(line.precomposedStringWithCanonicalMapping.utf8)
          let digest = Data(SHA256.hash(data: bytes)).base64EncodedString()
          digests[lines.count] = digest
          timers[preview + digest] = timerKey(line)
        }
        lines.append(preview)
        if let documentRegions { lineIndices?.append(documentRegions[index]) }
      }
    }
    var images: [String] = []
    for (index, raw) in rawImages.enumerated() {
      guard let url = PageAddress.validate(raw),
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
      else { continue }
      if options.retainedImageQueryNames.isEmpty { c.query = nil }
      else { c.filterQuery { options.retainedImageQueryNames.contains($0) } }
      c.fragment = nil
      guard let normalized = c.string else { continue }
      guard normalized.utf8.count <= maxImageURLBytes else { issue = "image address exceeds 8,192 bytes"; continue }
      guard images.count < maxLines else { issue = "more than 20,000 images"; break }
      images.append(normalized)
      if let imageRegions { imageIndices?.append(imageRegions[index]) }
    }
    var capture = Capture(lineRegions: lineIndices, imageRegions: imageIndices, regionCount: count > 1 ? count : nil,
      status: status, finalURL: finalURL, textLines: lines, imageURLs: images,
      incompleteReason: issue, matches: matches, singleDocument: nil,
      digests: digests.isEmpty ? nil : digests, timerKeys: timers.isEmpty ? nil : timers, recordedQuality: issue == nil ? quality : .incomplete)
    if let proof, capture.quality == .complete, capture.deliveryLines == [proof.key] {
      capture.transient.proof = proof
    }
    return capture
  }
}
func collapseWhitespace(_ s: String) -> String {
  s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
}
public enum LoadFailure: Equatable, Sendable {
  case network(String)
  case timeout
}
public enum LoadResult: Equatable, Sendable {
  /// WebKit lost visibility. Discard the pair without recording a site failure.
  case obscured
  case loaded(Capture)
  case failed(LoadFailure)
}
