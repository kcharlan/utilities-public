import AppKit
import SwiftUI
import ServiceManagement
import UserNotifications
import BrewVersionCore

// This entry exists only in the isolated renderer. No real inventory, state,
// notifications, login registration, HTTP, windows on screen or native input.
@main struct Snapshots {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        guard CommandLine.arguments.count == 2 else { fatalError("Expected private OS temporary output directory") }
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard home.resolvingSymlinksInPath().path.hasPrefix(temporary.path + "/"),
              (try FileManager.default.attributesOfItem(atPath: home.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { fatalError("Snapshots require a private OS temporary home") }
        var heights: [String: CGFloat] = [:]
        let states = ["empty", "watching", "other-updates", "search-results", "suggestions", "error", "settings", "tap-watching", "tap-suggestions", "scrolled", "upgrade-running", "upgrade-result"]
        for dark in [false, true] {
            for state in states {
                let directory = home.appendingPathComponent("fixture-\(state)-\(dark)")
                let fixture = try await makeFixture(state: state, home: directory)
                let view: AnyView
                if state == "settings" {
                    view = AnyView(SettingsView(controller: fixture.controller, notifier: fixture.notifier, login: LoginItem(service: SnapshotLogin())))
                } else {
                    view = AnyView(PopoverView(controller: fixture.controller, notifier: fixture.notifier, openSettings: {}, focusGeneration: UUID(), search: fixture.input, selection: fixture.selection))
                }
                let label = "\(state)-\(dark ? "dark" : "light")"
                let size = try render(view, width: state == "settings" ? 460 : 340, dark: dark, to: home.appendingPathComponent(label + ".png"),
                                      scrollOffset: state == "scrolled" ? 260 : nil)
                heights[label] = size.height
            }
            // Exercise the maintained full popover with an unbounded list too.
            let long = try await makeFixture(state: "long", home: home.appendingPathComponent("fixture-long-\(dark)"))
            let size = try render(AnyView(PopoverView(controller: long.controller, notifier: long.notifier, openSettings: {}, focusGeneration: UUID())), width: 340, dark: dark, to: nil)
            guard size.height <= 560, size.height > 400 else { fatalError("Long list lost its bounded viewport: \(size)") }
            let warningLong = try await makeFixture(state: "long-warning", home: home.appendingPathComponent("fixture-long-warning-\(dark)"))
            let warningSize = try render(AnyView(PopoverView(controller: warningLong.controller, notifier: warningLong.notifier, openSettings: {}, focusGeneration: UUID())), width: 340, dark: dark, to: nil)
            guard warningSize.height <= 560, warningSize.height > 400 else { fatalError("Wrapped notification warning displaced the footer: \(warningSize)") }
            let upgradeLong = try await makeFixture(state: "long-upgrade", home: home.appendingPathComponent("fixture-long-upgrade-\(dark)"))
            let upgradeSize = try render(AnyView(PopoverView(controller: upgradeLong.controller, notifier: upgradeLong.notifier, openSettings: {}, focusGeneration: UUID())), width: 340, dark: dark, to: nil)
            guard upgradeSize.height <= 560, upgradeSize.height > 400 else { fatalError("Wrapped upgrade reason displaced the footer: \(upgradeSize)") }
            let palette = dark ? "dark" : "light"
            guard heights["empty-\(palette)"]! < heights["watching-\(palette)"]!, heights["empty-\(palette)"]! < 300 else { fatalError("Empty popover does not hug content") }
        }
        let pngs = try FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil).filter { $0.pathExtension == "png" }
        guard pngs.count == states.count * 2 else { fatalError("Expected \(states.count * 2) PNGs") }
        print("Validated \(states.count * 2) maintained-view PNGs, both appearances, content-hugging empty state, bounded long lists and pinned list headers.")
    }

