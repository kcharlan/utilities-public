import Foundation

/// A WebKit-serialized origin and encoded path. The empty slot at index is
/// variable. All other components (even empty ones) are literal.
public struct LinkRule: Codable, Equatable, Sendable {
  public static let maximumKeys = 500
  public static let maximumBytes = 4096

  public func validInventory(_ keys: [String]) -> Bool {
    !keys.isEmpty && keys.count <= Self.maximumKeys &&
      zip(keys, keys.dropFirst()).allSatisfy(<) &&
      keys.allSatisfy { $0.utf8.count <= Self.maximumBytes && matches($0) }
  }

  public enum Landmark: String, Codable, Sendable { case body, main, feed, list }
  public enum Rows: String, Codable, Sendable { case article, listitem, children, statusLinks }
  public enum Role: String, Codable, Sendable { case timestamp, first }
  public enum Kind: String, Codable, Sendable { case digits, slug }

  public let version: Int
  public let scope: [Landmark]
  public let rows: Rows
  public let container: RegionRules.Entry?
  public let role: Role
  public let origin: String
  public let path: [String]
  public let index: Int
  public let kind: Kind
  public let ignoreQuery: Bool

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    version = try c.decode(Int.self, forKey: .version)
    scope = try c.decode([Landmark].self, forKey: .scope)
    rows = try c.decode(Rows.self, forKey: .rows)
    container = try c.decodeIfPresent(RegionRules.Entry.self, forKey: .container)
    role = try c.decode(Role.self, forKey: .role)
    origin = try c.decode(String.self, forKey: .origin)
    path = try c.decode([String].self, forKey: .path)
    index = try c.decode(Int.self, forKey: .index)
    kind = try c.decode(Kind.self, forKey: .kind)
    ignoreQuery = try c.decode(Bool.self, forKey: .ignoreQuery)
    guard version == 1, scope.first == .main || scope.first == .body,
      scope.count == 1 || (scope.count == 2 && (scope.last == .list || scope.last == .feed)),
      container.map({ rows == .children && $0.frames.isEmpty && $0.signatures != nil && $0.valid(exclusion: false) }) ?? true,
      Self.validOrigin(origin), path.indices.contains(index), path[index].isEmpty,
      path.allSatisfy(Self.validComponent),
      rows != .statusLinks || (role == .first && kind == .digits && index == 2 && path.count == 3 &&
        path[1] == "status" && !path[0].isEmpty && path[0].utf8.allSatisfy {
          (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
        }) else {
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid link rule"))
    }
    // The variable slot is always URL-safe ASCII. Check the fixed bytes
    // with the same parser that will hand a confirmed link to the browser.
    var sample = path
    sample[index] = "0"
    guard Self.exactURL(origin + "/" + sample.joined(separator: "/")) != nil else {
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
        debugDescription: "Unsupported link destination"))
    }
  }

  private static func validOrigin(_ value: String) -> Bool {
    guard let c = URLComponents(string: value, encodingInvalidCharacters: false),
      let scheme = c.scheme, ["http", "https"].contains(scheme),
      let host = c.percentEncodedHost, !host.isEmpty, host == host.lowercased(),
      !host.contains("%"), host.utf8.allSatisfy({ $0 < 128 }),
      value == scheme + "://" + host + (c.port.map { ":\($0)" } ?? ""),
      (c.port ?? 0) <= 65535, c.port != (scheme == "http" ? 80 : 443) else { return false }
    if let last = host.split(separator: ".").last,
      last.allSatisfy(\.isNumber) || (last.hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit)) {
      let fields = host.components(separatedBy: ".")
      return fields.count == 4 && fields.allSatisfy { part in UInt8(part).map { String($0) == part } == true }
    }
    return true
  }

  private static func validComponent(_ component: String) -> Bool {
    let dots = component.lowercased().replacingOccurrences(of: "%2e", with: ".")
    return dots != "." && dots != ".." && component.utf8.allSatisfy {
      (33...126).contains($0) && !"\"#<>?/\u{5c}{}^\u{60}".utf8.contains($0)
    }
  }

  private static func exactURL(_ key: String) -> URL? {
    guard let url = URL(string: key, encodingInvalidCharacters: false), url.absoluteString == key else { return nil }
    return url
  }

  public func matches(_ key: String) -> Bool {
    destination(key) != nil
  }

  /// Only accept a stored identity, never a URL requiring cleanup or query removal.
  public func destination(_ key: String) -> URL? {
    guard key.utf8.allSatisfy({ $0 < 128 }), key.hasPrefix(origin + "/") else { return nil }
    let parts = key.dropFirst(origin.count + 1).split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == path.count, !parts[index].isEmpty,
      parts.indices.allSatisfy({ $0 == index || parts[$0] == path[$0] }) else { return nil }
    guard parts[index].utf8.allSatisfy({
      (48...57).contains($0) || (kind == .slug && ((65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95))
    }) else { return nil }
    return Self.exactURL(key)
  }

  public var summary: String {
    var parts = path
    parts[index] = kind == .digits ? "{digits}" : "{letters, digits, - or _}"
    let list = scope.map(\.rawValue).joined(separator: " → ")
    let link = role == .timestamp ? "first timestamp" : "first link"
    let selection = rows == .statusLinks ? "post links" : "\(rows.rawValue) · \(link)"
    return "\(list) · \(selection) · \(origin)/" + parts.joined(separator: "/") +
      (ignoreQuery ? " · query parameters ignored" : " · no query parameters")
  }
}
