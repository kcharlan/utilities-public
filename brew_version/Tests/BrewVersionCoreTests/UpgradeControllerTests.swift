import Foundation
import Testing
@testable import BrewVersionCore

@MainActor struct UpgradeControllerTests {
    // Each case launches its own Swift Testing helper and PTY. Avoid a burst of
    // simultaneous helper launches alongside the process-monitoring suite.
    @Test(.serialized, arguments: ["repair", "caught-up", "changed", "missing", "unchanged"])
    func reinstallRequiresCurrentReceiptAndOlderApp(_ scenario: String) async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-repair-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let cask = try TerminalCaskFixture(root: root, current: false, managed: "2")
        let listing = cask.target.listing, id = cask.target.id
        let prefix = HomebrewPrefix(root: root), apps = root.appendingPathComponent("Applications")
        let reader = InstalledReader(prefixes: [prefix], applicationDirectories: [apps])
        let local = try #require(reader.installed(id.name, kind: .cask, listing: listing))
        #expect(local.needsReinstall(for: listing))
        var state = AppState.initial
        state.watched = [baseline(listing, installed: local)]
        try fixture.store.save(state)
        let script = root.appendingPathComponent("synthetic-brew")
        let current = root.appendingPathComponent("current")
        let plist = apps.appendingPathComponent("Synthetic.app/Contents/Info.plist")
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "example.synthetic", "CFBundleShortVersionString": "2"],
                                            format: .xml, options: 0).write(to: current)
        let fresh = scenario == "changed" ? "3" : "2"
        try Data("""
        #!/bin/sh
        set -e
        cd "$HOME"
        case "$1" in
          update) ;;
          info) echo '{"casks":[{"token":"synthetic-app","full_token":"synthetic-app","tap":"homebrew/cask","version":"\(fresh)","auto_updates":true,"artifacts":[{"app":["Synthetic.app"]}]}]}' ;;
          reinstall)
            echo "$*" >> calls
            if [ "\(scenario)" = repair ]; then cp current Applications/Synthetic.app/Contents/Info.plist; fi ;;
          *) exit 1 ;;
        esac
        """.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let upgrader = LiveBrewUpgrader(executable: script, prefix: prefix, logStore: UpgradeLogStore(home: root),
            applications: apps, environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"),
            terminalOpener: { command in
                if scenario == "caught-up" { try Data(contentsOf: current).write(to: plist) }
                if scenario == "missing" { try FileManager.default.removeItem(at: plist) }
                let store = TerminalHandoffStore(logStore: UpgradeLogStore(home: root), name: command.deletingLastPathComponent().lastPathComponent)
                try await runSyntheticCaskHelper(store: store, root: root, expectRefusal: scenario == "missing")
            }) { reader.upgradeObservation($0.name, kind: $0.kind, prefix: prefix) }
        let controller = WatchController(transport: StubTransport([:]), installed: reader, store: fixture.store,
                                         notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        #expect(controller.upgradeTargets.isEmpty)
        #expect(controller.reinstallTargets == [listing])
        await controller.upgrade(.all)
        await controller.upgrade(.package(id))
        #expect(controller.upgradeRun == nil)
        await controller.upgrade(.reinstall(id))
        let run = try #require(controller.upgradeRun)
        let calls = try? String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8)
        #expect(calls == (["repair", "unchanged"].contains(scenario) ? "reinstall --cask synthetic-app\n" : nil))
        #expect(controller.retryScope == nil)
        switch scenario {
        case "repair":
            #expect(run.outcomes[id] == .upgraded(to: "2"))
            #expect(controller.reinstallTargets.isEmpty)
        case "caught-up": #expect(run.outcomes[id] == .alreadyCurrent)
        case "unchanged": #expect(run.outcomes[id] == .completedUnverified)
        default: #expect(run.problem != nil)
        }
    }

    @Test func selectsOnlyInstalledAmberWatchesInKindAndNameOrder() throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let installed = InstalledVersion(version: "1", source: .cellar)
        func entry(_ name: String, _ kind: PackageKind = .formula) -> WatchEntry {
            let listing = Listing(name: PackageName(name)!, kind: kind, version: "2")
            return baseline(listing, installed: installed)
        }
        var skipped = entry("synthetic-skipped"); skipped.skippedRelease = skipped.lastListing.map(ReleaseID.init)
        var announced = entry("synthetic-announced"); announced.pendingRelease = announced.lastListing.map(ReleaseID.init)
        var uninstalled = entry("synthetic-uninstalled"); uninstalled.installed = nil; uninstalled.unseenRelease = true
        var current = entry("synthetic-current"); current.installed = InstalledVersion(version: "2", source: .cellar)
        var state = AppState.initial
        state.watched = [entry("synthetic-z", .cask), skipped, entry("synthetic-b"), announced, uninstalled, current, entry("synthetic-a")]
        try fixture.store.save(state)
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier())
        #expect(controller.upgradeTargets.map { $0.name.rawValue } == ["synthetic-a", "synthetic-b", "synthetic-z"])
    }
}

@MainActor private final class SyntheticUpgrader: BrewUpgrading {
    var version = "1"
    var commands: [PackageID] = []
    var updateFails = false
    var useTerminal = false
    var holdUpdate = false
    var updateContinuation: CheckedContinuation<Void, Never>?
    var holdRecovery = false
    var recoveryContinuation: CheckedContinuation<Void, Never>?
    var observations: [PackageID: UpgradeInstallationEvidence] = [:]
    var postObservation: UpgradeInstallationEvidence?
    var unverifiedAfter = false
    var failRunAfterFirst = false
    var failCommand = false
    var recoveries: [TerminalRecovery] = []
    var cleanedRecoveries: [String] = []
    var cleanupFailsOnce = false
    var cleanupAttempts = 0
    var holdTerminalClaim = false
    var terminalEarly = false
    var holdStep = false
    var stepContinuation: CheckedContinuation<Void, Never>?
    var interrupted = false
    var terminalClaimContinuation: CheckedContinuation<Void, Never>?
    var progressCount = 0
    var holdRecoveryClaim = false
    var recoveryClaimContinuation: CheckedContinuation<Void, Never>?
    var recoveryProgressCount = 0
    var recoveryProgressFailsOnce = false
    var terminalTargets: [PackageID] = []
    var routeCalls = 0
    var terminalFinishes = 0
    var holdFirstPostObservation = false
    var postObservationContinuation: CheckedContinuation<Void, Never>?
    func observe(_ id: PackageID) async -> UpgradeInstallationEvidence {
        if holdFirstPostObservation && commands.count == 1 {
            holdFirstPostObservation = false
            await withCheckedContinuation { postObservationContinuation = $0 }
        }
        if unverifiedAfter && !commands.isEmpty { return .init(observation: .identityUnverified) }
        if !commands.isEmpty, let postObservation { return postObservation }
        return observations[id] ?? .init(observation: .verified(version: version))
    }
    func beginRun(_ run: UpgradeRun) async throws {}
    func update(_ run: UpgradeRun) async throws -> UpgradeStepEvidence {
        if holdUpdate { await withCheckedContinuation { updateContinuation = $0 } }
        if updateFails { return .init(started: true, exitCode: 1, seconds: 1, outputRange: nil, interrupted: false, timedOut: false, diagnostic: "Error: synthetic failure") }
        return evidence()
    }
    func route(_ run: UpgradeRun) async throws -> UpgradeRoute { routeCalls += 1; return useTerminal ? .terminal(package: nil, reason: nil) : .silent }
    func upgrade(_ target: UpgradeTarget, in run: UpgradeRun) async throws -> UpgradeStepEvidence {
        commands.append(target.id); version = "2"
        if holdStep { await withCheckedContinuation { stepContinuation = $0 } }
        if failRunAfterFirst { run.problem = "Synthetic log failure" }
        if interrupted { return .init(started: true, exitCode: 130, seconds: 1, outputRange: nil, interrupted: true, timedOut: false, diagnostic: nil) }
        if failCommand { return .init(started: true, exitCode: 1, seconds: 1, outputRange: nil, interrupted: false, timedOut: false, diagnostic: "Error: synthetic failure") }
        return evidence()
    }
    func interrupt(_ run: UpgradeRun) { interrupted = true }
    func finishRun(_ run: UpgradeRun) throws { run.phase = .finished }
    func startInTerminal(_ run: UpgradeRun) async throws {
        run.phase = .inTerminal; run.terminalState = holdTerminalClaim ? .pending : .completed
        terminalTargets = run.targets.filter(\.isAdmitted).map(\.id)
        for target in run.targets where target.isAdmitted {
            run.steps[target.id] = terminalEarly ? .init(started: true, exitCode: nil, seconds: nil, outputRange: nil, interrupted: false, timedOut: false, diagnostic: nil) : evidence()
        }
        version = "2"
    }
    func terminalProgress(_ run: UpgradeRun) async throws {
        progressCount += 1
        if holdTerminalClaim && progressCount == 1 {
            await withCheckedContinuation { terminalClaimContinuation = $0 }
            run.terminalState = .busy
        } else { run.terminalState = .completed }
    }
    func finishTerminal(_ run: UpgradeRun) async throws { terminalFinishes += 1; run.phase = .finished }
    func recoverTerminalHandoffs() async throws -> [TerminalRecovery] {
        if holdRecovery { await withCheckedContinuation { recoveryContinuation = $0 } }
        return recoveries
    }
    func terminalRecoveryProgress(_ recovery: TerminalRecovery) async throws -> TerminalRecovery {
        recoveryProgressCount += 1
        if recoveryProgressFailsOnce && recoveryProgressCount == 1 { throw BrewCommandPolicyError("Synthetic recovery read failure") }
        if holdRecoveryClaim && recoveryProgressCount == 1 {
            await withCheckedContinuation { recoveryClaimContinuation = $0 }
            return TerminalRecovery(name: recovery.name, logURL: recovery.logURL, state: .busy)
        }
        return TerminalRecovery(name: recovery.name, logURL: recovery.logURL, state: .completed)
    }
    func finishTerminalRecovery(_ recovery: TerminalRecovery) async throws {
        cleanupAttempts += 1
        if cleanupFailsOnce && cleanupAttempts == 1 { throw BrewCommandPolicyError("Synthetic cleanup failure") }
        cleanedRecoveries.append(recovery.name)
    }
    private func evidence() -> UpgradeStepEvidence {
        .init(started: true, exitCode: 0, seconds: 1, outputRange: nil, interrupted: false, timedOut: false, diagnostic: nil)
    }
}

