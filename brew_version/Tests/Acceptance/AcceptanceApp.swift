import AppKit
import SwiftUI
import BrewVersionCore
import UserNotifications

// Compiled only by build.sh into a distinct bundle. No production simulation path.
@main struct AcceptanceApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        ApplicationMenu.install()
        let delegate = AcceptanceDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
@MainActor final class AcceptanceDelegate: NSObject, NSApplicationDelegate {
    let service = SyntheticTransport()
    let gate = SyntheticBrewGate()
    let notificationService = SyntheticNotificationService()
    let notifier: UserNotifier
    let controller: WatchController
    let upgrader: SyntheticAcceptanceUpgrader
    private var status: StatusItemController?
    override init() {
        notifier = UserNotifier(service: notificationService)
        var fixture: SyntheticAcceptanceUpgrader?
        controller = SyntheticEnvironment.makeController(service: service, notifier: notifier, gate: gate) { fixture = $0 }
        upgrader = fixture!
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let controls = AnyView(VStack {
            Text("Synthetic acceptance only").font(.caption)
            HStack {
                Button("Upgrades succeed") { self.upgrader.next = .success }
                Button("Next upgrade fails") { self.upgrader.next = .failure }
                Button("Next upgrade needs password") { self.upgrader.next = .password }
                Button("Next run needs Terminal") { self.upgrader.next = .terminal }
            }
            HStack {
                Button("Advance release and check") { Task { await self.service.advance(); await self.controller.checkNow() } }
                Button("Light") { self.status?.setAppearance(NSAppearance(named: .aqua)) }
                Button("Dark") { self.status?.setAppearance(NSAppearance(named: .darkAqua)) }
            }
            HStack {
                Button("Brew holds releases") { Task { await self.gate.setHolding(true) } }
                Button("Brew lists releases") { Task { await self.gate.setHolding(false); SyntheticEnvironment.advanceRefreshClock(); await self.controller.checkNow() } }
            }
            HStack {
                Button("Both in 5s") { Task {
                    try? await Task.sleep(for: .seconds(5)); await self.service.advance(); await self.service.advanceCask()
                    SyntheticEnvironment.advanceRefreshClock(); await self.controller.checkNow()
                } }
                Button("Cask then formula") { Task {
                    try? await Task.sleep(for: .seconds(5)); await self.service.advanceCask()
                    SyntheticEnvironment.advanceRefreshClock(); await self.controller.checkNow()
                    try? await Task.sleep(for: .seconds(20)); await self.service.advance()
                    SyntheticEnvironment.advanceRefreshClock(); await self.controller.checkNow()
                } }
            }
            HStack {
                Button("Delay next lookup") { Task { await self.service.delayNextLookup() } }
                Button("Test posting failure") {
                    self.notificationService.failNext = true
                    Task { await self.notifier.syncAlert(AlertDigest(names: [PackageName("synthetic-notice")!], title: "Synthetic retry notice", body: "Synthetic notification retry acceptance."), delivery: .withSound) }
                }
            }
            HStack {
                Button("Tap failures") { Task { await self.service.setTapFailures(true); SyntheticEnvironment.advanceRefreshClock(); await self.controller.refreshNow() } }
                Button("Restore tap responses") { Task { await self.service.setTapFailures(false); SyntheticEnvironment.advanceRefreshClock(); await self.controller.refreshNow() } }
            }
            HStack {
                Button("Remove tap") { Task { SyntheticEnvironment.setTapPresent(false); SyntheticEnvironment.advanceRefreshClock(); await self.controller.refreshNow() } }
                Button("Restore tap") { Task { SyntheticEnvironment.setTapPresent(true); SyntheticEnvironment.advanceRefreshClock(); await self.controller.refreshNow() } }
            }
        }.padding(10))
        let status = StatusItemController(controller: controller, notifier: notifier, accessory: controls, upgradeLogStore: upgrader.store)
        self.status = status
        notifier.showPopover = { [weak status] in status?.showPopover() }
        notifier.acknowledgeAlert = { [weak controller] in controller?.acknowledgeAlerts() }
        status.showPopover()
        Task { await controller.recoverTerminalHandoffs(); await controller.hydrateCatalog(); await controller.scheduledTick() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        status?.showPopover(); return true
    }
}
