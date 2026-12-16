import Foundation

public struct PageSnapshot: Sendable {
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
public enum RebaseReason: Equatable, Sendable { case returnedToAddress, firstReadableText, refusalText }
public enum CheckOutcome: Equatable, Sendable {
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
  public var confirmation = ConfirmationState()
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
    func fail(_ kind: FailureKind, _ detail: String = "") -> CheckDecision {
      CheckDecision(
        outcome: .failed(kind: kind, detail: detail), observedLandingKey: nil, newNoise: Noise(),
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
    func success(_ outcome: CheckOutcome, _ newNoise: Noise = Noise(), _ evidence: ConfirmationState = .init()) -> CheckDecision {
      CheckDecision(
        confirmation: evidence, outcome: outcome, observedLandingKey: rawSecond.locationKey, newNoise: newNoise,
        postFailureAlert: false,
        postRecoveryNotice: page.consecutiveFailures > 0
          && (page.failureNotified || page.failureAcknowledged))
    }
    guard a.locationKey == rawSecond.locationKey, a.status == rawSecond.status else {
      return fail(.unstable)
    }
    let b = Comparison.restoringOmittedImages(from: a, into: rawSecond)
    let baseline = page.baseline
    let reversing = page.mode == .any && baseline?.isRefusal == true &&
      page.openCapture?.isRefusal == false && b.isRefusal
    if reversing, let baseline {
      guard b.locationKey == baseline.locationKey, b.status == baseline.status,
        !baseline.textLines.isEmpty || !baseline.imageURLs.isEmpty,
        Comparison.difference(from: a, to: rawSecond, noise: Noise()).isEmpty
      else { return fail(.unstable) }
      var proof = Confirmation(page.confirmation, current: b, beganAt: beganAt, reversing: true)
      guard proof.accept(.reversal) else { return success(proof.waiting, Noise(), proof.state) }
      let d = Comparison.difference(from: baseline, to: b, noise: page.userNoise)
      return success(d.isEmpty ? .reverted : .changeUpdated(b, d))
    }
    if let baseline, b.locationKey != baseline.locationKey && b.locationKey != page.addressKey {
      return fail(.redirected, b.finalURL)
    }
    if b.isRefusal, let baseline, !baseline.isRefusal { return fail(.http, String(b.status)) }
    // A refusal baseline is compared with a refusal of the same status at the same landing.
    // Any other refusal baseline is not comparable with this capture.
    let comparable =
      page.baseline.map {
        $0.isRefusal == b.isRefusal && $0.locationKey == b.locationKey
          && !($0.isRefusal && ($0.status != b.status || $0.textLines.isEmpty))
      } ?? false
    let selected = page.selectedNoise(for: b.locationKey)
    let reference: Set<String>
    if let baseline, comparable {
      reference = Set(baseline.textLines).subtracting(selected.text)
    } else {
      reference = Set(a.textLines).union(b.textLines).subtracting(selected.text)
    }
    let learned = Comparison.noise(between: a, and: rawSecond).subtracting(selected)
    if reference.count >= noiseGuardMinimumLines
      && reference.intersection(learned.text).count * 2 > reference.count
    {
      // A block page whose content rotates is compared on its status alone.
      guard b.isRefusal, page.openChange == nil else { return fail(.unstable) }
      let blank = Capture(status: b.status, finalURL: b.finalURL, textLines: [], imageURLs: [])
      guard baseline != nil else { return success(.baselineCaptured(blank)) }
      return success(.refusalContinues(blank))
    }
    guard let baseline else { return success(.baselineCaptured(b), learned) }
    if b.isRefusal {
      if baseline.status != b.status || baseline.locationKey != b.locationKey {
        guard page.openChange == nil else { return fail(.unstable) }
        return success(.refusalContinues(b), learned)
      }
      // A refusal baselined before refusal text was kept has no content; adopt the text silently.
      if baseline.textLines.isEmpty && baseline.imageURLs.isEmpty
        && !(b.textLines.isEmpty && b.imageURLs.isEmpty)
      {
        return success(.rebased(b, .refusalText), learned)
      }
    }
    var rebase: RebaseReason?
    if baseline.isRefusal && !b.isRefusal && page.mode != .any {
      rebase = .firstReadableText
    } else if !baseline.isRefusal && baseline.locationKey != page.addressKey
      && b.locationKey == page.addressKey
    {
      rebase = .returnedToAddress
    }
    if let rebase { return success(.rebased(b, rebase), learned) }
    let accepted = Comparison.acceptedReference(baseline, for: b)
    let crossing = baseline.isRefusal && !b.isRefusal && page.openCapture?.isRefusal != false
    let base = crossing ? accepted : page.openCapture ?? baseline
    var proof = Confirmation(page.confirmation, current: b, beganAt: beganAt, crossing: crossing)
    let projection: Capture
    var d = Difference()
    if page.mode == .any {
      let ignored = selected.union(learned)
      let status = base.status != b.status && proof.accept(.status(base.status, b.status))
        ? b.status : base.status
      let lines = proof.project(base.textLines, b.textLines, excluding: ignored.text, images: false)
      let images = proof.project(base.imageURLs, b.imageURLs, excluding: ignored.images, images: true)
      projection = Capture(status: status, finalURL: b.finalURL, textLines: lines, imageURLs: images)
      d = Comparison.difference(from: accepted, to: projection, noise: page.userNoise)
    } else {
      let phrase = (page.phrase ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let was = page.openChange?.phrase.map { $0 == .appeared } ?? Comparison.contains(base, phrase: phrase)
      let now = Comparison.contains(b, phrase: phrase)
      if was != now {
        if page.openChange == nil && now != (page.mode == .textAppears) {
          return success(.unchanged(rebaseline: b), learned)
        }
        if proof.accept(.phrase(was, now)), page.openChange == nil {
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