private final class SyntheticInstalled: InstalledReading, @unchecked Sendable {
    let version: String
    let isVerified: Bool
    init(version: String = "2", isVerified: Bool = true) { self.version = version; self.isVerified = isVerified }
    func installed(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? {
        InstalledVersion(version: version, source: kind == .cask ? .caskroom : .cellar)
    }
    func snapshot(listings: [Listing]) -> InstalledSnapshot {
        var result = InstalledSnapshot()
        for listing in listings { result.versions[listing.kind, default: [:]][listing.name] = installed(listing.name, kind: listing.kind, listing: listing) }
        return result
    }
    func verifiedInstalled(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? {
        isVerified ? installed(name, kind: kind, listing: listing) : nil
    }
}
private final class OverlappingSyntheticInstalled: InstalledReading, @unchecked Sendable {
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var scans = 0
    var count: Int { lock.withLock { scans } }
    func release() { gate.signal() }
    func installed(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? {
        InstalledVersion(version: "2", source: .cellar)
    }
    func verifiedInstalled(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? { installed(name, kind: kind, listing: listing) }
    func snapshot(listings: [Listing]) -> InstalledSnapshot {
        let scan = lock.withLock { scans += 1; return scans }
        var result = InstalledSnapshot()
        for listing in listings where listing.kind == .formula {
            result.versions[.formula, default: [:]][listing.name] = InstalledVersion(version: scan == 1 ? "1" : "2", source: .cellar)
        }
        if scan == 1 { _ = gate.wait(timeout: .now() + 5) }
        return result
    }
}
private final class HeldVerifiedReader: InstalledReading, @unchecked Sendable {
    private let lock = NSLock(), gate = DispatchSemaphore(value: 0)
    private var waiting = false
    var started: Bool { lock.withLock { waiting } }
    func release() { gate.signal() }
    func installed(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? { .init(version: "2", source: .cellar) }
    func snapshot(listings: [Listing]) -> InstalledSnapshot {
        var snapshot = InstalledSnapshot()
        for listing in listings { snapshot.versions[listing.kind, default: [:]][listing.name] = installed(listing.name, kind: listing.kind, listing: listing) }
        return snapshot
    }
    func verifiedInstalled(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? {
        lock.withLock { waiting = true }
        _ = gate.wait(timeout: .now() + 5)
        return installed(name, kind: kind, listing: listing)
    }
}
private struct MismatchedVerifiedReader: InstalledReading {
    func installed(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? { .init(version: "2", source: .cellar) }
    func snapshot(listings: [Listing]) -> InstalledSnapshot {
        var snapshot = InstalledSnapshot()
        for listing in listings { snapshot.versions[listing.kind, default: [:]][listing.name] = installed(listing.name, kind: listing.kind, listing: listing) }
        return snapshot
    }
    func verifiedInstalled(_ name: PackageName, kind: PackageKind, listing: Listing?) -> InstalledVersion? { .init(version: "1", source: .cellar) }
}
@MainActor private final class SyntheticUpgradeNotifier: Notifier {
    var results: [(String, Bool)] = []
    var invalidations = 0
    func postUpgradeResult(_ summary: String, sound: Bool) async { results.append((summary, sound)) }
    func invalidateUpgradeResult() { invalidations += 1 }
}
private actor UpgradePollGate {
    private var continuation: CheckedContinuation<Void, Never>?
    var entered: Bool { continuation != nil }
    func wait() async { await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}

extension UpgradeControllerTests {
    @Test(arguments: [UpgradeObservation.absent, .differentIdentity])
    func unverifiedDisplayCannotPersistAfterAbsentOrDifferentReceipt(_ observation: UpgradeObservation) async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        let id = PackageID(kind: .formula, name: listing.name)
        var entry = baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))
        entry.alertPendingSince = Date(timeIntervalSince1970: 1)
        var state = AppState.initial; state.watched = [entry]; try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.observations[id] = .init(observation: .verified(version: "1")); upgrader.postObservation = .init(observation: observation)
        let controller = WatchController(transport: StubTransport([:]), installed: SyntheticInstalled(version: "2", isVerified: false), store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(controller.state.watched[0].installed?.version == "1")
        #expect(controller.state.watched[0].alertPendingSince != nil)
    }
    @Test func terminalSaveFailureFinishesWithResultAndPersistenceError() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let failures = IOFailures(); failures.operation = "replace"
        let store = WatchStore(fileURL: fixture.file, io: failures.io)
        let upgrader = SyntheticUpgrader(); upgrader.useTerminal = true
        let gate = UpgradePollGate()
        let controller = WatchController(transport: StubTransport([:]), installed: SyntheticInstalled(), store: store, notifier: RecordingNotifier(), upgrader: upgrader, upgradePoll: { await gate.wait() })
        await controller.recoverTerminalHandoffs()
        let run = Task { await controller.upgrade(.all) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while controller.upgradeRun?.phase != .finished && ContinuousClock.now < deadline {
            if await gate.entered { break }
            await Task.yield()
        }
        #expect(controller.upgradeRun?.phase == .finished)
        #expect(controller.persistenceIssue == .saveFailure)
        #expect(controller.state.watched[0].installed?.version == "1")
        #expect(upgrader.terminalFinishes == 1)
        failures.operation = nil
        await gate.release(); await run.value
    }
    @Test func quitLetsHeldSilentStepFinishAndAbandonsRemainingQueue() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        var state = AppState.initial
        state.watched = ["synthetic-a", "synthetic-b"].map { baseline(Listing(name: PackageName($0)!, kind: .formula, version: "2"), installed: InstalledVersion(version: "1", source: .cellar)) }
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.holdStep = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        let run = Task { await controller.upgrade(.all) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while upgrader.stepContinuation == nil && ContinuousClock.now < deadline { await Task.yield() }
        try #require(upgrader.stepContinuation != nil)
        var quitFinished = false
        let quit = Task { await controller.prepareForQuit(); quitFinished = true }
        for _ in 0..<100 { await Task.yield() }
        #expect(!quitFinished && !upgrader.interrupted)
        upgrader.stepContinuation?.resume(); await run.value; await quit.value
        #expect(upgrader.commands.map(\.name.rawValue) == ["synthetic-a"])
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: PackageName("synthetic-a")!)] == .upgraded(to: "2"))
        #expect(quitFinished)
    }
    @Test func stopBetweenStepsRetainsCompletedPackageResult() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        var state = AppState.initial
        state.watched = ["synthetic-a", "synthetic-b"].map { baseline(Listing(name: PackageName($0)!, kind: .formula, version: "2"), installed: InstalledVersion(version: "1", source: .cellar)) }
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.holdFirstPostObservation = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        let run = Task { await controller.upgrade(.all) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while upgrader.postObservationContinuation == nil && ContinuousClock.now < deadline { await Task.yield() }
        try #require(upgrader.postObservationContinuation != nil)
        controller.stopUpgrade(); upgrader.postObservationContinuation?.resume(); await run.value
        #expect(upgrader.commands.map(\.name.rawValue) == ["synthetic-a"])
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: PackageName("synthetic-a")!)] == .upgraded(to: "2"))
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: PackageName("synthetic-b")!)] == .notAttempted)
    }
    @Test func logFailureAfterMutationDoesNotOfferWholeRunRetry() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let first = PackageName("synthetic-a")!, second = PackageName("synthetic-b")!
        var state = AppState.initial
        state.watched = [first, second].map { baseline(Listing(name: $0, kind: .formula, version: "2"), installed: InstalledVersion(version: "1", source: .cellar)) }
        try fixture.store.save(state)
        let brew = fixture.directory.appendingPathComponent("synthetic-brew"), marker = fixture.directory.appendingPathComponent("started")
        let logs = fixture.directory.appendingPathComponent("synthetic-logs")
        let script = "#!/bin/sh\nif [ \"$1\" = upgrade ]; then printf '%s\\n' \"$4\" >> \"$SYNTHETIC_MARKER\"; for f in \"$SYNTHETIC_LOGS\"/upgrade-*.log; do /bin/rm \"$f\"; done; fi\nexit 0\n"
        try Data(script.utf8).write(to: brew)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
        let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: fixture.directory), logStore: UpgradeLogStore(directory: logs), environment: ["HOME": fixture.directory.path, "SYNTHETIC_MARKER": marker.path, "SYNTHETIC_LOGS": logs.path], systemConfig: fixture.directory.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(try String(contentsOf: marker, encoding: .utf8) == "synthetic-a\n")
        #expect(controller.upgradeRun?.steps[PackageID(kind: .formula, name: first)]?.exitCode == 0)
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: second)] == .notAttempted)
        #expect(controller.upgradeRun?.problem != nil && controller.retryScope == nil)
    }
    @Test func reconciliationPersistsVerifiedDisplayRatherThanEarlierMismatchedSnapshot() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var entry = baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))
        entry.alertPendingSince = Date(timeIntervalSince1970: 1)
        var state = AppState.initial; state.watched = [entry]; try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.observations[PackageID(kind: .formula, name: listing.name)] = .init(observation: .verified(version: "1"))
        let controller = WatchController(transport: StubTransport([:]), installed: MismatchedVerifiedReader(), store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(controller.state.watched[0].installed?.version == "1")
        #expect(controller.state.watched[0].alertPendingSince != nil)
    }
    @Test func terminalHandoffRemainsOwnedUntilReconciliationCompletes() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let reader = HeldVerifiedReader(), upgrader = SyntheticUpgrader(); upgrader.useTerminal = true
        let controller = WatchController(transport: StubTransport([:]), installed: reader, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        let run = Task { await controller.upgrade(.all) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !reader.started && ContinuousClock.now < deadline { await Task.yield() }
        #expect(reader.started && upgrader.terminalFinishes == 0)
        reader.release(); await run.value
        #expect(upgrader.terminalFinishes == 1)
        #expect(controller.state.watched[0].installed?.version == "2")
    }
    @Test func recoveryWorksWithoutAnAvailableUpgradeEngine() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let recovery = SyntheticUpgrader(); recovery.version = "2"
        recovery.recoveries = [TerminalRecovery(name: "synthetic-handoff", logURL: nil, state: .completed)]
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let controller = WatchController(transport: StubTransport([:]), installed: SyntheticInstalled(), store: fixture.store, notifier: RecordingNotifier(), terminalRecovery: recovery)
        #expect(!controller.upgradeAvailable)
        await controller.recoverTerminalHandoffs()
        #expect(controller.state.watched[0].installed?.version == "2")
        #expect(recovery.cleanedRecoveries == ["synthetic-handoff"])
        #expect(!controller.canStartUpgrade)
    }
    @Test func recoveryWithoutInstalledReaderPreservesSavedStateAndReleasesGuard() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let recovery = SyntheticUpgrader()
        recovery.recoveries = [TerminalRecovery(name: "synthetic-handoff", logURL: nil, state: .completed)]
        let transport = StubTransport([watchURL(listing.name): [watchResponse("2")]])
        let controller = WatchController(transport: transport, installed: nil, store: fixture.store, notifier: RecordingNotifier(), terminalRecovery: recovery, upgradePoll: {})
        await controller.recoverTerminalHandoffs()
        #expect(controller.state == state)
        #expect(recovery.cleanedRecoveries == ["synthetic-handoff"])
        #expect(controller.terminalRecoveries.isEmpty)
        #expect(controller.terminalRecoveryProblem != nil)
        #expect(!controller.upgradeNeedsQuitWait)
        await controller.checkNow()
        #expect(await transport.requests.count == 1)
    }
    @Test func alternatePrefixIdentityMismatchDoesNotHideInstallationOnRetry() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-cask")!, kind: .cask, version: "2")
        let id = PackageID(kind: .cask, name: listing.name)
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .caskroom))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.failCommand = true
        upgrader.observations[id] = .init(observation: .verified(version: "1"), caskfile: URL(fileURLWithPath: "/synthetic-caskfile.json"))
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        let retry = try #require(controller.retryScope)
        upgrader.observations[id] = .init(observation: .absent, installedInOtherPrefix: true)
        await controller.upgrade(retry)
        #expect(controller.upgradeRun?.problem == nil)
        #expect(controller.upgradeRun?.outcomes[id] == .failed("Installed in another Homebrew prefix. Use that installation's brew command to upgrade it."))
        upgrader.observations[id] = .init(observation: .differentIdentity, installedInOtherPrefix: true)
        await controller.upgrade(.package(id))
        #expect(controller.upgradeRun?.outcomes[id] == .failed("Installed in another Homebrew prefix. Use that installation's brew command to upgrade it."))
    }
    @Test func unverifiedSnapshotValueCannotBorrowLaterReceiptIdentity() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        let id = PackageID(kind: .formula, name: listing.name)
        var entry = baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))
        entry.alertPendingSince = Date(timeIntervalSince1970: 1)
        var state = AppState.initial; state.watched = [entry]; try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.observations[id] = .init(observation: .verified(version: "1"))
        let controller = WatchController(transport: StubTransport([:]), installed: SyntheticInstalled(version: "2", isVerified: false), store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(controller.state.watched[0].installed?.version == "1")
        #expect(controller.state.watched[0].alertPendingSince != nil)
    }
    @Test func openingAndClosingPanelBeforeQueuedResultSuppressesNotification() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let notifier = SyntheticUpgradeNotifier()
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: notifier, upgrader: SyntheticUpgrader())
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        controller.setPanelVisible(true); controller.setPanelVisible(false)
        for _ in 0..<100 { await Task.yield() }
        #expect(notifier.results.isEmpty)
    }
    @Test func recoveredHandoffCleanupFailureIsRetried() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let upgrader = SyntheticUpgrader(); upgrader.cleanupFailsOnce = true
        upgrader.recoveries = [TerminalRecovery(name: "synthetic-handoff", logURL: nil, state: .completed)]
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader, upgradePoll: {})
        await controller.recoverTerminalHandoffs()
        #expect(upgrader.cleanupAttempts == 2)
        #expect(upgrader.cleanedRecoveries == ["synthetic-handoff"])
        #expect(controller.canStartUpgrade)
    }
    @Test func dismissingResultInvalidatesPendingNotification() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let notifier = SyntheticUpgradeNotifier()
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: notifier, upgrader: SyntheticUpgrader())
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        let before = notifier.invalidations
        controller.dismissUpgradeResult()
        #expect(controller.upgradeRun == nil && notifier.invalidations == before + 1)
    }
    @Test func transientRecoveryReadFailureKeepsPollingUntilSettled() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let upgrader = SyntheticUpgrader(); upgrader.recoveryProgressFailsOnce = true
        upgrader.recoveries = [TerminalRecovery(name: "synthetic-handoff", logURL: nil, state: .pending)]
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader, upgradePoll: {})
        await controller.recoverTerminalHandoffs()
        #expect(upgrader.recoveryProgressCount == 2)
        #expect(upgrader.cleanedRecoveries == ["synthetic-handoff"])
        #expect(controller.canStartUpgrade)
    }
    @Test func terminalStepEventsOmitUnobservedTiming() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let log = FieldRecorder(), upgrader = SyntheticUpgrader(); upgrader.useTerminal = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), log: log, upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(log.fields("upgrade.step")["exit"] == .int(0))
        #expect(log.fields("upgrade.step")["ms"] == nil)
    }
    @Test func upgradeAlertCompactsCaskButLogRetainsVerifiedVersion() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-cask")!, kind: .cask, version: "2.0,42")
        let id = PackageID(kind: .cask, name: listing.name)
        var state = AppState.initial
        state.watched = [baseline(listing, installed: InstalledVersion(version: "1.0,41", source: .caskroom))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(), notifier = SyntheticUpgradeNotifier(), log = FieldRecorder()
        let file = URL(fileURLWithPath: "/synthetic-cask.json")
        upgrader.observations[id] = .init(observation: .verified(version: "1.0,41"), caskfile: file)
        upgrader.postObservation = .init(observation: .verified(version: listing.version), caskfile: file)
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store,
                                         notifier: notifier, log: log, upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        await controller.upgrade(.all)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while notifier.results.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        #expect(notifier.results.first?.0 == "Upgraded synthetic-cask to 2.0.")
        #expect(log.fields("upgrade.end")["summary"] == .string("Upgraded synthetic-cask to 2.0,42."))
        #expect(log.fields("version.compacted")["raw"] == .string(listing.version))
    }
    @Test func failedUpgradeNotificationUsesSound() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.failCommand = true
        let notifier = SyntheticUpgradeNotifier()
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: notifier, upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while notifier.results.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        #expect(notifier.results.first?.1 == true)
    }
    @Test func oldTokenOnlyCaskfileFailsAdmission() async throws {
        let fixture = try InstallationFixture()
        try fixture.install("prefix/Caskroom/synthetic-cask/1", kind: .cask)
        let casks = try fixture.directory("prefix/Caskroom/synthetic-cask/.metadata/1/20261208000000.000/Casks")
        try Data("{}".utf8).write(to: casks.appendingPathComponent("synthetic-old.json"))
        let listing = Listing(name: PackageName("synthetic-cask")!, kind: .cask, version: "2")
        let id = PackageID(kind: .cask, name: listing.name)
        let store = WatchStore(fileURL: fixture.root.appendingPathComponent("state/state.json"))
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .caskroom))]
        try store.save(state)
        let prefix = HomebrewPrefix(root: fixture.root.appendingPathComponent("prefix")), reader = fixture.reader()
        let upgrader = LiveBrewUpgrader(executable: fixture.root.appendingPathComponent("synthetic-never-run"), prefix: prefix, logStore: UpgradeLogStore(directory: fixture.root.appendingPathComponent("logs")), environment: ["HOME": fixture.root.path], systemConfig: fixture.root.appendingPathComponent("missing"), observe: { id in reader.upgradeObservation(id.name, kind: id.kind, prefix: prefix) })
        let controller = WatchController(transport: StubTransport([:]), installed: reader, store: store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(controller.upgradeRun?.outcomes[id] == .failed("Couldn't verify an installed caskfile. Repair or inspect the installation with Homebrew before retrying."))
        #expect(controller.upgradeRun?.logURL == nil)
    }
    @Test func alternatePrefixIsReportedWithoutAdmittingTarget() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        let id = PackageID(kind: .formula, name: listing.name)
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader()
        upgrader.observations[id] = .init(observation: .absent, installedInOtherPrefix: true)
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(controller.upgradeRun?.outcomes[id] == .failed("Installed in another Homebrew prefix. Use that installation's brew command to upgrade it."))
        #expect(upgrader.commands.isEmpty)
    }
    @Test func dependencyChangeProducesSameFinalResultsInBothRoutes() async throws {
        var allResults: [[PackageID: UpgradeOutcome]] = []
        for terminal in [false, true] {
            let fixture = WatchFixture(); defer { fixture.clean() }
            var state = AppState.initial
            state.watched = ["synthetic-a", "synthetic-b"].map { name in
                baseline(Listing(name: PackageName(name)!, kind: .formula, version: "2"), installed: InstalledVersion(version: "1", source: .cellar))
            }
            try fixture.store.save(state)
            // The first synthetic command changes the shared installed version, as a dependency operation would.
            let upgrader = SyntheticUpgrader(); upgrader.useTerminal = terminal
            let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
            await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
            allResults.append(try #require(controller.upgradeRun?.outcomes))
        }
        let a = PackageID(kind: .formula, name: PackageName("synthetic-a")!)
        let b = PackageID(kind: .formula, name: PackageName("synthetic-b")!)
        #expect(allResults[0] == allResults[1])
        #expect(allResults[0][a] == .upgraded(to: "2"))
        #expect(allResults[0][b] == .upgraded(to: "2"))
    }
    @Test func terminalRetryUsesFreshCaskEvidenceAndSkipsClassifier() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-cask")!, kind: .cask, version: "2")
        let id = PackageID(kind: .cask, name: listing.name)
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .caskroom))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.failCommand = true
        upgrader.observations[id] = .init(observation: .verified(version: "1"), caskfile: URL(fileURLWithPath: "/synthetic-first.json"))
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        let scope = try #require(controller.retryScope)
        #expect(upgrader.routeCalls == 1)
        upgrader.failCommand = false
        upgrader.observations[id] = .init(observation: .verified(version: "1"), caskfile: URL(fileURLWithPath: "/synthetic-new.json"))
        await controller.upgrade(scope)
        #expect(upgrader.routeCalls == 1 && upgrader.terminalTargets == [id])
        #expect(controller.upgradeRun?.targets.first?.caskfile?.path == "/synthetic-new.json")
        #expect(controller.upgradeRun?.route == .terminal(package: nil, reason: nil))
    }
    @Test func retryShowsProblemWhenFreshEvidenceFindsNothingInstalled() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-cask")!, kind: .cask, version: "2")
        let id = PackageID(kind: .cask, name: listing.name)
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .caskroom))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.failCommand = true
        upgrader.observations[id] = .init(observation: .verified(version: "1"), caskfile: URL(fileURLWithPath: "/synthetic-caskfile.json"))
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        let scope = try #require(controller.retryScope)
        upgrader.observations[id] = .init(observation: .absent)
        await controller.upgrade(scope)
        #expect(controller.upgradeRun?.problem == "No selected packages are still installed.")
        #expect(upgrader.terminalTargets.isEmpty)
    }
    @Test func otherUpdatesKeepSameNameKindsAndRespectWatchExclusionAndVisibility() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let name = PackageName("synthetic-shared")!
        let formula = #"[{"name":"synthetic-shared","versions":{"stable":"2"}}]"#
        let cask = #"[{"token":"synthetic-shared","version":"2"}]"#
        let bulk = StubTransport([catalogURL(.formula): [catalogResponse(200, formula)], catalogURL(.cask): [catalogResponse(200, cask)]])
        let directory = fixture.directory.appendingPathComponent("synthetic-catalog")
        let client = CatalogClient(transport: bulk, cacheDirectory: directory)
        let upgrader = SyntheticUpgrader(); upgrader.useTerminal = true
        let caskID = PackageID(kind: .cask, name: name), formulaID = PackageID(kind: .formula, name: name)
        upgrader.observations[caskID] = .init(observation: .verified(version: "1"), caskfile: URL(fileURLWithPath: "/synthetic-caskfile.json"))
        let controller = WatchController(transport: StubTransport([:]), installed: SyntheticInstalled(version: "1"), store: fixture.store, notifier: RecordingNotifier(), catalogClient: client, upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.refreshCatalogIfDue()
        #expect(controller.upgradeTargets.map { PackageID(kind: $0.kind, name: $0.name) } == [formulaID, caskID])
        controller.setOtherUpdatesCollapsed(true)
        #expect(controller.upgradeTargets.count == 2)
        await controller.upgrade(.all)
        #expect(upgrader.terminalTargets == [formulaID, caskID])
        await controller.upgrade(.package(caskID))
        #expect(upgrader.terminalTargets == [caskID])
        controller.setShowOtherUpdates(false)
        #expect(controller.upgradeTargets.isEmpty)
        var watchState = AppState.initial
        watchState.watched = [baseline(Listing(name: name, kind: .formula, version: "2"), installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(watchState)
        let watched = WatchController(transport: StubTransport([:]), installed: SyntheticInstalled(version: "1"), store: fixture.store, notifier: RecordingNotifier(), catalogClient: CatalogClient(transport: StubTransport([:]), cacheDirectory: directory))
        await watched.hydrateCatalog()
        #expect(watched.others.isEmpty)
        #expect(watched.upgradeTargets.map { PackageID(kind: $0.kind, name: $0.name) } == [formulaID])
        watched.skip(name)
        #expect(watched.upgradeTargets.isEmpty)
    }
    @Test func stopInterruptsCurrentStepAndLeavesRemainingPackagesUnattempted() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        var state = AppState.initial
        state.watched = ["synthetic-a", "synthetic-b"].map { name in
            baseline(Listing(name: PackageName(name)!, kind: .formula, version: "2"), installed: InstalledVersion(version: "1", source: .cellar))
        }
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.holdStep = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        let run = Task { await controller.upgrade(.all) }
        while upgrader.stepContinuation == nil { await Task.yield() }
        controller.stopUpgrade(); upgrader.stepContinuation?.resume(); await run.value
        #expect(upgrader.commands.map(\.name.rawValue) == ["synthetic-a"])
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: PackageName("synthetic-a")!)] == .failed("Upgrade stopped"))
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: PackageName("synthetic-b")!)] == .notAttempted)
    }
    @Test func terminalStepWithoutExitReportsEarlyEnd() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.useTerminal = true; upgrader.terminalEarly = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: listing.name)] == .failed("The Terminal run ended early"))
    }
    @Test func quitWaitsForRecoveredPendingHandoffToBeClaimed() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let upgrader = SyntheticUpgrader(); upgrader.holdRecoveryClaim = true
        upgrader.recoveries = [TerminalRecovery(name: "synthetic-handoff", logURL: nil, state: .pending)]
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader, upgradePoll: {})
        let recovery = Task { await controller.recoverTerminalHandoffs() }
        while upgrader.recoveryClaimContinuation == nil { await Task.yield() }
        var quitFinished = false
        let quit = Task { await controller.prepareForQuit(); quitFinished = true }
        for _ in 0..<100 { await Task.yield() }
        #expect(!quitFinished && controller.upgradeNeedsQuitWait)
        upgrader.recoveryClaimContinuation?.resume()
        await quit.value; await recovery.value
        #expect(quitFinished)
    }
    @Test func quitWaitsForPendingTerminalClaim() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.useTerminal = true; upgrader.holdTerminalClaim = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader, upgradePoll: {})
        await controller.recoverTerminalHandoffs()
        let run = Task { await controller.upgrade(.all) }
        while upgrader.terminalClaimContinuation == nil { await Task.yield() }
        var quitFinished = false
        let quit = Task { await controller.prepareForQuit(); quitFinished = true }
        for _ in 0..<100 { await Task.yield() }
        #expect(!quitFinished && controller.upgradeNeedsQuitWait)
        upgrader.terminalClaimContinuation?.resume()
        await quit.value; await run.value
        #expect(quitFinished)
    }
    @Test func postUpgradeCaptureSupersedesOverlappingOldSnapshotAndPreservesEdits() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-watch")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let directory = fixture.file.deletingLastPathComponent().appendingPathComponent("synthetic-catalog")
        _ = try await seedCatalog(directory)
        let installed = OverlappingSyntheticInstalled(), upgrader = SyntheticUpgrader()
        let controller = WatchController(transport: StubTransport([:]), installed: installed, store: fixture.store, notifier: RecordingNotifier(), catalogClient: CatalogClient(transport: StubTransport([:]), cacheDirectory: directory), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        let hydration = Task { await controller.hydrateCatalog() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while installed.count == 0 && ContinuousClock.now < deadline { await Task.yield() }
        try #require(installed.count == 1)
        controller.setOtherUpdatesCollapsed(true)
        await controller.upgrade(.all)
        #expect(installed.count >= 2)
        #expect(controller.state.watched[0].installed?.version == "2")
        #expect(controller.state.otherUpdatesCollapsed)
        #expect(controller.others.isEmpty)
        installed.release(); await hydration.value
        #expect(controller.state.watched[0].installed?.version == "2")
        #expect(controller.others.isEmpty)
    }
    @Test(arguments: [TerminalHandoffState.pending, .busy])
    func relaunchedTerminalRunOnlyRefreshesInstalledState(_ original: TerminalHandoffState) async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.version = "2"
        let logURL = URL(fileURLWithPath: "/synthetic-log.log")
        upgrader.recoveries = [TerminalRecovery(name: "synthetic-handoff", logURL: logURL, state: original)]
        let notifier = SyntheticUpgradeNotifier(), log = FieldRecorder()
        let controller = WatchController(transport: StubTransport([:]), installed: SyntheticInstalled(), store: fixture.store, notifier: notifier, log: log, upgrader: upgrader)
        #expect(!controller.canStartUpgrade)
        await controller.recoverTerminalHandoffs()
        #expect(controller.state.watched[0].installed?.version == "2")
        #expect(controller.recoveredLogURL == logURL)
        #expect(upgrader.cleanedRecoveries == ["synthetic-handoff"])
        #expect(controller.upgradeRun == nil && notifier.results.isEmpty)
        #expect(log.fields("upgrade.end").isEmpty)
        #expect(controller.canStartUpgrade)
    }
    @Test func runLevelProblemStopsRemainingQueue() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        var state = AppState.initial
        state.watched = ["synthetic-a", "synthetic-b"].map { name in
            baseline(Listing(name: PackageName(name)!, kind: .formula, version: "2"), installed: InstalledVersion(version: "1", source: .cellar))
        }
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.failRunAfterFirst = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(upgrader.commands.map(\.name.rawValue) == ["synthetic-a"])
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: PackageName("synthetic-b")!)] == .notAttempted)
    }
    @Test func caskWithoutCurrentSavedFileFailsAdmission() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-cask")!, kind: .cask, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .caskroom))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader()
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        let outcome = controller.upgradeRun?.outcomes[PackageID(kind: .cask, name: listing.name)]
        #expect(outcome == .failed("Couldn't verify an installed caskfile. Repair or inspect the installation with Homebrew before retrying."))
        #expect(upgrader.commands.isEmpty)
    }
    @Test func unreadableReceiptRejectsCaskWithoutClaimingCaskfileIsMissing() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-cask")!, kind: .cask, version: "2")
        let id = PackageID(kind: .cask, name: listing.name)
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .caskroom))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.observations[id] = .init(observation: .identityUnverified)
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(controller.upgradeRun?.outcomes[id] == .failed("The target installation couldn't be verified."))
    }
    @Test func caskWithUnknownManagedVersionCanCompleteInTerminalUnverified() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-cask")!, kind: .cask, version: "2")
        let id = PackageID(kind: .cask, name: listing.name)
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .caskroom))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.useTerminal = true
        upgrader.observations[id] = .init(observation: .verified(version: nil), caskfile: URL(fileURLWithPath: "/synthetic-caskfile.json"))
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(controller.upgradeRun?.targets.first?.isAdmitted == true)
        #expect(controller.upgradeRun?.route == .terminal(package: nil, reason: nil))
        #expect(controller.upgradeRun?.outcomes[id] == .completedUnverified)
    }
    @Test func successfulCommandWithUnverifiedPostReceiptDoesNotReportUpgrade() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.unverifiedAfter = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: listing.name)] == .completedUnverified)
    }
    @Test func eventsIncludeScopeCountsAndObservedStepEvidence() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let log = FieldRecorder()
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), log: log, upgrader: SyntheticUpgrader())
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(log.fields("upgrade.start")["scope"] == .string("all"))
        #expect(log.fields("upgrade.start")["packages"] == .list(["formula:synthetic-package"]))
        #expect(log.fields("upgrade.step")["exit"] == .int(0))
        #expect(log.fields("upgrade.step")["ms"] == .int(1000))
        #expect(log.fields("upgrade.end")["upgraded"] == .int(1))
    }
    @Test func quitWaitsForPreparationAndAbandonsPackageQueue() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.holdUpdate = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        let run = Task { await controller.upgrade(.all) }
        while upgrader.updateContinuation == nil { await Task.yield() }
        let quitting = Task { await controller.prepareForQuit() }
        for _ in 0..<100 { await Task.yield() }
        upgrader.updateContinuation?.resume()
        await run.value; await quitting.value
        #expect(upgrader.commands.isEmpty)
        #expect(controller.upgradeRun?.phase == .finished)
    }
    @Test func resultNotifiesOnlyWhilePanelClosed() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(), notifier = SyntheticUpgradeNotifier()
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: notifier, upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        await controller.upgrade(.all)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while notifier.results.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        #expect(notifier.results.count == 1)
        #expect(notifier.results.first?.1 == false)
        upgrader.version = "1"
        controller.setPanelVisible(true)
        await controller.upgrade(.all)
        #expect(notifier.results.count == 1)
    }
    @Test func retryUsesOriginalSelectionAfterPreparationFailure() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial
        state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.updateFails = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        await controller.upgrade(.all)
        controller.skip(listing.name)
        let retry = try #require(controller.retryScope)
        upgrader.updateFails = false
        await controller.upgrade(retry)
        #expect(upgrader.commands == [PackageID(kind: .formula, name: listing.name)])
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: listing.name)] == .upgraded(to: "2"))
        await controller.upgrade(retry)
        #expect(upgrader.commands.count == 1)
    }
    @Test func startupBlocksChecksUntilRecoveryCompletes() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let upgrader = SyntheticUpgrader(); upgrader.holdRecovery = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        #expect(!controller.canStartUpgrade)
        let recovery = Task { await controller.recoverTerminalHandoffs() }
        while upgrader.recoveryContinuation == nil { await Task.yield() }
        #expect(!controller.canStartUpgrade)
        upgrader.recoveryContinuation?.resume(); await recovery.value
        #expect(controller.canStartUpgrade)
    }
    @Test func completedRunReconcilesWatchedVersion() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var entry = baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))
        entry.alertPendingSince = Date(timeIntervalSince1970: 1)
        var state = AppState.initial; state.watched = [entry]; try fixture.store.save(state)
        let controller = WatchController(transport: StubTransport([:]), installed: SyntheticInstalled(), store: fixture.store, notifier: RecordingNotifier(), upgrader: SyntheticUpgrader())
        await controller.recoverTerminalHandoffs()
        await controller.upgrade(.all)
        #expect(controller.state.watched[0].installed?.version == "2")
        #expect(controller.state.watched[0].alertPendingSince == nil)
    }
    @Test func reconciliationSaveFailurePreservesRunResultAndReportsError() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial; state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let failures = IOFailures(); failures.operation = "replace"
        let store = WatchStore(fileURL: fixture.file, io: failures.io)
        let controller = WatchController(transport: StubTransport([:]), installed: SyntheticInstalled(), store: store, notifier: RecordingNotifier(), upgrader: SyntheticUpgrader())
        await controller.recoverTerminalHandoffs(); await controller.upgrade(.all)
        #expect(controller.state.watched[0].installed?.version == "1")
        #expect(controller.persistenceIssue == .saveFailure)
        #expect(controller.persistenceError?.contains("Couldn't save state") == true)
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: listing.name)] == .upgraded(to: "2"))
    }
    @Test func checkCannotStartDuringUpgradePreparation() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial
        state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.holdUpdate = true
        let transport = ControlledWatchTransport()
        let controller = WatchController(transport: transport, installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        let run = Task { await controller.upgrade(.all) }
        while upgrader.updateContinuation == nil { await Task.yield() }
        let check = Task { await controller.checkNow() }
        for _ in 0..<100 { await Task.yield() }
        let requests = await transport.started
        if !requests.isEmpty { for url in requests { await transport.finish(url) } }
        await check.value
        upgrader.updateContinuation?.resume(); await run.value
        #expect(requests.isEmpty)
    }
    @Test func terminalRouteClassifiesRecordedResults() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial
        state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.useTerminal = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        await controller.upgrade(.all)
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: listing.name)] == .upgraded(to: "2"))
        #expect(controller.upgradeRun?.phase == .finished)
    }
    @Test func failedPreparationShowsActionableProblemAndRunsNoPackages() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial
        state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader(); upgrader.updateFails = true
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        await controller.upgrade(.all)
        #expect(controller.upgradeRun?.problem == "Couldn't update Homebrew: Error: synthetic failure")
        #expect(upgrader.commands.isEmpty)
        #expect(controller.upgradeRun?.phase == .finished)
    }
    @Test func singlePackageRunReportsVerifiedVersionChange() async throws {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2")
        var state = AppState.initial
        state.watched = [baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))]
        try fixture.store.save(state)
        let upgrader = SyntheticUpgrader()
        let controller = WatchController(transport: StubTransport([:]), installed: nil, store: fixture.store, notifier: RecordingNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        await controller.upgrade(.package(PackageID(kind: .formula, name: listing.name)))
        #expect(controller.upgradeRun?.outcomes[PackageID(kind: .formula, name: listing.name)] == .upgraded(to: "2"))
        #expect(controller.upgradeRun?.phase == .finished)
    }
}

