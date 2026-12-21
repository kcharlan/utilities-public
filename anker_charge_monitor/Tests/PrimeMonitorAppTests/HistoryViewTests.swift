import Foundation
import Testing
import SwiftUI
import PrimeMonitorCore
@testable import PrimeMonitor

@Suite @MainActor struct HistoryViewTests {
    @Test func rememberRangeSavesOnlyDurableRanges() throws {
        let rig = try ControllerRig(configured: false)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        HistoryView.rememberRange(.week, monitor: rig.controller)
        HistoryView.rememberRange(.month(HistoryMonth(year: 2025, month: 1)), monitor: rig.controller)
        #expect(rig.controller.appState.historyRange == .week)
        let store = StateStore(fileURL: rig.directory.appending(path: "state.json", directoryHint: .notDirectory))
        #expect(store.load().state.historyRange == .week)
    }
    @Test func lastSeenLabelOmitsCurrentYear() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        let model = HistoryBrowserModel(recorder: recorder, calendar: calendar)
        model.now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let current = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10))!
        let previous = calendar.date(from: DateComponents(year: 2025, month: 12, day: 10))!
        #expect(model.lastSeenLabel(current) == DisplayFormatter.dayLabel(current, showYear: false, calendar: calendar, locale: .autoupdatingCurrent))
        #expect(model.lastSeenLabel(previous) == DisplayFormatter.dayLabel(previous, showYear: true, calendar: calendar, locale: .autoupdatingCurrent))
    }
    @Test func digestFontsMatchTheSessionList() {
        #expect(HistoryView.digestRowFont == .body)
        #expect(HistoryView.digestHeaderFont == .subheadline)
    }
    @Test func portsRefreshDefersDigestUntilDevicesMode() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(timeIntervalSinceReferenceDate: 900_000), id = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        let device = try await recorder.mutate { store in
            try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)])
            return try store.createAndAssign(name: "Synthetic Device", session: id, at: now)
        }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(nil, charger: "synthetic-charger", now: now)
        #expect(model.digest.isEmpty)
        #expect(model.devices == [device])
        await model.changeFilters(mode: .devices, now: now)
        #expect(model.digest.first?.device == device)
        #expect(model.digest.first?.aggregate.sessionCount == 1)
        await recorder.finish()
    }
    @Test func deepLinkFindsShortestRangeAndFallsBackForMissingSession() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(timeIntervalSinceReferenceDate: 900_000), id = UUID()
        let point = HistoryReading(at: now.addingTimeInterval(-2 * 86_400), powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: id, fallbackPort: .c2, focusNewDevice: true), charger: "synthetic-charger", now: now)
        #expect(model.range == .week)
        #expect(model.selectedSession == id)
        #expect(model.focusNewDevice)
        await model.open(.session(id: UUID(), fallbackPort: .c2, focusNewDevice: true), charger: "synthetic-charger", now: now)
        #expect(model.port == .c2)
        #expect(model.selectedSession == nil)
        #expect(!model.focusNewDevice)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func admittedCreateStaysWithCapturedSessionAfterSelectionChanges() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), first = UUID(), second = UUID(), gate = BrowserReadGate()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(first, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .open(second, "synthetic-charger", .c2, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: first, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        let blocked = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        let write = Task { await model.createDevice(name: "Synthetic Captured", session: first, charger: "synthetic-charger") }
        while !model.mutationPending { await Task.yield() }
        let selection = Task { await model.select(second) }
        while model.selectedSession != second { await Task.yield() }
        gate.release(); _ = try await blocked.value
        #expect(await write.value); await selection.value
        if case .manual = try await recorder.read({ try $0.assignment(session: first) }) { } else { Issue.record("Expected captured session assignment") }
        #expect(try await recorder.read { try $0.assignment(session: second) } == .untouched)
        #expect(!(await model.createDevice(name: "Synthetic Wrong Charger", session: first, charger: "synthetic-other")))
        #expect(try await recorder.read { try $0.devices().map(\.name) } == ["Synthetic Captured"])
        await recorder.finish()
    }
    @Test func timelineClipsInclusiveSpansAndPreservesInstants() {
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let range = DateInterval(start: now.addingTimeInterval(-100), end: now)
        #expect(HistoryTimeline.clip(start: now.addingTimeInterval(-120), end: now.addingTimeInterval(-80), to: range) == DateInterval(start: range.start, end: now.addingTimeInterval(-80)))
        #expect(HistoryTimeline.clip(start: range.start, end: range.start, to: range) == DateInterval(start: range.start, end: range.start))
        #expect(HistoryTimeline.clip(start: now.addingTimeInterval(1), end: now.addingTimeInterval(1), to: range) == nil)
    }
}

