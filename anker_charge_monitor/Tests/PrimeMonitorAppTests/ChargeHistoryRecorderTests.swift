import AppKit
import Foundation
import SwiftUI
import Testing
import PrimeMonitorCore
@testable import PrimeMonitor

@Suite @MainActor struct ChargeHistoryRecorderTests {
    @Test func droppedSnapshotWakesSaturatedBacklogAfterRecovery() async throws {
        let failures = HistoryFailureSwitch()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() }, beforeApply: { event in
            if case .reset = event, failures.active { throw HistoryStoreError.unavailable }
        })
        recorder.start(recording: true); await recorder.idle()
        let base = Date(timeIntervalSinceReferenceDate: 1000)
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base, gapLimit: 1000, ports: [port])); await recorder.idle()
        failures.set(true); recorder.receive(.reset); recorder.clear()
        for index in 1...HistoryPolicy.pendingSnapshotLimit {
            recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(Double(index)), gapLimit: 1000, ports: [port]))
        }
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(200), gapLimit: 1000, ports: [port]))
        await recorder.idle(); #expect(recorder.clearing)
        failures.set(false)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(201), gapLimit: 1000, ports: [port]))
        await recorder.idle(); #expect(!recorder.clearing)
        let sessions = try await recorder.read { try $0.sessions(charger: "synthetic-charger", before: nil) }
        #expect(sessions.count == 1 && sessions[0].started == base.addingTimeInterval(1) && sessions[0].readingCount == HistoryPolicy.pendingSnapshotLimit)
        await recorder.finish()
    }
    @Test func arrivingWriteRunsBeforeNextReadAfterBarrierRecovers() async throws {
        let failures = HistoryFailureSwitch(), gate = HistoryWriteGate()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() }, beforeApply: { event in
            if case .reset = event, failures.active { throw HistoryStoreError.unavailable }
        })
        recorder.start(recording: true); await recorder.idle()
        let base = Date(timeIntervalSinceReferenceDate: 1000)
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base, gapLimit: 60, ports: [port])); await recorder.idle()
        failures.set(true); recorder.receive(.reset); await recorder.idle()
        let first = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        let second = Task { try await recorder.read { try $0.sessions(charger: "synthetic-charger", before: nil).count } }
        await settle()
        failures.set(false)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(1), gapLimit: 60, ports: [port]))
        gate.release(); _ = try await first.value
        #expect(try await second.value == 2)
        await recorder.finish()
    }
    @Test func finishAdmittedDuringBlockedReadRetriesBarrierBeforeClosing() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite"), failures = HistoryFailureSwitch(), gate = HistoryWriteGate()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.open(at: url) }, beforeApply: { event in
            if case .reset = event, failures.active { throw HistoryStoreError.unavailable }
        })
        recorder.start(recording: true); await recorder.idle()
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: .now, gapLimit: 60, ports: [port])); await recorder.idle()
        failures.set(true); recorder.receive(.reset); await recorder.idle()
        let read = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        recorder.beginFinish(); failures.set(false); gate.release()
        _ = try await read.value; await recorder.finish()
        let store = try HistoryStore.open(at: url)
        let session = try #require(try store.sessions(charger: "synthetic-charger", before: nil).first)
        let capture = try #require(try store.capture(session: session.id, charger: "synthetic-charger"))
        #expect(capture.reason == .monitoringReset && !capture.trailingBreak)
    }
    @Test func finishRetriesAnAlreadyFailedBarrierOnceThenCloses() async throws {
        let failures = HistoryFailureSwitch(); failures.set(true)
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() }, beforeApply: { event in
            if case .reset = event, failures.check() { throw HistoryStoreError.unavailable }
        })
        recorder.start(recording: true); await recorder.idle()
        recorder.receive(.reset); await recorder.idle()
        #expect(failures.attempts == 1)
        await recorder.finish()
        #expect(failures.attempts == 2 && !recorder.available)
    }
    @Test func finishingSealsAdmissionAndJoinsOneOrderedClose() async throws {
        let rig = try ControllerRig()
        let url = rig.directory.appending(path: "history.sqlite")
        let gate = HistoryWriteGate()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.open(at: url) }, beforeApply: { event in
            if case .snapshot = event { gate.wait() }
        })
        recorder.start(recording: true); await recorder.idle()
        rig.controller.canChangeHistoryRecording = { !recorder.isFinishing }
        rig.controller.chargeHistoryChanged = { recorder.receive($0) }
        let now = Date()
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: now, gapLimit: 60, ports: [port]))
        while !gate.started { await Task.yield() }
        recorder.beginFinish()
        let first = Task { await recorder.finish() }, second = Task { await recorder.finish() }
        recorder.receive(.snapshot(charger: "synthetic-charger", at: now.addingTimeInterval(1), gapLimit: 60, ports: [port]))
        rig.controller.setRecordHistory(false)
        #expect(rig.controller.recordHistory)
        gate.release(); await first.value; await second.value
        #expect(!recorder.available)
        do {
            let store = try HistoryStore.open(at: url)
            let sessions = try store.sessions(charger: "synthetic-charger", before: nil)
            #expect(sessions.count == 1 && sessions[0].readingCount == 1)
        }
        await rig.finish()
    }
    @Test func blockedClearRemainsPendingAndCommittedRowsStayReadable() async throws {
        let failures = HistoryFailureSwitch()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() }, beforeApply: { event in
            if case .reset = event, failures.active { throw HistoryStoreError.unavailable }
        })
        recorder.start(recording: true); await recorder.idle()
        let base = Date(timeIntervalSinceReferenceDate: 1000)
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base, gapLimit: 60, ports: [port])); await recorder.idle()
        failures.set(true); recorder.receive(.reset); recorder.clear(); await recorder.idle()
        #expect(recorder.clearing)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(1), gapLimit: 60, ports: [port]))
        let before = try? await recorder.read { try $0.sessions(charger: "synthetic-charger", before: nil) }
        #expect(before?.count == 1)
        failures.set(false)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(2), gapLimit: 60, ports: [port]))
        await recorder.idle()
        let after = try await recorder.read { try $0.sessions(charger: "synthetic-charger", before: nil) }
        #expect(!recorder.clearing && after.count == 1 && after[0].started == base.addingTimeInterval(1) && after[0].readingCount == 2)
        await recorder.finish()
    }
    @Test func queuedClearRetriesFailedBarrierWithoutAnotherEvent() async throws {
        let gate = DispatchSemaphore(value: 0)
        let failures = HistoryFailureCounter()
        let recorder = ChargeHistoryRecorder(makeStore: { gate.wait(); return try HistoryStore.memory() }, beforeApply: { event in
            if case .reset = event, failures.takeFailure() { throw HistoryStoreError.unavailable }
        })
        recorder.start(recording: true); gate.signal(); await recorder.idle()
        recorder.receive(.reset); recorder.clear(); await recorder.idle()
        #expect(failures.attempts == 2)
        #expect(!recorder.clearing)
        await recorder.finish()
    }
    @Test func unavailableWarningSurvivesOverflow() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { throw HistoryStoreError.newerVersion })
        recorder.start(recording: true); await recorder.idle()
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 1, threshold: 20)
        for _ in 0...HistoryPolicy.pendingSnapshotLimit {
            recorder.receive(.snapshot(charger: "synthetic-charger", at: .now, gapLimit: 60, ports: [port]))
        }
        await recorder.idle()
        #expect(recorder.warning == "This history was saved by a newer version of Anker Charge Monitor.")
        await recorder.finish()
    }
    @Test func clearSeparatesQueuedSamplesAndKeepsRecording() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let base = Date(timeIntervalSinceReferenceDate: 1000)
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base, gapLimit: 60, ports: [port]))
        recorder.clear()
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(1), gapLimit: 60, ports: [port]))
        await recorder.idle()
        let sessions = try await recorder.read { try $0.sessions(charger: "synthetic-charger", before: nil) }
        #expect(sessions.count == 1 && sessions[0].readingCount == 1 && sessions[0].started == base.addingTimeInterval(1))
        await recorder.finish()
    }
    @Test func interruptedSessionClosesOnResetWithoutSuccessorReading() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true)
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: .init(timeIntervalSinceReferenceDate: 1000), gapLimit: 60, ports: [port]))
        recorder.receive(.interruption); recorder.receive(.reset); await recorder.idle()
        let capture = try await recorder.read { store in
            let session = try store.sessions(charger: "synthetic-charger", before: nil).first!
            return try store.capture(session: session.id, charger: "synthetic-charger")
        }
        #expect(capture?.reason == .monitoringReset && capture?.trailingBreak == true)
        await recorder.finish()
    }
    @Test func failedSnapshotIsNotReplayedAndNextReadingHasBreak() async throws {
        let failures = HistoryFailureCounter(failureAt: 2)
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() }, beforeApply: { event in
            if case .snapshot = event, failures.takeFailure() { throw HistoryStoreError.unavailable }
        })
        recorder.start(recording: true)
        let base = Date(timeIntervalSinceReferenceDate: 1000)
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        for second in 0...2 {
            recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(Double(second)), gapLimit: 60, ports: [port]))
        }
        await recorder.idle()
        let readings = try await recorder.read { store in
            let session = try store.sessions(charger: "synthetic-charger", before: nil).first!
            return try store.readings(session: session.id)
        }
        #expect(readings.count == 2 && readings[1].at == base.addingTimeInterval(2) && readings[1].afterBreak)
        #expect(recorder.warning == nil)
        await recorder.finish()
    }
    @Test func disabledLaunchRecoversOpenRowsAndWaitsForEnable() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        let now = Date()
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        do {
            let store = try HistoryStore.open(at: url)
            var segmenter = HistorySegmenter()
            try store.apply(segmenter: &segmenter) { $0.receive(charger: "synthetic-charger", at: now, gapLimit: 60, ports: [port]) }
        }
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.open(at: url) })
        recorder.start(recording: false)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: now.addingTimeInterval(1), gapLimit: 60, ports: [port]))
        await recorder.idle()
        let captures = try await recorder.read { store in
            try store.sessions(charger: "synthetic-charger", before: nil).compactMap { try store.capture(session: $0.id, charger: "synthetic-charger") }
        }
        #expect(captures.count == 1 && captures[0].reason == .monitoringReset && captures[0].trailingBreak)
        recorder.receive(.recording(true))
        recorder.receive(.snapshot(charger: "synthetic-charger", at: now.addingTimeInterval(2), gapLimit: 60, ports: [port]))
        await recorder.idle()
        let sessions = try await recorder.read { try $0.sessions(charger: "synthetic-charger", before: nil) }
        #expect(sessions.count == 2)
        await recorder.finish()
    }
    @Test func overflowWarningPersistsUntilAReadingAfterTheBreak() async throws {
        let gate = DispatchSemaphore(value: 0)
        let recorder = ChargeHistoryRecorder(makeStore: { gate.wait(); return try HistoryStore.memory() })
        recorder.start(recording: true)
        let base = Date(timeIntervalSinceReferenceDate: 1000)
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        for index in 0...HistoryPolicy.pendingSnapshotLimit {
            recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(Double(index)), gapLimit: 60, ports: [port]))
        }
        gate.signal(); await recorder.idle()
        #expect(recorder.warning == "Couldn't save charging history.")
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(150), gapLimit: 60, ports: []))
        await recorder.idle()
        #expect(recorder.warning == "Couldn't save charging history.")
        recorder.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(200), gapLimit: 60, ports: [port]))
        await recorder.idle()
        #expect(recorder.warning == nil)
        await recorder.finish()
    }
    @Test func recordingOffClosesWithoutAnotherSnapshot() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true)
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: now, gapLimit: 60, ports: [port]))
        recorder.receive(.recording(false))
        recorder.receive(.recording(true))
        await recorder.idle()
        let captures = try await recorder.read { store in
            try store.sessions(charger: "synthetic-charger", before: nil).map { try store.capture(session: $0.id, charger: "synthetic-charger") }
        }
        #expect(captures.count == 1)
        #expect(captures.first??.reason == .recordingOff)
        recorder.receive(.snapshot(charger: "synthetic-charger", at: now.addingTimeInterval(1), gapLimit: 60, ports: [port]))
        await recorder.idle()
        let sessions = try await recorder.read { try $0.sessions(charger: "synthetic-charger", before: nil) }
        #expect(sessions.count == 2)
        await recorder.finish()
    }
}

