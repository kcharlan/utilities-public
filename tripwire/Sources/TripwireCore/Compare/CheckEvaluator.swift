import Foundation

public struct PageSnapshot: Sendable {
  public var seenLinks: Set<String> = []
  public var retainedLocation: String?
  public var auth = AuthState()
  public var cookieLoss = false
  public var options = WatchOptions()
  public var lineRules = LineRuleState()
  public var addressKey: String
  public var mode: WatchMode
  public var phrase: String?
  public var baseline: Capture?
  public var noise: Noise
  public var userNoise: Noise
  public var automaticNoiseLocationKey: String?
  public var confirmation = ConfirmationState()
  public var openCapture: Capture?
  public var openChange: Difference?
  public var pendingSince: Date?
  public var pendingLocationKey: String?
  public var consecutiveFailures: Int
  public var failureAcknowledged: Bool
  public var failureNotified: Bool
  public init(
    addressKey: String, mode: WatchMode, phrase: String? = nil, baseline: Capture? = nil,
    noise: Noise = Noise(), userNoise: Noise = Noise(), automaticNoiseLocationKey: String? = nil,
    openChange: Difference? = nil, pendingSince: Date? = nil, pendingLocationKey: String? = nil,
    consecutiveFailures: Int = 0, failureAcknowledged: Bool = false, failureNotified: Bool = false
  ) {
    self.addressKey = addressKey
    self.mode = mode
    self.phrase = phrase
    self.baseline = baseline
    self.noise = noise
    self.userNoise = userNoise
    self.automaticNoiseLocationKey = automaticNoiseLocationKey
    self.openChange = openChange
    self.pendingSince = pendingSince
    self.pendingLocationKey = pendingLocationKey
    self.consecutiveFailures = consecutiveFailures
    self.failureAcknowledged = failureAcknowledged
    self.failureNotified = failureNotified
  }
  public func selectedNoise(for landing: String) -> Noise {
    landing == automaticNoiseLocationKey ? noise : userNoise
  }
}
public enum FailureKind: String, Sendable { case network, timeout, unstable, redirected, http }
public enum RebaseReason: Equatable, Sendable { case returnedToAddress, firstReadableText, refusalText, phraseUpgrade, previewUpgrade }
public enum CheckOutcome: Equatable, Sendable {
  case signInRequired(AuthReason)
  case baselineCaptured(Capture)
  case rebased(Capture, RebaseReason)
  case refusalContinues(Capture)
  case unchanged(rebaseline: Capture?)
  case pending, awaitingConfirmation
  case changed(Capture, Difference)
  case changeUpdated(Capture, Difference)
  case stillChanged(Capture)
  case reverted
  case failed(kind: FailureKind, detail: String)
}
public struct CheckDecision: Equatable, Sendable {
  public var linkInventory: [String]?
  public internal(set) var retryPostMismatch = false
  public var lineRules = LineRuleState()
  public var confirmation = ConfirmationState()
  public var diagnosticSample: Capture?
  var auth = AuthAssessment()
  var disputed: Noise?
  var retrySplit = false
  public var observedURL: String?
  public var outcome: CheckOutcome
  public var observedLandingKey: String?
  public var newNoise: Noise
  public var postFailureAlert: Bool
  public var postRecoveryNotice: Bool
}
public enum CheckEvaluator {
  public static let confirmationDelay: TimeInterval = 60
  public static let refusalStatuses: Set<Int> = Set([401, 403, 407, 429]).union(500...599)
  public static let noiseGuardMinimumLines = 4
  public static let automaticNoiseLimit = 5_000
  public static func evaluate(
    _ page: PageSnapshot, first: LoadResult, second: LoadResult?, beganAt: Date,
    failuresBeforeAlert: Int
  ) -> CheckDecision {
    var page = page
    let assessment = AuthAssessment.assess(page, first, second)
    if let reason = assessment.blocked {
      return CheckDecision(outcome: .signInRequired(reason), newNoise: Noise(),
        postFailureAlert: false, postRecoveryNotice: false)
    }
    if page.auth.episode != nil {
      page.confirmation = ConfirmationState()
      page.pendingSince = nil
      page.pendingLocationKey = nil
    }
    var result = compare(page, first: first, second: second, beganAt: beganAt,
                          failuresBeforeAlert: failuresBeforeAlert)
    result.auth = assessment
    return result
  }