extension HistoryViewTests {
    @Test func olderAndNewerPagesRetainCanonicalOrdering() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(timeIntervalSinceReferenceDate: 900_000)
        let actions = (0..<205).map { i in
            HistoryAction.open(UUID(), "synthetic-charger", .c1, UUID(), nil, 20, HistoryReading(at: now.addingTimeInterval(Double(-i)), powerCenti: i, gapLimit: 60, afterBreak: false), nil, nil, false)
        }
        try await recorder.mutate { try $0.apply(actions) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(nil, charger: "synthetic-charger", now: now)
        #expect(model.sessions.count == 200)
        #expect(!model.canGoNewer)
        #expect(model.sessions.first?.started == now)
        await model.older()
        #expect(model.canGoNewer)
        #expect(model.sessions.count == 5)
        #expect(model.sessions.first?.started == now.addingTimeInterval(-200))
        let oldest = try #require(model.sessions.last?.id)
        await model.newer()
        #expect(model.sessions.count == 200)
        #expect(model.sessions.first?.started == now)
        await model.open(.session(id: oldest, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        #expect(model.selectedSession == oldest && model.sessions.count == 5 && model.canGoNewer)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func rejectedDeviceNameKeepsSessionAndCanBeRetried() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(timeIntervalSinceReferenceDate: 900_000), id = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: id, fallbackPort: nil, focusNewDevice: true), charger: "synthetic-charger", now: now)
        #expect(!(await model.createDevice(name: "")))
        #expect(model.selectedSession == id && model.mutationError != nil)
        #expect(await model.createDevice(name: "Synthetic Device"))
        #expect(model.selectedSession == id && model.mutationError == nil)
        let assignment = try await recorder.read { try $0.assignment(session: id) }
        if case .manual = assignment { } else { Issue.record("Expected manual assignment") }
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func fixedLaneCoordinatesMatchDisplayedPortOrder() {
        #expect(HistoryTimeline.lane(for: .c1) == 5)
        #expect(HistoryTimeline.lane(for: .a2) == 0)
        #expect(HistoryTimeline.port(at: 4.1) == .c2)
        #expect(HistoryTimeline.port(at: -1) == nil)
    }
}

private final class BrowserReadGate: @unchecked Sendable {
    private let lock = NSCondition()
    private var opened = false
    private var entered = false
    var started: Bool { lock.lock(); defer { lock.unlock() }; return entered }
    func wait() { lock.lock(); entered = true; lock.broadcast(); while !opened { lock.wait() }; lock.unlock() }
    func release() { lock.lock(); opened = true; lock.broadcast(); lock.unlock() }
}

extension HistoryViewTests {
    @Test func closingWindowInvalidatesPendingDeepLink() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(timeIntervalSinceReferenceDate: 900_000), id = UUID(), gate = BrowserReadGate()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let blocker = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        let model = HistoryBrowserModel(recorder: recorder)
        let opening = Task { await model.open(.session(id: id, fallbackPort: nil, focusNewDevice: true), charger: "synthetic-charger", now: now) }
        while model.charger == nil { await Task.yield() }
        model.close(); gate.release(); _ = try await blocker.value; await opening.value
        #expect(model.selectedSession == nil && model.focusRequest == nil)
        await recorder.finish()
    }
}

private actor BrowserAsyncGate {
    private(set) var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async { entered = true; await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}

extension HistoryViewTests {
    @Test func closeAfterDeepLinkRefreshDoesNotRestoreSelection() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(timeIntervalSinceReferenceDate: 900_000), id = UUID(), gate = BrowserAsyncGate()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder, beforeDeepLinkSelection: { await gate.wait() })
        let opening = Task { await model.open(.session(id: id, fallbackPort: nil, focusNewDevice: true), charger: "synthetic-charger", now: now) }
        while !(await gate.entered) { await Task.yield() }
        model.close(); await gate.release(); await opening.value
        #expect(model.selectedSession == nil && model.focusRequest == nil)
        await recorder.finish()
    }

    @Test func committedNameIsSuccessWhenShutdownPreventsDisplayRefresh() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "history.sqlite")
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.open(at: path) })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), id = UUID(), gate = BrowserReadGate()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: id, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        let blocked = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        let write = Task { await model.createDevice(name: "Synthetic Durable Device") }
        while !model.mutationPending { await Task.yield() }
        recorder.beginFinish(); gate.release(); _ = try await blocked.value
        let success = await write.value; await recorder.finish()
        #expect(success)
        let reopened = try HistoryStore.open(at: path)
        #expect(try reopened.devices().map(\.name) == ["Synthetic Durable Device"])
    }
}

