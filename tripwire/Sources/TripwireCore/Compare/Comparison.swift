import Foundation

public struct Noise: Equatable, Sendable {
  public var text: Set<String>
  public var images: Set<String>
  public init(text: Set<String> = [], images: Set<String> = []) {
    self.text = text
    self.images = images
  }
  public func union(_ other: Noise) -> Noise {
    Noise(text: text.union(other.text), images: images.union(other.images))
  }
  public func subtracting(_ other: Noise) -> Noise {
    Noise(text: text.subtracting(other.text), images: images.subtracting(other.images))
  }
}
public enum PhraseFlip: String, Codable, Sendable { case disappeared, appeared }
public struct Difference: Codable, Equatable, Sendable {
  public var addedLinks: [String]?
  public var addedLines: [String] = []
  public var removedLines: [String] = []
  public var addedImages: [String] = []
  public var removedImages: [String] = []
  /// Parallel to added then removed lines, followed by added then removed images.
  public var rowRegions: [Int]?
  func validRegions(_ count: Int) -> Bool {
    let length = addedLines.count + removedLines.count + addedImages.count + removedImages.count
    guard let rowRegions else { return count == 1 || length == 0 }
    return count > 1 && rowRegions.count == length && rowRegions.allSatisfy { (0..<count).contains($0) }
  }
  /// Missing keys on legacy cards are safe only for untruncated values.
  public var lineKeys: [String]?
  public var imageKeys: [String]?
  private func displayed(_ kind: NoiseKind) -> [String] {
    kind == .image ? addedImages + removedImages : addedLines + removedLines
  }
  /// Missing identities cannot authorize Ignore, but the preview may still be visible.
  func mayDisplay(_ value: String, kind: NoiseKind) -> Bool {
    zip(keys(kind), displayed(kind)).contains { key, preview in
      key.isEmpty ? value.hasPrefix(preview) : key == value
    }
  }
  public func keys(_ kind: NoiseKind) -> [String] {
    let values = displayed(kind)
    if let exact = kind == .image ? imageKeys : lineKeys {
      return exact.count == values.count ? exact : Array(repeating: "", count: values.count)
    }
    return values.map { kind == .image || $0.count < Capture.maxLineLength ? $0 : "" }
  }
  public var statusBefore: Int?
  public var statusAfter: Int?
  public var phrase: PhraseFlip?
  public var watchedText: String?
  public init() {}
  public var isEmpty: Bool {
    addedLines.isEmpty && removedLines.isEmpty && addedImages.isEmpty && removedImages.isEmpty
      && statusBefore == nil && statusAfter == nil && phrase == nil && (addedLinks?.isEmpty ?? true)
  }
  public var summary: String {
    func content(_ added: Int, _ removed: Int, _ noun: String) -> String? {
      guard added + removed > 0 else { return nil }
      func label(_ n: Int) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
      if added > 0 && removed > 0 { return "\(label(added)) added, \(removed) removed" }
      return added > 0 ? "\(label(added)) added" : "\(label(removed)) removed"
    }
    var parts = [
      content(addedLinks?.count ?? 0, 0, "link"),
      content(addedLines.count, removedLines.count, "line"),
      content(addedImages.count, removedImages.count, "image"),
    ].compactMap { $0 }
    if let before = statusBefore, let after = statusAfter {
      parts.append("status changed from \(before) to \(after)")
    }
    if let phrase, let watchedText {
      parts.append(
        "“\(watchedText)” \(phrase == .appeared ? "is now on the page" : "is no longer on the page")"
      )
    }
    let result = parts.joined(separator: ", ")
    guard let first = result.first, first.isLetter else { return result }
    return first.uppercased() + result.dropFirst()
  }
}
public enum Comparison {
  static func restoring(_ keys: Set<String>, kind: NoiseKind, in capture: Capture,
                         from reference: Capture) -> Capture {
    if capture.regionCount != nil {
      return .joining(zip(capture.slices, reference.slices).map {
        restoring(keys, kind: kind, in: $0, from: $1)
      })
    }
    func restored(_ values: [String], _ accepted: [String]) -> [String] {
      let prior = Comparison.counts(accepted), current = Comparison.counts(values)
      let changed = keys.filter { prior[$0] != current[$0] }
      return values.filter { !changed.contains($0) } + accepted.filter(changed.contains)
    }
    return Capture.projected(status: capture.status, finalURL: capture.finalURL,
      identities: kind == .text ? restored(capture.identities, reference.identities) : capture.identities,
      images: kind == .image ? restored(capture.imageURLs, reference.imageURLs) : capture.imageURLs,
      sources: [reference, capture])
  }

