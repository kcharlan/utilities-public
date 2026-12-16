import CryptoKit
import Foundation

public enum WatchMode: String, Codable, Sendable { case any, textDisappears, textAppears }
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
  var identities: [String] {
    guard let digests else { return textLines }
    return textLines.enumerated().map { $1 + (digests[$0] ?? "") }
  }
  public static func preview(_ key: String) -> String { String(key.prefix(maxLineLength)) }

  static func projected(status: Int, finalURL: String, identities: [String], images: [String]) -> Capture {
    var digests: [Int: String] = [:]
    var lines: [String] = []
    for (index, key) in identities.enumerated() {
      let preview = preview(key)
      lines.append(preview)
      if preview != key { digests[index] = String(key.dropFirst(maxLineLength)) }
    }
    return Capture(status: status, finalURL: finalURL, textLines: lines, imageURLs: images,
      digests: digests.isEmpty ? nil : digests)
  }

  var hasUnknownPreviews: Bool {
    textLines.indices.contains { digests?[$0] == nil && textLines[$0].count == Self.maxLineLength }
  }

  func seedingPreviews(_ first: Capture, _ second: Capture) -> Capture? {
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
      if let key = b[textLines[i]]?.popLast() { known[i] = String(key.dropFirst(Self.maxLineLength)) }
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
                          policy: CapturePolicy, searchSegments: [String]? = nil,
                          quality: Quality = .complete, reason: String? = nil) -> Capture {
    let options = policy.options
    let matches = policy.matches(in: searchSegments ?? documents)
    var issue = reason
    var lines: [String] = []
    var digests: [Int: String] = [:]
    outer: for document in documents {
      for raw in document.split(whereSeparator: \.isNewline) {
        let line = collapseWhitespace(String(raw))
        guard !line.isEmpty else { continue }
        guard lines.count < maxLines else { issue = "more than 20,000 lines"; break outer }
        let preview = preview(line)
        if preview.count == maxLineLength {
          // Include exact-limit lines to distinguish them from ambiguous legacy previews.
          let bytes = Data(line.precomposedStringWithCanonicalMapping.utf8)
          digests[lines.count] = Data(SHA256.hash(data: bytes)).base64EncodedString()
        }
        lines.append(preview)
      }
    }
    var images: [String] = []
    for raw in rawImages {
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
    }
    return Capture(status: status, finalURL: finalURL, textLines: lines, imageURLs: images,
      incompleteReason: issue, matches: matches, singleDocument: nil,
      digests: digests.isEmpty ? nil : digests, recordedQuality: issue == nil ? quality : .incomplete)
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
  case loaded(Capture)
  case failed(LoadFailure)
}