  private static func compare(
    _ page: PageSnapshot, first: LoadResult, second: LoadResult?, beganAt: Date,
    failuresBeforeAlert: Int
  ) -> CheckDecision {
    var rules = page.lineRules
    rules.delivery?.lastCheckFiltered = false
    func fail(_ kind: FailureKind, _ detail: String = "") -> CheckDecision {
      rules.delivery?.suspend("The check failed.")
      var state = ConfirmationState()
      state.phraseRetry = page.confirmation.phraseRetry
      return CheckDecision(
        lineRules: rules, confirmation: state, outcome: .failed(kind: kind, detail: detail), observedLandingKey: nil, newNoise: Noise(),
        postFailureAlert: page.consecutiveFailures + 1 >= failuresBeforeAlert
          && !page.failureNotified && !page.failureAcknowledged, postRecoveryNotice: false)
    }
    func loadFailure(_ result: LoadResult?) -> CheckDecision? {
      guard case .failed(let failure) = result else { return nil }
      switch failure {
      case .network(let message): return fail(.network, message)
      case .timeout: return fail(.timeout)
      }
    }
    if let failure = loadFailure(first) ?? loadFailure(second) { return failure }
    guard case .loaded(let a) = first, case .loaded(let rawSecond) = second else {
      return fail(.unstable)
    }
    if page.mode == .newLinks || page.options.linkRule != nil {
      do { _ = try page.validateLinkPair(a, rawSecond) }
      catch RegionValidationError.differentLinks {
        var result = fail(.unstable, RegionValidationError.differentLinks.localizedDescription)
        result.retryPostMismatch = page.options.linkRule?.rows == .statusLinks
        return result
      }
      catch { return fail(.unstable, error.localizedDescription) }
      guard let keys = rawSecond.linkKeys else { return fail(.unstable, "Repair the link selection.") }
      func links(_ outcome: CheckOutcome, _ evidence: ConfirmationState = .init()) -> CheckDecision {
        CheckDecision(linkInventory: keys, confirmation: evidence, observedURL: rawSecond.finalURL,
          outcome: outcome, observedLandingKey: rawSecond.locationKey(options: page.options), newNoise: Noise(),
          postFailureAlert: false,
          postRecoveryNotice: page.consecutiveFailures > 0 && (page.failureNotified || page.failureAcknowledged))
      }
      guard let baseline = page.baseline else { return links(.baselineCaptured(rawSecond)) }
      let open = page.openChange?.addedLinks ?? []
      let known = page.seenLinks.union(baseline.linkKeys ?? []).union(open)
      var proof = Confirmation(page.confirmation, current: rawSecond, beganAt: beganAt, options: page.options)
      var additions = open
      for key in keys where !known.contains(key) {
        if proof.accept(.link(key)) { additions.append(key) }
      }
      let remaining = proof.state.candidates.isEmpty ? ConfirmationState() : proof.state
      if !proof.confirmed {
        if let card = page.openCapture { return links(.stillChanged(card), remaining) }
        return links(remaining.candidates.isEmpty ? .unchanged(rebaseline: nil) : proof.waiting, remaining)
      }
      guard additions.count <= LinkRule.maximumKeys else {
        // The pair itself was valid, even though its additions cannot fit on the card.
        var full = fail(.unstable, "Review the open change before adding more links. It would exceed \(LinkRule.maximumKeys) destinations.")
        full.linkInventory = keys
        full.observedURL = rawSecond.finalURL
        full.observedLandingKey = rawSecond.locationKey(options: page.options)
        return full
      }
      var card = rawSecond, difference = Difference()
      card.linkKeys = additions.sorted()
      difference.addedLinks = card.linkKeys
      return links(page.openChange == nil ? .changed(card, difference) : .changeUpdated(card, difference), remaining)
    }
    if let partial = [a, rawSecond].first(where: { $0.quality == .incomplete }) {
      return fail(.unstable, partial.incompleteReason.map { "incomplete page, " + $0 } ?? "incomplete page")
    }
    let count = page.options.effectiveRegions.regionCount
    guard [a, rawSecond, page.baseline, page.openCapture].compactMap({ $0 }).allSatisfy({
      $0.quality == .statusOnly || $0.validRegions(count)
    }), page.confirmation.validRegions(count) else { return fail(.unstable, "invalid region indices") }
    let landing = rawSecond.locationKey(options: page.options)
    let baselineKey = page.baseline?.locationKey(options: page.options)
    var disputed: Noise?
    func success(_ outcome: CheckOutcome, _ newNoise: Noise = Noise(), _ evidence: ConfirmationState = .init()) -> CheckDecision {
      if case .rebased = outcome { rules.delivery = nil }
      if rawSecond.status != 200 || rawSecond.quality != .complete { rules.delivery?.suspend("The response is unavailable.") }
      var state = evidence
      let split = disputed.map { $0 != Noise() } ?? false
      if split {
        state.split = true
        state.landing = landing
      }
      return CheckDecision(
        lineRules: rules, confirmation: state, diagnosticSample: rawSecond, disputed: disputed,
        retrySplit: split && !(page.confirmation.split == true && page.confirmation.landing == landing),
        observedURL: rawSecond.finalURL, outcome: outcome, observedLandingKey: landing, newNoise: newNoise,
        postFailureAlert: false,
        postRecoveryNotice: page.consecutiveFailures > 0
          && (page.failureNotified || page.failureAcknowledged))
    }
    guard a.locationKey(options: page.options) == landing, a.status > 0, a.status == rawSecond.status else {
      return fail(.unstable)
    }
    let b = a.quality == .complete && rawSecond.quality == .complete
      ? Comparison.restoringOmittedImages(from: a, into: rawSecond) : rawSecond
    guard b.imageURLs.count <= Capture.maxLines else { return fail(.unstable, "more than 20,000 images") }
    let baseline = page.baseline
    var pair = DeliveryLearning.verifiedPair(a, b, options: page.options)
    // Proven moves take precedence over failure and cannot seed another slot on this check.
    if let slot = rules.delivery, let (left, _) = pair,
       slot.landing != landing || slot.label != left.label || slot.path != left.path {
      rules.delivery = nil
      pair = nil
    }
    if !page.allows(landing) {
      return fail(.redirected, b.finalURL)
    }
    if (b.isRefusal && baseline?.isRefusal == false)
      || (page.mode.isPhrase && b.status >= 400 && !b.isRefusal) {
      return fail(.http, String(b.status))
    }
    let protectedCard = "the destination or response changed. Choose “Dismiss false alert” to keep the baseline. You can also mark the change as seen or start fresh"
    func statusOnly() -> CheckDecision {
      guard !page.options.effectiveRegions.hasExplicitRoots else {
        return fail(.unstable, "watched region unavailable")
      }
      guard page.options.requiredText == nil else { return fail(.unstable, "required text unavailable") }
      guard page.openChange == nil else { return fail(.unstable, protectedCard) }
      let blank = Capture.make(status: b.status, finalURL: b.finalURL, rawText: "", rawImages: [],
                               quality: .statusOnly)
      return success(baseline == nil ? .baselineCaptured(blank) : .refusalContinues(blank))
    }
    if let required = page.options.requiredText,
       !Comparison.contains(a, phrase: required) || !Comparison.contains(b, phrase: required) {
      return fail(.unstable, "required text missing")
    }
    if a.quality != .complete || rawSecond.quality != .complete {
      guard b.isRefusal, a.quality != .incomplete, rawSecond.quality != .incomplete else {
        return fail(.unstable, "incomplete page")
      }
      return statusOnly()
    }
    func manualKeys() -> Set<String> {
      guard page.mode == .any else { return [] }
      return Comparison.manualKeys(&rules, captures: [baseline, page.openCapture, a, b].compactMap { $0 },
        options: page.options, observed: [a, rawSecond], at: beganAt)
    }
    let reversing = page.mode == .any && baseline?.isRefusal == true &&
      page.openCapture?.isRefusal == false && b.isRefusal
    if reversing, let baseline {
      guard landing == baselineKey, b.status == baseline.status,
        !baseline.unverifiedEmptyRefusal,
        Comparison.difference(from: a, to: rawSecond, noise: Noise()).isEmpty
      else { return fail(.unstable) }
      var proof = Confirmation(page.confirmation, current: b, beganAt: beganAt, reversing: true, options: page.options)
      guard proof.accept(.reversal) else { return success(proof.waiting, Noise(), proof.state) }
      let keys = manualKeys()
      let projection = keys.isEmpty ? b : Comparison.restoring(keys, kind: .text, in: b, from: baseline)
      let d = Comparison.difference(from: baseline, to: projection, noise: page.userNoise.union(Noise(text: keys)))
      return success(d.isEmpty ? .reverted : .changeUpdated(projection, d))
    }
    // A refusal baseline is compared with a refusal of the same status at the same landing.
    // Any other refusal baseline is not comparable with this capture.
    let comparable =
      page.baseline.map {
        $0.isRefusal == b.isRefusal && baselineKey == landing
          && !($0.isRefusal && ($0.status != b.status || $0.textLines.isEmpty))
      } ?? false
    var selected = page.userNoise
    selected.text = Comparison.expanding(selected.text, in: [a, b, baseline, page.openCapture].compactMap { $0 })
    let left = a.slices, right = b.slices
    let references = comparable ? baseline?.slices : nil
    let variations = zip(left, rawSecond.slices).map { Comparison.noise(between: $0, and: $1) }
    for i in left.indices {
      let first = left[i].comparisonLines(excluding: selected.text)
      let second = right[i].comparisonLines(excluding: selected.text)
      let (extra, missing) = Comparison.differences(first, second, excluding: [])
      let reference = references.map { Set($0[i].comparisonLines(excluding: selected.text)) }
        ?? Set(first).union(second)
      if reference.count >= noiseGuardMinimumLines &&
          reference.intersection(extra + missing).count * 2 > reference.count {
        if b.isRefusal { return statusOnly() }
        if page.mode == .any { return fail(.unstable, count > 1 ? "region \(i + 1) did not settle" : "") }
      }
    }
    let phrase = (page.phrase ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if page.mode.isPhrase {
      guard b.isRefusal || (!a.textLines.isEmpty && !b.textLines.isEmpty) else {
        return fail(.unstable, "no readable text")
      }
      guard let firstMatch = a.match(phrase), let secondMatch = b.match(phrase) else {
        return fail(.unstable, "watched text unavailable")
      }
      if firstMatch != secondMatch {
        var retry = fail(.unstable, "the loads disagree about the watched text")
        if page.confirmation.phraseRetry != true {
          retry = success(.pending)
          retry.postRecoveryNotice = false
          retry.confirmation.landing = landing
        }
        retry.confirmation.phraseRetry = true
        return retry
      }
    }
    // Keep the raw instability guard above independent of every template.
    var previous = page.confirmation
    var resolved = manualKeys()
    let automatic = rules.resolveDelivery(page, pair, b, landing: landing, manual: resolved,
                                          previous: &previous, at: beganAt)
    resolved.formUnion(automatic)
    selected.text.formUnion(resolved)
    let learned = page.mode == .any ? variations.reduce(Noise()) { $0.union($1) } : Noise()
    let firstLines = left.map { $0.comparisonLines(excluding: selected.text) }
    let secondLines = right.map { $0.comparisonLines(excluding: selected.text) }
    if page.mode == .any {
      var text = Set<String>()
      for i in left.indices {
        let (extra, missing) = Comparison.differences(firstLines[i], secondLines[i], excluding: [])
        text.formUnion(Comparison.originals(extra, from: right[i], against: left[i], taking: .difference, excluding: selected.text))
        text.formUnion(Comparison.originals(missing, from: left[i], against: right[i], taking: .difference, excluding: selected.text))
      }
      disputed = Noise(text: text, images: learned.images.subtracting(selected.images))
    }
    func initial() -> Capture {
      guard page.mode == .any else { return b }
      return .joining(left.indices.map { i in
        Comparison.initial(left[i], right[i], mixed: !variations[i].images.isEmpty, ignoring: selected.text)
      })
    }
    guard let baseline else { return success(.baselineCaptured(initial()), learned) }
    if b.isRefusal {
      if baseline.status != b.status || baselineKey != landing {
        guard page.openChange == nil else { return fail(.unstable, protectedCard) }
        return success(.refusalContinues(initial()), learned)
      }
      // A verified empty body establishes absence. Only an unknown body needs adoption.
      if baseline.unverifiedEmptyRefusal {
        guard page.openChange == nil else { return fail(.unstable, protectedCard) }
        if b.textLines.isEmpty && b.imageURLs.isEmpty {
          return success(.unchanged(rebaseline: b), learned)
        }
        return success(.rebased(initial(), .refusalText), learned)
      }
    }
    var rebase: RebaseReason?
    if baseline.isRefusal && !b.isRefusal && page.mode.isPhrase {
      rebase = .firstReadableText
    } else if !baseline.isRefusal && baselineKey != page.addressKey
      && landing == page.addressKey
    {
      rebase = .returnedToAddress
    }
    if let rebase {
      guard page.openChange == nil else { return fail(.unstable, protectedCard) }
      return success(.rebased(initial(), rebase), learned)
    }
    if page.mode.isPhrase, baseline.match(phrase) == nil {
      guard page.openChange == nil else { return fail(.unstable, protectedCard) }
      return success(.rebased(b, .phraseUpgrade))
    }
    if page.mode == .any, baselineKey == landing, baseline.status == b.status,
       baseline.hasUnknownPreviews || page.openCapture?.hasUnknownPreviews == true {
      guard page.openChange == nil else { return fail(.unstable, protectedCard) }
      guard let seeded = baseline.seedingPreviews(a, b) else {
        return fail(.unstable, "the loads disagree beyond the preview")
      }
      if seeded != baseline { return success(.rebased(seeded, .previewUpgrade)) }
    }
    let accepted = Comparison.acceptedReference(baseline, for: b)
    let crossing = baseline.isRefusal && !b.isRefusal && page.openCapture?.isRefusal != false
    let base = crossing ? accepted : page.openCapture ?? baseline
    var proof = Confirmation(previous, current: b, beganAt: beganAt, crossing: crossing, options: page.options)
    let projection: Capture
    var d = Difference()
    if page.mode == .any {
      let status = base.status != b.status && proof.accept(.status(base.status, b.status))
        ? b.status : base.status
      let bases = base.slices, acceptedParts = accepted.slices
      projection = .joining(left.indices.map { i in
        let prior = bases[i].comparisonLines(excluding: selected.text)
        let current = Comparison.agreed(firstLines[i], secondLines[i], prior: prior)
        let inventory = variations[i].images.isEmpty ? right[i].imageURLs :
          Comparison.agreed(left[i].imageURLs, right[i].imageURLs, prior: bases[i].imageURLs)
        let region = count > 1 ? i : nil
        let lines = proof.project(prior, current, excluding: [], images: false, region: region)
        let images = proof.project(bases[i].imageURLs, inventory, excluding: selected.images, images: true, region: region)
        let visible = Comparison.originals(lines, from: bases[i], against: right[i], taking: .projection, excluding: selected.text)
        let hidden = selected.text.isEmpty ? [] : acceptedParts[i].identities.filter(selected.text.contains)
        return Capture.projected(status: status, finalURL: b.finalURL,
          identities: visible + hidden, images: images, sources: [bases[i], right[i], acceptedParts[i]])
      })
      d = Comparison.difference(from: accepted, to: projection, noise: selected)
    } else {
      let was = page.openChange?.phrase.map { $0 == .appeared } ?? Comparison.contains(base, phrase: phrase)
      let now = Comparison.contains(b, phrase: phrase)
      if was != now {
        if proof.accept(.phrase(was, now)), page.openChange == nil {
          if now != (page.mode == .textAppears) {
            return success(.unchanged(rebaseline: b), learned)
          }
          d.phrase = now ? .appeared : .disappeared
          d.watchedText = phrase
        }
      }
      projection = b
    }
    if !proof.confirmed {
      if !proof.state.candidates.isEmpty { return success(proof.waiting, learned, proof.state) }
      if let open = page.openCapture { return success(.stillChanged(open), learned) }
      return success(.unchanged(rebaseline: nil), learned)
    }
    var remaining = proof.state.candidates.isEmpty ? ConfirmationState() : proof.state
    // Once status is confirmed, outstanding lines belong to the readable projection.
    remaining.crossingStatus = nil
    if d.isEmpty {
      return success(page.openChange == nil ? .unchanged(rebaseline: nil) : .reverted, learned, remaining)
    }
    return success(page.openChange == nil ? .changed(projection, d) : .changeUpdated(projection, d),
                   learned, remaining)
  }
}
