import AppKit
import BrewVersionCore

@main struct Prototype {
    @MainActor static func main() {
        let app = NSApplication.shared
        ApplicationMenu.install()
        let delegate = PrototypeDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
@MainActor final class PrototypeDelegate: NSObject, NSApplicationDelegate {
    let notifier = UserNotifier(service: SyntheticNotificationService())
    private var settings: SettingsWindowController?
    private var output: UpgradeOutputWindowController?
    func applicationDidFinishLaunching(_ notification: Notification) {
        var fixture: SyntheticAcceptanceUpgrader?
        let controller = SyntheticEnvironment.makeController(service: SyntheticTransport(), notifier: notifier) { fixture = $0 }
        let settings = SettingsWindowController(controller: controller, notifier: notifier)
        let output = UpgradeOutputWindowController(controller: controller, store: fixture!.store)
        settings.showUpgradeOutput = { [weak output] in output?.show() }
        self.output = output
        self.settings = settings
        settings.show()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings?.show(); return true
    }
}
