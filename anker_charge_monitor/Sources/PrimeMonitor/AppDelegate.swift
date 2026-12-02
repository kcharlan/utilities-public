import AppKit
import PrimeMonitorCore

/// Lifecycle adapted from BrewVersion/AppDelegate.swift at 579ebb7;
/// async shutdown and lease ownership are Prime Monitor's checkpoint contract.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller: MonitorController
    let catalog: DeviceCatalogStore
    let history: ChargeHistoryRecorder?
    let historyWindow: HistoryWindowController?
    private let acquireLease: () throws -> AppInstanceLease
    private let reply: (NSApplication) -> Void
    private let reportFailure: (String) -> Void
    private let show: () -> Void
    private let statusFactory: (() -> any PopoverPresenting)?
    private var status: (any PopoverPresenting)?
    private let notifier: ChargeAlertNotifier?
    private var chargeNotifications: ChargeAlertNotifications?
    private var quitting = false
    private var pendingNotificationOpen = false
    private var lease: AppInstanceLease?
    private(set) var startupTask: Task<Void, Never>?
    private(set) var terminationTask: Task<Void, Never>?
    var notificationControls: NotificationControls? {
        notifier.map { notifier in
            NotificationControls(error: { notifier.lastError }, sendTest: { Task { await notifier.sendTestNotification() } },
                                 retry: { [weak self] in Task { await self?.chargeNotifications?.retry() } })
        }
    }
    init(controller: MonitorController, catalog: DeviceCatalogStore = DeviceCatalogStore(), history: ChargeHistoryRecorder? = nil, notifier: ChargeAlertNotifier? = nil, acquireLease: @escaping () throws -> AppInstanceLease,
         statusFactory: (() -> any PopoverPresenting)? = nil,
         show: @escaping () -> Void = {},
         reportFailure: @escaping (String) -> Void = { message in let alert = NSAlert(); alert.messageText = message; alert.runModal() },
         reply: @escaping (NSApplication) -> Void = { $0.reply(toApplicationShouldTerminate: true) }) {
        self.controller = controller; self.catalog = catalog; self.history = history; self.historyWindow = history.map { HistoryWindowController(monitor: controller, recorder: $0) }; self.notifier = notifier; self.acquireLease = acquireLease
        self.statusFactory = statusFactory
        self.show = show; self.reportFailure = reportFailure; self.reply = reply
        super.init()
        notifier?.response = { [weak self] response in
            guard let self, !self.quitting else { return }
            if case .open = response { self.pendingNotificationOpen = true }
        }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard startupTask == nil else { return }
        startupTask = Task { [self] in
            do { lease = try acquireLease() }
            catch { reportFailure("\(PrimeMonitorRelease.displayName) could not acquire its instance gate."); return }
            if let notifier { await notifier.clearAllDelivered() }
            guard !quitting else { return }
            if let history {
                controller.chargeHistoryChanged = { [weak history] event in history?.receive(event) }
                controller.canChangeHistoryRecording = { [weak history] in history?.isFinishing == false }
                history.start(recording: controller.recordHistory)
            }
            if let notifier {
                let coordinator = ChargeAlertNotifications(controller: controller, catalog: catalog, notifier: notifier)
                chargeNotifications = coordinator
                coordinator.showPopover = { [weak self] in self?.status?.showPopover() }
            }
            let needsSetup = controller.needsSetup
            if let statusFactory { status = statusFactory() }
            else {
                status = StatusItemController(controller: controller, catalog: catalog, history: history,
                                              settings: SettingsWindowController(controller: controller, catalog: catalog, history: history, notifications: notificationControls), historyWindow: historyWindow)
            }
            controller.start()
            if needsSetup { status?.showSettings() }
            if pendingNotificationOpen { pendingNotificationOpen = false; status?.showPopover() }
            show()
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !quitting {
            quitting = true; pendingNotificationOpen = false; chargeNotifications?.stop(); notifier?.response = nil
            // Save a name being typed before shutdown; failure does not block quitting.
            status?.settlePendingEdits()
            terminationTask = Task {
                await startupTask?.value
                // A restart attempts "on" while the connection is still intact;
                // the attempt is bounded by PortControlPolicy.exitAttemptTimeout.
                await controller.endPortOperation()
                await controller.stop(); await history?.finish(); lease?.release(); lease = nil
                reply(sender)
            }
        }
        return .terminateLater
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { status?.showPopover(); return true }
    func applicationWillTerminate(_ notification: Notification) { lease?.release(); lease = nil }
}