extension HistoryViewTests {
    @Test func failedWriteDoesNotPutOldErrorOnNewSelection() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), first = UUID(), second = UUID(), gate = BrowserReadGate()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(first, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .open(second, "synthetic-charger", .c2, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: first, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        await recorder.idle()
        let blocked = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        let write = Task { await model.createDevice(name: "") }
        while !model.mutationPending { await Task.yield() }
        let selection = Task { await model.select(second) }
        while model.selectedSession != second { await Task.yield() }
        gate.release(); _ = try await blocked.value
        #expect(!(await write.value)); await selection.value
        #expect(model.selectedSession == second && model.mutationError == nil)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func deviceConfirmationsCancelAndApplyAcrossChargers() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), first = UUID(), second = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(first, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .open(second, "synthetic-other", .c2, UUID(), nil, 20, point, nil, nil, false)]) }
        let source = try await recorder.mutate { try $0.createAndAssign(name: "Synthetic Source", session: first, at: now) }
        try await recorder.mutate { try $0.assign(session: second, device: source.id, at: now) }
        let target = try await recorder.mutate { try $0.createDevice(name: "Synthetic Target") }
        let model = HistoryBrowserModel(recorder: recorder)
        let merge = HistoryDeviceConfirmation.merge(source, target)
        model.requestConfirmation(merge)
        #expect(model.confirmation?.title == "Merge Synthetic Source into Synthetic Target on all chargers?")
        model.cancelConfirmation()
        #expect(try await recorder.read { try $0.assignment(session: first) } == .manual(source.id, now))
        #expect(try await recorder.read { try $0.assignment(session: second) } == .manual(source.id, now))
        model.requestConfirmation(merge)
        let mergeRequest = try #require(model.confirmation)
        let mergeAction = try #require(model.consumeConfirmation(mergeRequest))
        #expect(await mergeAction())
        #expect(try await recorder.read { try $0.assignment(session: first) } == .manual(target.id, now))
        #expect(try await recorder.read { try $0.assignment(session: second) } == .manual(target.id, now))
        let deletion = HistoryDeviceConfirmation.delete(target)
        model.requestConfirmation(deletion)
        #expect(model.confirmation?.title == "Delete Synthetic Target on all chargers? Its sessions become unassigned.")
        await model.open(nil, charger: "synthetic-other", now: now)
        #expect(model.confirmation?.id == nil)
        #expect(try await recorder.read { try $0.device(id: target.id) } == target)
        model.requestConfirmation(deletion)
        model.cancelConfirmation()
        #expect(try await recorder.read { try $0.device(id: target.id) } == target)
        model.requestConfirmation(deletion)
        let deleteRequest = try #require(model.confirmation)
        let deleteAction = try #require(model.consumeConfirmation(deleteRequest))
        #expect(await deleteAction())
        #expect(try await recorder.read { try $0.assignment(session: first) } == .unassigned)
        #expect(try await recorder.read { try $0.assignment(session: second) } == .unassigned)
        #expect(try await recorder.read { try $0.devices() }.isEmpty)
        await recorder.finish()
    }
}

private actor HeldAnalysis {
    private(set) var starts = 0
    private(set) var active = 0
    private(set) var maximum = 0
    private var continuation: CheckedContinuation<Void, Never>?
    func run(_ capture: HistoryCapture, _ points: [HistoryReading]) async -> HistoryStats {
        starts += 1; active += 1; maximum = max(maximum, active)
        if starts == 1 { await withCheckedContinuation { continuation = $0 } }
        let result = HistoryStats.compute(readings: points, threshold: capture.threshold, leadingBreak: capture.leadingBreak, trailingBreak: capture.trailingBreak)
        active -= 1; return result
    }
    func release() { continuation?.resume(); continuation = nil }
}

