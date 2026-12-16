import Foundation
import WebKit
import TripwireCore

enum PageDraftError: Error, Equatable {
  case name, address, phrase, interval, queryNames
  var message: String {
    switch self {
    case .queryNames: "Separate query names with commas. No name can be empty."
    case .name: "Enter a name."
    case .address: "Enter a full HTTP or HTTPS address without a username or password."
    case .phrase: "Enter the text to look for."
    case .interval: intervalError
    }
  }
  func isRelevant(mode: WatchMode, custom: Bool) -> Bool {
    switch self {
    case .phrase: mode != .any
    case .interval: custom
    case .name, .address, .queryNames: true
    }
  }
}
struct PageDraft {
  var name: String
  var address: String
  var mode: WatchMode
  var phrase: String
  var interval: Int?
  var ignoredNames = ""
  var retainedNames = ""
  var requiredText = ""
  var watch = ""
  var frames = ""
  var exclusions = ""

  var regions: RegionRules {
    func selectors(_ raw: String) -> [String] {
      raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    let root = watch.trimmingCharacters(in: .whitespacesAndNewlines)
    return RegionRules(watch: root.isEmpty ? nil : root, frames: selectors(frames), exclude: selectors(exclusions))
  }

  @MainActor func selectorError() async throws -> String? {
    guard regions != RegionRules() else { return nil }
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    let view = WKWebView(frame: .zero, configuration: configuration)
    return try await withCheckedThrowingContinuation { continuation in
      view.evaluateJavaScript(regions.validation, in: nil, in: .defaultClient) { [view] result in
        _ = view
        do {
          let message = try result.get() as? String ?? "Could not validate selectors."
          continuation.resume(returning: message.isEmpty ? nil : message)
        } catch { continuation.resume(throwing: error) }
      }
    }
  }

  func preview(at now: Date) throws -> PageRecord {
    let (name, url, phrase, options) = try validate()
    return .preview(name: name, url: url, mode: mode, phrase: phrase, interval: interval, options: options, at: now)
  }

  func validate() throws -> (String, URL, String?, WatchOptions) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw PageDraftError.name }
    guard let url = PageAddress.validate(address) else { throw PageDraftError.address }
    guard mode == .any || !phrase.isEmpty else { throw PageDraftError.phrase }
    guard interval == nil || Interval(seconds: interval!) != nil else { throw PageDraftError.interval }
    func names(_ text: String) -> [String] {
      text.isEmpty ? [] : text.components(separatedBy: ",")
    }
    guard let options = WatchOptions(ignoredPageQueryNames: names(ignoredNames),
      retainedImageQueryNames: names(retainedNames), requiredText: requiredText, regions: regions)
    else { throw PageDraftError.queryNames }
    return (name, url, mode == .any ? nil : phrase, options)
  }
  func save(store: Store, pageID: Int64?, at now: Date) throws -> Int64 {
    let (name, url, phrase, options) = try validate()
    if let pageID {
      try store.updatePage(pageID: pageID, name: name, url: url, mode: mode, phrase: phrase, intervalSeconds: interval, options: options, at: now)
      return pageID
    }
    return try store.addPage(name: name, url: url, mode: mode, phrase: phrase, intervalSeconds: interval, options: options, at: now).id
  }
}