@Test @MainActor func reconciliationClearsConfirmedRemovedDependencyButRetainsAmbiguousOne() async throws {
    for ambiguous in [false, true] {
        let fixture = WatchFixture(); defer { fixture.clean() }
        let installations = try InstallationFixture()
        _ = try installations.directory("selected/Cellar")
        _ = try installations.directory("other/Cellar")
        if ambiguous {
            let keg = try installations.install("other/Cellar/synthetic-dependency/1", kind: .formula)
            try installations.fm.removeItem(at: keg.appendingPathComponent("INSTALL_RECEIPT.json"))
        }
        let listing = Listing(name: PackageName("synthetic-dependency")!, kind: .formula, version: "2")
        var entry = baseline(listing, installed: InstalledVersion(version: "1", source: .cellar))
        entry.alertPendingSince = Date(timeIntervalSince1970: 1)
        var state = AppState.initial; state.watched = [entry]; try fixture.store.save(state)
        let recovery = SyntheticUpgrader()
        recovery.recoveries = [TerminalRecovery(name: "synthetic-handoff", logURL: nil, state: .completed)]
        let controller = WatchController(transport: StubTransport([:]), installed: installations.reader(["selected", "other"]), store: fixture.store, notifier: RecordingNotifier(), terminalRecovery: recovery)
        await controller.recoverTerminalHandoffs()
        #expect((controller.state.watched[0].installed != nil) == ambiguous)
        #expect((controller.state.watched[0].alertPendingSince != nil) == ambiguous)
    }
}

