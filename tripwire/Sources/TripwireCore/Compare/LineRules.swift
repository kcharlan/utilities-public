import Foundation

public struct LineTemplate: Codable, Hashable, Sendable {
  public enum Field: String, Codable, Sendable { case words, delivery }
  public let prefix: String
  public let suffix: String
  public let field: Field

  public static func eligible(_ key: String) -> Bool {
    !key.isEmpty && key.count < Capture.maxLineLength && collapseWhitespace(key) == key
      && Capture.timerKey(key) == nil
  }

  public static func words(_ key: String, range: ClosedRange<Int>) -> Self? {
    let parts = key.split(separator: " ")
    guard range.lowerBound >= 0, range.upperBound < parts.count else { return nil }
    let left = parts.prefix(range.lowerBound)
    let right = parts.dropFirst(range.upperBound + 1)
    // Punctuation around a fixed word stays literal. Digits inside the token
    // cannot turn a part number or label into a complete word.
    let edges = CharacterSet.punctuationCharacters.union(.symbols)
    let fixed = (Array(left) + right).map { $0.trimmingCharacters(in: edges) }
      .filter { word($0[...]) }
    guard fixed.count >= 2, fixed.joined().count(where: \.isLetter) >= 8 else { return nil }
    let rule = Self(prefix: left.isEmpty ? "" : left.joined(separator: " ") + " ",
                    suffix: right.isEmpty ? "" : " " + right.joined(separator: " "), field: .words)
    return rule.matches(key) ? rule : nil
  }

  public static func delivery(_ line: String) -> Self? {
    let key = collapseWhitespace(line)
    for prefix in ["Delivering to ", "Deliver to "] where key.hasPrefix(prefix) {
      let rule = Self(prefix: prefix, suffix: "", field: .delivery)
      if rule.matches(key) { return rule }
    }
    return nil
  }

  private static func word(_ text: Substring) -> Bool {
    var afterLetter = false
    for scalar in text.unicodeScalars {
      switch scalar.properties.generalCategory {
      case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
        afterLetter = true
      case .nonspacingMark, .spacingMark, .enclosingMark:
        if !afterLetter { return false }
      default:
        guard afterLetter, "'’.-".unicodeScalars.contains(scalar) else { return false }
        afterLetter = false
      }
    }
    return afterLetter
  }

  public func matches(_ normalizedLine: String) -> Bool {
    // Swift String comparisons use canonical equivalence, including at literal boundaries.
    guard normalizedLine.hasPrefix(prefix), normalizedLine.hasSuffix(suffix),
          normalizedLine.count > prefix.count + suffix.count,
          Self.eligible(normalizedLine) else { return false }
    let middle = normalizedLine.dropFirst(prefix.count).dropLast(suffix.count)
    guard middle.count <= 80 else { return false }
    var words = middle.split(separator: " ")
    if field == .delivery {
      guard let digits = words.popLast(), digits.utf8.count == 5,
            digits.utf8.allSatisfy({ (48...57).contains($0) }), (1...6).contains(words.count)
      else { return false }
      // A site may shorten the final location word just before the postal code.
      let last = words.count - 1
      if let marker = ["...", "…"].first(where: { words[last].hasSuffix($0) }) {
        words[last] = words[last].dropLast(marker.count)
      }
    }
    return !words.isEmpty && words.allSatisfy(Self.word)
  }

  func valid(for key: String) -> Bool {
    guard matches(key) else { return false }
    if field == .delivery { return Self.delivery(key) == self }
    let start = prefix.split(separator: " ").count
    let end = key.split(separator: " ").count - suffix.split(separator: " ").count - 1
    return start <= end && Self.words(key, range: start...end) == self
  }
}

public enum LineRuleSource: Codable, Equatable, Sendable {
  case card(key: String, id: Int64, revision: Int)
  case exact(key: String, source: NoiseSource, addedAt: Date)

  public var key: String {
    switch self {
    case .card(let key, _, _), .exact(let key, _, _): key
    }
  }
}

public struct LineRule: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let landing: String
  public let source: LineRuleSource
  public let template: LineTemplate
  public var lastMatched: Date?
}

public struct LineRuleState: Codable, Equatable, Sendable {
  public static let limit = 32
  public var manual: [LineRule] = []
  public internal(set) var delivery: DeliveryLearning?
  public internal(set) var deliveryStopped: Bool?

