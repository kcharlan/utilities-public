import Foundation

public enum ChargeAlertPortRule: Equatable, Sendable {
    case `default`, custom(Int), off
}

public struct ChargeAlertEffectiveRule: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case `default`, custom }
    public let thresholdCentiwatts: Int
    public let source: Source
}

public struct ChargeAlertSettings: Codable, Equatable, Sendable {
    public static let thresholdRange = 1...1000
    public static let holdChoices = [30] + (1...30).map { $0 * 60 }
    public var notify: Bool
    public var thresholdCentiwatts: Int
    public var holdSeconds: Int
    public var ports: [PortID: ChargeAlertPortRule]

    public init(notify: Bool = true, thresholdCentiwatts: Int = 20, holdSeconds: Int = 120,
                ports: [PortID: ChargeAlertPortRule] = [:]) {
        self.notify = notify
        self.thresholdCentiwatts = thresholdCentiwatts
        self.holdSeconds = holdSeconds
        self.ports = ports
    }

    public func rule(for port: PortID) -> ChargeAlertEffectiveRule? {
        switch ports[port] ?? .default {
        case .default: ChargeAlertEffectiveRule(thresholdCentiwatts: thresholdCentiwatts, source: .default)
        case .custom(let value): ChargeAlertEffectiveRule(thresholdCentiwatts: value, source: .custom)
        case .off: nil
        }
    }

    private enum CodingKeys: String, CodingKey { case notify, thresholdCentiwatts, holdSeconds, ports }
    private enum PortEntryKeys: String, CodingKey { case rule, thresholdCentiwatts }
    private struct PortEntry: Encodable {
        let rule: String
        let thresholdCentiwatts: Int?
    }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        notify = (try? container.decode(Bool.self, forKey: .notify)) ?? true
        let threshold = (try? container.decode(Int.self, forKey: .thresholdCentiwatts)) ?? 20
        thresholdCentiwatts = Self.thresholdRange.contains(threshold) ? threshold : 20
        let hold = (try? container.decode(Int.self, forKey: .holdSeconds)) ?? 120
        holdSeconds = Self.holdChoices.contains(hold) ? hold : 120
        ports = [:]
        if let entries = try? container.nestedContainer(keyedBy: DynamicKey.self, forKey: .ports) {
            for port in PortID.allCases {
                guard let key = DynamicKey(stringValue: port.rawValue),
                      let entry = try? entries.nestedContainer(keyedBy: PortEntryKeys.self, forKey: key),
                      let rule = try? entry.decode(String.self, forKey: .rule) else { continue }
                if rule == "off" { ports[port] = .off }
                if rule == "custom", let value = try? entry.decode(Int.self, forKey: .thresholdCentiwatts), Self.thresholdRange.contains(value) {
                    ports[port] = .custom(value)
                }
            }
        }
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(notify, forKey: .notify)
        try container.encode(thresholdCentiwatts, forKey: .thresholdCentiwatts)
        try container.encode(holdSeconds, forKey: .holdSeconds)
        var entries = container.nestedContainer(keyedBy: DynamicKey.self, forKey: .ports)
        for port in PortID.allCases {
            let key = DynamicKey(stringValue: port.rawValue)!
            switch ports[port] ?? .default {
            case .default: break
            case .off: try entries.encode(PortEntry(rule: "off", thresholdCentiwatts: nil), forKey: key)
            case .custom(let value): try entries.encode(PortEntry(rule: "custom", thresholdCentiwatts: value), forKey: key)
            }
        }
    }
    private struct DynamicKey: CodingKey {
        let stringValue: String
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { return nil }
    }
}

public struct ChargeAlertEpisode: Equatable, Sendable {
    public let port: PortID
    public let token: UUID
    public let since: Date
    public var acknowledged: Bool
}

public enum ChargeAlertPortState: Equatable, Sendable {
    case unwatched, charging
    case settlingDone(Date)
    case done(ChargeAlertEpisode)
    case settlingCharging(ChargeAlertEpisode, Date)
    public var episode: ChargeAlertEpisode? {
        switch self {
        case .done(let episode), .settlingCharging(let episode, _): episode
        default: nil
        }
    }
}

