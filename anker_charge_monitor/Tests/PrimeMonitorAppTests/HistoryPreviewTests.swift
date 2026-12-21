import Foundation
import Testing
import PrimeMonitorCore
@testable import PrimeMonitor

@Suite struct HistoryPreviewTests {
    @Test func preservesNewestSegmentEndpointsAndSingletonAcrossGaps() {
        let base = Date(timeIntervalSinceReferenceDate: 1000)
        let points = (0..<7).map { i in
            HistoryReading(at: base.addingTimeInterval(Double(i)), powerCenti: [1, 8, 2, 4, 9, 3, 6][i], gapLimit: 2, afterBreak: i == 3 || i == 6)
        }
        let result = HistoryCurvePreview.reduce(points, omittedPrefix: false, pointLimit: 5)
        #expect(result.segments.map { $0.map(\.powerCenti) } == [[1, 2], [4, 3], [6]])
        #expect(!result.omittedPrefix)
    }

    @Test func dropsOlderSegmentsBeforeBreakingNewerEndpoints() {
        let base = Date(timeIntervalSinceReferenceDate: 1000)
        let points = (0..<6).map { i in
            HistoryReading(at: base.addingTimeInterval(Double(i)), powerCenti: i, gapLimit: 2, afterBreak: i == 2 || i == 4)
        }
        let result = HistoryCurvePreview.reduce(points, omittedPrefix: false, pointLimit: 3)
        #expect(result.segments.map { $0.map(\.powerCenti) } == [[4, 5]])
        #expect(result.omittedPrefix)
    }
}

extension HistoryPreviewTests {
    @Test @MainActor func previewReadsNewestBoundedSliceAndLabelsOmittedPrefix() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let id = UUID(), base = Date(timeIntervalSinceReferenceDate: 1000)
        let first = HistoryReading(at: base, powerCenti: 0, gapLimit: 10, afterBreak: false)
        let actions = [HistoryAction.open(id, "synthetic-charger", .c1, UUID(), nil, 20, first, nil, nil, false)] + (1...1100).map { i in
            HistoryAction.append(id, HistoryReading(at: base.addingTimeInterval(Double(i)), powerCenti: i, gapLimit: 10, afterBreak: false))
        }
        try await recorder.mutate { try $0.apply(actions) }
        let capture = try #require(try await recorder.read { try $0.capture(session: id, charger: "synthetic-charger") })
        let preview = try await HistoryCurveReader(recorder: recorder).preview(capture, charger: "synthetic-charger")
        #expect(preview.omittedPrefix)
        #expect(preview.segments.flatMap { $0 }.count <= HistoryPolicy.curvePreviewPointLimit)
        #expect(preview.segments.first?.first?.powerCenti == 77)
        #expect(preview.segments.last?.last?.powerCenti == 1100)
        await recorder.finish()
    }
}

extension HistoryPreviewTests {
    @Test @MainActor func pagedLiveStatisticsMatchClosedSummary() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let id = UUID(), base = Date(timeIntervalSinceReferenceDate: 1000)
        let first = HistoryReading(at: base, powerCenti: 300, gapLimit: 10, afterBreak: false)
        let actions = [HistoryAction.open(id, "synthetic-charger", .c1, UUID(), nil, 20, first, nil, nil, false)] + (1...1100).map { i in
            HistoryAction.append(id, HistoryReading(at: base.addingTimeInterval(Double(i)), powerCenti: i, gapLimit: 10, afterBreak: i == 800))
        }
        try await recorder.mutate { try $0.apply(actions) }
        let capture = try #require(try await recorder.read { try $0.capture(session: id, charger: "synthetic-charger") })
        let live = try await HistoryCurveReader(recorder: recorder).liveStats(capture, charger: "synthetic-charger")
        try await recorder.mutate { try $0.apply([.close(id, .unplugged)]) }
        let closed = try #require(try await recorder.read { try $0.closedStats(session: id) })
        #expect(live == closed)
        await recorder.finish()
    }
}

extension HistoryPreviewTests {
    @Test func fragmentedPreviewKeepsOnlyNewestCompleteSegmentsWithinBudget() {
        let base = Date(timeIntervalSinceReferenceDate: 1000)
        let points = (0..<1024).map { i in
            HistoryReading(at: base.addingTimeInterval(Double(i)), powerCenti: i, gapLimit: 2, afterBreak: i % 2 == 0)
        }
        let preview = HistoryCurvePreview.reduce(points, omittedPrefix: true)
        #expect(prepreviewCount(preview) == HistoryPolicy.curvePreviewPointLimit)
        #expect(preview.segments.count == 60)
        #expect(preview.segments.first?.first?.powerCenti == 904)
        #expect(preview.segments.last?.last?.powerCenti == 1023)
        #expect(preview.omittedPrefix)
    }
    private func prepreviewCount(_ preview: HistoryCurvePreview) -> Int { preview.segments.reduce(0) { $0 + $1.count } }
}

