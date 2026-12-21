import Foundation

public enum HistoryPolicy {
    public static let swapLowCeilingCentiwatts = 50
    public static let swapMinimumLowSeconds: TimeInterval = 300
    public static let swapHighFloorCentiwatts = 1_000
    public static let splitGapFloor: TimeInterval = 600
    public static let readingRetention: TimeInterval = 30 * 86_400
    public static let sessionRetention: TimeInterval = 400 * 86_400
    public static let rangeMenuMonthLimit = 15
    public static let readingCap = 2_000_000
    public static let statsMinimumReadings = 5
    public static let statsMinimumSeconds: TimeInterval = 300
    public static let fullSpeedFraction = 0.75
    public static let pendingSnapshotLimit = 128
    public static let windowPageSize = 200
    public static let panelEarlierLimit = 2
    public static let curveReadBatchLimit = 1_024
    public static let curvePreviewPointLimit = 120
    public static let panelHeightLimit = 760.0
}

public struct HistoryReading: Equatable, Sendable {
    public let at: Date
    public let powerCenti: Int
    public let gapLimit: TimeInterval
    public let afterBreak: Bool
    public init(at: Date, powerCenti: Int, gapLimit: TimeInterval, afterBreak: Bool) {
        self.at = at; self.powerCenti = powerCenti; self.gapLimit = gapLimit; self.afterBreak = afterBreak
    }
}

public struct HistoryStats: Codable, Equatable, Sendable {
    public let energyCentiwattSeconds: Double
    public let observedSeconds: TimeInterval
    public let elapsedSeconds: TimeInterval
    public let hasGaps: Bool
    public let peakCentiwatts: Int?
    public let p25: Int?
    public let p50: Int?
    public let p75: Int?
    public let holdingSeconds: TimeInterval
    public let fullSpeedSeconds: TimeInterval
    public let taperingSeconds: TimeInterval
    public let meetsMinimums: Bool

    public init(energyCentiwattSeconds: Double, observedSeconds: TimeInterval, elapsedSeconds: TimeInterval, hasGaps: Bool, peakCentiwatts: Int?, p25: Int?, p50: Int?, p75: Int?, holdingSeconds: TimeInterval, fullSpeedSeconds: TimeInterval, taperingSeconds: TimeInterval, meetsMinimums: Bool) {
        self.energyCentiwattSeconds = energyCentiwattSeconds; self.observedSeconds = observedSeconds; self.elapsedSeconds = elapsedSeconds; self.hasGaps = hasGaps
        self.peakCentiwatts = peakCentiwatts; self.p25 = p25; self.p50 = p50; self.p75 = p75
        self.holdingSeconds = holdingSeconds; self.fullSpeedSeconds = fullSpeedSeconds; self.taperingSeconds = taperingSeconds; self.meetsMinimums = meetsMinimums
    }

    public static func interval(_ earlier: HistoryReading, _ later: HistoryReading) -> (seconds: TimeInterval, mean: Double)? {
        let seconds = later.at.timeIntervalSince(earlier.at)
        guard seconds > 0, seconds <= later.gapLimit, !later.afterBreak else { return nil }
        return (seconds, (Double(earlier.powerCenti) + Double(later.powerCenti)) / 2)
    }
    public static func compute(readings: [HistoryReading], threshold: Int, leadingBreak: Bool, trailingBreak: Bool) -> Self {
        var energy = 0.0, observed = 0.0, holding = 0.0, full = 0.0, taper = 0.0
        var gaps = leadingBreak || trailingBreak
        var intervals: [(mean: Double, seconds: Double)] = []
        let peak = readings.map(\.powerCenti).max()
        for (a, b) in zip(readings, readings.dropFirst()) {
            guard let item = interval(a, b) else { gaps = true; continue }
            energy += item.mean * item.seconds; observed += item.seconds
            intervals.append((item.mean, item.seconds))
            if item.mean <= Double(threshold) { holding += item.seconds }
            else if item.mean >= Double(peak ?? 0) * HistoryPolicy.fullSpeedFraction { full += item.seconds }
            else { taper += item.seconds }
        }
        intervals.sort { $0.mean < $1.mean }
        func percentile(_ fraction: Double) -> Int? {
            guard observed > 0 else { return nil }
            var accumulated = 0.0
            for item in intervals {
                accumulated += item.seconds
                if accumulated >= observed * fraction { return Int(item.mean.rounded()) }
            }
            return nil
        }
        let elapsed = readings.first.flatMap { first in readings.last.map { max(0, $0.at.timeIntervalSince(first.at)) } } ?? 0
        return Self(energyCentiwattSeconds: energy, observedSeconds: observed, elapsedSeconds: elapsed,
                    hasGaps: gaps, peakCentiwatts: peak, p25: percentile(0.25), p50: percentile(0.5), p75: percentile(0.75),
                    holdingSeconds: holding, fullSpeedSeconds: full, taperingSeconds: taper,
                    meetsMinimums: readings.count >= HistoryPolicy.statsMinimumReadings && observed >= HistoryPolicy.statsMinimumSeconds)
    }
}

