import Foundation

public enum ChargeAlertRule: Equatable, Sendable {
    case custom(Int), off
}

public struct ChargeAlertResolution: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case `default`, device, plugIn }
    public enum Mode: Equatable, Sendable { case `default`, custom, off }
    public let thresholdCentiwatts: Int?
    public let source: Source
    public var mode: Mode { source == .default ? .default : (thresholdCentiwatts == nil ? .off : .custom) }
}

public struct ChargeAlertSettings: Codable, Equatable, Sendable {
    public static let thresholdRange = 1...1000
    public static let holdChoices = [30] + (1...30).map { $0 * 60 }
    public var notify: Bool
    public var thresholdCentiwatts: Int
    public var holdSeconds: Int
    public var devices: [DeviceKey: ChargeAlertRule]

    public init(notify: Bool = true, thresholdCentiwatts: Int = 20, holdSeconds: Int = 120,
                devices: [DeviceKey: ChargeAlertRule] = [:]) {
        self.notify = notify
        self.thresholdCentiwatts = thresholdCentiwatts
        self.holdSeconds = holdSeconds
        self.devices = devices
    }

    public func resolve(device: DeviceKey?, plugIn: ChargeAlertRule?) -> ChargeAlertResolution {
        let profile = device.flatMap { devices[$0] }
        let source: ChargeAlertResolution.Source = plugIn != nil ? .plugIn : (profile != nil ? .device : .default)
        switch plugIn ?? profile {
        case .custom(let value): return .init(thresholdCentiwatts: value, source: source)
        case .off: return .init(thresholdCentiwatts: nil, source: source)
        case nil: return .init(thresholdCentiwatts: thresholdCentiwatts, source: source)
        }
    }

    private enum CodingKeys: String, CodingKey { case notify, thresholdCentiwatts, holdSeconds, devices }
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
        devices = [:]
        if let entries = try? container.nestedContainer(keyedBy: DynamicKey.self, forKey: .devices) {
            for key in entries.allKeys.sorted(by: { $0.stringValue < $1.stringValue }) {
                guard let device = DeviceKey(catalogKey: key.stringValue), devices[device] == nil,
                      let entry = try? entries.nestedContainer(keyedBy: PortEntryKeys.self, forKey: key),
                      let rule = try? entry.decode(String.self, forKey: .rule) else { continue }
                if rule == "off" { devices[device] = .off }
                if rule == "custom", let value = try? entry.decode(Int.self, forKey: .thresholdCentiwatts), Self.thresholdRange.contains(value) {
                    devices[device] = .custom(value)
                }
            }
        }
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(notify, forKey: .notify)
        try container.encode(thresholdCentiwatts, forKey: .thresholdCentiwatts)
        try container.encode(holdSeconds, forKey: .holdSeconds)
        var entries = container.nestedContainer(keyedBy: DynamicKey.self, forKey: .devices)
        for (device, rule) in devices {
            let key = DynamicKey(stringValue: device.catalogKey)!
            switch rule {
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

/// In-memory detection and connection presence. An unreported device is
/// indistinguishable from an empty port; some swaps cannot be detected.
public struct ChargeAlertTracker: Sendable {
    private struct Presence: Sendable {
        let connectionID: UUID
        var identity: PortIdentity?
        var plugIn: ChargeAlertRule?
        var device: DeviceKey? {
            guard case .identified(let vendor, let product, _, _) = identity else { return nil }
            return DeviceKey(vendorID: vendor, productID: product)
        }
    }
    private struct PortData: Sendable {
        var state: ChargeAlertPortState = .unwatched
        var baseline = false
        var threshold: Int?
    }
    private var data: [PortID: PortData] = [:]
    private var presence: [PortID: Presence] = [:]
    private var previousReceipt: Date?
    private var firstSnapshot = true
    public init() {}
    public func state(for port: PortID) -> ChargeAlertPortState { data[port]?.state ?? .unwatched }
    public func identity(for port: PortID) -> PortIdentity? { presence[port]?.identity }
    public func device(for port: PortID) -> DeviceKey? { presence[port]?.device }
    public func isPresent(_ port: PortID) -> Bool { presence[port] != nil }
    public func connectionID(for port: PortID) -> UUID? { presence[port]?.connectionID }
    public func resolution(for port: PortID, settings: ChargeAlertSettings) -> ChargeAlertResolution {
        settings.resolve(device: presence[port]?.device, plugIn: presence[port]?.plugIn)
    }
    @discardableResult public mutating func setPlugInRule(_ rule: ChargeAlertRule?, for port: PortID, settings: ChargeAlertSettings) -> Bool {
        guard presence[port] != nil else { return false }
        presence[port]?.plugIn = rule
        if resolution(for: port, settings: settings).thresholdCentiwatts == nil { data[port] = nil }
        return true
    }
    public var doneEpisodes: [ChargeAlertEpisode] {
        PortID.allCases.compactMap { state(for: $0).episode }.sorted {
            if $0.since != $1.since { return $0.since > $1.since }
            return PortID.allCases.firstIndex(of: $0.port)! < PortID.allCases.firstIndex(of: $1.port)!
        }
    }
    public var eligibleEpisodes: [ChargeAlertEpisode] { doneEpisodes.filter { !$0.acknowledged } }
    public mutating func reset() { self = Self() }
    public mutating func apply(settings: ChargeAlertSettings) {
        for port in PortID.allCases where resolution(for: port, settings: settings).thresholdCentiwatts == nil { data[port] = nil }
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
            if snapshot.details?.switchedOn(port) == false { data[port] = nil; continue }
            guard Self.connected(reading, details: snapshot.details) else {
                data[port] = nil
                presence[port] = nil
                continue
            }
            var current = presence[port] ?? Presence(connectionID: UUID(), identity: nil, plugIn: nil)
            if port.isUSBC, case .identified(let vendor, let product, _, _) = snapshot.details?.identities[port] {
                let key = DeviceKey(vendorID: vendor, productID: product)
                if let old = current.device, old != key {
                    current = Presence(connectionID: UUID(), identity: nil, plugIn: nil)
                    data[port] = nil
                } else if current.device == nil, settings.devices[key] != nil { current.plugIn = nil }
                current.identity = snapshot.details?.identities[port]
            }
            presence[port] = current
            guard let threshold = resolution(for: port, settings: settings).thresholdCentiwatts else { data[port] = nil; continue }
            var item = data[port] ?? PortData()
            let low = reading.powerCenti <= threshold
            let restart = gap || (item.threshold != nil && item.threshold != threshold)
            item.threshold = threshold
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