/// In-memory detection. An unreported device is indistinguishable from an empty
/// port; swaps without a disconnect or changed device key cannot be detected.
public struct ChargeAlertTracker: Sendable {
    private struct PortData: Sendable {
        var state: ChargeAlertPortState = .unwatched
        var identity: DeviceKey?
        var baseline = false
        var threshold: Int?
    }
    private var data: [PortID: PortData] = [:]
    private var previousReceipt: Date?
    private var firstSnapshot = true
    public init() {}
    public func state(for port: PortID) -> ChargeAlertPortState { data[port]?.state ?? .unwatched }
    public var doneEpisodes: [ChargeAlertEpisode] {
        PortID.allCases.compactMap { state(for: $0).episode }.sorted {
            if $0.since != $1.since { return $0.since > $1.since }
            return PortID.allCases.firstIndex(of: $0.port)! < PortID.allCases.firstIndex(of: $1.port)!
        }
    }
    public var eligibleEpisodes: [ChargeAlertEpisode] { doneEpisodes.filter { !$0.acknowledged } }
    public mutating func reset() { self = Self() }
    public mutating func apply(settings: ChargeAlertSettings) {
        for port in PortID.allCases where settings.rule(for: port) == nil { data[port] = nil }
    }
    public mutating func acknowledge(tokens: Set<UUID>) {
        for port in PortID.allCases {
            guard var item = data[port], var episode = item.state.episode, tokens.contains(episode.token) else { continue }
            episode.acknowledged = true
            switch item.state {
            case .done: item.state = .done(episode)
            case .settlingCharging(_, let since): item.state = .settlingCharging(episode, since)
            default: break
            }
            data[port] = item
        }
    }
    @discardableResult public mutating func receive(_ snapshot: ChargerSnapshot, settings: ChargeAlertSettings, closed: ClosedInterval) -> Bool {
        guard snapshot.readings.count == PortID.allCases.count,
              Set(snapshot.readings.map(\.port)).count == PortID.allCases.count else { return false }
        let time = snapshot.receivedAt
        let gap = previousReceipt.map { time.timeIntervalSince($0) < 0 || time.timeIntervalSince($0) > PollPolicy.maxReadingGap(closed: closed) } ?? false
        for reading in snapshot.readings {
            let port = reading.port
            guard let rule = settings.rule(for: port), Self.connected(reading, details: snapshot.details) else {
                data[port] = nil
                continue
            }
            var item = data[port] ?? PortData()
            if port.isUSBC, case .identified(let vendor, let product, _, _) = snapshot.details?.identities[port] {
                let key = DeviceKey(vendorID: vendor, productID: product)
                if let old = item.identity, old != key { item = PortData() }
                item.identity = key
            }
            let low = reading.powerCenti <= rule.thresholdCentiwatts
            let restart = gap || (item.threshold != nil && item.threshold != rule.thresholdCentiwatts)
            item.threshold = rule.thresholdCentiwatts
            if restart {
                switch item.state {
                case .settlingDone: item.state = .settlingDone(time)
                case .settlingCharging(let episode, _): item.state = .settlingCharging(episode, time)
                default: break
                }
            }
            switch item.state {
            case .unwatched:
                if low { item.state = .settlingDone(time); item.baseline = firstSnapshot }
                else { item.state = .charging }
            case .charging:
                if low { item.state = .settlingDone(time) }
            case .settlingDone(let since):
                if !low { item.state = .charging; item.baseline = false }
                else if time.timeIntervalSince(since) >= Double(settings.holdSeconds) {
                    item.state = .done(ChargeAlertEpisode(port: port, token: UUID(), since: since, acknowledged: item.baseline))
                    item.baseline = false
                }
            case .done(let episode):
                if !low { item.state = .settlingCharging(episode, time) }
            case .settlingCharging(let episode, let since):
                if low { item.state = .done(episode) }
                else if time.timeIntervalSince(since) >= Double(settings.holdSeconds) { item.state = .charging }
            }
            data[port] = item
        }
        previousReceipt = time
        firstSnapshot = false
        return true
    }
    public static func connected(_ reading: PortReading, details: ChargerDetails?) -> Bool {
        if details?.switchedOn(reading.port) == false { return false }
        if reading.port.isUSBC, let identity = details?.identities[reading.port], identity != .nothingAttached { return true }
        return reading.active || reading.powerCenti > 0
    }
}
