import AppKit
import Testing
import PrimeMonitorCore
@testable import PrimeMonitor

@Suite @MainActor struct AppDelegateTests {
    @Test func startsAndClosesHistoryWithinLease() async throws {
        let rig = try ControllerRig(); var released = false
        let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        let delegate = AppDelegate(controller: rig.controller, history: recorder, acquireLease: { AppInstanceLease { released = true } }, statusFactory: { RetainedStatusStub() }, reply: { _ in #expect(released) })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        await delegate.startupTask?.value; await recorder.idle()
        #expect(recorder.available)
        _ = delegate.applicationShouldTerminate(NSApplication.shared)
        await delegate.terminationTask?.value
        #expect(!recorder.available && released)
        await rig.finish()
    }
    @Test(arguments: [false, true]) func quittingSettlesHostedThresholdSilentlyBeforeStopping(queued: Bool) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter()
        let rig = try ControllerRig(configured: false, write: writes.write)
        var announcements: [String] = [], replies = 0, pendingPublishers: [@MainActor () -> Void] = []
        let feedback = SettingsFeedback(announce: { announcements.append($0) }, schedule: { _ in {} })
        let commits = SettingsEditCommits(feedback: feedback, enqueue: { pendingPublishers.append($0) })
        var window: NSWindow?
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, commits: commits)
        let delegate = AppDelegate(controller: rig.controller, acquireLease: { AppInstanceLease {} }, statusFactory: {
            StatusItemController(controller: rig.controller, settings: settings, monitorGlobalMouse: { _ in nil }, activate: {})
        }, reply: { _ in replies += 1 })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        await delegate.startupTask?.value; await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        let field = try await focusedThreshold(in: owned, value: "0.20")
        let beforeEdit = writes.attempts
        try await typeIntoFieldEditor(owned, "0.42")
        let oldDelegate = try #require(field.delegate)
        if queued {
            _ = owned.makeFirstResponder(nil)
            #expect(commits.hasPendingConfirmation(.defaultThreshold))
        } else {
            #expect(field.currentEditor() != nil && commits.currentDraft(.defaultThreshold) == "0.42")
            field.delegate = nil
        }
        #expect(delegate.applicationShouldTerminate(NSApp) == .terminateLater)
        #expect(!rig.events.stopped && rig.controller.chargeAlertSettings.thresholdCentiwatts == 42 && writes.attempts == beforeEdit + 1)
        #expect(StateStore(fileURL: rig.directory.appending(path: "state.json")).load().state.chargeAlerts?.thresholdCentiwatts == 42)
        if !queued {
            #expect(field.delegate == nil)
            oldDelegate.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        }
        let actions = pendingPublishers; pendingPublishers.removeAll(); actions.forEach { $0() }
        await delegate.terminationTask?.value; await pumpRunLoop()
        #expect(replies == 1 && writes.attempts == beforeEdit + 1 && announcements.isEmpty && !feedback.visible(.defaultThreshold))
        #expect(!nativeAccessibilityLabels(try #require(owned.contentView)).contains("Updated"))
        await rig.finish()
    }
    @Test func rejectedConcurrentLaunchDoesNotStartControllerOrShowWindow() async throws {
        let rig = try ControllerRig()
        var reported = false, shown = false
        let delegate = AppDelegate(controller: rig.controller, acquireLease: { throw AppInstanceGateError.alreadyRunning }, show: { shown = true }, reportFailure: { _ in reported = true })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        await delegate.startupTask?.value
        #expect(reported); #expect(!shown)
        #expect(await rig.backend.log.isEmpty); #expect(rig.events.handler == nil)
        await rig.finish()
    }
    @Test func terminationWaitsForBackendCleanup() async throws {
        let rig = try ControllerRig(); var released = false, replies = 0
        let delegate = AppDelegate(controller: rig.controller, acquireLease: { AppInstanceLease { released = true } }, statusFactory: { RetainedStatusStub() }, reply: { _ in #expect(released); replies += 1 })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)); await delegate.startupTask?.value
        await rig.backend.blockDisconnection()
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        await settle(); #expect(!released); #expect(replies == 0)
        await rig.backend.releaseDisconnection(); await delegate.terminationTask?.value
        #expect(replies == 1); await rig.finish()
    }
    @Test func reentrantTerminationSettlesOnce() async throws {
        let rig = try ControllerRig(); let status = RetainedStatusStub(); var replies = 0
        let delegate = AppDelegate(controller: rig.controller, acquireLease: { AppInstanceLease {} },
                                   statusFactory: { status }, reply: { _ in replies += 1 })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)); await delegate.startupTask?.value
        status.onSettle = { _ = delegate.applicationShouldTerminate(NSApplication.shared) }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        await delegate.terminationTask?.value
        #expect(status.settlements == 1 && replies == 1)
        await rig.finish()
    }
    @Test func quittingSettlesAPendingNameOnceBeforeShutdown() async throws {
        let rig = try ControllerRig(); var replies = 0
        let status = RetainedStatusStub()
        let delegate = AppDelegate(controller: rig.controller, acquireLease: { AppInstanceLease {} }, statusFactory: { status }, reply: { _ in replies += 1 })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)); await delegate.startupTask?.value
        var repliesAtSettle: Int?
        status.onSettle = { repliesAtSettle = replies }
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        // Settled synchronously, once, before shutdown replies; quitting continues.
        #expect(status.settlements == 1 && repliesAtSettle == 0)
        await delegate.terminationTask?.value
        #expect(replies == 1 && status.settlements == 1)
        await rig.finish()
    }
}