  /// Resolve whole identities once, before counting or projecting occurrences.
  static func manualKeys(_ rules: inout LineRuleState, captures: [Capture],
                         options: WatchOptions, observed: [Capture] = [], at date: Date? = nil) -> Set<String> {
    guard !rules.manual.isEmpty, let first = captures.first else { return [] }
    let landing = first.locationKey(options: options)
    guard captures.allSatisfy({ PageAddress.validate($0.finalURL) != nil &&
      $0.locationKey(options: options) == landing }) else { return [] }
    let current = Set(observed.flatMap(\.identities))
    let keys = current.union(captures.flatMap(\.identities))
    var result = Set<String>()
    for index in rules.manual.indices where rules.manual[index].landing == landing {
      let matched = keys.filter(rules.manual[index].template.matches)
      result.formUnion(matched)
      if let date, !current.isDisjoint(with: matched) { rules.manual[index].lastMatched = date }
    }
    return result
  }

  static func counts(_ values: [String]) -> [String: Int] {
    values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
  }
  static func differences(_ a: [String], _ b: [String], excluding: Set<String>) -> (
    [String], [String]
  ) {
    let ac = counts(a)
    let bc = counts(b)
    func extras(_ ordered: [String], _ left: [String: Int], _ right: [String: Int]) -> [String] {
      var seen = Set<String>()
      var result: [String] = []
      for value in ordered where !excluding.contains(value) && seen.insert(value).inserted {
        let count = max(0, left[value, default: 0] - right[value, default: 0])
        result.append(contentsOf: repeatElement(value, count: count))
      }
      return result
    }
    return (extras(b, bc, ac), extras(a, ac, bc))
  }
  public static func noise(between a: Capture, and b: Capture) -> Noise {
    if a.regionCount != nil {
      return zip(a.slices, b.slices).reduce(Noise()) { $0.union(noise(between: $1.0, and: $1.1)) }
    }
    let (la, lr) = differences(a.identities, b.identities, excluding: [])
    let (ia, ir) = differences(a.imageURLs, b.imageURLs, excluding: [])
    // An image only one load has is an omission, not variation; only a swap is noise.
    let images = !ia.isEmpty && !ir.isEmpty ? Set(ia + ir) : []
    return Noise(text: Set(la + lr), images: images)
  }
  /// Adds the images only the first load had when the second load merely omitted them.
  public static func restoringOmittedImages(from a: Capture, into b: Capture) -> Capture {
    if b.regionCount != nil {
      var result = b
      let repaired = Capture.joining(zip(a.slices, b.slices).map { restoringOmittedImages(from: $0, into: $1) })
      result.imageURLs = repaired.imageURLs
      result.imageRegions = repaired.imageRegions
      return result
    }
    let (extraInB, extraInA) = differences(a.imageURLs, b.imageURLs, excluding: [])
    guard extraInB.isEmpty, !extraInA.isEmpty else { return b }
    var restored = b
    restored.imageURLs = Array((b.imageURLs + extraInA).prefix(Capture.maxLines))
    return restored
  }
  public static func difference(from baseline: Capture, to current: Capture, noise: Noise)
    -> Difference
  {
    var d = Difference()
    if current.regionCount != nil {
      let parts = zip(baseline.slices, current.slices).map { difference(from: $0, to: $1, noise: noise) }
      d.statusBefore = parts.first?.statusBefore
      d.statusAfter = parts.first?.statusAfter
      d.addedLines = parts.flatMap(\.addedLines)
      d.removedLines = parts.flatMap(\.removedLines)
      d.addedImages = parts.flatMap(\.addedImages)
      d.removedImages = parts.flatMap(\.removedImages)
      let added = parts.flatMap { $0.keys(.text).prefix($0.addedLines.count) }
      let removed = parts.flatMap { $0.keys(.text).suffix($0.removedLines.count) }
      if !added.isEmpty || !removed.isEmpty { d.lineKeys = added + removed }
      if !d.addedImages.isEmpty || !d.removedImages.isEmpty { d.imageKeys = d.addedImages + d.removedImages }
      let rows: [KeyPath<Difference, [String]>] = [\.addedLines, \.removedLines, \.addedImages, \.removedImages]
      d.rowRegions = rows.flatMap { row in
        parts.enumerated().flatMap { repeatElement($0, count: $1[keyPath: row].count) }
      }
      return d
    }
    let ignored = expanding(noise.text, in: [baseline, current])
    let before = baseline.comparisonLines(excluding: ignored)
    let after = current.comparisonLines(excluding: ignored)
    let (plus, minus) = differences(before, after, excluding: [])
    let added = originals(plus, from: current, against: baseline, taking: .difference, excluding: ignored)
    let removed = originals(minus, from: baseline, against: current, taking: .difference, excluding: ignored)
    d.addedLines = added.map(Capture.preview)
    d.removedLines = removed.map(Capture.preview)
    (d.addedImages, d.removedImages) = differences(
      baseline.imageURLs, current.imageURLs, excluding: noise.images)
    if !added.isEmpty || !removed.isEmpty {
      d.lineKeys = (added + removed).map { $0.count == Capture.maxLineLength ? "" : $0 }
    }
    if !d.addedImages.isEmpty || !d.removedImages.isEmpty { d.imageKeys = d.addedImages + d.removedImages }
    if baseline.status != current.status {
      d.statusBefore = baseline.status
      d.statusAfter = current.status
    }
    return d
  }
  public static func contains(_ capture: Capture, phrase: String) -> Bool {
    capture.match(phrase) == true
  }
  // Old ignores intentionally cover every identity sharing the stored preview.
  static func expanding(_ ignored: Set<String>, in captures: [Capture]) -> Set<String> {
    guard ignored.contains(where: { $0.count == Capture.maxLineLength }) else { return ignored }
    var result = ignored
    for capture in captures {
      for key in capture.identities where ignored.contains(Capture.preview(key)) { result.insert(key) }
    }
    return result
  }
}

