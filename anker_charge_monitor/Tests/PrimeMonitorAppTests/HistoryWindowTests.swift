import AppKit
import SQLite3
import Foundation
import SwiftUI
import PrimeMonitorCore
import Testing
@testable import PrimeMonitor

private final class HistoryWindowGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var released = false, entered = false
    var started: Bool { condition.lock(); defer { condition.unlock() }; return entered }
    func wait() { condition.lock(); entered = true; while !released { condition.wait() }; condition.unlock() }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
}

@Suite @MainActor struct HistoryWindowTests {
    @Test func firstShowAppliesTheSavedRange() throws {
        for saved: HistoryRangePreference? in [nil, .thisMonth] {
            let rig = try ControllerRig(configured: false)
            defer { try? FileManager.default.removeItem(at: rig.directory) }
            if let saved { rig.controller.setHistoryRange(saved) }
            let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
            let controller = HistoryWindowController(monitor: rig.controller, recorder: recorder, activate: {}, present: { _ in })
            controller.show(nil)
            #expect(controller.model.range == (saved == nil ? .day : .thisMonth))
            controller.model.range = .week
            controller.show(nil)
            #expect(controller.model.range == .week)
        }
    }
    @Test func renderedSessionActionsRejectStaleSelectionAndQueuedDispatch() async throws {
        let rig = try ControllerRig(); await rig.start()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(timeIntervalSinceReferenceDate: 900_000), first = UUID(), second = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        let device = try await recorder.mutate { store in
            try store.apply([.open(first, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false), .open(second, "synthetic-charger", .c2, UUID(), nil, 20, point, nil, nil, false)])
            return try store.createDevice(name: "Synthetic Device")
        }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: first, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        let authority = HistoryView.SessionAuthority(session: first, charger: "synthetic-charger", context: model.contextRevision, dataset: recorder.datasetGeneration)
        let action = try #require(HistoryView.assignmentAction(device.id, authority: authority, monitor: rig.controller, model: model, recorder: recorder))
        await model.select(second)
        #expect(HistoryView.assignmentAction(nil, authority: authority, monitor: rig.controller, model: model, recorder: recorder) == nil)
        #expect(!(await action()))
        await model.select(first)
        #expect(HistoryView.assignmentAction(device.id, authority: authority, monitor: rig.controller, model: model, recorder: recorder) == nil)
        #expect(try await recorder.read { try $0.assignment(session: first) } == .untouched)
        await recorder.finish(); await rig.finish()
    }
    @Test func windowIsReusedAndPresentedOnActiveSpace() throws {
        let rig = try ControllerRig(configured: false)
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        var windows: [NSWindow] = [], activations = 0
        let controller = HistoryWindowController(monitor: rig.controller, recorder: recorder, activate: { activations += 1 }, present: { windows.append($0) })
        controller.show(nil); controller.show(nil)
        #expect(windows.count == 2 && windows[0] === windows[1])
        #expect(windows.first?.collectionBehavior.contains(.moveToActiveSpace) == true)
        #expect(activations == 2)
    }
}

