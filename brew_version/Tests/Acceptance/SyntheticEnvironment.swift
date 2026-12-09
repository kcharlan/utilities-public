import Foundation
import BrewVersionCore
import UserNotifications

@MainActor final class SyntheticNotificationService: NotificationService {
    var failNext = false
    func authorizationStatus() async -> UNAuthorizationStatus { .authorized }
    func requestAuthorization() async throws -> Bool { true }
    func deliveredIdentifiers() async -> Set<String> { [] }
    func listsInNotificationCenter() async -> Bool { true }
    func removeDelivered(_ identifiers: [String]) {}
    func post(_ request: UNNotificationRequest) async throws {
        if failNext { failNext = false; throw SyntheticPostingError() }
    }
}
private struct SyntheticPostingError: LocalizedError {
    var errorDescription: String? { "Synthetic posting failure for acceptance" }
}

final class SyntheticUpgradeReader: InstalledReading, @unchecked Sendable {
    let base: InstalledReader
    private let lock = NSLock()
    private var versions: [PackageID: InstalledVersion] = [:]
    init(base: InstalledReader) { self.base = base }
    func set(_ name: PackageName, kind: PackageKind, version: String) {
        lock.withLock { versions[PackageID(kind: kind, name: name)] = InstalledVersion(version: version, source: kind == .cask ? .caskroom : .cellar) }
    }
    func installed(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? {
        lock.withLock { versions[PackageID(kind: kind, name: name)] } ?? base.installed(name, kind: kind, listing: listing)
    }
    func verifiedDisplay(_ name: PackageName, kind: PackageKind, listing: Listing?) -> VerifiedInstalledDisplay {
        if let value = lock.withLock({ versions[PackageID(kind: kind, name: name)] }) { return .installed(value) }
        return base.verifiedDisplay(name, kind: kind, listing: listing)
    }
    func snapshot(listings: [Listing]) -> InstalledSnapshot {
        var result = base.snapshot(listings: listings)
        for listing in listings {
            if let value = lock.withLock({ versions[PackageID(kind: listing.kind, name: listing.name)] }) { result.setInstalled(value, for: listing.name, kind: listing.kind) }
        }
        return result
    }
}

@MainActor final class SyntheticAcceptanceUpgrader: BrewUpgrading {
    enum Next { case success, failure, password, terminal }
    let reader: SyntheticUpgradeReader
    let store: UpgradeLogStore
    var next: Next = .success
    private var stopped = false
    init(reader: SyntheticUpgradeReader, home: URL) { self.reader = reader; store = UpgradeLogStore(home: home) }
    func observe(_ id: PackageID) async -> UpgradeInstallationEvidence {
        let value = reader.installed(id.name, kind: id.kind, listing: nil)
        return .init(observation: value.map { .verified(version: $0.version) } ?? .absent, caskfile: id.kind == .cask ? store.directory.appendingPathComponent("synthetic-cask.rb") : nil)
    }
    func beginRun(_ run: UpgradeRun) async throws { stopped = false; run.logURL = try store.reserve(); _ = try store.append(Data("Synthetic upgrade output\n".utf8), to: run.logURL!) }
    func update(_ run: UpgradeRun) async throws -> UpgradeStepEvidence { evidence() }
    func route(_ run: UpgradeRun) async throws -> UpgradeRoute { next == .terminal ? .terminal(package: run.targets.first?.id, reason: "Synthetic password prompt") : .silent }
    func upgrade(_ target: UpgradeTarget, in run: UpgradeRun) async throws -> UpgradeStepEvidence {
        let mode = next; next = .success
        if stopped { return evidence(code: 130, interrupted: true) }
        if mode == .failure { return evidence(code: 1, diagnostic: "Synthetic failure") }
        if mode == .password { return evidence(code: 1, diagnostic: "Synthetic password refusal", password: true) }
        reader.set(target.id.name, kind: target.id.kind, version: target.listing.version)
        if let url = run.logURL { _ = try store.append(Data("Upgraded \(target.id.name.rawValue) (synthetic)\n".utf8), to: url) }
        return evidence()
    }
    func interrupt(_ run: UpgradeRun) { stopped = true }
    func finishRun(_ run: UpgradeRun) throws { run.phase = .finished }
    func startInTerminal(_ run: UpgradeRun) async throws { next = .success; run.phase = .inTerminal; run.terminalState = .pending }
    func terminalProgress(_ run: UpgradeRun) async throws {
        if run.terminalState == .pending { run.terminalState = .busy; return }
        for target in run.targets where target.isAdmitted { run.steps[target.id] = try await upgrade(target, in: run) }
        run.terminalState = .completed
    }
    func finishTerminal(_ run: UpgradeRun) async throws { run.phase = .finished }
    private func evidence(code: Int32 = 0, interrupted: Bool = false, diagnostic: String? = nil, password: Bool = false) -> UpgradeStepEvidence {
        .init(started: true, exitCode: code, seconds: 0, outputRange: nil, interrupted: interrupted, timedOut: false, diagnostic: diagnostic, noSudoRefusal: password)
    }
}

actor SyntheticBrewGate: BrewConfirming {
    private var holding = false
    func setHolding(_ value: Bool) { holding = value }
    func confirm(_ candidates: [Listing]) async -> BrewConfirmation {
        BrewConfirmation(listings: holding ? [:] : Dictionary(uniqueKeysWithValues: candidates.map { ($0.name, $0) }))
    }
}

@MainActor enum SyntheticEnvironment {
    static var now = Date()
    static func advanceRefreshClock() { now = now.addingTimeInterval(601) }
    static func setTapPresent(_ present: Bool, home: URL) throws {
        let tap = home.appendingPathComponent("synthetic-prefix/Library/Taps/synthetic-owner/homebrew-synthetic-tap")
        let parked = home.appendingPathComponent("synthetic-parked-tap")
        let source = present ? parked : tap
        let destination = present ? tap : parked
        if FileManager.default.fileExists(atPath: source.path) {
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: source) }
            else { try FileManager.default.moveItem(at: source, to: destination) }
        }
    }
    static func setTapPresent(_ present: Bool) {
        guard let path = Bundle.main.object(forInfoDictionaryKey: "SyntheticAcceptanceHome") as? String else { fatalError("Explicit acceptance home missing") }
        do { try setTapPresent(present, home: URL(fileURLWithPath: path)) }
        catch { fatalError("Cannot change synthetic tap: \(error)") }
    }
    static func prepareTapFixtures(home: URL) throws -> URL {
        let prefix = home.appendingPathComponent("synthetic-prefix")
        let active = prefix.appendingPathComponent("Library/Taps/synthetic-owner/homebrew-synthetic-tap")
        let parked = home.appendingPathComponent("synthetic-parked-tap")
        let tap = FileManager.default.fileExists(atPath: parked.path) && !FileManager.default.fileExists(atPath: active.path) ? parked : active
        for path in [".git", "Formula", "Casks"] {
            try FileManager.default.createDirectory(at: tap.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data("[remote \"origin\"]\nurl = https://github.com/synthetic-owner/homebrew-synthetic-tap.git\n".utf8).write(to: tap.appendingPathComponent(".git/config"))
        for (name, kind) in [("synthetic-tool", "Formula"), ("synthetic-shared", "Formula"), ("synthetic-app", "Casks")] {
            try Data("# Synthetic discovery only\n".utf8).write(to: tap.appendingPathComponent("\(kind)/\(name).rb"))
            let receipt = kind == "Formula" ? "Cellar/\(name)/1.0-synthetic" : "Caskroom/\(name)/.metadata"
            let directory = prefix.appendingPathComponent(receipt)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if kind == "Casks" { try FileManager.default.createDirectory(at: prefix.appendingPathComponent("Caskroom/\(name)/1.0-synthetic"), withIntermediateDirectories: true) }
            try Data(#"{"source":{"tap":"synthetic-owner/synthetic-tap"}}"#.utf8).write(to: directory.appendingPathComponent("INSTALL_RECEIPT.json"))
        }
        return prefix
    }
    static func makeController(service: SyntheticTransport, notifier: UserNotifier, gate: SyntheticBrewGate = SyntheticBrewGate(), configure: ((SyntheticAcceptanceUpgrader) -> Void)? = nil) -> WatchController {
        guard let path = Bundle.main.object(forInfoDictionaryKey: "SyntheticAcceptanceHome") as? String,
              path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { fatalError("Explicit acceptance home missing") }
        let home = URL(fileURLWithPath: path)
        let prefix = home.appendingPathComponent("synthetic-prefix")
        let keg = prefix.appendingPathComponent("Cellar/synthetic-installed/1.0-synthetic")
        let fallback = prefix.appendingPathComponent("Caskroom/synthetic-fallback/1.0-synthetic")
        do {
            _ = try prepareTapFixtures(home: home)
            try FileManager.default.createDirectory(at: keg, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
            try Data("{\"source\":{\"tap\":\"homebrew/core\"}}".utf8).write(to: keg.appendingPathComponent("INSTALL_RECEIPT.json"))
        } catch { fatalError("Cannot create synthetic inventory: \(error)") }
        let reader = SyntheticUpgradeReader(base: InstalledReader(prefixes: HomebrewPrefix.detectAll(candidates: [prefix]), applicationDirectories: [], tappedTaps: { TapIndex.scan(prefixes: HomebrewPrefix.detectAll(candidates: [prefix])).taps }))
        let upgrader = SyntheticAcceptanceUpgrader(reader: reader, home: home); configure?(upgrader)
        return WatchController(transport: service,
            installed: reader,
            store: WatchStore(fileURL: home.appendingPathComponent("state/state.json")), notifier: notifier, now: { now },
            catalogClient: CatalogClient(transport: service, cacheDirectory: home.appendingPathComponent("catalog")),
            taps: { TapIndex.scan(prefixes: HomebrewPrefix.detectAll(candidates: [prefix])) }, brewGate: gate, upgrader: upgrader)
    }
}
