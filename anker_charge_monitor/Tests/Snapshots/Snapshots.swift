import AppKit
import SwiftUI
import ServiceManagement
import PrimeMonitorCore

// Synthetic source-copy entry only. Never starts native event observation,
// provider commands, Keychain, networking, login registration or desktop input.
@main struct Snapshots {
    static let menuStates: [(String, MenuBarTextSize)] = [("live", .default), ("stale", .default), ("error", .default), ("not-set-up", .default), ("live", .pt10), ("done", .default)]
    static let appearances = [false, true]
    static let settingsPositions: [(String, CGFloat, Bool)] = [("top", 0, false), ("alerts", 0.30, false), ("devices", 0.47, false), ("profiles", 0.62, false), ("history", 0.85, false), ("history-warning", 0.85, true), ("bottom", 1, false)]
    static let historyStates = ["ports", "devices", "devices-compact", "month", "gap", "gap-overview", "summary", "split"]
    /// "details": invented faults, over-temperature, identity support 2 beside
    /// a resolved, a no-device and an unresolved port, and a catalog problem.
    /// "switches-off": invented switch states, C2 and the shared USB-A switch off,
    /// with C2 expanded to show its port-switch line.
    /// "expanded-named": an expanded row naming a synthetic device.
    /// "armed": Turn off armed on the expanded C4, with its caption.
    /// "restart-paused": a C1 restart held in its pause; the backend confirmed
    /// off and then stopped replying, under the non-firing scheduler.
    /// "outcome-off": a turn-on of C2 the charger ignored, reported as still off.
    static let panelStates = ["live", "stale", "signed-out", "choose-charger", "error", "session-ended", "details", "switches-off", "expanded-named",
                              "armed", "restart-paused", "outcome-off", "done", "done-expanded", "history-filled", "history-short", "history-earlier", "history-worst"]
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        guard CommandLine.arguments.count == 2 else { fatalError("Expected private temporary output directory") }
        let home = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory).standardizedFileURL
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath()
        // A caller-owned home may sit inside the caller's own private scratch.
        guard home.resolvingSymlinksInPath().pathComponents.starts(with: temporary.pathComponents),
              home.resolvingSymlinksInPath().pathComponents.count > temporary.pathComponents.count,
              (try FileManager.default.attributesOfItem(atPath: home.path(percentEncoded: false))[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { fatalError("Snapshots require a private OS temporary directory") }
        for dark in appearances {
            let palette = dark ? "dark" : "light"
            for (state, size) in menuStates {
                let name = size == .default ? state : "\(state)-\(size.rawValue)pt"
                let fixture = try await Fixture.make(state: state, directory: home.appending(path: "menu-\(name)-\(palette)", directoryHint: .isDirectory))
                let presentation = StatusPresentation.make(status: fixture.monitor.status, snapshot: fixture.monitor.snapshot, isStale: fixture.monitor.isStale, now: fixture.monitor.displayTime, textSize: size, doneCount: fixture.monitor.shownChargeAlertEpisodes.count)
                let button = NSButton(frame: .zero)
                button.isBordered = false
                presentation.apply(to: button); button.sizeToFit()
                // The composed image is the whole button: no title-cell insets.
                guard let image = button.image, button.frame.width == image.size.width, button.title.isEmpty else { fatalError("Status button wider than its image: \(button.frame.width)") }
                let background = NSView(frame: NSRect(x: 0, y: 0, width: max(32, button.frame.width + 12), height: 30))
                button.setFrameOrigin(NSPoint(x: 6, y: (30 - button.frame.height) / 2)); background.addSubview(button)
                try capture(background, size: background.frame.size, dark: dark, to: home.appending(path: "menu-\(name)-\(palette).png", directoryHint: .notDirectory))
                await fixture.monitor.stop()
            }
            for state in panelStates {
                let fixture = try await Fixture.make(state: state, directory: home.appending(path: "panel-\(state)-\(palette)", directoryHint: .isDirectory))
                var history: ChargeHistoryRecorder?
                if state.hasPrefix("history-") {
                    let recorder = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
                    recorder.start(recording: true); await recorder.idle()
                    let now = fixture.monitor.displayTime, old = UUID(), older = UUID(), active = UUID()
                    try await recorder.mutate { store in
                        let first = HistoryReading(at: now.addingTimeInterval(-1000), powerCenti: 600, gapLimit: 500, afterBreak: false)
                        try store.apply([.open(old, "synthetic-charger", .c1, UUID(), nil, 50, first, nil, nil, false),
                                         .append(old, HistoryReading(at: now.addingTimeInterval(-800), powerCenti: 400, gapLimit: 500, afterBreak: false)), .close(old, .unplugged)])
                        _ = try store.createAndAssign(name: "Synthetic Tablet", session: old, at: now)
                        if state == "history-earlier" {
                            try store.apply([.open(older, "synthetic-charger", .c1, UUID(), nil, 50, HistoryReading(at: now.addingTimeInterval(-2000), powerCenti: 300, gapLimit: 500, afterBreak: false), nil, nil, false),
                                             .append(older, HistoryReading(at: now.addingTimeInterval(-1800), powerCenti: 200, gapLimit: 500, afterBreak: false)), .close(older, .unplugged)])
                        }
                        if state != "history-earlier" {
                            let start = HistoryReading(at: now.addingTimeInterval(-400), powerCenti: 1200, gapLimit: 500, afterBreak: false)
                            try store.apply([.open(active, "synthetic-charger", .c1, UUID(), nil, 50, start, nil, nil, false)])
                            if state != "history-short" {
                                // Include all three charging bands in the filled panel.
                                let powers = state == "history-filled" ? [1000, 800, 40, 20] : [1000, 800, 600, 400]
                                for (offset, power) in powers.enumerated() {
                                    try store.apply([.append(active, HistoryReading(at: now.addingTimeInterval(Double(offset - 3) * 100), powerCenti: power, gapLimit: 500, afterBreak: offset == 1))])
                                }
                            }
                            _ = try store.createAndAssign(name: "Synthetic Device", session: active, at: now)
                        }
                    }
                    fixture.detail.toggle(.c1, NamingContext(monitor: fixture.monitor, store: fixture.catalog))
                    history = recorder
                }
                let settings = SettingsWindowController(controller: fixture.monitor, login: LoginItem(service: SnapshotLogin()), activate: {}, present: { _ in })
                let hosting = StatusContent(controller: fixture.monitor, catalog: fixture.catalog, history: history, detail: fixture.detail, settings: settings, focus: PopoverFocus()).makeHostingController()
                let view = hosting.view
                view.layoutSubtreeIfNeeded()
                if let history {
                    let owned = StatusPanelContentController(hosting: hosting)
                    let panel = StatusPanel(); panel.contentViewController = owned
                    for _ in 0..<100 { try await Task.sleep(for: .milliseconds(5)); owned.view.layoutSubtreeIfNeeded() }
                    let screen = StatusScreen(frame: NSRect(x: 0, y: 0, width: 1440, height: 1200), visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 1176))
                    guard let frame = StatusPanelFrame.make(contentSize: owned.desiredContentSize, anchor: nil, screens: [screen], heightLimit: CGFloat(HistoryPolicy.panelHeightLimit)), frame.width == 400, frame.height <= HistoryPolicy.panelHeightLimit else { fatalError("Invalid history viewport") }
                    panel.setFrame(frame, display: false)
                    try capture(owned.view, size: frame.size, dark: dark, to: home.appending(path: "panel-\(state)-\(palette).png"))
                    panel.contentViewController = nil
                    await history.finish(); await fixture.monitor.stop(); continue
                }
                let size = view.fittingSize
                let heightLimit: CGFloat = ["done-expanded", "armed"].contains(state) ? 580 : 560
                guard abs(size.width - 400) < 0.5, size.height > 100, size.height < heightLimit else { fatalError("Unexpected real panel size: \(size)") }
                try capture(view, size: size, dark: dark, to: home.appending(path: "panel-\(state)-\(palette).png", directoryHint: .notDirectory))
                await fixture.monitor.stop()
            }
            let fixture = try await Fixture.make(state: "settings", directory: home.appending(path: "settings-\(palette)", directoryHint: .isDirectory))
            for (position, fraction, warning) in settingsPositions {
                let history = ChargeHistoryRecorder(makeStore: { if warning { throw HistoryStoreError.newerVersion }; return try HistoryStore.memory() })
                history.start(recording: true); await history.idle()
                let hosting = NSHostingController(rootView: SettingsView(monitor: fixture.monitor, login: LoginItem(service: SnapshotLogin()), catalog: fixture.catalog, history: history,
                    expanded: [.port(.c1), .port(.c2), .saved(DeviceKey(vendorID: 0xcafe, productID: 0xbeef))], savedExpanded: true))
                hosting.sizingOptions = []
                try capture(hosting.view, size: NSSize(width: 460, height: 600), dark: dark,
                            to: home.appending(path: "settings-\(position)-\(palette).png", directoryHint: .notDirectory), scrollFraction: fraction)
                await history.finish()
            }
            for state in historyStates {
                let now = fixture.monitor.displayTime, id = UUID(), old = UUID()
                let history = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory(readingCap: 6, clock: { now }) })
                history.start(recording: true); await history.idle()
                let first = HistoryReading(at: now.addingTimeInterval(-70_000), powerCenti: 600, gapLimit: 8_000, afterBreak: false)
                let recent = HistoryReading(at: now.addingTimeInterval(-40_000), powerCenti: 800, gapLimit: 10_000, afterBreak: false)
                try await history.mutate { store in
                    try store.apply([.open(old, "synthetic-charger", .c2, UUID(), nil, 50, first, nil, nil, false),
                                     .append(old, HistoryReading(at: now.addingTimeInterval(-68_000), powerCenti: 800, gapLimit: 8_000, afterBreak: false)),
                                     .append(old, HistoryReading(at: now.addingTimeInterval(-66_000), powerCenti: 1200, gapLimit: 8_000, afterBreak: false)),
                                     .append(old, HistoryReading(at: now.addingTimeInterval(-64_000), powerCenti: 700, gapLimit: 8_000, afterBreak: false)),
                                     .append(old, HistoryReading(at: now.addingTimeInterval(-62_000), powerCenti: 300, gapLimit: 8_000, afterBreak: false)),
                                     .append(old, HistoryReading(at: now.addingTimeInterval(-60_000), powerCenti: 100, gapLimit: 8_000, afterBreak: false)), .close(old, .unplugged),
                                     .open(id, "synthetic-charger", .c1, UUID(), nil, 50, recent, nil, nil, false),
                                     .append(id, HistoryReading(at: now.addingTimeInterval(-32_000), powerCenti: 1200, gapLimit: 10_000, afterBreak: false)),
                                     .append(id, HistoryReading(at: now.addingTimeInterval(-24_000), powerCenti: 500, gapLimit: 10_000, afterBreak: state == "gap" || state == "gap-overview" || state == "split")),
                                     .append(id, HistoryReading(at: now.addingTimeInterval(-16_000), powerCenti: 300, gapLimit: 10_000, afterBreak: false)),
                                     .append(id, HistoryReading(at: now.addingTimeInterval(-8_000), powerCenti: 200, gapLimit: 10_000, afterBreak: false)),
                                     .append(id, HistoryReading(at: now, powerCenti: 100, gapLimit: 10_000, afterBreak: false))])
                    if state == "split" {
                        try store.apply([.identify(id, DeviceKey(vendorID: 0xFFFF, productID: 0xFFFF)), .interrupt(id), .close(id, .unplugged)])
                    }
                    let device = try store.createAndAssign(name: "Synthetic Device", session: id, at: now)
                    if state == "month" {
                        let extra = UUID()
                        let point = HistoryReading(at: now.addingTimeInterval(-40 * 86_400), powerCenti: 600, gapLimit: 8_000, afterBreak: false)
                        try store.apply([.open(extra, "synthetic-charger", .c3, UUID(), nil, 50, point, nil, nil, false), .close(extra, .unplugged)])
                        try store.assign(session: extra, device: device.id, at: now)
                    }
                    if state == "devices" || state == "devices-compact" {
                        let extra = UUID()
                        let reading = HistoryReading(at: now.addingTimeInterval(-50_000), powerCenti: 600, gapLimit: 8_000, afterBreak: false)
                        try store.apply([.open(extra, "synthetic-charger", .c3, UUID(), nil, 50, reading, nil, nil, false), .close(extra, .unplugged)])
                        _ = try store.createAndAssign(name: "Synthetic Long Device Name", session: extra, at: now)
                    }
                }
                let model = HistoryBrowserModel(recorder: history)
                await model.open(.session(id: state == "summary" ? old : id, fallbackPort: nil, focusNewDevice: false), charger: "synthetic-charger", now: now)
                if state == "devices" || state == "devices-compact" { await model.changeFilters(mode: .devices, now: now); await model.select(id) }
                for _ in 0..<1000 {
                    if (model.preview != nil || model.capture?.curveRetained == false) && model.stats != nil { break }
                    try await Task.sleep(for: .milliseconds(1))
                }
                guard model.stats != nil, model.preview != nil || model.capture?.curveRetained == false else { fatalError("History capture did not finish") }
                if state == "split", let expected = model.capture {
                    let authority = HistoryView.SessionAuthority(session: id, charger: "synthetic-charger", context: model.contextRevision, dataset: history.datasetGeneration)
                    model.beginSplit(expected, authority: authority, monitor: fixture.monitor)
                    guard let editor = model.splitEditor else { fatalError("Missing split editor") }
                    let deadline = ContinuousClock.now + .seconds(2)
                    while editor.page == nil, editor.error == nil, model.splitEditor === editor, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(1))
                    }
                    guard editor.page != nil else {
                        fatalError(editor.error ?? model.mutationError ?? "Split page did not load")
                    }
                    editor.choose(now.addingTimeInterval(-24_000))
                    editor.placement = .earlier
                    guard editor.canSubmit else { fatalError("Missing split selection") }
                    let hosting = NSHostingController(rootView: HistorySplitSheet(model: model, editor: editor))
                    try capture(hosting.view, size: hosting.view.fittingSize, dark: dark, to: home.appending(path: "history-split-\(palette).png"))
                    await history.finish()
                    continue
                }
                if state == "gap-overview" { model.clearSelection() }
                if state == "month" { await model.changeFilters(mode: .devices, range: .month(HistoryMonth(containing: now.addingTimeInterval(-40 * 86_400), calendar: .current)), now: now) }
                let hosting = NSHostingController(rootView: HistoryView(monitor: fixture.monitor, recorder: history, model: model))
                hosting.sizingOptions = []
                let size = (state == "devices-compact" || state == "month") ? HistoryWindowController.minimumContentSize : NSSize(width: 880, height: 620)
                try capture(hosting.view, size: size, dark: dark, to: home.appending(path: "history-\(state)-\(palette).png"))
                await history.finish()
            }
            await fixture.monitor.stop()
        }
        let pngs = try FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil).filter { $0.pathExtension == "png" }
        let expected = appearances.count * (menuStates.count + panelStates.count + settingsPositions.count + historyStates.count)
        guard pngs.count == expected else { fatalError("Expected \(expected) PNGs, got \(pngs.count)") }
        print("Validated \(expected) maintained-view PNGs: status, panel, Settings and History (\(historyStates.joined(separator: ", "))) in both appearances.")
    }

    // Port: BV Snapshots.swift render, 579ebb7. Offscreen NSWindow capture,
    // actual pixels/viewport checks; supported URL API replaces legacy copying.
    @MainActor private static func capture(_ view: NSView, size: NSSize, dark: Bool, to destination: URL, scrollFraction: CGFloat = 0) throws {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.appearance = appearance
        window.backgroundColor = .windowBackgroundColor; window.contentView = view
        view.appearance = appearance
        view.wantsLayer = true; view.layer?.backgroundColor = (dark ? NSColor(calibratedWhite: 0.14, alpha: 1) : NSColor(calibratedWhite: 0.97, alpha: 1)).cgColor
        for _ in 0..<8 {
            window.setContentSize(size); view.frame.size = size; view.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.025))
        }
        for scroll in scrolls(view) {
            guard scroll.frame.width <= size.width + 0.5, scroll.frame.height > 0 else { fatalError("Invalid scroll viewport") }
            if let document = scroll.documentView {
                guard document.frame.width <= scroll.contentView.bounds.width + 0.5 else { fatalError("Horizontally clipped content") }
                scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, document.frame.height - scroll.contentView.bounds.height) * scrollFraction)); scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        view.layoutSubtreeIfNeeded(); window.displayIfNeeded(); view.display()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("Cannot allocate image") }
        appearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        var colors: Set<UInt32> = []
        let sampleStep = size.height <= 30 ? 1 : 3
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: sampleStep) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: sampleStep) {
                if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.1 {
                    colors.insert(UInt32(color.redComponent * 255) << 16 | UInt32(color.greenComponent * 255) << 8 | UInt32(color.blueComponent * 255))
                }
            }
        }
        guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("Cannot encode PNG") }
        try data.write(to: destination)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path(percentEncoded: false))
        guard colors.count > 15 else { fatalError("Blank rendering: \(colors.count) colors, \(destination.path(percentEncoded: false))") }
        print("\(destination.path(percentEncoded: false)) (\(Int(size.width)) × \(Int(size.height)) pt; \(colors.count) colors")
        window.contentView = nil
    }
    @MainActor private static func scrolls(_ view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap(scrolls)
    }
}