private final class SettledThrowRunner: OwnedCommandRunning, Sendable {
    private let owned = OwnedBrewRunner()
    func interrupt() { owned.interrupt() }
    func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval?, validateEnvironment: @escaping @Sendable ([String: String]) throws -> [String: String], onProblem: @escaping @Sendable (String) -> Void, sink: @escaping @Sendable (ProcessBrewRunner.Stream, Data) throws -> Void) async throws -> OwnedBrewRunner.Result {
        try await owned.run(executable: executable, arguments: arguments, environment: environment, timeout: timeout, validateEnvironment: validateEnvironment, onProblem: onProblem, sink: sink)
    }
    func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval?, validateEnvironment: @escaping @Sendable ([String: String]) throws -> [String: String], onProblem: @escaping @Sendable (String) -> Void, progress: @escaping @Sendable (OwnedCommandProgress) -> Void, sink: @escaping @Sendable (ProcessBrewRunner.Stream, Data) throws -> Void) async throws -> OwnedBrewRunner.Result {
        let result = try await owned.run(executable: executable, arguments: arguments, environment: environment, timeout: timeout, validateEnvironment: validateEnvironment, onProblem: onProblem, progress: progress, sink: sink)
        if arguments.first == "upgrade" { throw POSIXError(.EIO) }
        return result
    }
}

