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
  public var addedLines: [String] = []
  public var removedLines: [String] = []
  public var addedImages: [String] = []
  public var removedImages: [String] = []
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
      && statusBefore == nil && statusAfter == nil && phrase == nil
  }
  public var summary: String {
    func content(_ added: Int, _ removed: Int, _ noun: String) -> String? {
      guard added + removed > 0 else { return nil }
      func label(_ n: Int) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
      if added > 0 && removed > 0 { return "\(label(added)) added, \(removed) removed" }
      return added > 0 ? "\(label(added)) added" : "\(label(removed)) removed"
    }
    var parts = [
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
    let (la, lr) = differences(a.identities, b.identities, excluding: [])
    let (ia, ir) = differences(a.imageURLs, b.imageURLs, excluding: [])
    // An image only one load has is an omission, not variation; only a swap is noise.
    let images = !ia.isEmpty && !ir.isEmpty ? Set(ia + ir) : []
    return Noise(text: Set(la + lr), images: images)
  }
  /// Adds the images only the first load had when the second load merely omitted them.
  public static func restoringOmittedImages(from a: Capture, into b: Capture) -> Capture {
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
    let (added, removed) = differences(baseline.identities, current.identities,
      excluding: expanding(noise.text, in: [baseline, current]))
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
