import CryptoKit
import Foundation

private func fingerprint(_ value: String) -> String {
  Data(SHA256.hash(data: Data(value.precomposedStringWithCanonicalMapping.utf8))).base64EncodedString()
}

public struct DeliveryHint: Sendable {
  let line: String
  let index: Int
  let path: [String]

  public init(line: String, index: Int, path: [String]) {
    self.line = line
    self.index = index
    self.path = path
  }

  public init?(_ object: Any?) {
    guard let fields = object as? [String: Any], let line = fields["line"] as? String,
          let index = fields["index"] as? Int, let path = fields["path"] as? [String] else { return nil }
    self.init(line: line, index: index, path: path)
  }

  func verify(_ documents: [String], regions: RegionRules) -> DeliveryProof? {
    guard regions.watch == nil, regions.frames.isEmpty, let body = documents.first,
          (1...32).contains(path.count),
          path.allSatisfy({ $0.wholeMatch(of: /[a-z][a-z0-9-]*:[1-9][0-9]*:(header|nav|banner|navigation)?/) != nil }),
          path.contains(where: { !$0.hasSuffix(":") }) else { return nil }
    let lines = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    let key = collapseWhitespace(line)
    guard lines.indices.contains(index), lines[index].utf8.elementsEqual(line.utf8),
          let rule = LineTemplate.delivery(key) else { return nil }
    return DeliveryProof(key: key, label: rule.prefix, path: fingerprint(path.joined(separator: "/")))
  }
}

struct DeliveryProof: Sendable {
  let key, label, path: String
  var digest: String { fingerprint(key) }
}

// Live provenance is neither part of a stored capture nor its content identity.
struct TransientDelivery: Equatable, Sendable {
  var auth = AuthEvidence()
  var proof: DeliveryProof?
  static func == (_: Self, _: Self) -> Bool { true }
}

extension Capture {
  var deliveryLines: [String] { identities.filter(DeliveryLearning.hasLabel) }
}

public struct DeliveryLearning: Codable, Equatable, Sendable {
  struct Pair: Codable, Equatable, Sendable {
    let first, second: String
    var split: Bool { first != second }
  }
  let landing, label, path: String
  // nil means a proven initial split, never inferred from an empty inventory.
  let accepted: String?
  var window: [Pair] = []
  public enum Activation: String, Codable, Sendable { case splits, rotation }
  public internal(set) var activation: Activation?
  public internal(set) var lastApplied: Date?
  public internal(set) var lastCheckFiltered = false
  public internal(set) var suspension: String?
  public var checks: Int { window.count }
  public var splits: Int { window.count(where: \.split) }
  public var filtering: Bool { activation != nil && suspension == nil }

  static func hasLabel(_ key: String) -> Bool {
    ["Deliver to", "Delivering to"].contains { label in
      guard key.hasPrefix(label) else { return false }
      guard let next = key.dropFirst(label.count).first else { return true }
      return next.isWhitespace || next.isPunctuation
    }
  }

  // The caller already checked that both effective landings agree.
  static func verifiedPair(_ a: Capture, _ b: Capture, options: WatchOptions) -> (DeliveryProof, DeliveryProof)? {
    guard a.status == 200, b.status == 200, a.quality == .complete, b.quality == .complete,
          options.regions.watch == nil, options.regions.frames.isEmpty,
          PageAddress.validate(a.finalURL) != nil, PageAddress.validate(b.finalURL) != nil,
          let left = a.transient.proof, let right = b.transient.proof,
          left.path == right.path, left.label == right.label else { return nil }
    return (left, right)
  }

  var valid: Bool {
    let hashes = [path] + [accepted].compactMap { $0 } + window.flatMap { [$0.first, $0.second] }
    return !landing.isEmpty && ["Deliver to ", "Delivering to "].contains(label) &&
      window.count <= 6 && hashes.allSatisfy { Data(base64Encoded: $0)?.count == 32 } &&
      (activation == nil) == (lastApplied == nil)
  }

  func matches(_ reference: Capture, options: WatchOptions) -> Bool {
    reference.status == 200 && reference.locationKey(options: options) == landing &&
      reference.deliveryLines.map(fingerprint) == [accepted].compactMap { $0 }
  }

  mutating func suspend(_ reason: String) {
    window = []
    suspension = reason
  }

  mutating func record(_ a: DeliveryProof, _ b: DeliveryProof, at now: Date) {
    suspension = nil
    window.append(Pair(first: a.digest, second: b.digest))
    if window.count > 6 { window.removeFirst() }
    if activation == nil {
      let last = window.suffix(3)
      if splits >= 2 { activation = .splits }
      else if last.count == 3 && !last.contains(where: \.split) &&
        zip(last, last.dropFirst()).allSatisfy({ $0.first != $1.first }) { activation = .rotation }
    }
    lastCheckFiltered = filtering
    if filtering { lastApplied = now }
  }
}

extension LineRuleState {
  mutating func stopDelivery() {
    deliveryStopped = true
    delivery = nil
  }

  mutating func resolveDelivery(_ page: PageSnapshot, _ pair: (DeliveryProof, DeliveryProof)?,
                                _ b: Capture, landing: String,
                                manual: Set<String>, previous: inout ConfirmationState, at now: Date) -> Set<String> {
    guard deliveryStopped != true, page.mode == .any else { return [] }
    if delivery != nil && page.baseline == nil {
      delivery = nil
      return []
    }
    let reference = page.baseline.map { Comparison.acceptedReference($0, for: b) }
    if let delivery, let reference, !reference.isRefusal,
       reference.quality == .complete, !reference.hasUnknownPreviews,
       !delivery.matches(reference, options: page.options) {
      self.delivery = nil
      return []
    }
    guard let (left, right) = pair else {
      delivery?.suspend("Could not verify the same delivery control on both loads.")
      return []
    }
    let accepted = reference?.deliveryLines ?? []
    let keys = Set(accepted + [left.key, right.key])
    guard reference.map({ $0.quality == .complete && $0.status == 200 && !$0.hasUnknownPreviews &&
      $0.locationKey(options: page.options) == landing }) ?? true,
      keys.isDisjoint(with: manual) else {
      delivery?.suspend("A similar-line rule applies or the accepted page is unavailable.")
      return []
    }
    if let card = page.openChange {
      guard let open = page.openCapture, open.status == 200, open.quality == .complete,
            !open.hasUnknownPreviews, open.locationKey(options: page.options) == landing,
            open.deliveryLines == accepted,
            !(card.addedLines + card.removedLines).contains(where: DeliveryLearning.hasLabel) else {
        delivery?.suspend("Review the open change before learning resumes.")
        return []
      }
    }
    if delivery == nil {
      guard reference == nil || (accepted == [left.key] && left.key == right.key) else { return [] }
      delivery = DeliveryLearning(landing: landing, label: left.label, path: left.path,
                                  accepted: left.key == right.key ? left.digest : nil)
    }
    let activating = delivery?.activation == nil
    delivery?.record(left, right, at: now)
    guard let delivery, delivery.filtering else { return [] }
    if activating {
      let hidden = Set(delivery.window.flatMap { [$0.first, $0.second] } + accepted.map(fingerprint))
      previous.removeHiddenText { DeliveryLearning.hasLabel($0) && hidden.contains(fingerprint($0)) }
    }
    return keys
  }
}