extension HistoryWindowTests {
    @Test func heldSubmissionCannotClearReplacementEditor() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), id = UUID(), gate = HistoryWindowGate()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        let replacement = try await recorder.mutate { store in
            try store.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)])
            return try store.createDevice(name: "Synthetic Replacement")
        }
        let model = HistoryBrowserModel(recorder: recorder)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 880, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: HistoryView(monitor: rig.controller, recorder: recorder, model: model))
        defer { window.orderOut(nil); window.contentViewController = nil }
        window.makeKeyAndOrderFront(nil); await pumpRunLoop()
        await model.open(.session(id: id, fallbackPort: nil, focusNewDevice: true), charger: "synthetic-charger", now: now); await pumpRunLoop()
        try await typeIntoFieldEditor(window, "Synthetic Submitted")
        let blocked = Task { try await recorder.read { _ in gate.wait(); return true } }
        while !gate.started { await Task.yield() }
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.sendEvent(enter)
        while !model.mutationPending { await Task.yield() }
        model.requestRename(replacement); await pumpRunLoop()
        gate.release(); _ = try await blocked.value; await recorder.idle(); await pumpRunLoop()
        let fields = editableTextFields(in: try #require(window.contentView))
        #expect(fields.count == 1 && fields.first?.stringValue == "Synthetic Replacement")
        #expect(try await recorder.read { try $0.devices().map(\.name).sorted() } == ["Synthetic Replacement", "Synthetic Submitted"])
        await recorder.finish()
    }
    @Test func renderedActionRejectsChargerChangeAndClearedDataset() async throws {
        let rig = try ControllerRig(); await rig.start()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(), id = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: id, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        let authority = HistoryView.SessionAuthority(session: id, charger: "synthetic-charger", context: model.contextRevision, dataset: recorder.datasetGeneration)
        let action = try #require(HistoryView.assignmentAction(nil, authority: authority, monitor: rig.controller, model: model, recorder: recorder))
        await rig.controller.select(ChargerInfo(serial: "synthetic-other", model: "Synthetic", alias: "", name: "Synthetic"))
        #expect(HistoryView.assignmentAction(nil, authority: authority, monitor: rig.controller, model: model, recorder: recorder) == nil)
        #expect(!(await action()))
        await rig.controller.select(ChargerInfo(serial: "synthetic-charger", model: "Synthetic", alias: "", name: "Synthetic"))
        recorder.clear(); await recorder.idle()
        #expect(HistoryView.assignmentAction(nil, authority: authority, monitor: rig.controller, model: model, recorder: recorder) == nil)
        #expect(!(await action()))
        await recorder.finish(); await rig.finish()
    }
    @Test func panelDismissesBeforeHistoryPresentation() throws {
        let rig = try ControllerRig(configured: false)
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        var events: [String] = []
        let window = HistoryWindowController(monitor: rig.controller, recorder: recorder, activate: {}, present: { _ in events.append("present") })
        let settings = SettingsWindowController(controller: rig.controller, activate: {}, present: { _ in })
        let content = StatusContent(controller: rig.controller, settings: settings, historyWindow: window, focus: PopoverFocus(), dismiss: { events.append("dismiss") })
        content.showHistory(nil)
        #expect(events == ["dismiss", "present"])
    }
}

extension HistoryWindowTests {
    @Test func resolvedNameRequestFocusesRealHostedFieldAndConsumesRequest() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(timeIntervalSinceReferenceDate: 900_000), id = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 880, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: HistoryView(monitor: rig.controller, recorder: recorder, model: model))
        defer { window.orderOut(nil); window.contentViewController = nil }
        window.makeKeyAndOrderFront(nil); await pumpRunLoop()
        await model.open(.session(id: id, fallbackPort: nil, focusNewDevice: true), charger: "synthetic-charger", now: now)
        await pumpRunLoop()
        let content = try #require(window.contentView)
        let field = try #require(editableTextFields(in: content).first)
        #expect(field.placeholderString == "Name")
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(editor.delegate as? NSTextField === field)
        #expect(model.focusRequest == nil)
        func key(_ code: UInt16, characters: String) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        window.sendEvent(try key(36, characters: "\r")); await pumpRunLoop(); await recorder.idle(); await pumpRunLoop()
        #expect(model.mutationError != nil && model.selectedSession == id)
        try await typeIntoFieldEditor(window, "Synthetic Hosted Device")
        window.sendEvent(try key(36, characters: "\r")); await pumpRunLoop(); await recorder.idle(); await pumpRunLoop()
        #expect(try await recorder.read { try $0.devices().map(\.name) } == ["Synthetic Hosted Device"])
        await model.open(.session(id: id, fallbackPort: nil, focusNewDevice: true), charger: "synthetic-charger", now: now)
        await pumpRunLoop()
        try await typeIntoFieldEditor(window, "Synthetic Discarded Draft")
        window.sendEvent(try key(53, characters: "\u{1b}")); await pumpRunLoop()
        #expect(editableTextFields(in: content).isEmpty)
        #expect(try await recorder.read { try $0.devices().map(\.name) } == ["Synthetic Hosted Device"])
        await model.open(.session(id: id, fallbackPort: nil, focusNewDevice: true), charger: "synthetic-charger", now: now)
        await pumpRunLoop()
        try await typeIntoFieldEditor(window, "Synthetic Closing Draft")
        model.close(); await pumpRunLoop()
        #expect(editableTextFields(in: content).isEmpty)
        #expect(try await recorder.read { try $0.devices().map(\.name) } == ["Synthetic Hosted Device"])
        await recorder.finish()
    }
}