private enum QueueScenario: CaseIterable { case quitRetry, missingBefore, missingAfter, terminalMissingBefore, terminalMissingAfter, mixed, terminalMixed, terminalSkipped, blankPrimary, single, settledThrow, skipped, saveFailure, eventFailure, stop, appendFailure, syncFailure, commandSync, headerFailure }

private final class CaskValidationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    let release = DispatchSemaphore(value: 0)
    var waiting: Bool { lock.withLock { count == 4 } }
    func observe() {
        // Admission, preparation, route preflight, then the launch guard.
        let hold = lock.withLock { count += 1; return count == 4 }
        if hold { _ = release.wait(timeout: .now() + 10) }
    }
}


private struct MonitorCase: Sendable {
    enum Fault: Sendable { case scan, collection, both }
    let command: Int
    let fault: Fault?
    let status: Int
}

// One instance per serial runner. Fail collection only after actually reaping the fixture.
private final class QueueMonitorScript: @unchecked Sendable {
    var command = 0, scanned = false
    func runner(_ test: MonitorCase) -> OwnedBrewRunner {
        var operations = OwnedMonitorOperations()
        operations.capture = { pid in
            self.command += 1; self.scanned = false
            return try OwnedBrewRunner.captureOwnedLeader(pid)
        }
        operations.scan = { leader in
            if !self.scanned {
                self.scanned = true
                if test.fault == nil && [1, 2, 4].contains(self.command) {
                    return .inconsistent(pid: 77, group: 88)
                }
                if self.command == test.command && (test.fault == .scan || test.fault == .both) {
                    throw OwnedBrewError("Synthetic member denial")
                }
            }
            return try OwnedBrewRunner.scan(leader: leader)
        }
        return OwnedBrewRunner(operations: operations, collect: { pid, status in
            let result = waitpid(pid, &status, 0)
            if result == pid && self.command == test.command && (test.fault == .collection || test.fault == .both) {
                errno = ECHILD; return -1
            }
            return result
        })
    }
}

