import Foundation

public struct LinkInventory: Codable, Equatable, Sendable {
  public let keys: [String]
  public let capturedAt: Date
}
public struct OpenChange: Equatable, Sendable {
  public var id: Int64
  public var revision = 0
  public var capture: Capture?
  public var capturedAt: Date?
  public var episode: String { "\(id):\(revision)" }
  public var detectedAt: Date
  public var updatedAt: Date
  public var difference: Difference
}
public enum PageStatus: Equatable, Sendable {
  case paused, changed, couldntCheck, refused, starting, watching
}
public struct PageRecord: Equatable, Sendable, Identifiable {
  public var retainedLocation: String?
  public var auth = AuthState()
  public var id: Int64
  public var name: String
  public var url: URL
  public var mode: WatchMode
  public var phrase: String?
  public var intervalSeconds: Int?
  public var paused: Bool
  public var revision: Int
  public var createdAt: Date
  public var lastCheckAt: Date?
  public var nextCheckAt: Date?
  public var pendingSince: Date?
  public var pendingLocationKey: String?
  public var automaticNoiseLocationKey: String?
  public var consecutiveFailures: Int
  public var failureKind: FailureKind?
  public var failureDetail: String?
  public var failureEpisodeID: UUID?
  public var failureAcknowledged: Bool
  public var failureNotified: Bool
  public var baseline: Capture?
  public var baselineAt: Date?
  public var openChange: OpenChange?
  public var options = WatchOptions()
  public var observedURL: String?
  public var confirmation = ConfirmationState()
  public var linkInventory: LinkInventory?
  public var pendingLinks: [String] { confirmation.candidates.compactMap { $0.unit.linkKey } }
  public var lineRules = LineRuleState()
  public static let previewID: Int64 = -1
  public func resetsDefinition(url: URL, mode: WatchMode, phrase: String?, options: WatchOptions) -> Bool {
    self.url != url || self.mode != mode || self.phrase != phrase || !self.options.sameEffectiveDefinition(as: options)
  }
  public static func preview(name: String, url: URL, mode: WatchMode, phrase: String?,
                             interval: Int?, options: WatchOptions, at now: Date) -> PageRecord {
    PageRecord(id: previewID, name: name, url: url, mode: mode, phrase: phrase, intervalSeconds: interval,
      paused: true, revision: 0, createdAt: now, consecutiveFailures: 0,
      failureAcknowledged: false, failureNotified: false, options: options)
  }

  public var status: PageStatus {
    if paused { return .paused }
    if openChange != nil { return .changed }
    if consecutiveFailures > 0 { return .couldntCheck }
    guard let baseline else { return .starting }
    return baseline.isRefusal ? .refused : .watching
  }
  public func snapshot(noise: Noise, userNoise: Noise) -> PageSnapshot {
    var snapshot = PageSnapshot(
      addressKey: PageAddress.locationKey(url, options: options), mode: mode, phrase: phrase, baseline: baseline,
      noise: noise, userNoise: userNoise, automaticNoiseLocationKey: automaticNoiseLocationKey,
      openChange: openChange?.difference, pendingSince: pendingSince,
      pendingLocationKey: pendingLocationKey, consecutiveFailures: consecutiveFailures,
      failureAcknowledged: failureAcknowledged, failureNotified: failureNotified)
    snapshot.retainedLocation = retainedLocation
    snapshot.auth = auth
    snapshot.options = options
    snapshot.lineRules = lineRules
    snapshot.confirmation = confirmation
    snapshot.openCapture = openChange?.capture
    return snapshot
  }
}
public struct NoiseRecord: Equatable, Sendable {
  public var kind: NoiseKind
  public var value: String
  public var source: NoiseSource
  public var addedAt: Date
}
extension Noise {
  public init(rows: [NoiseRecord], userOnly: Bool = false) {
    let selected = rows.filter { !userOnly || $0.source == .user }
    self.init(
      text: Set(selected.filter { $0.kind == .text }.map(\.value)),
      images: Set(selected.filter { $0.kind == .image }.map(\.value)))
  }
}
public enum NoiseKind: String, Sendable { case text, image }
public enum NoiseSource: String, Codable, Sendable { case auto, user }
public struct EventRecord: Equatable, Sendable, Identifiable {
  public var id: Int64
  public var at: Date
  public var text: String
}