private actor PreviewGate {
    private(set) var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async { entered = true; await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}

extension HistoryPreviewTests {
    @Test @MainActor func clearBetweenPrefixPagesDiscardsIncompleteStatistics() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let id = UUID(), base = Date(timeIntervalSinceReferenceDate: 1000), gate = PreviewGate()
        let first = HistoryReading(at: base, powerCenti: 100, gapLimit: 10, afterBreak: false)
        let actions = [HistoryAction.open(id, "synthetic-charger", .c1, UUID(), nil, 20, first, nil, nil, false)] + (1...1100).map { i in
            HistoryAction.append(id, HistoryReading(at: base.addingTimeInterval(Double(i)), powerCenti: i, gapLimit: 10, afterBreak: false))
        }
        try await recorder.mutate { try $0.apply(actions) }
        let capture = try #require(try await recorder.read { try $0.capture(session: id, charger: "synthetic-charger") })
        let reader = HistoryCurveReader(recorder: recorder, afterPage: { await gate.wait() })
        let job = Task { try await reader.liveStats(capture, charger: "synthetic-charger") }
        while !(await gate.entered) { await Task.yield() }
        recorder.clear(); await recorder.idle(); await gate.release()
        do { _ = try await job.value; Issue.record("Cleared prefix must be discarded") } catch { }
        await recorder.finish()
    }
}

extension HistoryPreviewTests {
    @Test @MainActor func heldAnalysisDoesNotBlockRecorderWritesOrControl() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let base = Date(timeIntervalSinceReferenceDate: 1000), gate = PreviewGate()
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 200, threshold: 20)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base, gapLimit: 60, ports: [port])); await recorder.idle()
        let id = try #require(try await recorder.read { try $0.sessions(charger: "synthetic-charger", before: nil).first?.id })
        let capture = try #require(try await recorder.read { try $0.capture(session: id, charger: "synthetic-charger") })
        let reader = HistoryCurveReader(recorder: recorder, analyze: { capture, points in
            await gate.wait()
            return HistoryStats.compute(readings: points, threshold: capture.threshold, leadingBreak: capture.leadingBreak, trailingBreak: capture.trailingBreak)
        })
        let job = Task { try await reader.liveStats(capture, charger: "synthetic-charger") }
        while !(await gate.entered) { await Task.yield() }
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(1), gapLimit: 60, ports: [port]))
        recorder.receive(.reset); await recorder.idle()
        let after = try #require(try await recorder.read { try $0.capture(session: id, charger: "synthetic-charger") })
        #expect(after.readingCount == 2 && after.reason == .monitoringReset)
        await gate.release(); _ = try await job.value
        await recorder.finish()
    }
}

extension HistoryPreviewTests {
    @Test @MainActor func laterAppendBetweenPagesDoesNotInvalidateCapturedPrefix() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let id = UUID(), base = Date(timeIntervalSinceReferenceDate: 1000), gate = PreviewGate()
        let points = (0...1100).map { i in HistoryReading(at: base.addingTimeInterval(Double(i)), powerCenti: i, gapLimit: 10, afterBreak: false) }
        let actions = [HistoryAction.open(id, "synthetic-charger", .c1, UUID(), nil, 20, points[0], nil, nil, false)] + points.dropFirst().map { HistoryAction.append(id, $0) }
        try await recorder.mutate { try $0.apply(actions) }
        let capture = try #require(try await recorder.read { try $0.capture(session: id, charger: "synthetic-charger") })
        let reader = HistoryCurveReader(recorder: recorder, afterPage: { await gate.wait() })
        let job = Task { try await reader.liveStats(capture, charger: "synthetic-charger") }
        while !(await gate.entered) { await Task.yield() }
        let later = HistoryReading(at: base.addingTimeInterval(1101), powerCenti: 9999, gapLimit: 10, afterBreak: false)
        try await recorder.mutate { try $0.apply([.append(id, later)]) }
        await gate.release()
        let actual = try await job.value
        #expect(actual == HistoryStats.compute(readings: points, threshold: 20, leadingBreak: false, trailingBreak: false))
        await recorder.finish()
    }
}

extension HistoryPreviewTests {
    @MainActor @Test(arguments: [0, 1])
    func splitPagesPartitionAtNewestAndKeepContext(_ remainder: Int) throws {
        let now = Date(timeIntervalSinceReferenceDate: 900_000.125), limit = HistoryPolicy.curveReadBatchLimit
        let store = try HistoryStore.memory(clock: { now })
        let session = try syntheticSplitSession(store, end: now, count: 2 * limit + remainder + 1, interruption: limit + 3)
        let all = try store.readings(session: session.id)
        func page(_ cursor: SplitCursor) throws -> SplitPage {
            try store.splitPage(charger: "synthetic-charger", expected: session, cursor: cursor)
        }
        var current = try page(.older(nil))
        var bodies = [[HistoryReading]]()
        #expect(current.newer == nil)
        #expect(current.preview.segments.count == 2)
        while true {
            let rows = current.points, context = rows[0].at
            #expect(current.preview.segments.flatMap { $0 } == rows)
            #expect(current.nearest(context) == nil)
            #expect(current.nearest(context.addingTimeInterval(-1)) == nil)
            #expect(current.nearest(context.addingTimeInterval(1)) == 1)
            if rows.count > 2 { #expect(current.nearest(context.addingTimeInterval(15)) == 2) }
            let curve = HistoryCurveView(preview: current.preview, capture: session, choose: { _ in })
            let expected = [session.started, session.lastSample].filter { $0 == context || $0 == rows.last?.at }
            #expect(curve.visibleEdges == expected)
            bodies.append(Array(rows.dropFirst()))
            guard let cursor = current.older else { break }
            current = try page(cursor)
            #expect(current.points.last?.at == context)
        }
        #expect(bodies.count == 2 + remainder)
        #expect(bodies.reversed().flatMap { $0 } == Array(all.dropFirst()))
        for body in bodies.reversed() {
            #expect(Array(current.points.dropFirst()) == body)
            if let cursor = current.newer { current = try page(cursor) }
        }
        #expect(current.newer == nil)
    }
}