@Test(arguments: [1, 2, 4], [0, 7]) @MainActor
private func monitoredSilentQueue(_ command: Int, _ status: Int) async throws {
    for fault: MonitorCase.Fault? in [.scan, .collection, .both, nil] where fault != nil || command == 4 {
        try await exerciseCaskQueue(.mixed, monitoring: MonitorCase(command: command, fault: fault, status: status))
    }
}

@Test(arguments: QueueScenario.allCases) @MainActor private func queuedSelfUpdatingCasksUseObservedProgress(_ scenario: QueueScenario) async throws {
    try await exerciseCaskQueue(scenario)
}

@MainActor private func exerciseCaskQueue(_ scenario: QueueScenario, monitoring: MonitorCase? = nil) async throws {
    let fixture = WatchFixture(); defer { fixture.clean() }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-self-update-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let apps = root.appendingPathComponent("Applications"), prefix = HomebrewPrefix(root: root)
    let reader = InstalledReader(prefixes: [prefix], applicationDirectories: [apps])
    var state = AppState.initial, records: [String] = []
    let terminal = [.terminalMixed, .terminalSkipped, .terminalMissingBefore, .terminalMissingAfter].contains(scenario)
    let missingBefore = [.missingBefore, .terminalMissingBefore].contains(scenario)
    let missingAfter = [.missingAfter, .terminalMissingAfter].contains(scenario)
    let names = ["synthetic-a", "synthetic-b", "synthetic-c"]
    func plist(_ version: String) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version, "CFBundleIdentifier": "example.synthetic"], format: .xml, options: 0)
    }
    for name in names {
        let rack = root.appendingPathComponent("Caskroom/\(name)")
        let metadata = rack.appendingPathComponent(".metadata")
        let casks = metadata.appendingPathComponent("1/0001/Casks")
        let contents = apps.appendingPathComponent("\(name).app/Contents")
        for url in [casks, rack.appendingPathComponent("1"), contents] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let artifacts = #"[{"app":["\#(name).app"]}]"#
        try Data(#"{"artifacts":\#(artifacts)}"#.utf8).write(to: casks.appendingPathComponent("\(name).json"))
        try Data(#"{"source":{"tap":"homebrew/cask"},"uninstall_flight_blocks":false,"uninstall_artifacts":\#(artifacts)}"#.utf8).write(to: metadata.appendingPathComponent("INSTALL_RECEIPT.json"))
        let behind = missingBefore || missingAfter || [.quitRetry, .mixed, .terminalMixed, .settledThrow, .commandSync, .headerFailure].contains(scenario)
        let initial = missingBefore && name == names.first ? "0.0" : (behind ? "1" : "2")
        try plist(initial).write(to: contents.appendingPathComponent("Info.plist"))
        let fresh = scenario == .blankPrimary ? (name == "synthetic-a" ? ",42" : "  ,42") : "2"
        let definition = terminal && name == names.first ? String(artifacts.dropLast()) + #",{"pkg":["synthetic.pkg"]}]"# : artifacts
        records.append(#"{"token":"\#(name)","full_token":"\#(name)","tap":"homebrew/cask","version":"\#(fresh)","auto_updates":true,"old_tokens":[],"depends_on":{},"artifacts":\#(definition)}"#)
        let listing = Listing(name: PackageName(name)!, kind: .cask, version: name == "synthetic-c" ? "2" : "3", autoUpdates: true, appNames: ["\(name).app"])
        var entry = baseline(listing, installed: .init(version: "1", source: .appBundle))
        entry.alertPendingSince = Date(timeIntervalSince1970: 1)
        state.watched.append(entry)
    }
    if scenario == .single {
        state.watched[0].skippedRelease = state.watched[0].lastListing.map(ReleaseID.init)
        records = [records[2]]
    }
    try fixture.store.save(state)
    try plist("2").write(to: root.appendingPathComponent("current"))
    var replacement = ["CFBundleIdentifier": "example.replacement"]
    if !missingAfter && monitoring == nil { replacement["CFBundleShortVersionString"] = "2" }
    try PropertyListSerialization.data(fromPropertyList: replacement, format: .xml, options: 0)
        .write(to: root.appendingPathComponent("replacement"))
    let script = root.appendingPathComponent("synthetic-brew")
    try Data("""
    #!/bin/sh
    set -e
    cd "$HOME"
    if [ "\(monitoring != nil)" = true ]; then
      echo "$*" >> commands
      if [ "\(monitoring?.fault != nil)" = true ] && [ "$(wc -l < commands)" -eq \(monitoring?.command ?? 0) ]; then
        if [ "\(monitoring?.status ?? 0)" != 0 ]; then printf partial; fi
        exit \(monitoring?.status ?? 0)
      fi
    fi
    case "$1" in
      info)
        if [ -e hold ]; then
          touch waiting
          while [ -e hold ]; do sleep 0.02; done
        fi
        echo '{"casks":[\(records.joined(separator: ","))]}' ;;
      upgrade)
        echo "$4" >> calls
        if [ "\(scenario == .quitRetry)" = true ]; then exit 1; fi
        echo "processed $4"
        case "$4" in
          synthetic-a)
            if [ "\(monitoring != nil)" = true ]; then cp replacement Applications/synthetic-a.app/Contents/Info.plist
            else cp current Applications/synthetic-b.app/Contents/Info.plist; fi
            if [ "\(missingBefore || missingAfter)" = true ]; then cp replacement Applications/synthetic-a.app/Contents/Info.plist; fi
            cd Caskroom/synthetic-a
            mkdir -p 2 .metadata/2/0002
            cp -R .metadata/1/0001/Casks .metadata/2/0002/ ;;
          synthetic-b)
            if [ "\(monitoring != nil)" = true ]; then
              if [ "\(monitoring?.status ?? 0)" != 0 ]; then exit \(monitoring?.status ?? 0); fi
              cp current Applications/synthetic-b.app/Contents/Info.plist
            fi ;;
          synthetic-c)
            cp current Applications/synthetic-c.app/Contents/Info.plist
            cp current Applications/synthetic-a.app/Contents/Info.plist ;;
        esac ;;
    esac
    """.utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let gated = [.stop, .appendFailure, .headerFailure, .syncFailure, .commandSync].contains(scenario)
    let gate = CaskValidationGate()
    var transcript = UpgradeLogStore(home: root)
    let synchronize = transcript.synchronize
    if scenario == .syncFailure || scenario == .commandSync {
        transcript.synchronize = { fd in
            if gate.waiting || FileManager.default.fileExists(atPath: root.appendingPathComponent("fail-sync").path) {
                throw POSIXError(.EIO)
            }
            try synchronize(fd)
        }
    }
    let upgrader = LiveBrewUpgrader(executable: script, prefix: prefix, logStore: transcript, applications: apps, environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), runnerFactory: {
        if scenario == .settledThrow { return SettledThrowRunner() }
        if let monitoring { return QueueMonitorScript().runner(monitoring) }
        return OwnedBrewRunner()
    }, terminalOpener: { command in
        let store = TerminalHandoffStore(logStore: UpgradeLogStore(home: root), name: command.deletingLastPathComponent().lastPathComponent)
        #expect(scenario != .quitRetry)
        try await runSyntheticCaskHelper(store: store, root: root)
        throw OwnedBrewError("Synthetic opener error after helper settlement.")
    }) {
        if gated, $0.name.rawValue == "synthetic-a" { gate.observe() }
        return reader.upgradeObservation($0.name, kind: $0.kind, prefix: prefix)
    }
    let log = FieldRecorder()
    let failures = IOFailures()
    if scenario == .saveFailure { failures.operation = "replace" }
    let store = WatchStore(fileURL: fixture.file, io: failures.io)
    let broken = scenario == .eventFailure ? EventLog(directory: script) : nil
    let events: any EventLogging = broken.map { $0 as any EventLogging } ?? log
    let notifier = SyntheticUpgradeNotifier()
    let controller = WatchController(transport: StubTransport([:]), installed: reader, store: store, notifier: notifier, log: events, upgrader: upgrader)
    await controller.recoverTerminalHandoffs()
    let ids = names.map { PackageID(kind: .cask, name: PackageName($0)!) }
    let work = Task { await controller.upgrade(scenario == .single ? .package(ids[2]) : .all) }
    if gated {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !gate.waiting && ContinuousClock.now < deadline { await Task.yield() }
        defer { gate.release.signal() }
        try #require(gate.waiting)
        switch scenario {
        case .stop: controller.stopUpgrade()
        case .appendFailure, .headerFailure: try FileManager.default.removeItem(at: #require(controller.upgradeRun?.logURL))
        case .syncFailure, .commandSync: try Data().write(to: root.appendingPathComponent("fail-sync"))
        default: break
        }
    }
    await work.value
    let run = try #require(controller.upgradeRun)
    if let monitoring {
        let data = try Data(contentsOf: #require(run.logURL))
        let text = String(decoding: data, as: UTF8.self)
        let calls = try String(contentsOf: root.appendingPathComponent("commands"), encoding: .utf8)
        let ordered = ["update", "info --json=v2 --cask synthetic-a synthetic-b synthetic-c"] + names.map { "upgrade --yes --cask \($0)" }
        let fatal = monitoring.fault != nil
        let expected = Array(ordered.prefix(fatal ? monitoring.command : ordered.count))
        #expect(calls.split(separator: "\n").map(String.init) == expected)
        #expect((run.problem != nil) == fatal)
        let sections = text.components(separatedBy: "$ brew ").dropFirst()
        try #require(sections.count == expected.count)
        for (index, section) in sections.enumerated() {
            let number = index + 1
            #expect(section.hasPrefix(expected[index] + "\n"))
            let failing = fatal && number == monitoring.command
            let lost = failing && monitoring.fault != .scan
            let code = number == monitoring.command && fatal || number == 4 && !fatal ? monitoring.status : 0
            #expect(section.contains("[exit ") == !lost)
            if !lost { #expect(section.contains("[exit \(code)]")) }
            if failing {
                let category = monitoring.fault == .collection ? "collection" : "membership"
                #expect(section.contains("[monitor fatal category=\(category) "))
                #expect(section.contains("[command failed:"))
            } else if !fatal && [1, 2, 4].contains(number) {
                #expect(section.contains("[monitor recovered leader="))
                #expect(section.contains("discarded=1 recovered=1 max=1 member=77"))
            } else { #expect(!section.contains("[monitor ")) }
            if number > 2 {
                let step = try #require(run.steps[ids[number - 3]])
                #expect(step.exitCode == (lost ? nil : Int32(code)))
                let range = try #require(step.outputRange)
                let output = number == 4 && fatal ? (code == 0 ? "" : "partial") : "processed \(names[number - 3])\n"
                #expect(data.subdata(in: range) == Data(output.utf8))
            }
        }
        #expect(run.steps.count == max(0, expected.count - 2))
        if !fatal {
            #expect(run.outcomes[ids[0]] == .completedUnverified)
            #expect(run.outcomes[ids[2]] == .upgraded(to: "2"))
            #expect(log.fields("upgrade.end")["upgraded"] == .int(monitoring.status == 0 ? 2 : 1))
            #expect(log.fields("upgrade.step")["exit"] == .int(0))
            if monitoring.status != 0 {
                // Plain process output is not an Error: or Warning: diagnostic.
                #expect(run.outcomes[ids[1]] == .failed("Homebrew exited with status 7."))
            } else { #expect(run.outcomes[ids[1]] == .upgraded(to: "2")) }
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while notifier.results.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
            #expect(notifier.results.count == 1)
            #expect(notifier.results.first?.0 == run.displayedSummary)
            #expect(notifier.results.first?.1 == (monitoring.status != 0))
        }
        return
    }
    if terminal {
        guard case .terminal = run.route else { Issue.record("Expected Terminal route"); return }
        #expect(run.terminalState == .completed)
        #expect(run.steps.count == 3 && run.problem == nil)
        #expect(try transcript.terminalHandoffs().isEmpty)
    } else { try #require(run.route == .silent) }
    let marker = root.appendingPathComponent("calls")
    if missingBefore || missingAfter {
        #expect(run.steps[ids[0]]?.cask?.after?.managed == .verified(version: "2"))
        #expect(run.outcomes[ids[0]] == .completedUnverified)
        #expect(run.decisionReasons[ids[0]] == "invalid-evidence")
        return
    }
    if scenario == .quitRetry {
        let scope = try #require(controller.retryScope)
        let hold = root.appendingPathComponent("hold")
        try Data().write(to: hold)
        try FileManager.default.removeItem(at: marker)
        let retry = Task { await controller.upgrade(scope) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        let waiting = root.appendingPathComponent("waiting")
        while !FileManager.default.fileExists(atPath: waiting.path) && ContinuousClock.now < deadline { await Task.yield() }
        #expect(FileManager.default.fileExists(atPath: waiting.path))
        var quitFinished = false
        let quit = Task { await controller.prepareForQuit(); quitFinished = true }
        while controller.upgradeRun?.cancelled != true && ContinuousClock.now < deadline { await Task.yield() }
        #expect(controller.upgradeRun?.cancelled == true && !quitFinished && controller.upgradeNeedsQuitWait)
        try FileManager.default.removeItem(at: hold)
        await retry.value
        await quit.value
        #expect(quitFinished && controller.upgradeRun?.phase == .finished)
        #expect(controller.upgradeRun?.terminalState == nil)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(try transcript.terminalHandoffs().isEmpty)
        return
    }
    if scenario == .blankPrimary {
        let calls = try String(contentsOf: marker, encoding: .utf8)
        #expect(calls == "synthetic-a\nsynthetic-b\nsynthetic-c\n")
        #expect(run.steps.values.allSatisfy { $0.cask == nil })
        #expect(run.outcomes[ids[0]] == .upgraded(to: "2"))
        #expect(run.outcomes[ids[1]] == .nothingToUpgrade(nil))
        return
    }
    if scenario != .mixed && scenario != .terminalMixed {
        if scenario == .single {
            #expect(run.displayedSummary == "synthetic-c is already up to date.")
            #expect(controller.state.watched[0].skippedRelease != nil)
            #expect(controller.state.watched[1].alertPendingSince != nil)
            #expect(controller.state.watched[2].alertPendingSince == nil)
            return
        }
        if scenario == .commandSync || scenario == .settledThrow {
            #expect(run.problem != nil && run.steps.count == 1)
            #expect(run.steps[ids[0]]?.cask?.after?.managed == .verified(version: "2"))
            #expect(run.outcomes[ids[0]] == .completedUnverified)
            return
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        if scenario == .stop || scenario == .headerFailure {
            #expect(run.steps.isEmpty && run.problem != nil)
            #expect(run.outcomes[ids[0]] == .notAttempted)
            return
        }
        #expect(run.outcomes[ids[0]] == .alreadyCurrent)
        if scenario == .syncFailure || scenario == .appendFailure {
            #expect(run.steps.count == 1 && run.problem != nil && run.preparationRetry)
            #expect(controller.retryTargets.map(\.name) == ids.dropFirst().map(\.name))
            #expect(run.outcomes[ids[1]] == .notAttempted)
            return
        }
        #expect(run.steps.count == 3 && run.problem == nil)
        #expect(run.displayedSummary == "Upgraded 0 of 3. 3 unchanged.")
        if let broken {
            await broken.flush()
            #expect(broken.lastWriteError != nil)
        } else {
            #expect(log.fields("upgrade.end")["unchanged"] == .int(3))
            #expect(log.fields("upgrade.step")["reason"] == .string("current-at-launch"))
            #expect(log.fields("upgrade.step")["ms"] == nil && log.fields("upgrade.step")["exit"] == nil)
        }
        if scenario == .saveFailure {
            #expect(controller.persistenceIssue == .saveFailure)
            #expect(controller.state.watched[2].installed?.version == "1")
        } else {
            #expect(controller.state.watched[2].alertPendingSince == nil)
            #expect(controller.state.watched[1].alertPendingSince != nil)
            #expect(controller.state.watched[1].isAmber)
        }
        return
    }
    let calls = try String(contentsOf: marker, encoding: .utf8)
    let bytes = try Data(contentsOf: #require(run.logURL))
    let text = String(decoding: bytes, as: UTF8.self)
    #expect(text.contains("synthetic-b: Already up to date"))
    #expect(!text.contains("$ brew upgrade --yes --cask synthetic-b"))
    let skipped = try #require(run.steps[ids[1]])
    #expect(!skipped.started && skipped.seconds == nil && skipped.outputRange == nil && skipped.diagnostic == nil && skipped.exitCode == nil)
    for index in [0, 2] {
        let range = try #require(run.steps[ids[index]]?.outputRange)
        #expect(String(decoding: bytes[range], as: UTF8.self) == "processed \(names[index])" + (terminal ? "\r\n" : "\n"))
    }
    #expect(log.fields("upgrade.end")["upgraded"] == .int(1))
    #expect(log.fields("upgrade.end")["unchanged"] == .int(1))
    #expect(log.fields("upgrade.end")["unverified"] == .int(1))
    #expect(log.fields("upgrade.step")["shortAfter"] == .string("2"))
    #expect(run.steps[ids[0]]?.logFields()["managedOnly"] == .bool(true))
    #expect(!calls.contains("synthetic-b"))
    #expect(run.outcomes[ids[0]] != .upgraded(to: "2"))
    #expect(calls == "synthetic-a\nsynthetic-c\n")
    #expect(run.outcomes[ids[0]] == .completedUnverified)
    #expect(run.outcomes[ids[1]]?.rowText == "Already up to date")
    #expect(run.outcomes[ids[2]] == .upgraded(to: "2"))
}
