import AppKit
import BrewVersionCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller: WatchController
    let notifier: UserNotifier
    private var status: (any PopoverPresenting)?
    private var events: SystemEvents?
    private let log: any EventLogging
    private let brewPath: String
    private let uptime: @MainActor () -> TimeInterval
    /// Monotonic uptime at launch, for the quit event's `uptimeSeconds`.
    var launchUptime: TimeInterval?
    override convenience init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let prefixes = HomebrewPrefix.detectAll(candidates: [URL(fileURLWithPath: "/opt/homebrew"), URL(fileURLWithPath: "/usr/local")])
        let installed = prefixes.isEmpty ? nil : InstalledReader(prefixes: prefixes, applicationDirectories: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")], tappedTaps: { TapIndex.scan(prefixes: prefixes).taps })
        let log = EventLog(directory: home.appendingPathComponent("Library/Logs/Brew Version"))
        let gate = BrewGate.live(prefixes: prefixes, home: home, log: log)
        let upgrader = installed.flatMap { reader in
            LiveBrewUpgrader.live(prefixes: prefixes, home: home, reader: reader, terminalOpener: { command in
                guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                    throw CocoaError(.fileNoSuchFile)
                }
                _ = try await NSWorkspace.shared.open([command], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
            })
        }
        let notifier = UserNotifier()
        notifier.log = log
        let controller = WatchController(transport: LoggingTransport(URLSessionTransport.standard(), log: log), installed: installed,
            store: WatchStore(fileURL: home.appendingPathComponent("Library/Application Support/Brew Version/state.json")),
            notifier: notifier,
            catalogClient: CatalogClient(transport: LoggingTransport(CatalogClient.makeTransport(), log: log), cacheDirectory: home.appendingPathComponent("Library/Caches/Brew Version")), networkAvailable: false,
            taps: { TapIndex.scan(prefixes: prefixes) }, brewGate: gate, log: log, upgrader: upgrader,
            terminalRecovery: LiveTerminalRecovery(logStore: UpgradeLogStore(home: home)))
        self.init(controller: controller, notifier: notifier, log: log, brewPath: gate?.executablePath ?? "none")
    }
    init(controller: WatchController, notifier: UserNotifier, status: (any PopoverPresenting)? = nil, log: any EventLogging = NoEventLog(), brewPath: String = "none",
         uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.controller = controller; self.notifier = notifier; self.status = status; self.log = log; self.brewPath = brewPath; self.uptime = uptime
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        launchUptime = uptime()
        log.record("app.launch", ["version": .string(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"), "build": .string(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"), "os": .string(ProcessInfo.processInfo.operatingSystemVersionString), "brew": .string(brewPath), "upgrader": .bool(controller.upgradeAvailable), "confirmWithBrew": .bool(controller.state.confirmWithBrew), "watched": .int(controller.state.watched.count)])
        let status = StatusItemController(controller: controller, notifier: notifier)
        self.status = status
        notifier.showPopover = { [weak status] in status?.showPopover() }
        notifier.showUpgradePopover = { [weak status] in status?.showUpgradePopover() }
        notifier.acknowledgeAlert = { [weak controller] in controller?.acknowledgeAlerts() }
        events = SystemEvents(network: { [weak self] in await self?.controller.setNetworkAvailable($0) }) { [weak self] in
            await self?.controller.scheduledTick()
        }
        events?.start()
        Task { await notifier.removeLegacyAlerts(); controller.reconcileAlert(); await controller.recoverTerminalHandoffs(); await controller.hydrateCatalog() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        status?.showPopover(); return true
    }
    func flushLog() async { await (log as? EventLog)?.flush() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let appleEvent = NSAppleEventManager.shared().currentAppleEvent
        let trigger = QuitTrigger.classify(appleEventClass: appleEvent?.eventClass, appleEventID: appleEvent?.eventID, eventType: sender.currentEvent?.type)
        let seconds = launchUptime.map { max(0, Int(uptime() - $0)) } ?? 0
        log.record("app.quit", ["trigger": .string(trigger.rawValue), "upgradeWaiting": .bool(controller.upgradeNeedsQuitWait), "uptimeSeconds": .int(seconds)])
        guard log is EventLog || controller.upgradeNeedsQuitWait else { return .terminateNow }
        events?.stop()
        Task { await controller.prepareForQuit(); await flushLog(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) { events?.stop() }
}

/// What asked the app to quit, for the `app.quit` event's `trigger` field.
enum QuitTrigger: String, CaseIterable {
    case system, keyboard, click, other
    /// A quit Apple Event (logout, restart, shutdown, Dock Quit, `osascript`)
    /// wins over whatever input event is current.
    static func classify(appleEventClass: AEEventClass?, appleEventID: AEEventID?, eventType: NSEvent.EventType?) -> QuitTrigger {
        if appleEventClass == AEEventClass(kCoreEventClass), appleEventID == AEEventID(kAEQuitApplication) { return .system }
        switch eventType {
        case .keyDown: return .keyboard
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp: return .click
        default: return .other
        }
    }
}
