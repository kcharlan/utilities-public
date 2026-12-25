import Foundation
import WebKit
import TripwireCore

enum PageDraftError: Error, Equatable {
  case regions, name, address, phrase, interval, queryNames, links, linkScrolling
  var message: String {
    switch self {
    case .linkScrolling: "Choose Stay at top or Full page for link checks."
    case .links: "Choose links for this address before continuing."
    case .regions: "Select a region or exclusion and complete every CSS or frame field."
    case .queryNames: "Separate query names with commas. No name can be empty."
    case .name: "Enter a name."
    case .address: "Enter a full HTTP or HTTPS address without a username or password."
    case .phrase: "Enter the text to look for."
    case .interval: intervalError
    }
  }
  func isRelevant(mode: WatchMode, custom: Bool) -> Bool {
    switch self {
    case .phrase: mode.isPhrase
    case .links, .linkScrolling: mode == .newLinks
    case .interval: custom
    case .regions, .name, .address, .queryNames: true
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
  var regions = RegionRules()
  var savedRegions = RegionDrafts(nil)
  var scrolling = Scrolling.fullPage
  var linkRule: LinkRule?

  func transport(at now: Date) throws -> PageRecord {
    if mode == .newLinks {
      let (name, url, _, options) = try validate(navigationOnly: true)
      return .preview(name: name, url: url, mode: mode, phrase: nil, interval: interval, options: options, at: now)
    }
    guard regions.isValid || (regions.watches.isEmpty && regions.exclusions.isEmpty) else { throw PageDraftError.regions }
    var copy = self
    copy.regions = .init()
    return try copy.preview(at: now)
  }

  @MainActor func selectorError() async throws -> String? {
    guard mode != .newLinks, regions != RegionRules() else { return nil }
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
    try validate(navigationOnly: false)
  }

  private func validate(navigationOnly: Bool) throws -> (String, URL, String?, WatchOptions) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw PageDraftError.name }
    guard let url = PageAddress.validate(address) else { throw PageDraftError.address }
    guard !mode.isPhrase || !phrase.isEmpty else { throw PageDraftError.phrase }
    if mode == .newLinks {
      guard scrolling != .selectedRegion else { throw PageDraftError.linkScrolling }
      guard navigationOnly || (linkRule != nil && phrase.isEmpty) else { throw PageDraftError.links }
    } else if linkRule != nil { throw PageDraftError.links }
    guard interval == nil || Interval(seconds: interval!) != nil else { throw PageDraftError.interval }
    func names(_ text: String) -> [String] {
      text.isEmpty ? [] : text.components(separatedBy: ",")
    }
    // Inactive edits have not been checked by WebKit. Keep only the saved
    // selection for this address, even if the unfinished fields look valid.
    let regions = mode == .newLinks ? savedRegions[address] : self.regions
    guard regions.isValid else { throw PageDraftError.regions }
    guard let options = WatchOptions(ignoredPageQueryNames: names(ignoredNames),
      retainedImageQueryNames: names(retainedNames), requiredText: requiredText, regions: regions,
      scrolling: scrolling.effective(for: mode == .newLinks ? .init() : regions),
      linkRule: navigationOnly ? nil : linkRule)
    else { throw PageDraftError.queryNames }
    return (name, url, mode.isPhrase ? phrase : nil, options)
  }
  func save(store: Store, pageID: Int64?, original: PageRecord? = nil, confirmLinkReset: Bool = false,
            owner: UUID? = nil, generation: Int? = nil, proof: RegionProof? = nil, at now: Date) throws -> Int64 {
    let (name, url, phrase, options) = try validate()
    func verify(_ current: PageRecord?) throws {
      if mode == .newLinks {
        if let current, current.mode == mode, current.url == url,
          current.options.sameEffectiveDefinition(as: options) { return }
        guard let owner, let generation, let reviewed = proof?.reviewed, let rule = options.linkRule,
          rule.validInventory(reviewed.preview), rule.validInventory(reviewed.production),
          !reviewed.examples.intersection(reviewed.preview).isDisjoint(with: reviewed.production),
          proof == RegionProof(owner: owner, generation: generation, draft: try preview(at: now),
            saved: current, store: store, reviewed: reviewed) else { throw RegionValidationError.stale }
        return
      }
      guard regions.scope == .selectedRegions else { return }
      // A growing feed may never settle. Stopping the sweep can reuse the
      // saved selection, but must not authorize a new address or new rules.
      if let current, current.url == url, current.options.effectiveRegions == regions,
         options.scrolling == .stayAtTop || current.options.scrolling == options.scrolling { return }
      guard let owner, let generation, proof == RegionProof(owner: owner, generation: generation,
        draft: try preview(at: now), saved: current, store: store) else { throw RegionValidationError.stale }
    }
    if let pageID {
      try store.updatePage(pageID: pageID, name: name, url: url, mode: mode, phrase: phrase, intervalSeconds: interval,
        options: options, original: original, confirmLinkReset: confirmLinkReset, validate: verify, at: now)
      return pageID
    }
    try verify(nil)
    return try store.addPage(name: name, url: url, mode: mode, phrase: phrase, intervalSeconds: interval, options: options, at: now).id
  }
}
