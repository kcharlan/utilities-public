import Foundation

public struct CapturePolicy: Equatable, Sendable {
  public let options: WatchOptions
  public let phrase: String?

  public init(options: WatchOptions = .init(), phrase: String? = nil) {
    self.options = options
    self.phrase = phrase.map(collapseWhitespace)
  }

  public init(_ page: PageSnapshot) {
    self.init(options: page.options, phrase: page.mode.isPhrase ? page.phrase : nil)
  }

  public var needsSearch: Bool { phrase != nil || options.requiredText != nil }

  public func linkScript(validate: String = "") -> String {
    precondition(options.linkRule != nil)
    return options.effectiveRegions.script("", search: needsSearch, checking: true,
      beforeFiltering: validate, linkRule: options.linkRule)
  }

  func matches(in documents: [String]) -> [String: Bool] {
    let needles = Set([phrase, options.requiredText].compactMap { $0 })
    guard !needles.isEmpty else { return [:] }
    let normalized = documents.map(collapseWhitespace)
    return Dictionary(uniqueKeysWithValues: needles.map { needle in
      (needle, normalized.contains { $0.localizedCaseInsensitiveContains(needle) })
    })
  }
}

/// These patterns run in both ICU and JavaScriptCore. Keep the captured prefix verbatim.
public enum Countdown {
  private static let clock = #"(?:[0-9]+:)?[0-5][0-9]:[0-5][0-9](?![\p{L}\p{N}_]|:[0-9])"#
  private static let unit = #"[0-9]+ *(?:hours?|hr|h|minutes?|min|m|seconds?|sec|s)(?![\p{L}\p{N}_])"#
  private static let prefix = #"((?<![\p{L}\p{N}_])(?:ends in|time left|remaining|countdown)(?: *: *| +))"#
  private static let pattern = prefix + "(?:" + clock + "|" + unit + "(?: +" + unit + ")*)"
  private static let regex = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)

  static func normalized(_ line: String) -> String {
    let range = NSRange(line.startIndex..., in: line)
    return regex.stringByReplacingMatches(in: line, range: range, withTemplate: "$1⟨timer⟩")
  }

  public static var settlingScript: String {
    #"""
    function settledText(value) {
      return value.split(/\r\n|[\r\n\v\f\u0085\u2028\u2029]/u).map(line =>
        line.trim().replace(/\s+/gu, " ").replace(/\#(pattern)/giu, "$1⟨timer⟩")
          .replace(/(?<![\p{L}\p{N}_])(?<![0-9]:)\#(clock)/gu, "⟨clock⟩")
      ).join("\n");
    }
    """#
  }
}
