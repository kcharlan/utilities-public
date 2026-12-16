import Foundation

/// One landing and selected root per observation. Dates are assigned only at commit.
public struct ConfirmationState: Codable, Equatable, Sendable {
  enum Unit: Hashable, Codable, Sendable {
    case text(String, Int, adding: Bool)
    case image(String, Int, adding: Bool)
    case status(Int, Int)
    case phrase(Bool, Bool)
    case reversal
  }
  struct Candidate: Codable, Equatable, Sendable {
    var unit: Unit
    var since: Date?
  }
  var split: Bool?
  var phraseRetry: Bool?
  var landing: String?
  var root = "document"
  var crossingStatus: Int?
  var reversal: Capture?
  // Confirmed additions still accompany removals first seen in the same observation.
  var companions: Set<Unit>?
  var candidates: [Candidate] = []
  var oldest: Date? { candidates.compactMap(\.since).min() }
  mutating func removeHiddenText(_ hidden: (String) -> Bool) {
    func matches(_ unit: Unit) -> Bool {
      if case .text(let key, _, _) = unit { return hidden(key) }
      return false
    }
    candidates.removeAll { matches($0.unit) }
    companions = companions?.filter { !matches($0) }
  }
  public init() {}
  func stamped(at completion: Date) -> Self {
    var copy = self
    for i in candidates.indices where candidates[i].since == nil {
      copy.candidates[i].since = completion
    }
    return copy
  }
}

extension Comparison {
  static func acceptedReference(_ baseline: Capture, for current: Capture) -> Capture {
    baseline.isRefusal && !current.isRefusal
      ? Capture(status: baseline.status, finalURL: baseline.finalURL, textLines: [], imageURLs: [])
      : baseline
  }
}

/// Shared addition sets avoid storing a quadratic list of companions per removal.
struct Confirmation {
  typealias Unit = ConfirmationState.Unit
  private let prior: [Unit: Date]
  private var companions: Set<Unit> = []
  private let beganAt: Date
  private(set) var state = ConfirmationState()
  private(set) var confirmed = false
  var waiting: CheckOutcome {
    state.candidates.contains { $0.since == nil } ? .pending : .awaitingConfirmation
  }

  init(_ previous: ConfirmationState, current: Capture, beganAt: Date,
       crossing: Bool = false, reversing: Bool = false, options: WatchOptions = .init()) {
    self.beganAt = beganAt
    state.landing = current.locationKey(options: options)
    if crossing { state.crossingStatus = current.status }
    if reversing { state.reversal = current }
    let sameReversal: Bool
    if let old = previous.reversal, reversing {
      sameReversal = Comparison.difference(from: old, to: current, noise: Noise()).isEmpty
    } else { sameReversal = (previous.reversal == nil && !reversing) }
    var stamps: [Unit: Date] = [:]
    if previous.landing == state.landing && previous.root == state.root &&
        previous.crossingStatus == state.crossingStatus && sameReversal {
      companions = previous.companions ?? []
      for candidate in previous.candidates { stamps[candidate.unit] = candidate.since }
    }
    prior = stamps
  }

  mutating func accept(_ unit: Unit, compatible: Bool = true) -> Bool {
    let since = compatible ? prior[unit] : nil
    if let since, beganAt >= since.addingTimeInterval(CheckEvaluator.confirmationDelay) {
      confirmed = true
      return true
    }
    state.candidates.append(.init(unit: unit, since: since))
    return false
  }

  mutating func project(_ base: [String], _ current: [String], excluding ignored: Set<String>,
                        images: Bool) -> [String] {
    let (added, removed) = Comparison.differences(base, current, excluding: ignored)
    let counts = Comparison.counts(base)
    var increments: [String: Int] = [:]
    var extras: [String] = []
    var common = false
    for key in added {
      increments[key, default: 0] += 1
      let n = counts[key, default: 0] + increments[key, default: 0]
      let unit: Unit = images ? .image(key, n, adding: true) : .text(key, n, adding: true)
      if companions.contains(unit) { common = true }
      if !removed.isEmpty {
        if state.companions == nil { state.companions = [] }
        state.companions?.insert(unit)
      }
      if accept(unit) { extras.append(key) }
    }
    let wasPure = !companions.contains {
      switch $0 {
      case .image(_, _, true): images
      case .text(_, _, true): !images
      default: false
      }
    }
    var decrements: [String: Int] = [:]
    var drop: [String: Int] = [:]
    for key in removed {
      let n = counts[key, default: 0] - decrements[key, default: 0]
      decrements[key, default: 0] += 1
      let unit: Unit = images ? .image(key, n, adding: false) : .text(key, n, adding: false)
      if accept(unit, compatible: common || (wasPure && added.isEmpty)) {
        drop[key, default: 0] += 1
      }
    }
    return base.filter { key in
      guard drop[key, default: 0] > 0 else { return true }
      drop[key, default: 0] -= 1
      return false
    } + extras
  }
}