extension Comparison {
  enum Allocation { case projection, difference }

  /// Pair exact readings before matching the remaining copies by timer label.
  /// Survivors take the front of each group and differences take the back.
  static func originals(_ keys: [String], from source: Capture, against other: Capture,
                        taking part: Allocation, excluding ignored: Set<String>) -> [String] {
    guard keys.contains(where: { $0.hasPrefix(Capture.timerPrefix) })
    else { return keys }
    func groups(_ capture: Capture) -> [String: [String]] {
      var raw: [String: [String]] = [:]
      for (identity, key) in zip(capture.identities, capture.comparisonLines) where identity != key && !ignored.contains(identity) {
        raw[key, default: []].append(identity)
      }
      return raw
    }
    var raw = groups(source)
    for (key, readings) in groups(other) {
      var left = counts(readings)
      var shared: [String] = [], unmatched: [String] = []
      for value in raw[key] ?? [] {
        if left[value, default: 0] > 0 {
          left[value, default: 0] -= 1
          shared.append(value)
        } else { unmatched.append(value) }
      }
      if part == .projection {
        let new = readings.filter { value in
          guard left[value, default: 0] > 0 else { return false }
          left[value, default: 0] -= 1
          return true
        }
        // Ticks consume one reading per unmatched prior copy before any additions.
        raw[key] = shared + unmatched + new.dropFirst(unmatched.count)
      } else { raw[key] = unmatched }
    }
    if part == .projection {
      for key in raw.keys { raw[key]?.reverse() }
    }
    return keys.map { raw[$0]?.popLast() ?? $0 }
  }

  /// Every count between the two observations is uncertain. Keep the previous
  /// count within that interval, accepting only deltas both loads establish.
  static func agreed(_ first: [String], _ second: [String], prior: [String]) -> [String] {
    if first == second { return second }
    let a = counts(first), b = counts(second), old = counts(prior)
    var left = b
    for key in Set(a.keys).union(b.keys) {
      let x = a[key, default: 0], y = b[key, default: 0]
      left[key] = max(min(x, y), min(max(x, y), old[key, default: 0]))
    }
    return (second + prior).filter { key in
      guard left[key, default: 0] > 0 else { return false }
      left[key, default: 0] -= 1
      return true
    }
  }

  static func initial(_ first: Capture, _ second: Capture, mixed: Bool, ignoring ignored: Set<String>) -> Capture {
    let visible = second.comparisonLines(excluding: ignored)
    let keys = agreed(first.comparisonLines(excluding: ignored), visible, prior: [])
    let images = mixed ? agreed(first.imageURLs, second.imageURLs, prior: []) : second.imageURLs
    if ignored.isEmpty && keys == visible && images == second.imageURLs { return second }
    // At a fresh baseline there is no previous hidden count. Retain only
    // ignored copies that agree by raw identity, independently of visible timers.
    let hidden = ignored.isEmpty ? [] : agreed(first.identities.filter(ignored.contains),
      second.identities.filter(ignored.contains), prior: [])
    return Capture.projected(status: second.status, finalURL: second.finalURL,
      identities: originals(keys, from: second, against: first, taking: .projection, excluding: ignored) + hidden,
      images: images, sources: [second])
  }
}
