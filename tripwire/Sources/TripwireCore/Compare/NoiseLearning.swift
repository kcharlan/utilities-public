import Foundation

/// Automatic rows explain past instability. Only a manual ignore filters evidence.
struct NoiseLearning: Codable {
  struct Item: Hashable, Codable, Comparable {
    var kind: String
    var value: String

    static func < (lhs: Self, rhs: Self) -> Bool {
      (lhs.kind, lhs.value) < (rhs.kind, rhs.value)
    }
  }
  static func delivery(_ item: Item) -> Bool {
    item.kind == "text" && LineTemplate.delivery(item.value) != nil
  }

  var probation: Set<Item> = []
  var agreedOnce: Set<Item> = []
  var overrides: [Item: Date] = [:]

  mutating func interrupt() {
    probation = []
    agreedOnce = []
  }

  mutating func protect(_ item: Item, at now: Date) {
    overrides[item] = now
    if overrides.count > CheckEvaluator.automaticNoiseLimit,
       let oldest = overrides.min(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
      overrides.removeValue(forKey: oldest.key)
    }
  }

  mutating func observe(_ variation: Noise, rows: [NoiseRecord]) -> (promote: Set<Item>, retire: Set<Item>) {
    let automatic = Set(rows.filter { $0.source == .auto }.map { Item(kind: $0.kind.rawValue, value: $0.value) })
    let disputed = Set(variation.text.map { Item(kind: "text", value: $0) } +
      variation.images.map { Item(kind: "image", value: $0) })
    let eligible = disputed.subtracting(automatic).subtracting(overrides.keys)
    let promote = probation.intersection(eligible)
    let stable = automatic.subtracting(disputed)
    let retire = agreedOnce.intersection(stable)
    agreedOnce = stable.subtracting(retire)
    probation = Set(eligible.subtracting(promote).sorted().suffix(CheckEvaluator.automaticNoiseLimit))
    return (promote, retire)
  }
}
