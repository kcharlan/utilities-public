import Foundation
import Testing
import BrewVersionCore
@testable import Acceptance

struct AcceptanceServiceTests {
    @MainActor @Test func syntheticCatalogUpgradeClearsOtherAndKeepsOutputResult() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-other-upgrade-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let service = SyntheticTransport(), reader = SyntheticUpgradeReader(base: InstalledReader(prefixes: [], applicationDirectories: []))
        let name = PackageName("synthetic-installed")!
        reader.set(name, kind: .formula, version: "1.0-synthetic")
        let upgrader = SyntheticAcceptanceUpgrader(reader: reader, home: home)
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var state = AppState.initial; state.showOtherUpdates = true; state.otherUpdatesCollapsed = false; try store.save(state)
        let controller = WatchController(transport: service, installed: reader, store: store, notifier: AcceptanceQuietNotifier(), catalogClient: CatalogClient(transport: service, cacheDirectory: home.appendingPathComponent("cache")), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.refreshCatalogIfDue()
        #expect(controller.others.map(\.listing.name) == [name])
        await controller.upgrade(.all)
        #expect(controller.others.isEmpty)
        let run = try #require(controller.upgradeRun)
        #expect(UpgradeResultsView(run: run).rows.first?.1 == "Upgraded to 2.0-synthetic")
        let model = UpgradeOutputModel(controller: controller, store: upgrader.store)
        model.select(try #require(run.logURL))
        #expect(model.text.contains("synthetic-installed"))
    }
    @MainActor @Test func syntheticUpgradeAllClearsUpdates() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-upgrade-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let name = PackageName("synthetic-installed")!
        let listing = Listing(name: name, kind: .formula, version: "2.0-synthetic")
        let reader = SyntheticUpgradeReader(base: InstalledReader(prefixes: [], applicationDirectories: []))
        reader.set(name, kind: .formula, version: "1.0-synthetic")
        let upgrader = SyntheticAcceptanceUpgrader(reader: reader, home: home)
        var state = AppState.initial
        state.watched = [WatchEntry(name: name, kind: .formula, lastListing: listing, installed: .init(version: "1.0-synthetic", source: .cellar), unseenRelease: true)]
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json")); try store.save(state)
        let controller = WatchController(transport: SyntheticTransport(), installed: reader, store: store, notifier: AcceptanceQuietNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        #expect(controller.upgradeTargets.count == 1)
        await controller.upgrade(.all)
        #expect(controller.upgradeRun?.phase == .finished)
        #expect(controller.upgradeTargets.isEmpty)
        #expect(controller.state.watched.first?.installed?.version == "2.0-synthetic")
    }
    @MainActor @Test func heldReleaseBecomesListed() async throws {
        let service = SyntheticTransport(), gate = SyntheticBrewGate()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-gate-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let clock = AcceptanceClock()
        let controller = WatchController(transport: service, installed: InstalledReader(prefixes: [], applicationDirectories: []),
            store: WatchStore(fileURL: home.appendingPathComponent("state.json")), notifier: AcceptanceQuietNotifier(), now: { clock.now }, brewGate: gate)
        let name = PackageName("synthetic-formula")!
        await controller.add(name, kind: .formula)
        await gate.setHolding(true); await service.advance()
        clock.now = clock.now.addingTimeInterval(601); await controller.checkNow()
        #expect(controller.state.watched.first?.isAnnounced == true)
        await gate.setHolding(false)
        clock.now = clock.now.addingTimeInterval(601); await controller.checkNow()
        #expect(controller.state.watched.first?.isAnnounced == false)
        #expect(controller.state.watched.first?.isAmber == true)
    }
    @Test func advanceStepsEachPackageIndependently() async throws {
        let service = SyntheticTransport(); let client = HomebrewClient(transport: service)
        let formula = PackageName("synthetic-formula")!, cask = PackageName("synthetic-cask")!
        await service.advance(); await service.advance(); await service.advanceCask()
        #expect(try await client.lookup(formula, kinds: .formula).version == "3.0-synthetic")
        #expect(try await client.lookup(cask, kinds: .cask).version == "2.0-synthetic")
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let catalog = try await CatalogClient(transport: service, cacheDirectory: home).load().catalog
        #expect(catalog.listing(for: cask, kind: .cask)?.version == "2.0-synthetic")
    }
    @MainActor @Test func tapTransportAndInventoryAreSynthetic() async throws {
        let service = SyntheticTransport()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-taps-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let prefix = try SyntheticEnvironment.prepareTapFixtures(home: home)
        let prefixes = HomebrewPrefix.detectAll(candidates: [prefix])
        let index = TapIndex.scan(prefixes: prefixes)
        let name = PackageName("synthetic-owner/synthetic-tap/synthetic-tool")!
        let listing = try await TapClient(transport: service).lookup(index.entry(name, kind: .formula)!)
        #expect(listing.version == "4.5.6")
        let reader = InstalledReader(prefixes: prefixes, applicationDirectories: [], tappedTaps: { TapIndex.scan(prefixes: prefixes).taps })
        #expect(reader.installed(name, kind: .formula, listing: listing)?.version == "1.0-synthetic")
        await service.setTapFailures(true)
        let url = URL(string: "https://raw.githubusercontent.com/synthetic-owner/homebrew-synthetic-tap/HEAD/Formula/synthetic-tool.rb")!
        #expect(try await service.get(url, ifNoneMatch: nil).status == 503)
        let clock = AcceptanceClock()
        let controller = WatchController(transport: service, installed: reader,
            store: WatchStore(fileURL: home.appendingPathComponent("state.json")), notifier: AcceptanceQuietNotifier(), now: { clock.now },
            catalogClient: CatalogClient(transport: service, cacheDirectory: home.appendingPathComponent("cache")), taps: { TapIndex.scan(prefixes: prefixes) })
        await controller.refreshNow()
        #expect(controller.tapCheckFailures == 1)
        #expect(controller.tapUncheckable == 1)
        #expect(controller.suggestions(prefix: "synthetic-tool").first?.installed == true)
        #expect(controller.suggestions(prefix: "synthetic-app").first?.kind == .cask)
        await service.setTapFailures(false)
        clock.now = clock.now.addingTimeInterval(601)
        await controller.refreshNow()
        #expect(controller.tapCheckFailures == 0 && controller.tapUncheckable == 0)
        await controller.add(name, kind: .formula)
        try SyntheticEnvironment.setTapPresent(false, home: home)
        clock.now = clock.now.addingTimeInterval(601)
        await controller.refreshNow()
        #expect(controller.state.watched.first?.lastError == "synthetic-owner/synthetic-tap is no longer tapped.")
        try SyntheticEnvironment.setTapPresent(true, home: home)
        #expect(TapIndex.scan(prefixes: prefixes).entry(name, kind: .formula) != nil)
        try SyntheticEnvironment.setTapPresent(false, home: home)
        _ = try SyntheticEnvironment.prepareTapFixtures(home: home)
        try SyntheticEnvironment.setTapPresent(false, home: home)
        #expect(TapIndex.scan(prefixes: prefixes).entry(name, kind: .formula) == nil)
        try SyntheticEnvironment.setTapPresent(true, home: home)
        #expect(TapIndex.scan(prefixes: prefixes).entry(name, kind: .formula) != nil)
    }
    @Test func baselineAdvanceAndCatalogAreSynthetic() async throws {
        let service = SyntheticTransport()
        let name = PackageName("synthetic-formula")!
        let client = HomebrewClient(transport: service)
        #expect(try await client.lookup(name, kinds: .auto).version == "1.0-synthetic")
        await service.advance()
        #expect(try await client.lookup(name, kinds: .auto).version == "2.0-synthetic")
        let unknown = URL(string: "https://formulae.brew.sh/api/formula/synthetic-missing.json")!
        #expect(try await service.get(unknown, ifNoneMatch: nil).status == 404)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-catalog-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let catalog = try await CatalogClient(transport: service, cacheDirectory: home).load().catalog
        let installed = try #require(catalog.listing(for: PackageName("synthetic-installed")!, kind: .formula))
        #expect(installed.version == "2.0-synthetic")
        #expect(catalog.suggestions(prefix: "synthetic").count == 6)
        let shared = PackageName("synthetic-shared")!
        #expect(try await client.lookup(shared, kinds: .formula).version == "3.0-synthetic")
        #expect(try await client.lookup(shared, kinds: .cask).version == "4.0-synthetic")
        let fallback = try await client.lookup(PackageName("synthetic-fallback")!, kinds: .cask)
        #expect(fallback.autoUpdates)
        #expect(fallback.appNames == ["Synthetic Missing.app"])
    }
}
private struct AcceptanceQuietNotifier: Notifier {}
@MainActor private final class AcceptanceClock { var now = Date() }
