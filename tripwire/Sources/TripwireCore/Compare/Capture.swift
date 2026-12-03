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
  public static func locationKey(_ url: URL) -> String {
    guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let host = c.host?.lowercased(), let scheme = c.scheme?.lowercased()
    else { return url.absoluteString }
    let port = c.port
    let authority =
      (port == nil || (scheme == "http" && port == 80) || (scheme == "https" && port == 443))
      ? "web://\(host)" : "\(scheme)://\(host):\(port!)"
    var path = c.percentEncodedPath
    if path.hasSuffix("/") { path.removeLast() }
    return authority + path + (c.percentEncodedQuery.map { "?" + $0 } ?? "")
  }
}
public struct Capture: Codable, Equatable, Sendable {
  public static let maxLines = 20_000
  public static let maxLineLength = 500
  public static let maxImageURLBytes = 8_192
  public let status: Int
  public let finalURL: String
  public let textLines: [String]
  public let imageURLs: [String]
  public var locationKey: String {
    PageAddress.validate(finalURL).map(PageAddress.locationKey) ?? finalURL
  }
  public var isRefusal: Bool { CheckEvaluator.refusalStatuses.contains(status) }
  public static func make(status: Int, finalURL: String, rawText: String, rawImages: [String])
    -> Capture
  {
    guard !CheckEvaluator.refusalStatuses.contains(status) else {
      return Capture(status: status, finalURL: finalURL, textLines: [], imageURLs: [])
    }
    let lines = rawText.components(separatedBy: .newlines).lazy.map { collapseWhitespace($0) }
      .filter { !$0.isEmpty }.prefix(maxLines).map { String($0.prefix(maxLineLength)) }
    let images = rawImages.lazy.compactMap { raw -> String? in
      guard let url = PageAddress.validate(raw),
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
      else { return nil }
      c.query = nil
      c.fragment = nil
      guard let normalized = c.string, normalized.utf8.count <= maxImageURLBytes else { return nil }
      return normalized
    }.prefix(maxLines)
    return Capture(
      status: status, finalURL: finalURL, textLines: Array(lines), imageURLs: Array(images))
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
