import Foundation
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
      retainedImageQueryNames: names(retainedNames), requiredText: requiredText)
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