@MainActor private final class RetainedStatusStub: PopoverPresenting {
    var openings = 0
    var settlements = 0
    var onSettle: () -> Void = {}
    func showPopover() { openings += 1 }
    func settlePendingEdits() { settlements += 1; onSettle() }
}
extension AppDelegateTests {
    @Test func launchRetainsStatusItemAndReopenUsesIt() async throws {
        let rig = try ControllerRig(configured: false)
        weak var retained: RetainedStatusStub?
        var factories = 0
        let delegate = AppDelegate(controller: rig.controller, acquireLease: { AppInstanceLease {} }, statusFactory: {
            factories += 1
            let result = RetainedStatusStub(); retained = result; return result
        })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        await delegate.startupTask?.value
        #expect(retained != nil && factories == 1)
        #expect(retained?.openings == 0)
        #expect(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))
        #expect(retained?.openings == 1 && factories == 1)
        await rig.finish()
    }
}
extension AppDelegateTests {
    private enum RestartPhase: CaseIterable { case turningOff, paused, turningOn }
    /// Launches through the delegate and leaves a fresh reading, so controls are available.
    private func launched(_ rig: ControllerRig, replies: @escaping () -> Void) async -> AppDelegate {
        let delegate = AppDelegate(controller: rig.controller, acquireLease: { AppInstanceLease {} }, statusFactory: { RetainedStatusStub() }, reply: { _ in replies() })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)); await delegate.startupTask?.value
        await rig.events.send(.network(true)); await settle(); await rig.reply()
        return delegate
    }
    @Test func terminationDuringEachRestartPhaseRestoresOnBeforeStopping() async throws {
        for phase in RestartPhase.allCases {
            let rig = try ControllerRig(); var replies = 0
            let delegate = await launched(rig) { replies += 1 }
            #expect(rig.controller.restartPort(.c3)); await settle()
            if phase != .turningOff { await rig.switchReply(.c3, false) }
            if phase == .turningOn { await rig.clock.advance(PortControlPolicy.restartPause) }
            let start = await rig.backend.log.count
            #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
            await delegate.terminationTask?.value
            #expect(replies == 1)
            #expect(await rig.commands().last == "c3 on")
            let restore = try #require(await rig.logIndex("switch", after: start))
            let stop = try #require(await rig.logIndex("disconnect", after: start))
            #expect(restore < stop)
            #expect(rig.controller.portOutcome?.kind == .mayStillBeOff)
            await rig.finish()
        }
    }
    @Test func terminationWithABlockedPublishAbortsAtTheWriteBudgetBeforeStopping() async throws {
        let rig = try ControllerRig(); var replies = 0
        let delegate = await launched(rig) { replies += 1 }
        await rig.backend.blockSwitches()
        rig.controller.restartPort(.c3); await settle()
        let start = await rig.backend.log.count
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        await settle()
        #expect(replies == 0)
        #expect(await rig.logIndex("disconnect", after: start) == nil)
        // The ending attempt runs before stop(): the controller is still running.
        #expect(!rig.events.stopped)
        let began = rig.clock.date
        await rig.clock.advance(MonitorController.portEndingWriteBudget - 0.5)
        #expect(await rig.logIndex("abort", after: start) == nil)
        await rig.clock.advance(0.5)
        #expect(await rig.logIndex("abort", after: start) != nil)
        // Abort, drain, stop and reply complete without the clock reaching the budget.
        await delegate.terminationTask?.value
        #expect(rig.clock.date.timeIntervalSince(began) == MonitorController.portEndingWriteBudget)
        #expect(rig.clock.date.timeIntervalSince(began) < PortControlPolicy.exitAttemptTimeout)
        #expect(replies == 1)
        let abort = try #require(await rig.logIndex("abort", after: start))
        let stop = try #require(await rig.logIndex("disconnect", after: start))
        #expect(abort < stop)
        #expect(await rig.commands() == ["c3 off"])
        await rig.finish()
    }
}
