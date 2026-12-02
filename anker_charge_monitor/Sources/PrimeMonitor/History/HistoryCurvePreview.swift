import Foundation
import PrimeMonitorCore

/// A bounded, chronological representation; separate segments never bridge a gap.
struct HistoryCurvePreview: Sendable {
    let segments: [[HistoryReading]]
    let omittedPrefix: Bool

    static func reduce(_ readings: [HistoryReading], omittedPrefix: Bool, pointLimit: Int = HistoryPolicy.curvePreviewPointLimit) -> Self {
        guard pointLimit > 0, !readings.isEmpty else {
            return Self(segments: [], omittedPrefix: omittedPrefix || !readings.isEmpty)
        }
        var segments: [[HistoryReading]] = []
        for point in readings {
            if let previous = segments.last?.last, HistoryStats.interval(previous, point) != nil {
                segments[segments.count - 1].append(point)
            } else {
                segments.append([point])
            }
        }
        var retained: [[HistoryReading]] = []
        var reserved = 0
        var omitted = omittedPrefix
        for segment in segments.reversed() {
            let cost = min(2, segment.count)
            guard reserved + cost <= pointLimit else { omitted = true; break }
            reserved += cost
            retained.append(segment)
        }
        retained.reverse()
        let interiors = retained.enumerated().flatMap { index, segment in
            segment.dropFirst().dropLast().map { (index, $0) }
        }
        let slots = min(pointLimit - reserved, interiors.count)
        var selected: [[HistoryReading]] = retained.map { segment in
            segment.count == 1 ? segment : [segment[0], segment[segment.count - 1]]
        }
        if slots > 0 {
            for bucket in 0..<slots {
                let start = bucket * interiors.count / slots
                let end = (bucket + 1) * interiors.count / slots
                let best = interiors[start..<end].max { lhs, rhs in
                    if lhs.1.powerCenti != rhs.1.powerCenti { return lhs.1.powerCenti < rhs.1.powerCenti }
                    return lhs.1.at > rhs.1.at
                }!
                selected[best.0].append(best.1)
            }
        }
        return Self(segments: selected.map { $0.sorted { $0.at < $1.at } }, omittedPrefix: omitted)
    }
}

private actor HistoryStatsAnalyzer {
    static let shared = HistoryStatsAnalyzer()
    func compute(_ capture: HistoryCapture, _ points: [HistoryReading]) -> HistoryStats {
        HistoryStats.compute(readings: points, threshold: capture.threshold, leadingBreak: capture.leadingBreak, trailingBreak: capture.trailingBreak)
    }
}

@MainActor final class HistoryCurveReader {
    private let recorder: ChargeHistoryRecorder
    private let afterPage: @Sendable () async -> Void
    private let analyze: @Sendable (HistoryCapture, [HistoryReading]) async -> HistoryStats
    init(recorder: ChargeHistoryRecorder, afterPage: @escaping @Sendable () async -> Void = {}, analyze: @escaping @Sendable (HistoryCapture, [HistoryReading]) async -> HistoryStats = { capture, points in HistoryStatsAnalyzer.shared.compute(capture, points) }) {
        self.recorder = recorder; self.afterPage = afterPage; self.analyze = analyze
    }
    func liveStats(_ capture: HistoryCapture, charger: String) async throws -> HistoryStats {
        let generation = recorder.datasetGeneration
        var points: [HistoryReading] = []
        var before: Date?
        repeat {
            try Task.checkCancellation()
            let cursor = before
            let page = try await recorder.read { store in
                try store.curvePage(session: capture.id, through: capture.lastSample, before: cursor)
            }
            points.append(contentsOf: page)
            before = page.last?.at
            if page.count == HistoryPolicy.curveReadBatchLimit { await afterPage() }
            if page.count < HistoryPolicy.curveReadBatchLimit { break }
        } while before != nil
        guard points.count == capture.readingCount, generation == recorder.datasetGeneration else { throw HistoryStoreError.unavailable }
        points.reverse()
        if let predecessor = capture.predecessor { points.insert(predecessor, at: 0) }
        let input = points
        let result = await analyze(capture, input)
        let current = try await recorder.read { try $0.capture(session: capture.id, charger: charger) }
        guard generation == recorder.datasetGeneration, let current, current.curveRetained,
              current.readingCount >= capture.readingCount else { throw HistoryStoreError.unavailable }
        return result
    }
    func preview(_ capture: HistoryCapture, charger: String) async throws -> HistoryCurvePreview {
        let generation = recorder.datasetGeneration
        let rows = try await recorder.read { store in
            try store.curvePage(session: capture.id, through: capture.lastSample, before: nil, limit: HistoryPolicy.curveReadBatchLimit + 1)
        }
        let omitted = rows.count > HistoryPolicy.curveReadBatchLimit
        var chronological = Array(rows.prefix(HistoryPolicy.curveReadBatchLimit).reversed())
        if !omitted, chronological.first?.at == capture.firstStored, let predecessor = capture.predecessor {
            chronological.insert(predecessor, at: 0)
        }
        let input = chronological
        let result = await Task.detached { HistoryCurvePreview.reduce(input, omittedPrefix: omitted) }.value
        let current = try await recorder.read { try $0.capture(session: capture.id, charger: charger) }
        guard generation == recorder.datasetGeneration, let current, current.curveRetained,
              current.readingCount >= capture.readingCount else { throw HistoryStoreError.unavailable }
        return result
    }
}