extension HistoryViewTests {
    @Test(arguments: [false, true]) func liveAnalysisStaysSingleAcrossSelectionsAndRunsLatest(closeFirst: Bool) async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), a = UUID(), b = UUID(), held = HeldAnalysis()
        let point = HistoryReading(at: now, powerCenti: 200, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(a, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .open(b, "synthetic-charger", .c2, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder, makeCurveReader: { HistoryCurveReader(recorder: $0, analyze: { await held.run($0, $1) }) })
        await model.open(.session(id: a, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        while await held.starts == 0 { await Task.yield() }
        if closeFirst {
            model.close()
            await model.open(.session(id: b, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        } else { await model.select(b) }
        for _ in 0..<100 { await Task.yield() }
        #expect(await held.starts == 1)
        await held.release()
        while await held.starts < 2 { await Task.yield() }
        for _ in 0..<200 { await Task.yield() }
        #expect(await held.maximum == 1)
        #expect(model.capture?.id == b && model.stats?.peakCentiwatts == 200)
        await recorder.finish()
    }
    @Test func sameSessionCloseKeepsStoredStatsAfterHeldLiveResult() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), id = UUID(), held = HeldAnalysis()
        let point = HistoryReading(at: now, powerCenti: 200, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder, makeCurveReader: { HistoryCurveReader(recorder: $0, analyze: { await held.run($0, $1) }) })
        await model.open(.session(id: id, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        while await held.starts == 0 { await Task.yield() }
        try await recorder.mutate { try $0.apply([.interrupt(id), .close(id, .unplugged)]) }
        await model.select(id)
        #expect(model.stats?.hasGaps == true)
        await held.release()
        for _ in 0..<200 { await Task.yield() }
        #expect(model.capture?.ended != nil && model.stats?.hasGaps == true)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func deepLinkFallsBackIfClearOvertakesDetailResolution() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), id = UUID(), gate = BrowserAsyncGate()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder, beforeDeepLinkSelection: { await gate.wait() })
        let opening = Task { await model.open(.session(id: id, fallbackPort: .c2, focusNewDevice: true), charger: "synthetic-charger", now: now) }
        while !(await gate.entered) { await Task.yield() }
        recorder.clear(); await recorder.idle(); await gate.release(); await opening.value
        #expect(model.port == .c2 && model.selectedSession == nil && model.focusRequest == nil && !model.canGoNewer)
        await recorder.finish()
    }
    @Test func refreshClearsSelectionWhenItsRowNoLongerAppears() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), id = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: id, fallbackPort: nil, focusNewDevice: true), charger: "synthetic-charger", now: now)
        recorder.clear(); await recorder.idle(); await model.refresh()
        #expect(model.selectedSession == nil && model.capture == nil && model.focusRequest == nil)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func staleConfirmationCannotDispatchAfterCancelOrChargerChange() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let device = try await recorder.mutate { try $0.createDevice(name: "Synthetic Confirmation") }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(nil, charger: "synthetic-charger", now: Date())
        model.requestConfirmation(.delete(device))
        let canceled = try #require(model.confirmation)
        model.cancelConfirmation()
        #expect(model.consumeConfirmation(canceled) == nil)
        model.requestConfirmation(.delete(device))
        let previousCharger = try #require(model.confirmation)
        await model.open(nil, charger: "synthetic-other", now: Date())
        #expect(model.consumeConfirmation(previousCharger) == nil)
        model.requestConfirmation(.delete(device))
        let current = try #require(model.confirmation)
        model.cancelConfirmation(previousCharger)
        model.confirmation = nil // SwiftUI may clear presentation before the primary callback.
        let action = try #require(model.consumeConfirmation(current))
        #expect(model.consumeConfirmation(current) == nil)
        #expect(await action())
        #expect(try await recorder.read { try $0.device(id: device.id) } == nil)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func gapMarkerUsesMetadataBeforeSelectionAndClipsToVisibleSpan() {
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let interval = DateInterval(start: now.addingTimeInterval(-100), end: now)
        let session = HistorySummary(id: UUID(), port: .c1, started: now.addingTimeInterval(-200), lastSample: now.addingTimeInterval(-80), ended: nil, readingCount: 2, energyCentiwattSeconds: 0, hasGaps: true, curveRetained: true, device: nil)
        #expect(HistoryTimeline.gapMarker(session, in: interval) == now.addingTimeInterval(-90))
    }
}

