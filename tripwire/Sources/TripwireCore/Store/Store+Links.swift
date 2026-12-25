import Foundation

extension Store {
  func validateLinkDecision(_ decision: CheckDecision, for page: PageRecord) throws {
    let invalid = StoreError.invalidData("Inconsistent link check")
    let keys = decision.linkInventory ?? []
    var open = Set(page.openChange?.difference.addedLinks ?? [])
    switch decision.outcome {
    case .failed where decision.linkInventory != nil:
      guard decision.confirmation == .init(), page.openChange != nil else { throw invalid }
    case .failed, .signInRequired:
      guard decision.confirmation == .init(), decision.linkInventory == nil else { throw invalid }
      return
    case .baselineCaptured(let sample):
      guard page.baseline == nil, sample.linkKeys == keys, decision.confirmation == .init() else { throw invalid }
      return
    case .changed(let sample, _), .changeUpdated(let sample, _):
      let updated = Set(sample.linkKeys ?? [])
      guard open.isStrictSubset(of: updated),
            updated.subtracting(open).isSubset(of: Set(page.pendingLinks).intersection(keys)) else { throw invalid }
      if case .changeUpdated = decision.outcome, page.openChange == nil { throw invalid }
      open = updated
    case .stillChanged:
      guard page.openChange != nil else { throw invalid }
    case .unchanged(nil), .pending, .awaitingConfirmation:
      guard page.openChange == nil else { throw invalid }
    default: throw invalid
    }
    guard page.baseline != nil, page.options.linkRule?.validInventory(keys) == true,
          decision.observedLandingKey == page.accessLocation else { throw invalid }
    if case .failed = decision.outcome { return }

    // Validate before stamping. Each unseen destination outside the resulting
    // card must either retain its old timestamp or arrive without one.
    let accepted = try seenLinks(pageID: page.id, among: keys)
    let prior = Dictionary(uniqueKeysWithValues: page.confirmation.candidates.map { ($0.unit, $0) })
    let expected = keys.compactMap { key -> ConfirmationState.Candidate? in
      guard !accepted.contains(key), !open.contains(key) else { return nil }
      let unit = ConfirmationState.Unit.link(key)
      return prior[unit] ?? .init(unit: unit, since: nil)
    }
    guard decision.confirmation.candidates == expected else { throw invalid }
  }

  /// Only query bounded sets from a capture or a saved card. The lifetime set may be large.
  public func seenLinks(pageID: Int64, among keys: [String]) throws -> Set<String> {
    guard !keys.isEmpty else { return [] }
    guard keys.count <= LinkRule.maximumKeys else { throw StoreError.invalidData("Too many link keys") }
    let slots = Array(repeating: "?", count: keys.count).joined(separator: ",")
    return Set(try query("SELECT destination FROM seen_links WHERE page_id=? AND destination IN (\(slots))",
      [.int(pageID)] + keys.map(SQLValue.text)) { $0.text(0) })
  }

  func acceptLinks(_ keys: [String], for page: PageRecord) throws {
    guard page.options.linkRule?.validInventory(keys) == true else {
      throw StoreError.invalidData("Invalid link destinations")
    }
    let insert = try prepare("INSERT INTO seen_links(page_id,destination) VALUES(?,?)")
    for key in keys { try insert.run([.int(page.id), .text(key)]) }
  }

  /// Validate a complete record. During Mark as seen, for example, the open
  /// and accepted sets overlap until the old card has been closed.
  func validateLinks(_ page: PageRecord) throws {
    let invalid = StoreError.invalidData("Inconsistent saved link evidence")
    let proof = page.confirmation
    if page.mode != .newLinks {
      guard page.options.linkRule == nil, page.linkInventory == nil, page.baseline?.linkKeys == nil,
            page.openChange?.capture?.linkKeys == nil, page.openChange?.difference.addedLinks == nil,
            proof.reversal?.linkKeys == nil, page.pendingLinks.isEmpty,
            proof.companions?.contains(where: { $0.linkKey != nil }) != true else { throw invalid }
      return
    }
    guard let rule = page.options.linkRule, page.phrase == nil, page.options.scrolling != .selectedRegion,
          PageAddress.validate(page.url.absoluteString) != nil, try userVersion() >= 4 else { throw invalid }
    guard let baseline = page.baseline else {
      guard page.linkInventory == nil, page.openChange == nil, proof == .init(), page.pendingSince == nil,
            try query("SELECT 1 FROM seen_links WHERE page_id=? LIMIT 1", [.int(page.id)], { $0.int(0) }).isEmpty
      else { throw invalid }
      return
    }
    func valid(_ sample: Capture) -> Bool {
      sample.quality == .complete && sample.incompleteReason == nil && (200...299).contains(sample.status) &&
        PageAddress.validate(sample.finalURL) != nil && sample.locationKey(options: page.options) == page.accessLocation &&
        sample.textLines.isEmpty && sample.imageURLs.isEmpty && rule.validInventory(sample.linkKeys ?? []) &&
        (page.options.requiredText.map { sample.match($0) == true } ?? true)
    }
    guard valid(baseline), let seed = baseline.linkKeys, let latest = page.linkInventory,
          rule.validInventory(latest.keys), try seenLinks(pageID: page.id, among: seed).count == seed.count
    else { throw invalid }
    var open = Set<String>()
    if let card = page.openChange {
      guard let capture = card.capture, valid(capture), let keys = capture.linkKeys else { throw invalid }
      var expected = Difference()
      expected.addedLinks = keys
      guard rule.validInventory(card.difference.addedLinks ?? []), expected == card.difference,
            try seenLinks(pageID: page.id, among: keys).isEmpty else { throw invalid }
      open = Set(keys)
    }
    let pending = page.pendingLinks
    var expected = ConfirmationState()
    if !pending.isEmpty {
      expected.landing = page.accessLocation
      expected.candidates = proof.candidates
      guard rule.validInventory(pending), pending.count == proof.candidates.count,
            proof.candidates.allSatisfy({ $0.since != nil }), Set(pending).isSubset(of: latest.keys),
            open.isDisjoint(with: pending), try seenLinks(pageID: page.id, among: pending).isEmpty
      else { throw invalid }
    }
    guard proof == expected, page.pendingSince == proof.oldest, page.pendingLocationKey == expected.landing
    else { throw invalid }
  }
}
