import Foundation

public enum RegionValidationError: LocalizedError, Equatable {
  case conflict, stale, invalid(String)
  public var errorDescription: String? {
    switch self {
    case .conflict: "This page changed or was deleted. Reopen it before saving."
    case .stale: "Verify the selection in Edit regions, then save again."
    case .invalid(let message): message
    }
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
      self.options.retainedImageQueryNames == options.retainedImageQueryNames &&
      self.options.requiredText == options.requiredText
  }

  /// Evaluate both policies without applying a check or learning a new destination.
  public func validateRegions(_ a: Capture, _ b: Capture, saved: PageRecord?, cookieLoss: Bool) throws -> Bool {
    guard mode != .newLinks, options.linkRule == nil else {
      throw RegionValidationError.invalid("Link verification unavailable.")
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
        regions: options.effectiveRegions, scrolling: options.scrolling)!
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
    present.formUnion(imageRegions ?? (imageURLs.isEmpty ? [] : [0]))
    return (0..<count).filter { !present.contains($0) }
  }
}