private final class HistoryFailureSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private var count = 0
    var active: Bool { lock.withLock { value } }
    var attempts: Int { lock.withLock { count } }
    func check() -> Bool { lock.withLock { count += 1; return value } }
    func set(_ active: Bool) { lock.withLock { value = active } }
}

private final class HistoryWriteGate: @unchecked Sendable {
    private let lock = NSLock(), semaphore = DispatchSemaphore(value: 0)
    private var entered = false
    var started: Bool { lock.withLock { entered } }
    func wait() { lock.withLock { entered = true }; semaphore.wait() }
    func release() { semaphore.signal() }
}

private final class HistoryFailureCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let failureAt: Int
    init(failureAt: Int = 1) { self.failureAt = failureAt }
    var attempts: Int { lock.withLock { count } }
    func takeFailure() -> Bool { lock.withLock { count += 1; return count == failureAt } }
}

extension ChargeHistoryRecorderTests {
    @Test func viewMutationPersistsAndFailureDoesNotPublishRevision() async throws {
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let prior = recorder.revision
        let device = try await recorder.mutate { try $0.createDevice(name: "Synthetic Device") }
        #expect(recorder.revision > prior)
        #expect(try await recorder.read { try $0.devices() } == [device])
        let successful = recorder.revision
        do {
            _ = try await recorder.mutate { try $0.createDevice(name: "Synthetic Device") }
            Issue.record("duplicate name should fail")
        } catch { }
        #expect(recorder.revision == successful)
        await recorder.finish()
    }
}

