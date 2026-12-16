import Foundation

public struct CapturePolicy: Equatable, Sendable {
  public let options: WatchOptions
  public let phrase: String?

  public init(options: WatchOptions = .init(), phrase: String? = nil) {
    self.options = options
    self.phrase = phrase.map(collapseWhitespace)
  }

  public init(_ page: PageSnapshot) {
    self.init(options: page.options, phrase: page.mode == .any ? nil : page.phrase)
  }

  public var needsSearch: Bool { phrase != nil || options.requiredText != nil }

  func matches(in documents: [String]) -> [String: Bool] {
    let needles = Set([phrase, options.requiredText].compactMap { $0 })
    guard !needles.isEmpty else { return [:] }
    let normalized = documents.map(collapseWhitespace)
    return Dictionary(uniqueKeysWithValues: needles.map { needle in
      (needle, normalized.contains { $0.localizedCaseInsensitiveContains(needle) })
    })
  }
}