extension HistoryViewTests {
    @Test func deepLinkFallsBackWhenNewRowsMoveTargetOffItsPage() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), id = UUID(), gate = BrowserAsyncGate()
        let point = HistoryReading(at: now.addingTimeInterval(-1000), powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder, beforeDeepLinkSelection: { await gate.wait() })
        let opening = Task { await model.open(.session(id: id, fallbackPort: .c2, focusNewDevice: true), charger: "synthetic-charger", now: now) }
        while !(await gate.entered) { await Task.yield() }
        let newer = (0..<200).map { i in HistoryAction.open(UUID(), "synthetic-charger", .c1, UUID(), nil, 20, HistoryReading(at: now.addingTimeInterval(Double(-i)), powerCenti: i, gapLimit: 60, afterBreak: false), nil, nil, false) }
        try await recorder.mutate { try $0.apply(newer) }
        await gate.release(); await opening.value
        #expect(model.port == .c2 && model.selectedSession == nil && model.focusRequest == nil && !model.canGoNewer)
        await recorder.finish()
    }
    @Test func deepLinkFallsBackWhenRangeExpiresDuringResolution() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), id = UUID(), gate = BrowserAsyncGate()
        let point = HistoryReading(at: now.addingTimeInterval(-86_399), powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder, beforeDeepLinkSelection: { await gate.wait() })
        let opening = Task { await model.open(.session(id: id, fallbackPort: .c2, focusNewDevice: true), charger: "synthetic-charger", now: now) }
        while !(await gate.entered) { await Task.yield() }
        model.tick(now.addingTimeInterval(2)); await gate.release(); await opening.value
        #expect(model.port == .c2 && model.selectedSession == nil && model.focusRequest == nil)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func expiryClearsSelectionEvenWhileCaptureIsInFlight() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), id = UUID(), gate = BrowserReadGate()
        let point = HistoryReading(at: now.addingTimeInterval(-86_399), powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(nil, charger: "synthetic-charger", now: now)
        let blocked = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        let selection = Task { await model.select(id) }
        while model.selectedSession != id { await Task.yield() }
        model.tick(now.addingTimeInterval(2)); gate.release(); _ = try await blocked.value
        await selection.value; await recorder.idle(); await settle()
        #expect(model.selectedSession == nil && model.capture == nil)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test(arguments: [false, true]) func manualSelectionRetiresOlderDeepLink(duringValidation: Bool) async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), a = UUID(), b = UUID(), gate = BrowserAsyncGate()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(a, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .open(b, "synthetic-charger", .c2, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder, beforeDeepLinkSelection: { if !duringValidation { await gate.wait() } }, beforeDeepLinkValidation: { if duringValidation { await gate.wait() } })
        let opening = Task { await model.open(.session(id: a, fallbackPort: .c3, focusNewDevice: true), charger: "synthetic-charger", now: now) }
        while !(await gate.entered) { await Task.yield() }
        model.selectManually(b)
        while model.capture?.id != b { await Task.yield() }
        await gate.release(); await opening.value; await settle()
        #expect(model.selectedSession == b && model.capture?.id == b && model.focusRequest == nil && model.port == nil)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func sessionRouteSelectsInRangeAndFallsBackForFutureSession() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(timeIntervalSinceReferenceDate: 900_000), current = UUID(), future = UUID()
        try await recorder.mutate { store in
            let point = HistoryReading(at: now.addingTimeInterval(-60), powerCenti: 100, gapLimit: 120, afterBreak: false)
            let futurePoint = HistoryReading(at: now.addingTimeInterval(60), powerCenti: 100, gapLimit: 120, afterBreak: false)
            try store.apply([.open(current, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .close(current, .unplugged),
                             .open(future, "synthetic-charger", .c1, UUID(), nil, 20, futurePoint, nil, nil, false), .close(future, .gap)])
        }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: current, fallbackPort: .c1, focusNewDevice: false), charger: "synthetic-charger", now: now)
        #expect(model.selectedSession == current && model.capture?.id == current)
        await model.open(.session(id: future, fallbackPort: .c1, focusNewDevice: false), charger: "synthetic-charger", now: now)
        #expect(model.port == .c1 && model.selectedSession == nil)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    private func monthFixture() async throws -> (HistoryBrowserModel, ChargeHistoryRecorder, Date, Date, UUID) {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 12))!
        let old = UUID(), recent = UUID(), recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory(clock: { now }) })
        recorder.start(recording: true); await recorder.idle()
        let earlier = HistoryReading(at: now.addingTimeInterval(-40 * 86_400), powerCenti: 100, gapLimit: 60, afterBreak: false)
        let current = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { store in
            try store.apply([.open(old, "synthetic-charger", .c1, UUID(), nil, 20, earlier, nil, nil, false), .close(old, .unplugged), .open(recent, "synthetic-charger", .c2, UUID(), nil, 20, current, nil, nil, false)])
            let device = try store.createAndAssign(name: "Synthetic Device", session: old, at: now)
            try store.assign(session: recent, device: device.id, at: now)
        }
        return (HistoryBrowserModel(recorder: recorder, calendar: calendar), recorder, now, earlier.at, old)
    }
    @Test func monthRangeListsSessionsStartedInThatMonth() async throws {
        let (model, recorder, now, _, old) = try await monthFixture()
        await model.open(nil, charger: "synthetic-charger", now: now)
        await model.changeFilters(mode: .devices, range: .month(HistoryMonth(year: 2026, month: 10)), now: now)
        #expect(model.sessions.map(\.id) == [old] && model.digest.first?.aggregate.sessionCount == 1)
        await recorder.finish()
    }
    @Test func deepLinkToAnOlderSessionSelectsItsMonth() async throws {
        let (model, recorder, now, _, old) = try await monthFixture()
        await model.open(.session(id: old, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        #expect(model.range == .month(HistoryMonth(year: 2026, month: 10)) && model.selectedSession == old)
        await recorder.finish()
    }
    @Test func earliestFollowsTheCharger() async throws {
        let (model, recorder, now, earlier, _) = try await monthFixture()
        await model.open(nil, charger: "synthetic-charger", now: now)
        #expect(model.earliest == earlier)
        await model.open(nil, charger: "synthetic-other", now: now)
        #expect(model.earliest == nil)
        await recorder.finish()
    }
    @Test func onlyRangesEndingNowDrawTheNowRule() async throws {
        let (model, recorder, now, _, _) = try await monthFixture()
        await model.open(nil, charger: "synthetic-charger", now: now)
        await model.changeFilters(range: .month(HistoryMonth(year: 2026, month: 10)), now: now)
        #expect(!model.window.endsNow)
        await model.changeFilters(range: .thisMonth, now: now)
        #expect(model.window.endsNow)
        await recorder.finish()
    }
    @Test func thisMonthRollsOverAndClearsOldPagination() async throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23))!
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory(clock: { now }) })
        recorder.start(recording: true); await recorder.idle()
        let ids = (0..<201).map { _ in UUID() }
        try await recorder.mutate { store in
            try store.apply(ids.enumerated().map { i, id in .open(id, "synthetic-charger", .c1, UUID(), nil, 20, HistoryReading(at: now.addingTimeInterval(Double(-i)), powerCenti: 100, gapLimit: 60, afterBreak: false), nil, nil, false) })
        }
        let model = HistoryBrowserModel(recorder: recorder, calendar: calendar)
        model.range = .thisMonth
        await model.open(nil, charger: "synthetic-charger", now: now)
        await model.older()
        #expect(model.canGoNewer)
        let selected = try #require(model.sessions.first?.id)
        await model.select(selected)
        model.tick(now.addingTimeInterval(7200))
        for _ in 0..<1000 { if model.sessions.isEmpty { break }; try await Task.sleep(for: .milliseconds(1)) }
        #expect(model.range == .thisMonth && model.window.endsNow)
        #expect(model.sessions.isEmpty && model.selectedSession == nil && !model.canGoNewer)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test(arguments: [false, true]) func monthChangeImmediatelyRetiresRowsAndPendingSelection(explicit: Bool) async throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let boundary = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1))!
        let before = boundary.addingTimeInterval(-3600), after = boundary.addingTimeInterval(3600)
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory(clock: { before }) })
        recorder.start(recording: true); await recorder.idle()
        let id = UUID(), gate = BrowserReadGate()
        let start = HistoryReading(at: before, powerCenti: 100, gapLimit: 10_000, afterBreak: false)
        let end = HistoryReading(at: after, powerCenti: 100, gapLimit: 10_000, afterBreak: false)
        try await recorder.mutate { store in
            try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, start, nil, nil, false), .append(id, end)])
            _ = try store.createAndAssign(name: "Synthetic Device", session: id, at: before)
        }
        let model = HistoryBrowserModel(recorder: recorder, calendar: calendar)
        model.range = explicit ? .month(HistoryMonth(year: 2026, month: 12)) : .thisMonth
        let initialTime = explicit ? after : before
        await model.open(nil, charger: "synthetic-charger", now: initialTime)
        await model.changeFilters(mode: .devices, now: initialTime)
        #expect(model.sessions.map(\.id) == [id] && model.digest.count == 1)
        let blocked = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        let selection = Task { await model.select(id) }
        while model.selectedSession == nil { await Task.yield() }
        if explicit {
            let change = Task { await model.changeFilters(mode: .devices, range: .thisMonth, now: after) }
            while model.range != .thisMonth { await Task.yield() }
            #expect(model.sessions.isEmpty && model.digest.isEmpty && model.selectedSession == nil)
            gate.release(); _ = try await blocked.value; await selection.value; await change.value
        } else {
            model.tick(after)
            #expect(model.sessions.isEmpty && model.digest.isEmpty && model.selectedSession == nil)
            gate.release(); _ = try await blocked.value; await selection.value
        }
        #expect(model.capture == nil && model.selectedSession == nil)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func deepLinkUsesCurrentTimeAfterWaitingForCapture() async throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let before = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23))!
        let after = before.addingTimeInterval(7200), started = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory(clock: { before }) })
        recorder.start(recording: true); await recorder.idle()
        let id = UUID(), gate = BrowserReadGate(), point = HistoryReading(at: started, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .close(id, .unplugged)]) }
        let model = HistoryBrowserModel(recorder: recorder, calendar: calendar)
        let blocked = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        let opening = Task { await model.open(.session(id: id, fallbackPort: .c2, focusNewDevice: false), charger: "synthetic-charger", now: before) }
        while model.charger == nil { await Task.yield() }
        model.tick(after)
        gate.release(); _ = try await blocked.value; await opening.value
        #expect(model.range == .month(HistoryMonth(year: 2026, month: 12)))
        #expect(model.selectedSession == id && model.port == nil)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func thisMonthDeepLinkSurvivesRolloverWhileCaptureWaits() async throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let before = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23))!
        let after = before.addingTimeInterval(7200), started = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory(clock: { before }) })
        recorder.start(recording: true); await recorder.idle()
        let id = UUID(), gate = BrowserReadGate(), point = HistoryReading(at: started, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .close(id, .unplugged)]) }
        let model = HistoryBrowserModel(recorder: recorder, calendar: calendar)
        model.range = .thisMonth
        let blocked = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        let opening = Task { await model.open(.session(id: id, fallbackPort: .c2, focusNewDevice: true), charger: "synthetic-charger", now: before) }
        while model.charger == nil { await Task.yield() }
        model.tick(after)
        #expect(model.sessions.isEmpty && model.capture == nil && !model.canGoNewer)
        gate.release(); _ = try await blocked.value; await opening.value
        for _ in 0..<1000 { if model.focusRequest != nil { break }; try await Task.sleep(for: .milliseconds(1)) }
        #expect(model.range == .month(HistoryMonth(year: 2026, month: 12)))
        #expect(model.selectedSession == id && model.capture?.id == id && model.port == nil && model.focusRequest != nil)
        await recorder.finish()
    }
}

