import Foundation

public struct WatchOptions: Codable, Equatable, Sendable {
  public let ignoredPageQueryNames: Set<String>
  public let retainedImageQueryNames: Set<String>
  public let requiredText: String?

  public let regions: RegionRules

  public var effectiveRegions: RegionRules { regions.scope == .entirePage ? .init() : regions }

  public func sameEffectiveDefinition(as other: WatchOptions) -> Bool {
    ignoredPageQueryNames == other.ignoredPageQueryNames &&
      retainedImageQueryNames == other.retainedImageQueryNames && requiredText == other.requiredText &&
      effectiveRegions == other.effectiveRegions
  }

  public init() {
    ignoredPageQueryNames = []
    retainedImageQueryNames = []
    requiredText = nil
    regions = .init()
  }

  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    guard let options = try WatchOptions(
      ignoredPageQueryNames: fields.decodeIfPresent([String].self, forKey: .ignoredPageQueryNames) ?? [],
      retainedImageQueryNames: fields.decodeIfPresent([String].self, forKey: .retainedImageQueryNames) ?? [],
      requiredText: fields.decodeIfPresent(String.self, forKey: .requiredText),
      regions: fields.decodeIfPresent(RegionRules.self, forKey: .regions) ?? .init())
    else {
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Empty query name"))
    }
    self = options
  }

  public init?(ignoredPageQueryNames: [String], retainedImageQueryNames: [String], requiredText: String?,
               regions: RegionRules = .init()) {
    guard regions.isValid else { return nil }
    self.regions = regions
    func names(_ raw: [String]) -> Set<String> {
      Set(raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
    }
    self.ignoredPageQueryNames = names(ignoredPageQueryNames)
    self.retainedImageQueryNames = names(retainedImageQueryNames)
    guard !self.ignoredPageQueryNames.contains(""), !self.retainedImageQueryNames.contains("") else { return nil }
    let text = requiredText.map(collapseWhitespace)
    self.requiredText = text == "" ? nil : text
  }
}

extension URLComponents {
  // Match decoded keys while preserving the original encoding and order of retained items.
  mutating func filterQuery(_ keep: (String) -> Bool) {
    guard let query = percentEncodedQuery else { return }
    let items = query.split(separator: "&", omittingEmptySubsequences: false).filter { item in
      let key = String(item.prefix { $0 != "=" })
      return keep(key.removingPercentEncoding ?? key)
    }
    percentEncodedQuery = items.isEmpty ? nil : items.joined(separator: "&")
  }
}