    @MainActor private static func render(_ root: AnyView, width: CGFloat, dark: Bool, to destination: URL?, scrollOffset: CGFloat? = nil) throws -> NSSize {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        // An offscreen content capture has no popover compositor behind its clear
        // pixels. Supply the native material only at this rendering boundary.
        let view = NSHostingView(rootView: root.background(.regularMaterial).environment(\.colorScheme, dark ? .dark : .light))
        view.appearance = appearance
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: width, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.backgroundColor = .windowBackgroundColor
        window.contentView = view
        // Rendering does not order the offscreen window onto the display.
        for _ in 0..<8 {
            view.frame.size = view.fittingSize
            view.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.025))
        }
        let size = view.fittingSize
        // Settings has a taller bound to fit its controls and captions.
        guard abs(size.width - width) < 0.5, size.height > 100, size.height <= (width == 460 ? 880 : 560) else { fatalError("Invalid maintained layout \(size), expected width \(width)") }
        view.frame.size = size
        window.setContentSize(size)
        view.layoutSubtreeIfNeeded()
        for scroll in nativeScrolls(view) {
            guard scroll.frame.height > 0, scroll.frame.width <= width + 0.5 else { fatalError("Collapsed or horizontally clipped scroll viewport") }
            if let document = scroll.documentView {
                guard document.frame.width <= scroll.contentView.bounds.width + 0.5 else { fatalError("Horizontally clipped package content") }
            }
        }
        // A scrolled list shows its section header pinned above the rows beneath it.
        if let scrollOffset, let list = nativeScrolls(view).first {
            list.contentView.scroll(to: NSPoint(x: 0, y: scrollOffset))
            list.reflectScrolledClipView(list.contentView)
            view.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            view.layoutSubtreeIfNeeded()
        }
        window.displayIfNeeded()
        view.display()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("Cannot allocate image") }
        appearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: bitmap)
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("Cannot encode PNG") }
        // Verify actual bitmap pixels, not just an allocated PNG or alpha plane.
        var colors: Set<UInt32> = []
        var opaque = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 3) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 3) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.1 {
                    opaque += 1
                    let value = UInt32(color.redComponent * 255) << 16 | UInt32(color.greenComponent * 255) << 8 | UInt32(color.blueComponent * 255)
                    colors.insert(value)
                }
            }
        }
        if let destination { try data.write(to: destination) }
        guard colors.count > 25, opaque > 100 else { fatalError("Blank rendering: \(colors.count) colors, \(opaque) painted pixels, \(destination?.path ?? "long-list")") }
        if let destination {
            try data.write(to: destination)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
            print("\(destination.path) (\(Int(size.width)) × \(Int(size.height)) pt; \(colors.count) colors)")
        }
        window.contentView = nil
        return size
    }
    @MainActor private static func nativeScrolls(_ view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap(nativeScrolls)
    }

    @MainActor private static func makeFixture(state: String, home: URL) async throws -> Fixture {
        let service = SnapshotTransport()
        let notificationFailure = state == "error" || state == "long-warning"
        let notifier = UserNotifier(service: SnapshotNotifications(failAuthorization: notificationFailure))
        if notificationFailure { await notifier.requestAuthorization() }
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var saved = AppState.initial
        saved.lastCheck = Date(timeIntervalSince1970: 1_700_000_000)
        saved.showOtherUpdates = ["other-updates", "tap-watching", "scrolled"].contains(state)
        saved.otherUpdatesCollapsed = false
        if !["empty", "settings", "suggestions", "search-results"].contains(state) {
            saved.watched = ((state.hasPrefix("long") || state == "scrolled") ? (0..<35).map { "synthetic-item-\($0)" } : ["synthetic-a", "synthetic-b", "synthetic-c"]).enumerated().map { index, text in
                let kind: PackageKind = index == 1 ? .cask : .formula
                let version = index == 1 ? "1.0.1,9999999999999999" : (index == 2 ? "1.0.0" : "1.0.1")
                let prior = index == 1 && state == "watching" ? "1.0.1,8888888888888888" : "1.0.0"
                let listing = Listing(name: PackageName(text)!, kind: kind, version: version)
                return WatchEntry(name: listing.name, kind: kind, lastListing: listing,
                    installed: index == 1 ? nil : InstalledVersion(version: "1.0.0", source: .cellar),
                    lastSeenRelease: ReleaseID(Listing(name: listing.name, kind: kind, version: prior)),
                    unseenRelease: index == 1, lastError: state == "error" && index == 2 ? "Couldn't reach Homebrew. Check your connection and try again." : nil)
            }
        }
        if state == "watching" {
            let listing = Listing(name: PackageName("synthetic-d")!, kind: .formula, version: "1.0.1")
            var entry = WatchEntry(name: listing.name, kind: .formula, lastListing: listing, installed: .init(version: "1.0.0", source: .cellar))
            entry.pendingRelease = ReleaseID(listing)
            saved.watched.append(entry)
        }
        if state == "upgrade-result" {
            let listing = Listing(name: PackageName("synthetic-repair")!, kind: .cask, version: "8.7.6,4",
                                  autoUpdates: true, appNames: ["Synthetic.app"])
            var installed = InstalledVersion(version: "8.7.2+3", source: .appBundle)
            installed.caskVersion = listing.version
            saved.watched.insert(WatchEntry(name: listing.name, kind: .cask, lastListing: listing, installed: installed), at: 1)
        }
        if state == "tap-watching" {
            let name = PackageName("synthetic-owner/synthetic-tap/synthetic-tool")!
            let listing = Listing(name: name, kind: .formula, version: "4.5.6")
            saved.watched = [saved.watched[0], WatchEntry(name: name, kind: .formula, lastListing: listing,
                installed: .init(version: "1.0-synthetic", source: .cellar), unseenRelease: true),
                WatchEntry(name: PackageName("synthetic-owner/synthetic-tap/synthetic-app")!, kind: .cask,
                           lastError: "synthetic-owner/synthetic-tap is no longer tapped.")]
        }
        if state == "tap-suggestions" { saved.watched = [] }
        try store.save(saved)
        let prefix = home.appendingPathComponent("synthetic-prefix")
        let keg = prefix.appendingPathComponent("Cellar/synthetic-d/1.0.0")
        try FileManager.default.createDirectory(at: keg, withIntermediateDirectories: true)
        try Data(#"{"source":{"tap":"homebrew/core"}}"#.utf8).write(to: keg.appendingPathComponent("INSTALL_RECEIPT.json"))
        if state == "tap-suggestions" {
            let tap = prefix.appendingPathComponent("Library/Taps/synthetic-owner/homebrew-synthetic-tap")
            for path in [".git", "Formula", "Casks"] { try FileManager.default.createDirectory(at: tap.appendingPathComponent(path), withIntermediateDirectories: true) }
            try Data("[remote \"origin\"]\nurl = https://github.com/synthetic-owner/homebrew-synthetic-tap.git\n".utf8).write(to: tap.appendingPathComponent(".git/config"))
            for path in ["Formula/synthetic-tool.rb", "Casks/synthetic-app.rb"] { try Data("# synthetic discovery".utf8).write(to: tap.appendingPathComponent(path)) }
            let installed = prefix.appendingPathComponent("Cellar/synthetic-tool/1.0-synthetic")
            try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
            try Data(#"{"source":{"tap":"synthetic-owner/synthetic-tap"}}"#.utf8).write(to: installed.appendingPathComponent("INSTALL_RECEIPT.json"))
        }
        let prefixes = HomebrewPrefix.detectAll(candidates: [prefix])
        let reader = SnapshotReader(base: InstalledReader(prefixes: prefixes, applicationDirectories: [], tappedTaps: { TapIndex.scan(prefixes: prefixes).taps }))
        let isUpgrade = ["upgrade-running", "upgrade-result", "long-upgrade"].contains(state)
        if isUpgrade { for entry in saved.watched { if let kind = entry.kind, let installed = entry.installed { reader.set(entry.name, kind: kind, value: installed) } } }
        let snapshotUpgrader = isUpgrade ? SnapshotUpgrader(hold: state != "upgrade-result", terminal: state == "long-upgrade", home: home, reader: reader) : nil
        let controller = WatchController(transport: service, installed: reader, store: store, notifier: notifier, catalogClient: CatalogClient(transport: service, cacheDirectory: home.appendingPathComponent("cache")), taps: { TapIndex.scan(prefixes: prefixes) }, upgrader: snapshotUpgrader)
        if snapshotUpgrader != nil {
            await controller.recoverTerminalHandoffs()
            Task { await controller.upgrade(.all) }
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while (controller.upgradeRun == nil || controller.upgradeRun?.phase == .preparing), ContinuousClock.now < deadline { await Task.yield() }
            if state == "upgrade-result" { while controller.upgradeRun?.phase != .finished, ContinuousClock.now < deadline { await Task.yield() } }
            let expected: UpgradePhase = state == "upgrade-result" ? .finished : state == "long-upgrade" ? .inTerminal : .running
            guard let run = controller.upgradeRun, run.phase == expected else { fatalError("Synthetic upgrade did not reach the expected phase") }
            if state == "upgrade-result" {
                guard let target = run.targets.first, controller.state.watched.first(where: { $0.name == target.id.name })?.installed?.version == target.listing.version else { fatalError("Synthetic installed version was not reconciled") }
            }
        }
        if ["other-updates", "suggestions", "tap-suggestions", "scrolled"].contains(state) { await controller.refreshCatalogIfDue() }
        let input = SearchInput()
        if state == "search-results" { input.text = "synthetic-a synthetic-b synthetic-c"; await input.lookup(controller: controller) }
        if state == "suggestions" || state == "tap-suggestions" { input.text = "synthetic"; await input.lookup(controller: controller) }
        let selection = WatchRowSelection()
        if state == "watching", let name = saved.watched.first?.name { selection.select(name) }
        return Fixture(controller: controller, notifier: notifier, input: input, selection: selection)
    }
}
private final class SnapshotReader: InstalledReading, @unchecked Sendable {
    let base: InstalledReader
    private let lock = NSLock()
    private var values: [PackageID: InstalledVersion] = [:]
    init(base: InstalledReader) { self.base = base }
    func set(_ name: PackageName, kind: PackageKind, value: InstalledVersion) { lock.withLock { values[PackageID(kind: kind, name: name)] = value } }
    func installed(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? { lock.withLock { values[PackageID(kind: kind, name: name)] } ?? base.installed(name, kind: kind, listing: listing) }
    func verifiedDisplay(_ name: PackageName, kind: PackageKind, listing: Listing?) -> VerifiedInstalledDisplay {
        if let value = lock.withLock({ values[PackageID(kind: kind, name: name)] }) { return .installed(value) }
        return base.verifiedDisplay(name, kind: kind, listing: listing)
    }
    func snapshot(listings: [Listing]) -> InstalledSnapshot {
        var result = base.snapshot(listings: listings)
        for listing in listings { if let value = lock.withLock({ values[PackageID(kind: listing.kind, name: listing.name)] }) { result.setInstalled(value, for: listing.name, kind: listing.kind) } }
        return result
    }
}
@MainActor private final class SnapshotUpgrader: BrewUpgrading {
    let hold: Bool
    let terminal: Bool
    let store: UpgradeLogStore
    let reader: SnapshotReader
    init(hold: Bool, terminal: Bool, home: URL, reader: SnapshotReader) { self.hold = hold; self.terminal = terminal; self.reader = reader; store = UpgradeLogStore(directory: home.appendingPathComponent("logs")) }
    func observe(_ id: PackageID) async -> UpgradeInstallationEvidence { .init(observation: reader.installed(id.name, kind: id.kind, listing: nil).map { .verified(version: $0.version) } ?? .absent, caskfile: id.kind == .cask ? store.directory.appendingPathComponent("synthetic.rb") : nil) }
    func beginRun(_ run: UpgradeRun) async throws { run.logURL = try store.reserve() }
    func update(_ run: UpgradeRun) async throws -> UpgradeStepEvidence { evidence() }
    func route(_ run: UpgradeRun) async throws -> UpgradeRoute { terminal ? .terminal(package: run.targets.first?.id, reason: "Synthetic classification requires a long explanation that wraps while the package list remains scrollable") : .silent }
    func upgrade(_ target: UpgradeTarget, in run: UpgradeRun) async throws -> UpgradeStepEvidence {
        if hold { try? await Task.sleep(for: .seconds(30)) }
        reader.set(target.id.name, kind: target.id.kind, value: InstalledVersion(version: target.listing.version, source: target.id.kind == .cask ? .caskroom : .cellar)); return evidence()
    }
    func interrupt(_ run: UpgradeRun) {}
    func finishRun(_ run: UpgradeRun) throws { run.phase = .finished }
    func startInTerminal(_ run: UpgradeRun) async throws { run.phase = .inTerminal; run.terminalState = .pending }
    func terminalProgress(_ run: UpgradeRun) async throws {}
    func finishTerminal(_ run: UpgradeRun) async throws {}
    private func evidence() -> UpgradeStepEvidence { .init(started: true, exitCode: 0, seconds: 0, outputRange: nil, interrupted: false, timedOut: false, diagnostic: nil) }
}
private struct Fixture {
    let controller: WatchController
    let notifier: UserNotifier
    let input: SearchInput
    let selection: WatchRowSelection
}
private actor SnapshotTransport: HTTPTransport {
    func get(_ url: URL, ifNoneMatch: String?) async throws -> HTTPResponse {
        let path = url.path
        if path == "/api/formula.json" { return .init(status: 200, body: Data(#"[{"name":"synthetic-a","versions":{"stable":"1.0.1"}},{"name":"synthetic-c","versions":{"stable":"1.0.0"}},{"name":"synthetic-d","versions":{"stable":"1.0.1"}}]"#.utf8)) }
        if path == "/api/cask.json" { return .init(status: 200, body: Data(#"[{"token":"synthetic-b","version":"1.0.1"}]"#.utf8)) }
        if path.contains("synthetic-b") && path.contains("/cask/") { return .init(status: 200, body: Data(#"{"version":"1.0.1"}"#.utf8)) }
        if ["synthetic-a.json", "synthetic-c.json"].contains(url.lastPathComponent), path.contains("/formula/") { return .init(status: 200, body: Data(#"{"versions":{"stable":"1.0.1"}}"#.utf8)) }
        return .init(status: 404, body: Data())
    }
}
@MainActor private struct SnapshotNotifications: NotificationService {
    func listsInNotificationCenter() async -> Bool { true }
    var failAuthorization = false
    func authorizationStatus() async -> UNAuthorizationStatus { failAuthorization ? .notDetermined : .authorized }
    func requestAuthorization() async throws -> Bool {
        if failAuthorization { throw SnapshotAuthorizationFailure() }
        return true
    }
    func post(_ request: UNNotificationRequest) async throws {}
    func deliveredIdentifiers() async -> Set<String> { [] }
    func removeDelivered(_ identifiers: [String]) {}
}
private struct SnapshotAuthorizationFailure: LocalizedError {
    var errorDescription: String? { "Synthetic authorization was refused. Open System Settings, choose Notifications, select Brew Version, enable notifications, then retry." }
}
@MainActor private struct SnapshotLogin: LoginService {
    var status: SMAppService.Status { .notRegistered }
    func register() throws {}
    func unregister() throws {}
    func openSettings() {}
}