extension HistoryViewTests {
    @Test func thisMonthDeepLinkSurvivesRolloverAfterPageRead() async throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let before = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23))!
        let after = before.addingTimeInterval(7200), started = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory(clock: { before }) })
        recorder.start(recording: true); await recorder.idle()
        let id = UUID(), gate = BrowserAsyncGate(), point = HistoryReading(at: started, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .close(id, .unplugged)]) }
        var holdFirstSelection = true
        let model = HistoryBrowserModel(recorder: recorder, calendar: calendar, beforeDeepLinkSelection: {
            if holdFirstSelection { holdFirstSelection = false; await gate.wait() }
        })
        model.range = .thisMonth
        let opening = Task { await model.open(.session(id: id, fallbackPort: .c2, focusNewDevice: false), charger: "synthetic-charger", now: before) }
        while !(await gate.entered) { await Task.yield() }
        model.tick(after)
        #expect(model.sessions.isEmpty && model.selectedSession == nil && !model.canGoNewer)
        await gate.release(); await opening.value
        for _ in 0..<1000 { if model.capture?.id == id { break }; try await Task.sleep(for: .milliseconds(1)) }
        #expect(model.range == .month(HistoryMonth(year: 2026, month: 12)) && model.selectedSession == id && model.capture?.id == id && model.port == nil)
        await recorder.finish()
    }
    @Test(arguments: ["close", "selection", "charger"]) func rolloverRetryDoesNotOverrideLaterAuthority(action: String) async throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let before = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23))!
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory(clock: { before }) })
        recorder.start(recording: true); await recorder.idle()
        let old = UUID(), new = UUID(), gate = BrowserReadGate()
        let earlier = HistoryReading(at: before.addingTimeInterval(-10 * 86_400), powerCenti: 100, gapLimit: 60, afterBreak: false)
        let recent = HistoryReading(at: before.addingTimeInterval(7200), powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(old, "synthetic-charger", .c1, UUID(), nil, 20, earlier, nil, nil, false), .open(new, "synthetic-charger", .c2, UUID(), nil, 20, recent, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder, calendar: calendar); model.range = .thisMonth
        let blocked = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        let opening = Task { await model.open(.session(id: old, fallbackPort: .c1, focusNewDevice: true), charger: "synthetic-charger", now: before) }
        while model.charger == nil { await Task.yield() }
        model.tick(before.addingTimeInterval(7200))
        var replacement: Task<Void, Never>?
        if action == "close" { model.close() }
        else if action == "selection" { model.selectManually(new) }
        else {
            replacement = Task { await model.open(nil, charger: "synthetic-other", now: before.addingTimeInterval(7200)) }
            while model.charger != "synthetic-other" { await Task.yield() }
        }
        gate.release(); _ = try await blocked.value; await opening.value; await replacement?.value
        if action == "selection" { for _ in 0..<1000 { if model.capture?.id == new { break }; try await Task.sleep(for: .milliseconds(1)) } }
        await recorder.idle(); await settle()
        let expected = action == "selection" ? new : nil
        #expect(model.selectedSession == expected)
        #expect(model.capture?.id == expected && model.focusRequest == nil && model.port == nil)
        if action == "charger" { #expect(model.charger == "synthetic-other") }
        await recorder.finish()
    }
}