  var valid: Bool {
    guard delivery?.valid != false, deliveryStopped != true || delivery == nil else { return false }
    var seen: [String: Set<LineTemplate>] = [:]
    return manual.count <= Self.limit && Set(manual.map(\.id)).count == manual.count &&
      manual.allSatisfy { rule in
        guard let url = URLComponents(string: rule.landing), let host = url.host, !host.isEmpty,
              ["web", "http", "https"].contains(url.scheme), url.user == nil, url.password == nil,
              rule.template.valid(for: rule.source.key),
              seen[rule.landing, default: []].insert(rule.template).inserted else { return false }
        switch rule.source {
        case .card(_, let id, let revision): return id > 0 && revision >= 0
        case .exact(_, let source, _): return source == .user
        }
      }
  }
}

public struct LineRuleMatches: Equatable, Sendable {
  public let baseline: [String]
  public let card: [String]
  public let ignored: [NoiseRecord]
  public let overlaps: [LineRule]

  public init(page: PageRecord, noise: [NoiseRecord], source: LineRuleSource, template: LineTemplate,
              landing: String, excluding ruleID: UUID? = nil) {
    baseline = page.baseline?.identities.filter(template.matches) ?? []
    card = page.openChange?.capture?.identities.filter(template.matches) ?? []
    ignored = noise.filter { $0.kind == .text && template.matches($0.value) }
    let examples = Set(baseline + card + ignored.map(\.value) + [source.key])
    overlaps = page.lineRules.manual.filter { rule in
      rule.id != ruleID && rule.landing == landing &&
        (template.matches(rule.source.key) || examples.contains(where: rule.template.matches))
    }
  }
}

public struct LineRulePreview: Equatable, Sendable {
  public let page: PageRecord
  public let source: LineRuleSource
  public let template: LineTemplate
  public let landing: String
  public let baselineMatches: [String]
  public let cardMatches: [String]
  public let ignoredMatches: [NoiseRecord]
  public let overlaps: [LineRule]

  public static func unavailable(_ page: PageRecord, key: String) -> String? {
    guard page.mode == .any else { return "Available only when watching anything changing." }
    guard LineTemplate.eligible(key) else { return "Choose complete text without a countdown." }
    guard page.lineRules.manual.count < LineRuleState.limit else { return "Remove a rule first. This watch has 32 rules." }
    guard let base = page.baseline, base.quality == .complete, !base.isRefusal, base.status > 0,
          !base.textLines.isEmpty, let url = PageAddress.validate(base.finalURL)
    else { return "Wait for a complete, readable baseline." }
    let landing = PageAddress.locationKey(url, options: page.options)
    if page.openChange != nil && page.openChange?.capture == nil { return "The change has no saved capture." }
    for address in [page.observedURL, page.openChange?.capture?.finalURL].compactMap({ $0 }) {
      guard let observed = PageAddress.validate(address),
            PageAddress.locationKey(observed, options: page.options) == landing
      else { return "The destination differs from the accepted page." }
    }
    return nil
  }

  public init(page: PageRecord, noise: [NoiseRecord], source: LineRuleSource, template: LineTemplate) throws {
    if let reason = Self.unavailable(page, key: source.key) { throw StoreError.invalidData(reason) }
    guard let base = page.baseline, template.valid(for: source.key)
    else { throw StoreError.invalidData("Choose a valid field.") }
    let stale = StoreError.invalidData("The original line changed. Review the latest page.")
    switch source {
    case .card(let key, let id, let revision):
      guard let card = page.openChange, card.id == id, card.revision == revision,
            card.difference.keys(.text).contains(key) else { throw stale }
    case .exact(let key, let source, let added):
      guard source == .user, noise.contains(.init(kind: .text, value: key, source: source, addedAt: added))
      else { throw stale }
    }
    self.page = page
    self.source = source
    self.template = template
    let landing = base.locationKey(options: page.options)
    self.landing = landing
    let existing = page.lineRules.manual.filter { $0.landing == landing }
    guard !existing.contains(where: { $0.template == template })
    else { throw StoreError.invalidData("This rule already exists.") }
    let matches = LineRuleMatches(page: page, noise: noise, source: source, template: template, landing: landing)
    baselineMatches = matches.baseline
    cardMatches = matches.card
    ignoredMatches = matches.ignored
    overlaps = matches.overlaps
  }
}