extension ChargeHistoryRecorderTests {
    private func readySplitWithWriteGate() async throws -> (ControllerRig, ChargeHistoryRecorder, HistoryBrowserModel, HistorySplitEditor, HistoryWriteGate, HistoryFailureSwitch) {
        let now = Date(), gate = HistoryWriteGate(), armed = HistoryFailureSwitch()
        let rig = try ControllerRig(); await rig.start()
        let recorder = ChargeHistoryRecorder(makeStore: {
            try HistoryStore.memory(clock: {
                if armed.active { armed.set(false); gate.wait() }
                return now
            })
        })
        recorder.start(recording: true); await recorder.idle()
        let source = try await recorder.mutate { try syntheticSplitSession($0, end: now) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: source.id, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        let editor = try beginSyntheticSplit(model, rig, recorder)
        try await waitForSplit(editor)
        return (rig, recorder, model, editor, gate, armed)
    }

    @Test(arguments: ["close", "clear", "charger", "selection"])
    func splitAdmittedBeforeContextChangeRemainsScoped(_ change: String) async throws {
        let (rig, recorder, model, editor, gate, armed) = try await readySplitWithWriteGate()
        let source = editor.expected
        editor.step(false)
        armed.set(true)
        defer { gate.release() }
        let revision = recorder.revision
        let task = try #require(model.confirmSplit(editor, boundary: source.lastSample, placement: nil))
        // The injected clock runs inside the split transaction, after recorder admission.
        for _ in 0..<1000 where !gate.started { try await Task.sleep(for: .milliseconds(1)) }
        try #require(gate.started)
        switch change {
        case "clear": recorder.clear()
        case "charger": await rig.controller.select(ChargerInfo(serial: "synthetic-other", model: "Synthetic", alias: "", name: "Synthetic"))
        case "selection": model.clearSelection()
        default: model.close()
        }
        model.mutationError = "Synthetic replacement"
        gate.release(); await task.value; await recorder.idle()
        #expect(model.mutationError == "Synthetic replacement")
        #expect(!editor.valid && !model.mutationPending)
        #expect(recorder.revision == revision + (change == "clear" ? 2 : 1))
        let sessions = try await recorder.read { try $0.sessions(charger: "synthetic-charger", before: nil) }
        #expect(sessions.count == (change == "clear" ? 0 : 2))
        model.close(); await recorder.finish(); await rig.finish()
    }
}

extension ChargeHistoryRecorderTests {
    @Test func hostedSplitArrowsAnnounceSelectionWithoutFalseLimitsDuringSave() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let (rig, recorder, model, editor, gate, armed) = try await readySplitWithWriteGate()
        let now = editor.expected.lastSample
        var announcements: [String] = []
        let sheet = HistorySplitSheet(model: model, editor: editor, announce: { announcements.append($0) })
        let hosting = NSHostingController(rootView: sheet)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 680, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentViewController = hosting
        defer { window.orderOut(nil); window.contentViewController = nil }
        window.makeKeyAndOrderFront(nil); await pumpRunLoop()
        func arrow(_ forward: Bool) async throws {
            let key = String(UnicodeScalar(forward ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey)!)
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: forward ? 124 : 123))
            #expect(hosting.view.performKeyEquivalent(with: event))
            await pumpRunLoop()
        }
        try await arrow(false)
        #expect(editor.index == 4 && announcements.last?.contains("Last possible cut") == true)
        try await arrow(false); try await arrow(false); try await arrow(false)
        #expect(editor.index == 1 && announcements.last?.contains("First possible cut") == true)
        try await arrow(true)
        let cut = now.addingTimeInterval(-20)
        #expect(editor.index == 2 && editor.pair?.later.at == cut)
        let spoken = try #require(announcements.last)
        #expect(spoken.contains("Later starts") && spoken.contains(HistorySplitSheet.timestamp(cut)))
        #expect(!spoken.contains("possible cut"))
        let prior = announcements
        armed.set(true); defer { gate.release() }
        let task = try #require(model.confirmSplit(editor, boundary: cut, placement: nil))
        for _ in 0..<1000 where !gate.started { try await Task.sleep(for: .milliseconds(1)) }
        try #require(gate.started)
        await pumpRunLoop()
        #expect(!editor.canStep(false) && !editor.canStep(true))
        #expect(!sheet.limits.contains("possible cut"))
        #expect(announcements == prior)
        gate.release(); await task.value
        #expect(model.capture?.reason == .manualSplit)
        model.close(); await recorder.finish(); await rig.finish()
    }
}