public struct HistoryPortInput: Equatable, Sendable {
    public let port: PortID
    public let connectionID: UUID?
    public let device: DeviceKey?
    public let switchedOn: Bool
    public let powerCenti: Int
    public let threshold: Int
    public init(port: PortID, connectionID: UUID?, device: DeviceKey?, switchedOn: Bool, powerCenti: Int, threshold: Int) {
        self.port = port; self.connectionID = connectionID; self.device = device
        self.switchedOn = switchedOn; self.powerCenti = powerCenti; self.threshold = threshold
    }
}
public enum HistoryCloseReason: String, Equatable, Sendable { case unplugged, gap, readingLimit, monitoringReset, recordingOff, manualSplit, suspectedSwap }
public enum HistoryAction: Equatable, Sendable {
    case open(UUID, String, PortID, UUID, DeviceKey?, Int, HistoryReading, UUID?, HistoryReading?, Bool)
    case append(UUID, HistoryReading)
    case interrupt(UUID)
    case identify(UUID, DeviceKey)
    case close(UUID, HistoryCloseReason)
}
public struct HistorySegmenter: Sendable {
    private struct Open: Sendable {
        var id: UUID; var connection: UUID; var device: DeviceKey?
        var last: HistoryReading; var count: Int; var interrupted: Bool
        var lowSince: Date?

        mutating func interrupt() {
            interrupted = true
            lowSince = nil
        }
    }
    private var open: [PortID: Open] = [:]
    private let limit: Int
    public init(readingCap: Int = HistoryPolicy.readingCap) {
        precondition(readingCap >= PortID.allCases.count)
        limit = readingCap / PortID.allCases.count
    }
    public mutating func receive(charger: String, at: Date, gapLimit: TimeInterval, ports: [HistoryPortInput]) -> [HistoryAction] {
        var actions: [HistoryAction] = []
        for input in ports {
            var prior = open[input.port]
            if let old = prior, input.connectionID == nil || input.connectionID != old.connection {
                actions.append(.close(old.id, .unplugged)); open[input.port] = nil; prior = nil
            }
            guard let connection = input.connectionID else { continue }
            if !input.switchedOn {
                if var old = prior, !old.interrupted { old.interrupt(); open[input.port] = old; actions.append(.interrupt(old.id)) }
                continue
            }
            let candidate = HistoryReading(at: at, powerCenti: input.powerCenti, gapLimit: gapLimit, afterBreak: prior?.interrupted ?? false)
            let continuous = prior.map { HistoryStats.interval($0.last, candidate) != nil } ?? false
            let low = input.port.isUSBC && input.device == nil && (0...HistoryPolicy.swapLowCeilingCentiwatts).contains(input.powerCenti)
            if var old = prior {
                // Even a discarded duplicate invalidates evidence before late identification.
                if !continuous { old.lowSince = nil }
                if let start = old.lowSince, old.device == nil, input.device != nil,
                   old.last.at.timeIntervalSince(start) >= HistoryPolicy.swapMinimumLowSeconds,
                   input.powerCenti >= HistoryPolicy.swapHighFloorCentiwatts {
                    actions.append(.close(old.id, .suspectedSwap))
                    prior = nil
                } else {
                    if old.device == nil, let device = input.device {
                        old.device = device
                        actions.append(.identify(old.id, device))
                    }
                    open[input.port] = old
                    prior = old
                }
            }
            var predecessor: UUID?
            var predecessorPoint: HistoryReading?
            var leadingBreak = false
            if let old = prior {
                let elapsed = at.timeIntervalSince(old.last.at)
                if elapsed < 0 || elapsed > max(HistoryPolicy.splitGapFloor, gapLimit) {
                    if !old.interrupted { actions.append(.interrupt(old.id)) }
                    actions.append(.close(old.id, .gap)); leadingBreak = true; open[input.port] = nil; prior = nil
                } else if elapsed == 0 { continue }
                else if old.count >= limit {
                    if continuous { predecessorPoint = old.last }
                    else {
                        leadingBreak = true
                        if !old.interrupted { actions.append(.interrupt(old.id)) }
                    }
                    actions.append(.close(old.id, .readingLimit)); predecessor = old.id; open[input.port] = nil; prior = nil
                }
            }
            let reading = HistoryReading(at: at, powerCenti: input.powerCenti, gapLimit: gapLimit, afterBreak: prior?.interrupted ?? false)
            if var old = prior {
                old.lowSince = low && old.device == nil ? old.lowSince ?? at : nil
                actions.append(.append(old.id, reading)); old.last = reading; old.count += 1; old.interrupted = false; open[input.port] = old
            } else {
                let id = UUID()
                actions.append(.open(id, charger, input.port, connection, input.device, input.threshold, reading, predecessor, predecessorPoint, leadingBreak))
                open[input.port] = Open(id: id, connection: connection, device: input.device, last: reading, count: 1, interrupted: false, lowSince: low ? at : nil)
            }
        }
        return actions
    }
    public mutating func interrupt() -> [HistoryAction] {
        var actions: [HistoryAction] = []
        for port in PortID.allCases {
            guard var item = open[port], !item.interrupted else { continue }
            item.interrupt(); open[port] = item; actions.append(.interrupt(item.id))
        }
        return actions
    }
    public mutating func reset() -> [HistoryAction] { closeAll(.monitoringReset) }
    public mutating func recordingOff() -> [HistoryAction] { closeAll(.recordingOff) }
    private mutating func closeAll(_ reason: HistoryCloseReason) -> [HistoryAction] {
        let actions = PortID.allCases.compactMap { open[$0].map { HistoryAction.close($0.id, reason) } }
        open.removeAll(); return actions
    }
}