extension HistoryWindowTests {
    @Test func keyboardListSelectionUpdatesSessionDetail() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig(configured: false)
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let now = Date(timeIntervalSinceReferenceDate: 900_000), id = UUID()
        let point = HistoryReading(at: now, powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(nil, charger: "synthetic-charger", now: now)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 880, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: HistoryView(monitor: rig.controller, recorder: recorder, model: model))
        defer { window.orderOut(nil); window.contentViewController = nil }
        window.makeKeyAndOrderFront(nil); await pumpRunLoop()
        func tables(_ view: NSView) -> [NSTableView] { ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables) }
        let content = try #require(window.contentView)
        let table = try #require(tables(content).first)
        #expect(window.makeFirstResponder(table))
        let arrow = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!), isARepeat: false, keyCode: 125))
        window.sendEvent(arrow); await pumpRunLoop(); await recorder.idle(); await pumpRunLoop()
        #expect(model.selectedSession == id && model.capture?.id == id)
        await recorder.finish()
    }
}

@MainActor private final class HistoryTestClock: PollScheduler {
    final class Entry: Cancellable { let fire: @MainActor () -> Void; var cancelled = false; init(_ fire: @escaping @MainActor () -> Void) { self.fire = fire }; func cancel() { cancelled = true } }
    var date = Date(timeIntervalSinceReferenceDate: 900_000)
    var latest: Entry?
    func schedule(after: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> any Cancellable { let entry = Entry(fire); latest = entry; return entry }
    func advance(_ seconds: TimeInterval) { date = date.addingTimeInterval(seconds); let entry = latest; if entry?.cancelled == false { entry?.fire() } }
}

extension HistoryWindowTests {
    @Test func visibleHistoryClockAgesSessionsWithoutMonitorTicks() async throws {
        let rig = try ControllerRig(), clock = HistoryTestClock()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let id = UUID(), now = clock.date
        let point = HistoryReading(at: now.addingTimeInterval(-86_399), powerCenti: 100, gapLimit: 60, afterBreak: false)
        try await recorder.mutate { try $0.apply([.open(id, "synthetic-charger", .c1, UUID(), nil, 20, point, nil, nil, false)]) }
        let controller = HistoryWindowController(monitor: rig.controller, recorder: recorder, now: { clock.date }, scheduler: clock, activate: {}, present: { _ in })
        controller.show(.session(id: id, fallbackPort: nil, focusNewDevice: false)); await settle(); await recorder.idle(); await settle()
        #expect(controller.model.now == now && controller.model.selectedSession == id)
        clock.advance(2); await settle(); await recorder.idle(); await settle()
        #expect(controller.model.now == now.addingTimeInterval(2) && controller.model.selectedSession == nil)
        controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        clock.advance(5); await settle()
        #expect(controller.model.now == now.addingTimeInterval(2))
        await recorder.finish()
    }
}

extension HistoryWindowTests {
    @Test func noSessionRenameDraftCannotCommitAfterChargerChange() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let device = try await recorder.mutate { try $0.createDevice(name: "Synthetic Original") }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(nil, charger: "synthetic-charger", now: Date())
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 880, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: HistoryView(monitor: rig.controller, recorder: recorder, model: model))
        defer { window.orderOut(nil); window.contentViewController = nil }
        window.makeKeyAndOrderFront(nil); await pumpRunLoop()
        model.requestRename(device); await pumpRunLoop()
        try await typeIntoFieldEditor(window, "Synthetic Stale Rename")
        await model.open(nil, charger: "synthetic-other", now: Date())
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.sendEvent(enter); await pumpRunLoop(); await recorder.idle(); await pumpRunLoop()
        #expect(try await recorder.read { try $0.device(id: device.id)?.name } == "Synthetic Original")
        let content = try #require(window.contentView)
        #expect(editableTextFields(in: content).isEmpty)
        await recorder.finish()
    }
}

