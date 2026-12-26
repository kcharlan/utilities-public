import Foundation

public enum RegionValidationError: LocalizedError, Equatable {
  case conflict, stale, differentLinks, invalid(String)
  public var errorDescription: String? {
    switch self {
    case .conflict: "This page changed or was deleted. Reopen it before saving."
    case .stale: "Verify your selection again using Choose links or Edit regions, then save."
    case .differentLinks: "The two fresh loads found different links. Retry verification or repair selection."
    case .invalid(let message): message
    }
  }
}

extension PageSnapshot {
  /// A production pair always compares complete sets. Only the interactive
  /// browser may have mounted a different number of rows.
  func validateLinkPair(_ a: Capture, _ b: Capture, interactiveExamples: Set<String>? = nil) throws -> Bool {
    guard mode == .newLinks, phrase == nil, let rule = options.linkRule else {
      throw RegionValidationError.invalid("Choose links before verification.")
    }
    if let issue = a.incompleteReason ?? b.incompleteReason { throw RegionValidationError.invalid(issue) }
    guard let left = a.linkKeys, let right = b.linkKeys,
      rule.validInventory(left), rule.validInventory(right) else {
      throw RegionValidationError.invalid("No valid matching links. Check sign-in or repair selection.")
    }
    let landing = a.locationKey(options: options)
    guard PageAddress.validate(a.finalURL) != nil, PageAddress.validate(b.finalURL) != nil,
      landing == b.locationKey(options: options), referenceLocation == nil || referenceLocation == landing else {
      throw RegionValidationError.invalid("The destinations disagree or differ from the saved landing.")
    }
    let assessment = AuthAssessment.assess(self, .loaded(a), .loaded(b))
    guard assessment.eligible, assessment.blocked == nil else {
      throw RegionValidationError.invalid("Check sign-in, successful loads and required text in the list.")
    }
    if let interactiveExamples {
      guard !interactiveExamples.intersection(left).isDisjoint(with: right) else {
        throw RegionValidationError.invalid("Pick a matching link visible on both the preview and fresh load.")
      }
    } else if left != right {
      throw RegionValidationError.differentLinks
    }
    return assessment.possible
  }
}

extension PageRecord {
  public var accessLocation: String? { baseline?.locationKey(options: options) ?? retainedLocation }

  func sameEditorFields(_ other: Self) -> Bool {
    id == other.id && name == other.name && url == other.url && mode == other.mode &&
      phrase == other.phrase && intervalSeconds == other.intervalSeconds && options == other.options
  }

  func keepsAccess(url: URL, mode: WatchMode, phrase: String?, options: WatchOptions) -> Bool {
    self.url == url && self.mode == mode && self.phrase == phrase &&
      self.options.ignoredPageQueryNames == options.ignoredPageQueryNames &&
      (mode == .newLinks || self.options.retainedImageQueryNames == options.retainedImageQueryNames) &&
      self.options.requiredText == options.requiredText
  }

  /// Evaluate both policies without applying a check or learning a new destination.
  public func validateRegions(_ a: Capture, _ b: Capture, saved: PageRecord?, cookieLoss: Bool,
                              interactiveExamples: Set<String>? = nil) throws -> Bool {
    guard (mode == .newLinks) == (options.linkRule != nil) else {
      throw RegionValidationError.invalid("Choose links before verification.")
    }
    if mode == .newLinks, let issue = a.incompleteReason ?? b.incompleteReason {
      throw RegionValidationError.invalid(issue)
    }
    guard a.status == b.status, (200...299).contains(a.status),
      a.quality == .complete, b.quality == .complete, a.auth.form == false, b.auth.form == false
    else { throw RegionValidationError.invalid("Both loads need a successful response, complete content and no sign-in form.") }
    for sample in [a, b] {
      if let index = sample.emptyRegions(options.effectiveRegions.regionCount).first {
        throw RegionValidationError.invalid("Region \(index + 1) has no usable text or images. Wait, expand or reselect.")
      }
    }
    if mode.isPhrase {
      guard let phrase, !a.textLines.isEmpty, !b.textLines.isEmpty,
        let match = a.match(phrase), match == b.match(phrase)
      else { throw RegionValidationError.invalid("The two loads must agree on the phrase in readable text.") }
    }
    var future = snapshot(noise: .init(), userNoise: .init())
    var checks = [PageSnapshot]()
    if let saved, saved.url == url {
      var current = future
      current.options = WatchOptions(ignoredPageQueryNames: Array(saved.options.ignoredPageQueryNames),
        retainedImageQueryNames: Array(options.retainedImageQueryNames), requiredText: options.requiredText,
        regions: options.effectiveRegions, scrolling: options.scrolling, linkRule: options.linkRule)!
      current.addressKey = PageAddress.locationKey(url, options: current.options)
      current.auth = saved.auth
      current.retainedLocation = saved.accessLocation
      current.cookieLoss = cookieLoss
      checks.append(current)
      if saved.keepsAccess(url: url, mode: mode, phrase: phrase, options: options) {
        future = current
      }
    }
    checks.append(future)
    var possible = false
    for check in checks {
      if mode == .newLinks {
        possible = try check.validateLinkPair(a, b, interactiveExamples: interactiveExamples) || possible
        continue
      }
      let landing = a.locationKey(options: check.options)
      guard landing == b.locationKey(options: check.options), check.allows(landing)
      else { throw RegionValidationError.invalid("The destinations disagree or differ from the saved landing.") }
      let assessment = AuthAssessment.assess(check, .loaded(a), .loaded(b))
      guard assessment.eligible, assessment.blocked == nil else {
        throw RegionValidationError.invalid("Check sign-in, readable content and required text on both loads.")
      }
      possible = possible || assessment.possible
    }
    return possible
  }
}

extension Capture {
  public func emptyRegions(_ count: Int) -> [Int] {
    var present = Set(lineRegions ?? (textLines.isEmpty ? [] : [0]))
    if linkKeys?.isEmpty == false { present.insert(0) }
    present.formUnion(imageRegions ?? (imageURLs.isEmpty ? [] : [0]))
    return (0..<count).filter { !present.contains($0) }
  }
}
