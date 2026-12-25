import Foundation

public enum Scrolling: String, Codable, CaseIterable, Sendable {
  case fullPage, stayAtTop, selectedRegion

  public func effective(for regions: RegionRules) -> Self {
    self == .selectedRegion && !regions.hasExplicitRoots ? .fullPage : self
  }
}

public struct WatchOptions: Codable, Equatable, Sendable {
  public let ignoredPageQueryNames: Set<String>
  public let retainedImageQueryNames: Set<String>
  public let requiredText: String?

  public let linkRule: LinkRule?
  public let regions: RegionRules
  public let scrolling: Scrolling

  public var effectiveRegions: RegionRules { linkRule != nil || regions.scope == .entirePage ? .init() : regions }

  public func sameEffectiveDefinition(as other: WatchOptions) -> Bool {
    ignoredPageQueryNames == other.ignoredPageQueryNames &&
      (linkRule != nil || retainedImageQueryNames == other.retainedImageQueryNames) && requiredText == other.requiredText &&
      sameCaptureScope(as: other)
  }

  public func sameCaptureScope(as other: WatchOptions) -> Bool {
    linkRule == other.linkRule && effectiveRegions == other.effectiveRegions && scrolling == other.scrolling
  }

  public init() {
    ignoredPageQueryNames = []
    retainedImageQueryNames = []
    requiredText = nil
    linkRule = nil
    regions = .init()
    scrolling = .fullPage
  }

  public init(from decoder: Decoder) throws {
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    guard let options = try WatchOptions(
      ignoredPageQueryNames: fields.decodeIfPresent([String].self, forKey: .ignoredPageQueryNames) ?? [],
      retainedImageQueryNames: fields.decodeIfPresent([String].self, forKey: .retainedImageQueryNames) ?? [],
      requiredText: fields.decodeIfPresent(String.self, forKey: .requiredText),
      regions: fields.decodeIfPresent(RegionRules.self, forKey: .regions) ?? .init(),
      scrolling: fields.contains(.scrolling) ? fields.decode(Scrolling.self, forKey: .scrolling) : .fullPage,
      linkRule: fields.decodeIfPresent(LinkRule.self, forKey: .linkRule))
    else {
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid watch options"))
    }
    self = options
  }

  public init?(ignoredPageQueryNames: [String], retainedImageQueryNames: [String], requiredText: String?,
               regions: RegionRules = .init(), scrolling: Scrolling = .fullPage, linkRule: LinkRule? = nil) {
    guard regions.isValid, scrolling.effective(for: regions) == scrolling else { return nil }
    guard linkRule == nil || scrolling != .selectedRegion else { return nil }
    self.linkRule = linkRule
    self.regions = regions
    self.scrolling = scrolling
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