extension HistoryWindowTests {
    @Test func oldConfirmationCannotDispatchBeforeChargerObservationUpdatesModel() async throws {
        let rig = try ControllerRig(); await rig.start()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let device = try await recorder.mutate { try $0.createDevice(name: "Synthetic Old Charger Device") }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(nil, charger: "synthetic-charger", now: Date())
        model.requestConfirmation(.delete(device))
        let request = try #require(model.confirmation)
        let replacement = ChargerInfo(serial: "synthetic-other", model: "Synthetic", alias: "", name: "Synthetic")
        await rig.controller.select(replacement)
        #expect(rig.controller.appState.charger?.serial == "synthetic-other" && model.charger == "synthetic-charger")
        let action = HistoryView.consumeConfirmation(request, monitor: rig.controller, model: model)
        #expect(action == nil)
        #expect(try await recorder.read { try $0.device(id: device.id) } == device)
        await recorder.finish(); await rig.finish()
    }
}

extension HistoryWindowTests {
    @Test(arguments: ["close", "charger", "selection", "clear", "replace"])
    func splitReadCannotReviveRetiredEditor(_ change: String) async throws {
        let rig = try ControllerRig(); await rig.start()
        let now = Date(), gate = HistoryWindowGate()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory(clock: { now }) })
        recorder.start(recording: true); await recorder.idle()
        let source = try await recorder.mutate { try syntheticSplitSession($0, end: now) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: source.id, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        let blocked = Task { try await recorder.read { _ in gate.wait() } }
        while !gate.started { await Task.yield() }
        defer { gate.release() }
        let old = try beginSyntheticSplit(model, rig, recorder)
        switch change {
        case "close": model.close()
        case "charger": await rig.controller.select(ChargerInfo(serial: "synthetic-other", model: "Synthetic", alias: "", name: "Synthetic"))
        case "selection": model.clearSelection()
        case "clear": recorder.clear()
        default:
            model.dismissSplit(old)
            _ = try beginSyntheticSplit(model, rig, recorder)
        }
        gate.release(); try await blocked.value; await recorder.idle()
        if let replacement = model.splitEditor, replacement !== old { try await waitForSplit(replacement) }
        #expect(!old.valid && old.page == nil && !old.canSubmit)
        if change == "replace" { #expect(model.splitEditor?.page != nil) }
        #expect(model.mutationError == nil)
        model.close(); await recorder.finish(); await rig.finish()
    }

    @Test func splitRejectsCompetingNameAndRecoversFromStorageFailure() async throws {
        let rig = try ControllerRig(); await rig.start()
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite"), now = Date()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.open(at: url, clock: { now }) })
        recorder.start(recording: true); await recorder.idle()
        let source = try await recorder.mutate { try syntheticSplitSession($0, end: now) }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(.session(id: source.id, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
        let db = try HistorySQLite(path: url.path(percentEncoded: false), flags: SQLITE_OPEN_READWRITE)
        try db.exec("BEGIN EXCLUSIVE")
        let editor = try beginSyntheticSplit(model, rig, recorder)
        try await waitForSplit(editor)
        #expect(editor.error != nil && !editor.canSubmit)
        try db.exec("ROLLBACK")
        editor.load(.older(nil)); try await waitForSplit(editor)
        editor.step(false)
        try db.exec("BEGIN IMMEDIATE")
        let failed = try #require(model.confirmSplit(editor, boundary: source.lastSample, placement: nil))
        await failed.value
        #expect(editor.error != nil && !editor.canSubmit && editor.page == nil)
        try db.exec("ROLLBACK")
        editor.load(.older(nil)); try await waitForSplit(editor)
        #expect(editor.index == nil && editor.error == nil)
        editor.step(false)
        try await recorder.mutate { try $0.clearAssignment(session: source.id) }
        let stale = try #require(model.confirmSplit(editor, boundary: source.lastSample, placement: nil))
        await stale.value
        #expect(model.splitEditor == nil && model.mutationError == SplitProblem.changed.rawValue)
        await model.refresh()
        #expect(model.sessions.count == 1 && model.capture?.assignment == .unassigned)
        let retry = try beginSyntheticSplit(model, rig, recorder)
        try await waitForSplit(retry)
        #expect(model.mutationError == nil)
        retry.step(false)
        let success = try #require(model.confirmSplit(retry, boundary: source.lastSample, placement: nil))
        await success.value
        #expect(model.mutationError == nil && model.splitEditor == nil)
        #expect(model.capture?.id == source.id && model.capture?.reason == .manualSplit && model.sessions.count == 2)
        model.close(); await recorder.finish(); await rig.finish()
    }
}

extension HistoryWindowTests {
    @Test func staleRenameCannotSubmitBeforeChargerObservationUpdatesModel() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig(); await rig.start()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let device = try await recorder.mutate { try $0.createDevice(name: "Synthetic Original") }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(nil, charger: "synthetic-charger", now: Date())
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 880, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: HistoryView(monitor: rig.controller, recorder: recorder, model: model))
        defer { window.orderOut(nil); window.contentViewController = nil }
        window.makeKeyAndOrderFront(nil); await pumpRunLoop()
        model.requestRename(device); await pumpRunLoop()
        try await typeIntoFieldEditor(window, "Synthetic Stale Rename")
        let replacement = ChargerInfo(serial: "synthetic-other", model: "Synthetic", alias: "", name: "Synthetic")
        await rig.controller.select(replacement)
        #expect(rig.controller.appState.charger?.serial == "synthetic-other" && model.charger == "synthetic-charger")
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1, windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        window.sendEvent(enter); await pumpRunLoop(); await recorder.idle(); await pumpRunLoop()
        #expect(try await recorder.read { try $0.device(id: device.id)?.name } == "Synthetic Original")
        await recorder.finish(); await rig.finish()
    }
}

extension HistoryWindowTests {
    @Test func acceptedConfirmationDoesNotWriteAfterChargerChangesBeforeAsyncDispatch() async throws {
        let rig = try ControllerRig(); await rig.start()
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        recorder.start(recording: true); await recorder.idle()
        let device = try await recorder.mutate { try $0.createDevice(name: "Synthetic Pending Device") }
        let model = HistoryBrowserModel(recorder: recorder)
        await model.open(nil, charger: "synthetic-charger", now: Date())
        model.requestConfirmation(.delete(device))
        let request = try #require(model.confirmation)
        let action = try #require(HistoryView.consumeConfirmation(request, monitor: rig.controller, model: model))
        let replacement = ChargerInfo(serial: "synthetic-other", model: "Synthetic", alias: "", name: "Synthetic")
        await rig.controller.select(replacement)
        #expect(!(await action()))
        #expect(try await recorder.read { try $0.device(id: device.id) } == device)
        await recorder.finish(); await rig.finish()
    }
}