@MainActor private struct Fixture {
    let monitor: MonitorController
    let catalog: DeviceCatalogStore
    let detail: PortDetailState
    /// Invented detail values; never captured from a charger.
    static func details(for state: String) -> ChargerDetails? {
        switch state {
        case "done", "done-expanded":
            ChargerDetails(faultBits: 0, identitySupport: 6, identities: [
                .c1: .identified(vendorID: 0x0a1b, productID: 0x2c3d, brandClass: 7, modelCode: 3),
                .c2: .nothingAttached, .c3: .nothingAttached, .c4: .nothingAttached,
            ], rawFields: [:], switches: [.c1: true, .c2: true, .c3: true, .c4: true, .usbA: true])
        case "settings":
            ChargerDetails(faultBits: 0, identitySupport: 6, identities: [
                .c1: .identified(vendorID: 0x0a1b, productID: 0x2c3d, brandClass: 7, modelCode: 3),
                .c2: .identifying, .c3: .identifying, .c4: .identified(vendorID: 0x0a1b, productID: 0x2c3d, brandClass: 7, modelCode: 3),
            ], rawFields: [:])
        case "details", "history-worst":
            // Over-temperature, C2 and the shared USB-A bit.
            ChargerDetails(faultBits: 0x25, identitySupport: 2, identities: [
                .c1: .identified(vendorID: 0xfeed, productID: 0xbeef, brandClass: 10, modelCode: 7),
                .c2: .nothingAttached, .c3: .identifying, .c4: .nothingAttached,
            ], rawFields: [:])
        case "expanded-named":
            ChargerDetails(faultBits: 0, identitySupport: 6, identities: [
                .c1: .identified(vendorID: 0x0a1b, productID: 0x2c3d, brandClass: 7, modelCode: 3),
                .c2: .identified(vendorID: 0xfeed, productID: 0xbeef, brandClass: 42, modelCode: nil),
                .c3: .identifying, .c4: .nothingAttached,
            ], rawFields: [:], switches: [.c1: true, .c2: true, .c3: true, .c4: true, .usbA: true])
        case "switches-off":
            // C2 and the shared USB-A switch off; C3 reports no switch, so it makes no claim.
            ChargerDetails(faultBits: 0, identitySupport: 6, identities: [
                .c1: .identified(vendorID: 0x0a1b, productID: 0x2c3d, brandClass: 7, modelCode: 3),
                .c2: .nothingAttached, .c3: .identifying, .c4: .nothingAttached,
            ], rawFields: [:], switches: [.c1: true, .c2: false, .c4: true, .usbA: false])
        case "armed":
            // C4 supplies the fixture's only power to the named lamp.
            ChargerDetails(faultBits: 0, identitySupport: 6, identities: [
                .c1: .nothingAttached, .c2: .nothingAttached, .c3: .identifying,
                .c4: .identified(vendorID: 0x0a1b, productID: 0x2c3d, brandClass: 7, modelCode: 3),
            ], rawFields: [:], switches: [.c1: true, .c2: true, .c3: true, .c4: true, .usbA: true])
        case "restart-paused", "outcome-off":
            // Every switch on, except C2 for the ignored turn-on.
            ChargerDetails(faultBits: 0, identitySupport: 6, identities: [
                .c1: .identified(vendorID: 0x0a1b, productID: 0x2c3d, brandClass: 7, modelCode: 3),
                .c2: .nothingAttached, .c3: .identifying, .c4: .nothingAttached,
            ], rawFields: [:], switches: [.c1: true, .c2: state != "outcome-off", .c3: true, .c4: true, .usbA: true])
        default: nil
        }
    }
    static let syntheticCatalog = Data(#"{"brands": {"10": "Synthetic Brand Ten", "7": "Synthetic Brand"}, "devices": {"0A1B:2C3D": "Synthetic Desk Lamp"}, "schema": 1, "source": "synthetic snapshot catalog", "vendors": {}}"#.utf8)
    static func make(state: String, directory: URL) async throws -> Self {
        let empty = state == "signed-out" || state == "not-set-up"
        let store = StateStore(fileURL: directory.appending(path: "state.json", directoryHint: .notDirectory))
        let charger = ChargerInfo(serial: "synthetic-charger", model: "A2345", alias: "Desk charger", name: "Anker Prime")
        if !empty { try store.save(.init(charger: state == "choose-charger" ? nil : charger, closedInterval: .default, credentials: OnePasswordConfiguration(item: "Anker", vault: nil, country: "US").selection)) }
        let scheduler = SnapshotScheduler(), date = scheduler.date
        // The paused restart's backend reports the commanded switch once, then
        // stops replying; the outcome's backend ignores commands.
        let backend = SnapshotBackend(charger: charger, receivedAt: state == "stale" ? date.addingTimeInterval(-180) : date, details: details(for: state),
                                      followsCommandOnce: state == "restart-paused", doneFixture: state == "done" || state == "done-expanded")
        let events = SnapshotEvents()
        let monitor = MonitorController(backend: backend, secrets: MemorySessionStore(), state: store, events: SystemEvents(sources: [events]), now: { scheduler.date }, scheduler: scheduler, makeProvider: { _ in SnapshotProvider() })
        monitor.start()
        await events.handler?(.network(true))
        for _ in 0..<1000 {
            if empty && monitor.status == .notConfigured { break }
            if state == "choose-charger" && !monitor.chargers.isEmpty { break }
            if monitor.snapshot != nil { break }
            await Task.yield()
        }
        if !empty && state != "choose-charger" { guard monitor.snapshot != nil else { fatalError("Synthetic snapshot not delivered") } }
        if state == "error" { await events.handler?(.network(false)) }
        if state == "session-ended" { backend.output.yield(.status(.sessionEnded)); for _ in 0..<100 { await Task.yield() } }
        // An explicit private temporary catalog; never the owner's runtime file.
        let catalogFile = directory.appending(path: "devices.json", directoryHint: .notDirectory)
        let catalog = DeviceCatalogStore(fileURL: catalogFile, seedURL: nil, scheduler: scheduler)
        if details(for: state) != nil { try PrivateFile.replace(catalogFile, with: syntheticCatalog, temporaryPrefix: ".snapshot-") }
        catalog.load()
        if state == "details" || state == "history-worst" {
            // An invalid edit: the last good names stay and the panel reports the entry.
            try PrivateFile.replace(catalogFile, with: Data(#"{"brands": {}, "devices": {"0a1b:2c3d": ""}, "schema": 1, "vendors": {}}"#.utf8), temporaryPrefix: ".snapshot-")
            catalog.load()
            guard catalog.problem != nil, !catalog.catalog.brands.isEmpty else { fatalError("Synthetic catalog problem not reported") }
        }
        if state == "settings" {
            var settings = monitor.chargeAlertSettings
            settings.devices[DeviceKey(vendorID: 0x0a1b, productID: 0x2c3d)] = .custom(42)
            settings.devices[DeviceKey(vendorID: 0xdead, productID: 0xbeef)] = .off
            settings.devices[DeviceKey(vendorID: 0xcafe, productID: 0xbeef)] = .custom(75)
            guard monitor.setChargeAlertSettings(settings) == .saved,
                  monitor.setChargeAlertRule(.off, for: .c2) == .saved,
                  monitor.setChargeAlertRule(.custom(65), for: .c3) == .saved else { fatalError("Settings rules not saved") }
            let identified = ChargerDetails(faultBits: 0, identitySupport: 6, identities: [
                .c1: .identified(vendorID: 0x0a1b, productID: 0x2c3d, brandClass: 7, modelCode: 3),
                .c2: .identified(vendorID: 0xfeed, productID: 0x0001, brandClass: nil, modelCode: nil),
                .c3: .identifying, .c4: .identified(vendorID: 0x0a1b, productID: 0x2c3d, brandClass: 7, modelCode: 3),
            ], rawFields: [:])
            await backend.setDetails(identified)
            monitor.refreshNow()
            for _ in 0..<1000 where monitor.chargeAlertDevice(for: .c2) == nil { await Task.yield() }
            guard monitor.chargeAlertDevice(for: .c2) == DeviceKey(vendorID: 0xfeed, productID: 0x0001),
                  monitor.chargeAlertResolution(for: .c2).source == .plugIn,
                  monitor.chargeAlertResolution(for: .c2).mode == .off else { fatalError("Settings identified plug-in Off rule missing") }
        }
        let detail = PortDetailState()
        if state == "expanded-named" {
            detail.toggle(.c1, NamingContext(monitor: monitor, store: catalog))
            guard detail.expanded == .c1 else { fatalError("Synthetic row not expanded") }
        }
        if state == "switches-off" {
            detail.toggle(.c2, NamingContext(monitor: monitor, store: catalog))
            guard detail.expanded == .c2 else { fatalError("Synthetic row not expanded") }
        }
        let naming = NamingContext(monitor: monitor, store: catalog)
        detail.now = { scheduler.date }
        switch state {
        case "done", "done-expanded":
            for _ in 0..<4 {
                scheduler.date = scheduler.date.addingTimeInterval(30)
                await backend.setReceivedAt(scheduler.date); monitor.refreshNow()
                for _ in 0..<1000 where monitor.snapshot?.receivedAt != scheduler.date { await Task.yield() }
            }
            guard Set(monitor.chargeAlertEpisodes.map(\.port)) == Set([.c1, .a1]) else { fatalError("Synthetic done episodes missing") }
            if state == "done-expanded" { detail.toggle(.c1, naming) }
        case "armed":
            detail.toggle(.c4, naming)
            guard monitor.portControlBlock == nil, !detail.press(.turnOff, target: .c4, in: monitor.portControlGenerations, available: true),
                  detail.armedAction(in: monitor.portControlGenerations, available: true) != nil else { fatalError("Synthetic action not armed") }
        case "restart-paused":
            guard monitor.restartPort(.c1) else { fatalError("Synthetic restart refused") }
            for _ in 0..<10000 where monitor.portOperation?.pauseEnd == nil { await Task.yield() }
            guard monitor.portOperation?.pauseSecondsRemaining(at: scheduler.date) == Int(PortControlPolicy.restartPause) else { fatalError("Synthetic restart not paused") }
            detail.toggle(.c1, naming)
        case "outcome-off":
            guard monitor.turnPort(.c2, on: true) else { fatalError("Synthetic turn-on refused") }
            for _ in 0..<10000 where monitor.portOperation?.latestFreshReport != false { await Task.yield() }
            guard monitor.portOperation?.latestFreshReport == false else { fatalError("Synthetic off report not delivered") }
            // Past the confirmation deadline, the next reply still reports C2 off.
            scheduler.date = scheduler.date.addingTimeInterval(PortControlPolicy.confirmationDeadline)
            await backend.setReceivedAt(scheduler.date)
            monitor.refreshNow()
            for _ in 0..<10000 where monitor.portOutcome == nil { await Task.yield() }
            guard monitor.portOutcome?.kind == .stillOff else { fatalError("Synthetic outcome not reported") }
            detail.toggle(.c2, naming)
        default: break
        }
        return .init(monitor: monitor, catalog: catalog, detail: detail)
    }
}
private struct SnapshotProvider: CredentialProvider {
    func retrieve() async throws -> AnkerCredentials { .init(email: "synthetic@example.invalid", password: "synthetic-password", country: "US") }
}
@MainActor private final class SnapshotEvents: SystemEventSource {
    var handler: (@MainActor @Sendable (SystemEvent) async -> Void)?
    func start(_ handler: @escaping @MainActor @Sendable (SystemEvent) async -> Void) { self.handler = handler }
    func stop() { handler = nil }
}
@MainActor private final class SnapshotScheduler: PollScheduler {
    var date = Date()
    private final class Token: Cancellable { func cancel() {} }
    func schedule(after: TimeInterval, _ fire: @escaping @MainActor () -> Void) -> any Cancellable { Token() }
}
@MainActor private struct SnapshotLogin: LoginService {
    var status: SMAppService.Status { .requiresApproval }
    func register() throws { fatalError("Snapshot cannot register login item") }
    func unregister() throws { fatalError("Snapshot cannot unregister login item") }
    func openSettings() { fatalError("Snapshot cannot open System Settings") }
}
private actor SnapshotBackend: ChargerBackend {
    final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var channels: [UUID: AsyncThrowingStream<BackendEvent, Error>.Continuation] = [:]
        func subscribe() -> AsyncThrowingStream<BackendEvent, Error> {
            let id = UUID(), (stream, continuation) = AsyncThrowingStream<BackendEvent, Error>.makeStream()
            lock.withLock { channels[id] = continuation }
            continuation.onTermination = { [weak self] _ in self?.remove(id) }
            return stream
        }
        private func remove(_ id: UUID) { _ = lock.withLock { channels.removeValue(forKey: id) } }
        func yield(_ event: BackendEvent) { for channel in lock.withLock({ Array(channels.values) }) { channel.yield(event) } }
    }
    nonisolated let output = Output()
    let charger: ChargerInfo
    private var receivedAt: Date
    private var details: ChargerDetails?
    /// Applies the first switch command to the reported switches, answers one
    /// more request, then stops replying.
    private let followsCommandOnce: Bool
    private let doneFixture: Bool
    private var repliesLeft: Int?
    init(charger: ChargerInfo, receivedAt: Date, details: ChargerDetails?, followsCommandOnce: Bool = false, doneFixture: Bool = false) {
        self.charger = charger; self.receivedAt = receivedAt; self.details = details; self.followsCommandOnce = followsCommandOnce; self.doneFixture = doneFixture
    }
    func setReceivedAt(_ date: Date) { receivedAt = date }
    func setDetails(_ value: ChargerDetails) { details = value }
    nonisolated var events: AsyncThrowingStream<BackendEvent, Error> { output.subscribe() }
    func subscribeToEvents() async -> AsyncThrowingStream<BackendEvent, Error> { output.subscribe() }
    func signIn(_ credentials: AnkerCredentials) async throws -> AccountSession { .init(authToken: "synthetic-token", userID: "synthetic-user", expiresAt: .distantFuture, nickname: "") }
    func restore(_ session: AccountSession, credentials: AnkerCredentials) async {}
    func listChargers() async throws -> [ChargerInfo] { [charger] }
    func connect(to charger: ChargerInfo) async throws {}
    func requestSnapshot() async throws {
        if let left = repliesLeft {
            guard left > 0 else { return }
            repliesLeft = left - 1
        }
        let readings = PortID.allCases.map { port in
            PortReading(port: port, active: port == .c4 || (doneFixture && port == .a1), voltageMilli: port == .c4 ? 20000 : 0,
                        currentMilli: port == .c4 ? 1490 : (port.rawValue.hasPrefix("c") ? 20 : 0), powerCenti: port == .c4 ? 4321 : 0)
        }
        replies += 1
        output.yield(.snapshot(.init(receivedAt: receivedAt, readings: readings, details: details),
                               ReceiveMark(connection: ConnectionEpoch(1), sequence: replies)))
    }
    private var replies: UInt64 = 0
    /// Recorded only; the snapshot renderer never sends a command to a charger.
    private(set) var switchCommands: [(target: PortSwitch, on: Bool)] = []
    func setPortSwitch(_ target: PortSwitch, on: Bool) async throws -> PortCommandReceipt {
        switchCommands.append((target, on))
        if followsCommandOnce, repliesLeft == nil, let current = details {
            var switches = current.switches; switches[target] = on
            details = ChargerDetails(faultBits: current.faultBits, identitySupport: current.identitySupport,
                                     identities: current.identities, rawFields: current.rawFields, switches: switches)
            repliesLeft = 1
        }
        return PortCommandReceipt(fence: ReceiveMark(connection: ConnectionEpoch(1), sequence: replies))
    }
    func commandFence() async throws -> PortCommandReceipt {
        PortCommandReceipt(fence: ReceiveMark(connection: ConnectionEpoch(1), sequence: replies))
    }
    func abortCommands() async {}
    func disconnect() async {}
}