@MainActor func beginSyntheticSplit(_ model: HistoryBrowserModel, _ rig: ControllerRig,
                                    _ recorder: ChargeHistoryRecorder) throws -> HistorySplitEditor {
    let capture = try #require(model.capture)
    let authority = HistoryView.SessionAuthority(session: capture.id, charger: "synthetic-charger",
        context: model.contextRevision, dataset: recorder.datasetGeneration)
    model.beginSplit(capture, authority: authority, monitor: rig.controller)
    return try #require(model.splitEditor)
}

@MainActor func waitForSplit(_ editor: HistorySplitEditor) async throws {
    for _ in 0..<1000 where editor.request != nil { try await Task.sleep(for: .milliseconds(1)) }
    try #require(editor.request == nil)
}

extension HistoryViewTests {
    @Test(arguments: [1, HistoryPolicy.curveReadBatchLimit])
    func splitKeyboardSeamsCancellationAndSingleConfirmation(_ oldest: Int) async throws {
        let rig = try ControllerRig(); await rig.start()
        let now = Date(timeIntervalSinceReferenceDate: 900_000.125)
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory(clock: { now }) })
        recorder.start(recording: true); await recorder.idle()
        let session = try await recorder.mutate {
            try syntheticSplitSession($0, end: now, count: HistoryPolicy.curveReadBatchLimit + oldest + 1,
                                      key: DeviceKey(vendorID: 0xFFFF, productID: 0xFFFF), interruption: oldest + 1)
        }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(nil, charger: "synthetic-charger", now: now)
        await model.changeFilters(mode: .devices, device: .unassigned, now: now)
        await model.select(session.id)
        let canceled = try beginSyntheticSplit(model, rig, recorder)
        model.dismissSplit(canceled)
        let editor = try beginSyntheticSplit(model, rig, recorder)
        try await waitForSplit(editor)
        #expect(!canceled.valid && canceled.page == nil)
        #expect(!editor.canSubmit && editor.pair == nil)
        let sheet = HistorySplitSheet(model: model, editor: editor)
        editor.step(true)
        let first = try #require(editor.pair)
        #expect(first.later.afterBreak && !editor.canSubmit)
        #expect(sheet.selectionText.contains(".125") && sheet.selectionText.contains("Later starts") && sheet.selectionText.contains("W"))
        editor.step(false); try await waitForSplit(editor)
        #expect(editor.pair?.later == first.earlier && editor.index == oldest)
        if oldest == 1 { #expect(!editor.canStep(false) && sheet.limits.contains("First possible cut")) }
        editor.step(true); try await waitForSplit(editor)
        #expect(editor.pair?.later == first.later)
        editor.load(try #require(editor.page?.older)); try await waitForSplit(editor)
        #expect(editor.index == nil)
        editor.load(try #require(editor.page?.newer)); try await waitForSplit(editor)
        editor.step(false)
        #expect(editor.pair?.later.at == now && !editor.canStep(true))
        #expect(sheet.limits.contains("Last possible cut"))
        editor.placement = .later
        #expect(editor.canSubmit)
        #expect(model.confirmSplit(editor, boundary: first.later.at, placement: .later) == nil)
        #expect(model.confirmSplit(editor, boundary: now, placement: .earlier) == nil)
        let task = try #require(model.confirmSplit(editor, boundary: now, placement: .later))
        #expect(model.mutationPending && !editor.canSubmit)
        #expect(model.confirmSplit(editor, boundary: now, placement: .later) == nil)
        await task.value
        #expect(model.splitEditor == nil && !model.mutationPending)
        #expect(model.selectedSession == session.id && model.capture?.reason == .manualSplit)
        #expect(model.capture?.lastSample == now.addingTimeInterval(-10))
        for _ in 0..<1000 where model.preview == nil { try await Task.sleep(for: .milliseconds(1)) }
        let preview = try #require(model.preview)
        #expect(preview.segments.last?.last?.at == now.addingTimeInterval(-10))
        let spans = model.sessions.compactMap {
            HistoryTimeline.clip(start: $0.started, end: $0.lastSample, to: model.window.span)
        }
        #expect(spans == [DateInterval(start: now, end: now),
                          DateInterval(start: session.started, end: now.addingTimeInterval(-10))])
        #expect(model.mode == .devices && model.deviceFilter == .unassigned)
        #expect(model.sessions.count == 2 && model.digest.first?.aggregate.sessionCount == 2)
        let panel = PortHistoryModel(recorder: recorder)
        await panel.refresh(charger: "synthetic-charger", port: .c1)
        #expect(panel.earlier.map(\.id) == model.sessions.map(\.id))
        #expect(panel.earlier.first?.key == session.key && panel.earlier.last?.key == nil)
        panel.close(); model.close(); await recorder.finish(); await rig.finish()
    }
}
