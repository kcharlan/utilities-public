import Foundation
import Observation

public protocol Notifier: Sendable {
    func syncAlert(_ digest: AlertDigest?, delivery: AlertDelivery) async
    @MainActor func publishAlert(_ digest: AlertDigest?, delivery: AlertDelivery) -> Task<Void, Never>
    func alertWasCleared() async -> Bool
    func requestAuthorization() async
    @MainActor func postUpgradeResult(_ summary: String, sound: Bool) async
    @MainActor func invalidateUpgradeResult()
}
public extension Notifier {
    func syncAlert(_ digest: AlertDigest?, delivery: AlertDelivery) async {}
    @MainActor func publishAlert(_ digest: AlertDigest?, delivery: AlertDelivery) -> Task<Void, Never> {
        Task { await syncAlert(digest, delivery: delivery) }
    }
    func alertWasCleared() async -> Bool { false }
    func requestAuthorization() async {}
    @MainActor func postUpgradeResult(_ summary: String, sound: Bool) async {}
    @MainActor func invalidateUpgradeResult() {}
}

public struct Suggestion: Equatable, Sendable {
    public let name: PackageName
    public let kind: PackageKind
    public let installed: Bool
}

public enum PersistenceIssue: Sendable { case recoveryWarning, loadFailure, saveFailure }

public enum AutomaticCheckSchedule: Equatable, Sendable {
    case blocked, checking, ready
    case scheduled(Date)
    case waitingForNetwork(notBefore: Date?)
}

@MainActor @Observable public final class WatchController {
    public private(set) var state: AppState
    public private(set) var persistenceError: String?
    public private(set) var persistenceIssue: PersistenceIssue?
    public private(set) var networkAvailable: Bool
    public private(set) var canSave: Bool
    public private(set) var isChecking = false
    public private(set) var results: [LookupResult] = []
    private var searchGeneration = UUID()
    private let scheduler = LookupScheduler()
    public private(set) var tapIndex: TapIndex
    public private(set) var tapCheckFailures = 0
    public private(set) var tapUncheckable = 0
    public private(set) var installedNames: [PackageKind: Set<PackageName>] = [:]
    private let taps: @Sendable () -> TapIndex
    private var tapListings: [PackageKind: [PackageName: Listing]] = [:]
    private var combinedCatalog: Catalog?
    private var pendingIdentities: Set<PackageName> = []
    private var resolver: PackageResolver {
        PackageResolver(client: client, tapClient: TapClient(transport: transport, cache: cache), taps: tapIndex)
    }
    public private(set) var catalog: Catalog?
    public private(set) var others: [OtherUpdate] = []
    public var upgradeTargets: [Listing] { targets(reinstall: false) }
    public var reinstallTargets: [Listing] { targets(reinstall: true) }
    private func targets(reinstall: Bool) -> [Listing] {
        let watched = state.watched.compactMap { entry -> Listing? in
            guard entry.isAmber, let installed = entry.installed, let listing = entry.lastListing,
                  installed.needsReinstall(for: listing) == reinstall else { return nil }
            return listing
        }
        var seen = Set<PackageID>()
        let otherTargets = others.filter { $0.installed.needsReinstall(for: $0.listing) == reinstall }
        return (watched + otherTargets.map(\.listing)).filter {
            seen.insert(PackageID(kind: $0.kind, name: $0.name)).inserted
        }.sorted {
            if $0.kind != $1.kind { return $0.kind == .formula }
            return $0.name.rawValue < $1.name.rawValue
        }
    }
    public private(set) var isRefreshingCatalog = false
    public private(set) var catalogWriteError: String?
    /// Why the most recent catalog refresh failed; cleared by the next success.
    public private(set) var catalogRefreshError: String?
    /// Installed self-updating casks left out of Other updates because their
    /// real version can't be read and `includeSelfUpdating` is off.
    public private(set) var hiddenSelfUpdatingCount = 0
    public var amberCount: Int { state.watched.filter(\.isAmber).count }
    /// Follows the Other updates list when enabled; viewing the list never clears it.
    public var badgedOtherCount: Int { state.badgeOtherUpdates ? others.count : 0 }
    public var nextAutomaticCheck: AutomaticCheckSchedule {
        guard canSave else { return .blocked }
        guard !isChecking else { return .checking }
        if !networkAvailable {
            let deadline = watchCheckDeadline(reconnecting: true).flatMap { $0 > now() ? $0 : nil }
            return .waitingForNetwork(notBefore: deadline)
        }
        if let deadline = watchCheckDeadline(), deadline > now() { return .scheduled(deadline) }
        return .ready
    }

    private let transport: any HTTPTransport
    private let installed: (any InstalledReading)?
    private var installedUpdates: [OtherUpdate] = []
    private var installationCapture: InstallationCapture?
    private var latestInstallationCaptureID: UUID?
    private var installedCallers = 0
    private var targetedVersions: [PackageKind: [PackageName: TargetedInstallation]] = [:]
    private var installationRevision = 0
    private let store: WatchStore
    private let brewGate: (any BrewConfirming)?
    private let upgrader: (any BrewUpgrading)?
    private let terminalRecovery: (any TerminalRecovering)?
    private let upgradePoll: @Sendable () async -> Void
    public private(set) var upgradeRun: UpgradeRun?
    private var upgradeBusy = false
    private var quitWaiters: [CheckedContinuation<Void, Never>] = []
    public private(set) var panelVisible = false
    private var panelGeneration = UUID()
    public func setPanelVisible(_ visible: Bool) {
        if panelVisible != visible { panelGeneration = UUID() }
        panelVisible = visible
        if visible { notifier.invalidateUpgradeResult() }
    }
    private var upgradeRecoveryPending: Bool
    public private(set) var terminalRecoveries: [TerminalRecovery] = []
    public private(set) var recoveredLogURL: URL?
    public private(set) var terminalRecoveryProblem: String?
    public var upgradeAvailable: Bool { upgrader != nil }
    public var brewBusy: Bool { upgradeBusy || upgradeRecoveryPending }
    public var retryTargets: [Listing] {
        guard let run = upgradeRun, run.phase == .finished else { return [] }
        if case .reinstall = run.scope { return [] }
        let candidates: [UpgradeTarget]
        if run.preparationRetry { candidates = run.targets.filter { run.steps[$0.id]?.cask?.skipped != true } }
        else { candidates = run.targets.filter { target in
            guard target.id.kind == .cask, let outcome = run.outcomes[target.id] else { return false }
            switch outcome { case .failed, .needsPassword: return true; default: return false }
        } }
        return candidates.filter { target in
            installedNames[target.id.kind]?.contains(target.id.name) == true ||
            state.watched.contains { $0.name == target.id.name && $0.kind == target.id.kind && $0.installed != nil } ||
            others.contains { $0.listing.name == target.id.name && $0.listing.kind == target.id.kind }
        }.map(\.listing)
    }
    public var retryAvailable: Bool { !retryTargets.isEmpty }
    public var retryScope: UpgradeScope? {
        guard retryAvailable, let run = upgradeRun else { return nil }
        return .retry(run.id)
    }
    public var canStartUpgrade: Bool {
        upgradeAvailable && canSave && !isChecking && !isRefreshingCatalog && !upgradeBusy && !upgradeRecoveryPending
    }
    public var brewGateAvailable: Bool { brewGate?.isAvailable ?? false }
    private var gateActive: Bool { state.confirmWithBrew && (brewGate?.isAvailable ?? false) }
    public private(set) var brewCheckProblem: String?
    private let log: any EventLogging
    private var versionDiagnostics = VersionDiagnostics()

    private func observeWatches() {
        for entry in state.watched {
            guard let listing = entry.lastListing else { continue }
            versionDiagnostics.observe(listing, previous: entry.installed?.source == .appBundle ? nil : entry.installed?.version ?? entry.lastSeenRelease?.displayVersion, log: log)
        }
    }
    private let notifier: any Notifier
    private var alertQueue: Task<Void, Never>?
    @discardableResult private func enqueueAlert(_ delivery: AlertDelivery) -> Task<Void, Never> {
        let digest = alertDigest(for: state.watched), previous = alertQueue
        if delivery != .keepCurrent, let digest { log.record("alert.enqueue", ["delivery": .string(String(describing: delivery)), "names": .list(digest.names.map(\.rawValue)), "title": .string(digest.title)]) }
        let deliveryTask = notifier.publishAlert(digest, delivery: delivery)
        let next = Task { await previous?.value; await deliveryTask.value }
        alertQueue = next
        return next
    }
    public func alertQueueDrained() async { await alertQueue?.value }
    private let now: () -> Date
    private var cache: ListingCache
    private var client: HomebrewClient
    private var generations: [PackageName: UUID]
    private var pendingAdds: Set<PackageName> = []
    private let catalogClient: CatalogClient?
    private var lastCatalogAttempt: Date?
    /// Each launch refreshes the catalog once, however recent the saved fetch is.
    private var launchCatalogRefreshDone = false
    private var lastCheckAttempt: Date?
    private var lastFailedSave: Date?
    private var retryWatchesOnReconnect = false

    public convenience init(transport: any HTTPTransport, installed: (any InstalledReading)?, store: WatchStore,
                notifier: any Notifier, now: @escaping () -> Date = Date.init,
                catalogClient: CatalogClient? = nil, networkAvailable: Bool = true, taps: @escaping @Sendable () -> TapIndex = { .empty }, brewGate: (any BrewConfirming)? = nil, log: any EventLogging = NoEventLog(), upgrader: (any BrewUpgrading)? = nil, terminalRecovery: (any TerminalRecovering)? = nil, upgradePoll: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(2)) }) {
        self.init(transport: transport, installed: installed, store: store, notifier: notifier, now: now,
                  catalogClient: catalogClient, networkAvailable: networkAvailable, initialCache: nil, taps: taps, brewGate: brewGate, log: log, upgrader: upgrader, terminalRecovery: terminalRecovery, upgradePoll: upgradePoll)
    }

    init(transport: any HTTPTransport, installed: (any InstalledReading)?, store: WatchStore,
         notifier: any Notifier, now: @escaping () -> Date = Date.init,
         catalogClient: CatalogClient? = nil, networkAvailable: Bool = true, initialCache: ListingCache?, taps: @escaping @Sendable () -> TapIndex = { .empty }, brewGate: (any BrewConfirming)? = nil, log: any EventLogging = NoEventLog(), upgrader: (any BrewUpgrading)? = nil, terminalRecovery: (any TerminalRecovering)? = nil, upgradePoll: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(2)) }) {
        let load = store.load()
        state = load.state; persistenceError = load.problem; canSave = load.canSave
        persistenceIssue = load.problem == nil ? nil : (load.canSave ? .recoveryWarning : .loadFailure)
        self.networkAvailable = networkAvailable
        self.transport = transport; self.installed = installed; self.store = store
        self.notifier = notifier; self.now = now; self.brewGate = brewGate; self.log = log; self.upgrader = upgrader
        self.terminalRecovery = terminalRecovery ?? upgrader
        self.upgradeRecoveryPending = (terminalRecovery ?? upgrader) != nil
        self.upgradePoll = upgradePoll
        self.catalogClient = catalogClient
        self.taps = taps; tapIndex = taps()
        let cache = initialCache ?? ListingCache(entries: load.state.listingCache)
        self.cache = cache; client = HomebrewClient(transport: transport, cache: cache)
        generations = Dictionary(uniqueKeysWithValues: load.state.watched.map { ($0.name, UUID()) })
        observeWatches()
        if let problem = load.problem { log.record("state.problem", ["kind": .string(load.canSave ? "recoveryWarning" : "loadFailure"), "message": .string(problem)]) }
    }

    public func retryLoad() {
        guard !isChecking, !isRefreshingCatalog, pendingAdds.isEmpty else { return }
        let load = store.load()
        state = load.state; persistenceError = load.problem; canSave = load.canSave
        persistenceIssue = load.problem == nil ? nil : (load.canSave ? .recoveryWarning : .loadFailure)
        if let problem = load.problem { log.record("state.problem", ["kind": .string(load.canSave ? "recoveryWarning" : "loadFailure"), "message": .string(problem)]) }
        cache = ListingCache(entries: load.state.listingCache)
        client = HomebrewClient(transport: transport, cache: cache)
        generations = Dictionary(uniqueKeysWithValues: load.state.watched.map { ($0.name, UUID()) })
        observeWatches()
        installationCapture = nil
        targetedVersions = [:]
        recomputeOthers()
        reconcileAlert()
        Task { await self.refreshInstalled() }
    }

    public func reconcileAlert() { if canSave { enqueueAlert(.keepCurrent) } }
    public func recoverTerminalHandoffs() async {
        guard upgradeRecoveryPending, !upgradeBusy, let recovery = terminalRecovery else { return }
        upgradeBusy = true
        defer { upgradeBusy = false }
        while true {
            do { terminalRecoveries = try await recovery.recoverTerminalHandoffs(); break }
            catch { terminalRecoveryProblem = error.localizedDescription; await upgradePoll() }
        }
        resumeQuitWaitersIfSafe()
        while !terminalRecoveries.isEmpty {
            var remaining: [TerminalRecovery] = []
            for recovered in terminalRecoveries {
                let current: TerminalRecovery
                do { current = try await recovery.terminalRecoveryProgress(recovered) }
                catch {
                    terminalRecoveryProblem = error.localizedDescription
                    remaining.append(TerminalRecovery(name: recovered.name, logURL: recovered.logURL, state: .unresolved, problem: error.localizedDescription))
                    continue
                }
                if [TerminalHandoffState.pending, .busy, .unresolved].contains(current.state) {
                    remaining.append(current)
                } else {
                    recoveredLogURL = current.logURL
                    let reconciled = await reconcileAfterUpgrade()
                    if !reconciled && installed == nil { terminalRecoveryProblem = "Couldn't refresh installed packages." }
                    do { try await recovery.finishTerminalRecovery(current) }
                    catch { terminalRecoveryProblem = error.localizedDescription; remaining.append(current) }
                }
            }
            terminalRecoveries = remaining
            resumeQuitWaitersIfSafe()
            if !remaining.isEmpty { await upgradePoll() }
        }
        upgradeRecoveryPending = false
        if installed != nil { terminalRecoveryProblem = nil }
        resumeQuitWaitersIfSafe()
    }
    public func stopUpgrade() {
        guard let run = upgradeRun, run.phase == .running else { return }
        run.cancelled = true
        upgrader?.interrupt(run)
    }
    public func prepareForQuit() async {
        guard upgradeNeedsQuitWait else { return }
        if let run = upgradeRun, run.phase != .inTerminal { run.cancelled = true }
        await withCheckedContinuation { quitWaiters.append($0) }
    }
    public var upgradeNeedsQuitWait: Bool {
        if upgradeRecoveryPending {
            if terminalRecoveries.isEmpty { return true }
            return terminalRecoveries.contains { [.pending, .unresolved].contains($0.state) }
        }
        guard upgradeBusy, let run = upgradeRun, run.phase != .finished else { return false }
        if run.phase != .inTerminal { return true }
        return run.terminalState == nil || run.terminalState == .pending || run.terminalState == .unresolved
    }
    private func resumeQuitWaitersIfSafe() {
        guard !upgradeNeedsQuitWait else { return }
        let waiters = quitWaiters; quitWaiters = []
        for waiter in waiters { waiter.resume() }
    }
    public func dismissUpgradeResult() {
        if !upgradeBusy, upgradeRun?.phase == .finished {
            notifier.invalidateUpgradeResult()
            upgradeRun = nil
        }
    }
    public func upgrade(_ scope: UpgradeScope) async {
        guard canStartUpgrade, let upgrader else { return }
        let selected: [Listing]
        let isRetry: Bool
        if case .retry(let id) = scope {
            guard upgradeRun?.id == id, upgradeRun?.phase == .finished else { return }
            isRetry = true
        } else { isRetry = false }
        let preparationRetry = upgradeRun?.preparationRetry ?? false
        let terminalRetry = isRetry && !preparationRetry
        switch scope {
        case .all: selected = upgradeTargets
        case .package(let id): selected = upgradeTargets.filter { $0.kind == id.kind && $0.name == id.name }
        case .reinstall(let id): selected = reinstallTargets.filter { $0.kind == id.kind && $0.name == id.name }
        case .retry: selected = retryTargets
        }
        guard !selected.isEmpty else {
            if isRetry {
                notifier.invalidateUpgradeResult()
                let run = UpgradeRun(scope: scope, targets: [], startedAt: now())
                run.problem = "No selected packages are still installed."
                run.phase = .finished; upgradeRun = run
            }
            return
        }
        upgradeBusy = true
        defer {
            upgradeBusy = false
            let waiters = quitWaiters; quitWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        notifier.invalidateUpgradeResult()
        let run = UpgradeRun(scope: scope, targets: selected.map { UpgradeTarget(listing: $0, baseline: .identityUnverified) }, startedAt: now())
        upgradeRun = run
        var admitted: [UpgradeTarget] = []
        var otherPrefix: Set<PackageID> = []
        for listing in selected {
            let evidence = await upgrader.observe(PackageID(kind: listing.kind, name: listing.name))
            if evidence.installedInOtherPrefix { otherPrefix.insert(PackageID(kind: listing.kind, name: listing.name)) }
            admitted.append(UpgradeTarget(listing: listing, baseline: evidence.observation, caskfile: evidence.caskfile, versionScheme: evidence.versionScheme))
        }
        run.installAdmission(admitted)
        for target in admitted where !target.isAdmitted {
            let reason: String
            switch target.baseline {
            case .absent: reason = otherPrefix.contains(target.id) ? "Installed in another Homebrew prefix. Use that installation's brew command to upgrade it." : "The installation is absent."
            case .differentIdentity: reason = otherPrefix.contains(target.id) ? "Installed in another Homebrew prefix. Use that installation's brew command to upgrade it." : "The installation has a different identity."
            case .identityUnverified: reason = "The target installation couldn't be verified."
            case .verified:
                reason = target.id.kind == .cask && target.caskfile == nil ? "Couldn't verify an installed caskfile. Repair or inspect the installation with Homebrew before retrying." : "The target installation couldn't be verified."
            }
            run.outcomes[target.id] = .failed(reason)
        }
        let scopeName: String
        switch scope { case .all: scopeName = "all"; case .reinstall: scopeName = "reinstall"; case .package: scopeName = "package"; case .retry: scopeName = "retry" }
        log.record("upgrade.start", ["scope": .string(scopeName), "packages": .list(admitted.map { "\($0.id.kind.rawValue):\($0.id.name.rawValue)" })])
        if isRetry && admitted.allSatisfy({ $0.baseline == .absent && !otherPrefix.contains($0.id) }) {
            run.problem = "No selected packages are still installed."
            run.phase = .finished
        } else if !run.cancelled, admitted.contains(where: \.isAdmitted) {
            await executeUpgrade(run, admitted: admitted, terminalRetry: terminalRetry, upgrader: upgrader)
        } else { run.phase = .finished }
        let results = run.targets.map { ($0.id.name, run.outcomes[$0.id] ?? .notAttempted) }
        let summary = UpgradeSummary.format(results, problem: run.problem)
        for target in run.targets {
            var fields: [String: LogValue] = ["name": .string(target.id.name.rawValue), "kind": .string(target.id.kind.rawValue), "outcome": .string((run.outcomes[target.id] ?? .notAttempted).rowText)]
            if let step = run.steps[target.id] {
                fields.merge(step.logFields()) { _, new in new }
                if let exit = step.exitCode { fields["exit"] = .int(Int(exit)) }
                if run.route == .silent, let seconds = step.seconds { fields["ms"] = .int(Int(seconds * 1000)) }
            }
            fields["reason"] = .string(run.decisionReasons[target.id] ?? "no-step")
            log.record("upgrade.step", fields)
        }
        var end: [String: LogValue] = ["ms": .int(max(0, Int(now().timeIntervalSince(run.startedAt) * 1000))), "summary": .string(summary), "targets": .int(run.targets.count)]
        var counts: [String: Int] = ["upgraded": 0, "failed": 0, "password": 0, "unverified": 0, "unchanged": 0, "notAttempted": 0]
        for outcome in run.outcomes.values {
            let key: String
            switch outcome {
            case .upgraded: key = "upgraded"
            case .failed: key = "failed"
            case .needsPassword: key = "password"
            case .completedUnverified: key = "unverified"
            case .nothingToUpgrade, .alreadyCurrent: key = "unchanged"
            case .notAttempted: key = "notAttempted"
            }
            counts[key, default: 0] += 1
        }
        for (key, value) in counts { end[key] = .int(value) }
        if let problem = run.problem { end["problem"] = .string(problem) }
        if let url = run.logURL { end["log"] = .string(url.lastPathComponent) }
        log.record("upgrade.end", end)
        if !panelVisible {
            let sound = run.problem != nil || run.outcomes.values.contains { if case .failed = $0 { true } else if case .needsPassword = $0 { true } else { false } }
            let generation = panelGeneration
            Task { [weak self] in
                guard let self, self.upgradeRun?.id == run.id, !self.panelVisible, self.panelGeneration == generation else { return }
                await self.notifier.postUpgradeResult(run.displayedSummary, sound: sound)
            }
        }
    }
    private func executeUpgrade(_ run: UpgradeRun, admitted: [UpgradeTarget], terminalRetry: Bool, upgrader: any BrewUpgrading) async {
        var stage = "Couldn't create the upgrade log"
        do {
            try await upgrader.beginRun(run)
            guard !run.cancelled else { try upgrader.finishRun(run); return }
            stage = "Couldn't update Homebrew"
            let update = try await upgrader.update(run)
            guard update.started, update.exitCode == 0, !update.interrupted, !update.timedOut else {
                run.problem = "Couldn't update Homebrew: \(update.diagnostic ?? "Homebrew did not complete successfully.")"
                try upgrader.finishRun(run); return
            }
            guard !run.cancelled else { try upgrader.finishRun(run); return }
            let route: UpgradeRoute = terminalRetry || run.isReinstall ? .terminal(package: nil, reason: nil) : try await upgrader.route(run)
            run.route = route
            var fields: [String: LogValue] = [:]
            switch route {
            case .silent: fields["route"] = .string("silent")
            case .terminal(let package, let reason):
                fields["route"] = .string("terminal")
                if let package { fields["package"] = .string("\(package.kind.rawValue):\(package.name.rawValue)") }
                if let reason { fields["reason"] = .string(reason) }
            }
            log.record("upgrade.route", fields)
            guard !run.cancelled else { try upgrader.finishRun(run); return }
            if route == .silent {
                stage = "Couldn't complete the upgrade"
                run.phase = .running
                for (index, target) in admitted.enumerated() where target.isAdmitted {
                    guard !run.cancelled, run.problem == nil else { break }
                    run.currentIndex = index
                    let step = try await upgrader.upgrade(target, in: run)
                    run.steps[target.id] = step
                    if step.interrupted { run.cancelled = true }
                    let after = await upgrader.observe(target.id)
                    run.project(target, step: step, final: after, terminal: false)
                }
                _ = await finalizeUpgradeEvidence(run, admitted: admitted, terminal: false, upgrader: upgrader)
                try upgrader.finishRun(run)
            } else {
                stage = "Couldn't open Terminal"
                try await upgrader.startInTerminal(run)
                if run.cancelled && run.phase != .inTerminal { try upgrader.finishRun(run); return }
                resumeQuitWaitersIfSafe()
                while true {
                    if let state = run.terminalState, ![TerminalHandoffState.pending, .busy, .unresolved].contains(state) {
                        _ = await finalizeUpgradeEvidence(run, admitted: admitted, terminal: true, upgrader: upgrader)
                        do { try await upgrader.finishTerminal(run); break }
                        catch { run.problem = error.localizedDescription }
                    }
                    await upgradePoll()
                    do { try await upgrader.terminalProgress(run); resumeQuitWaitersIfSafe() }
                    catch { run.problem = error.localizedDescription }
                }
            }
        } catch {
            if run.problem == nil { run.problem = "\(stage): \(error.localizedDescription)" }
            if stage == "Couldn't complete the upgrade" || !run.steps.isEmpty {
                _ = await finalizeUpgradeEvidence(run, admitted: admitted, terminal: false, upgrader: upgrader)
            }
            try? upgrader.finishRun(run)
            run.phase = .finished
        }
    }
    private func finalizeUpgradeEvidence(_ run: UpgradeRun, admitted: [UpgradeTarget], terminal: Bool, upgrader: any BrewUpgrading) async -> Bool {
        for target in admitted where target.isAdmitted {
            guard let step = run.steps[target.id] else { continue }
            let after = await upgrader.observe(target.id)
            run.project(target, step: step, final: after, terminal: terminal)
        }
        return await reconcileAfterUpgrade()
    }
    private func reconcileAfterUpgrade() async -> Bool {
        guard installed != nil else { return false }
        let watched = state.watched.compactMap { entry -> (PackageName, UUID?, Listing)? in
            entry.lastListing.map { (entry.name, generations[entry.name], $0) }
        }
        installationCapture = nil
        targetedVersions = [:]
        let snapshot = await refreshInstalled()
        let reader = installed
        let verified: [PackageName: VerifiedInstalledDisplay] = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var values: [PackageName: VerifiedInstalledDisplay] = [:]
                for (name, _, listing) in watched {
                    values[name] = reader?.verifiedDisplay(name, kind: listing.kind, listing: listing)
                }
                continuation.resume(returning: values)
            }
        }
        guard snapshot.captureID == latestInstallationCaptureID else {
            return await reconcileAfterUpgrade()
        }
        var candidate = state
        var changed: [(PackageName, String?, String?)] = []
        var cleared = false
        for (name, generation, listing) in watched {
            guard generations[name] == generation,
                  let index = candidate.watched.firstIndex(where: { $0.name == name }),
                  candidate.watched[index].lastListing == listing else { continue }
            let before = candidate.watched[index].installed?.version
            let local: InstalledVersion?
            switch verified[name] {
            case .installed(let value): local = value
            case .absent: local = nil
            default: continue
            }
            candidate.watched[index].installed = local
            if before != local?.version { changed.append((name, before, local?.version)) }
            if !candidate.watched[index].isAmber && candidate.watched[index].alertPendingSince != nil {
                candidate.watched[index].alertPendingSince = nil; cleared = true
            }
        }
        guard commit(candidate) else { return false }
        for (name, before, after) in changed {
            log.record("installed.changed", ["name": .string(name.rawValue), "from": .string(before ?? "none"), "to": .string(after ?? "none")])
        }
        if cleared { log.record("alert.ack", ["how": "upgrade"]); enqueueAlert(.keepCurrent) }
        return true
    }
    public func acknowledgeAlerts() {
        guard canSave, state.watched.contains(where: { $0.alertPendingSince != nil }) else { return }
        var candidate = state
        for index in candidate.watched.indices { candidate.watched[index].alertPendingSince = nil }
        if commit(candidate) { log.record("alert.ack", ["how": "acknowledgeAlerts"]); enqueueAlert(.keepCurrent) }
    }

    @discardableResult private func commit(_ candidate: AppState) -> Bool {
        guard canSave else { return false }
        var candidate = candidate
        let watched = Set(candidate.watched.map(\.name))
        candidate.listingCache = candidate.listingCache.filter { watched.contains($0.value.listing.name) }
        guard candidate != state else { return true }
        do {
            try store.save(candidate)
            state = candidate; persistenceError = nil; persistenceIssue = nil
            observeWatches()
            if !state.watched.contains(where: \.isAnnounced) { brewCheckProblem = nil }
            refreshSearchWatchState()
            recomputeOthers()
            return true
        } catch {
            persistenceError = "Couldn't save state: \(error.localizedDescription)"
            persistenceIssue = .saveFailure; lastFailedSave = now()
            log.record("state.problem", ["kind": "saveFailure", "message": .string(persistenceError ?? "")])
            return false
        }
    }

    /// Raw input may resolve a unique tap; a selected row must retain its source
    /// through this final lookup even if the official package has disappeared.
    public func add(_ name: PackageName, kind: PackageKind?, exactSource: Bool = false) async {
        guard canSave, !state.watched.contains(where: { $0.name == name }), !pendingAdds.contains(name) else { return }
        pendingAdds.insert(name)
        let search = searchGeneration
        var reserved: PackageName?
        defer {
            pendingAdds.remove(name)
            if let reserved { pendingIdentities.remove(reserved) }
        }
        var entry = WatchEntry(name: name, kind: kind)
        var found: Listing?
        var installation = InstalledSnapshot()
        do {
            let resolver = self.resolver
            let listing = try await scheduler.run {
                let kinds = kind.map(KindPreference.init) ?? .auto
                return try await exactSource ? resolver.lookup(name, kinds: kinds) : resolver.resolveBare(name, kinds: kinds)
            }
            // Resolve first, then reserve the canonical identity without suspending.
            guard canSave, !state.watched.contains(where: { $0.name == listing.name }),
                  !pendingIdentities.contains(listing.name) else { return }
            pendingIdentities.insert(listing.name); reserved = listing.name
            entry = WatchEntry(name: listing.name, kind: listing.kind)
            found = listing
            installation = await lookupInstalled([listing])
        } catch {
            let message = (error as? LookupError)?.rowMessage ?? "Couldn't reach Homebrew."
            if name.tap == nil {
                if searchGeneration == search {
                    results.removeAll { result in
                        switch result {
                        case .failed(let value, _), .notFound(let value): value == name
                        case .found(let listing, _, _): listing.name == name
                        case .invalid: false
                        }
                    }
                    results.append(.failed(name, message))
                }
                return
            }
            guard !pendingIdentities.contains(name) else { return }
            pendingIdentities.insert(name); reserved = name
            entry.lastError = message
        }
        let snapshot = cache.snapshot()
        guard canSave, !state.watched.contains(where: { $0.name == entry.name }) else { return }
        if let listing = found {
            entry = evaluate(entry, listing: listing, installed: installation.installed(entry.name, kind: listing.kind)).0
        }
        var candidate = state
        candidate.watched.append(entry)
        candidate.listingCache = snapshot
        if commit(candidate) {
            generations[entry.name] = UUID()
            log.record("watch.add", ["name": .string(entry.name.rawValue)])
            await notifier.requestAuthorization()
        }
    }

    public func remove(_ name: PackageName) -> (entry: WatchEntry, index: Int)? {
        guard canSave, let index = state.watched.firstIndex(where: { $0.name == name }) else { return nil }
        var candidate = state
        var entry = candidate.watched.remove(at: index)
        let wasPending = entry.alertPendingSince != nil
        entry.alertPendingSince = nil
        guard commit(candidate) else { return nil }
        if wasPending { log.record("alert.ack", ["how": "remove"]); enqueueAlert(.keepCurrent) }
        log.record("watch.remove", ["name": .string(name.rawValue)])
        generations.removeValue(forKey: name)
        // Replace the cache boundary synchronously: in-flight lookups can finish
        // into their old actor, but cannot resurrect a removed watch's ETag.
        cache = ListingCache(entries: state.listingCache)
        client = HomebrewClient(transport: transport, cache: cache)
        return (entry, index)
    }
    @discardableResult public func restore(_ entry: WatchEntry, at index: Int) -> Bool {
        guard canSave, !state.watched.contains(where: { $0.name == entry.name }) else { return false }
        var candidate = state
        candidate.watched.insert(entry, at: min(max(index, 0), candidate.watched.count))
        guard commit(candidate) else { return false }
        generations[entry.name] = UUID()
        log.record("watch.add", ["name": .string(entry.name.rawValue)])
        return true
    }
    public func skip(_ name: PackageName) {
        guard canSave, let index = state.watched.firstIndex(where: { $0.name == name }),
              let listing = state.watched[index].lastListing else { return }
        var candidate = state
        let wasPending = candidate.watched[index].alertPendingSince != nil
        candidate.watched[index].pendingRelease = nil; candidate.watched[index].announcedSince = nil
        candidate.watched[index].skippedRelease = ReleaseID(listing)
        candidate.watched[index].unseenRelease = false
        candidate.watched[index].alertPendingSince = nil
        if commit(candidate) {
            log.record("watch.skip", ["name": .string(name.rawValue)])
            if wasPending { log.record("alert.ack", ["how": "skip"]); enqueueAlert(.keepCurrent) }
        }
    }
    public func popoverClosed() {
        guard canSave else { return }
        var candidate = state
        let wasPending = candidate.watched.contains { $0.alertPendingSince != nil }
        for index in candidate.watched.indices { candidate.watched[index].alertPendingSince = nil }
        for index in candidate.watched.indices where candidate.watched[index].installed == nil && !candidate.watched[index].isAnnounced {
            if let listing = candidate.watched[index].lastListing {
                candidate.watched[index].lastSeenRelease = ReleaseID(listing)
            }
            candidate.watched[index].unseenRelease = false
        }
        if commit(candidate), wasPending { log.record("alert.ack", ["how": "popoverClosed"]); enqueueAlert(.keepCurrent) }
    }
    public func setInterval(_ interval: CheckInterval) {
        guard canSave else { return }
        var candidate = state; candidate.interval = interval; if commit(candidate) { log.record("setting", ["key": "interval", "value": .int(interval.minutes)]) }
    }
    public func setCatalogInterval(_ interval: CheckInterval) {
        guard canSave else { return }
        var candidate = state; candidate.catalogInterval = interval; if commit(candidate) { log.record("setting", ["key": "catalogInterval", "value": .int(interval.minutes)]) }
    }
    public func setConfirmWithBrew(_ on: Bool) {
        guard canSave else { return }
        var candidate = state; candidate.confirmWithBrew = on
        if commit(candidate) { log.record("setting", ["key": "confirmWithBrew", "value": .bool(on)]) }
    }
    public func setAnnouncedInterval(_ interval: CheckInterval) {
        guard canSave else { return }
        var candidate = state; candidate.announcedInterval = interval
        if commit(candidate) { log.record("setting", ["key": "announcedInterval", "value": .int(interval.minutes)]) }
    }
    public func setIncludeSelfUpdating(_ on: Bool) {
        guard canSave else { return }
        var candidate = state; candidate.includeSelfUpdating = on; if commit(candidate) { log.record("setting", ["key": "includeSelfUpdating", "value": .bool(on)]) }
    }
    public func setBadgeOtherUpdates(_ on: Bool) {
        guard canSave else { return }
        var candidate = state; candidate.badgeOtherUpdates = on; if commit(candidate) { log.record("setting", ["key": "badgeOtherUpdates", "value": .bool(on)]) }
    }
    public func checkIfDue() async {
        guard networkAvailable,
              watchCheckDeadline().map({ $0 <= now() }) ?? true else { return }
        await checkNow(trigger: "scheduled")
    }

    /// All watch retry gates share this deadline, including its reconnect preview.
    private func watchCheckDeadline(reconnecting: Bool = false) -> Date? {
        let interval = watchInterval
        return [lastFailedSave,
         reconnecting && retryWatchesOnReconnect ? nil : lastCheckAttempt,
         retryWatchesOnReconnect ? nil : state.lastCheck]
            .compactMap { CheckSchedule.nextDue(lastCheck: $0, interval: interval, now: now()) }.max()
    }

    private var watchInterval: CheckInterval {
        gateActive && state.watched.contains(where: \.isAnnounced) && state.announcedInterval.minutes < state.interval.minutes ? state.announcedInterval : state.interval
    }

    private var automaticRequestsAllowed: Bool {
        networkAvailable && CheckSchedule.isDue(lastCheck: lastFailedSave, interval: state.interval, now: now())
    }

    /// The app starts with networkAvailable=false until its path monitor answers.
    /// Reconnection bypasses transport-failure backoff, never failed-save backoff.
    public func setNetworkAvailable(_ available: Bool) async {
        if networkAvailable != available { log.record("network", ["available": .bool(available)]) }
        let reconnect = !networkAvailable && available
        networkAvailable = available
        guard reconnect else { return }
        if retryWatchesOnReconnect { lastCheckAttempt = nil }
        lastCatalogAttempt = nil
        await scheduledTick()
    }

    private func recomputeOthers() {
        guard state.showOtherUpdates else { others = []; hiddenSelfUpdatingCount = 0; return }
        let watched = Set(state.watched.map(\.name))
        let candidates = installedUpdates.filter { !watched.contains($0.listing.name) }
        // Match `brew outdated`: a self-updating cask whose app can't be read only
        // has Homebrew's install record, which is often older than the real app.
        let unreadable = candidates.filter { $0.listing.autoUpdates && $0.installed.source == .caskroomFallback }
        hiddenSelfUpdatingCount = state.includeSelfUpdating ? 0 : unreadable.count
        others = state.includeSelfUpdating ? candidates : candidates.filter {
            !($0.listing.autoUpdates && $0.installed.source == .caskroomFallback)
        }
    }

    /// A group of overlapping callers shares one capture, plus at most one
    /// replacement for new listing metadata. Late metadata uses targeted reads.
    @discardableResult private func refreshInstalled(extraListings: [Listing] = []) async -> InstalledSnapshot {
        installedCallers += 1
        defer {
            installedCallers -= 1
            if installedCallers == 0 { installationCapture = nil; targetedVersions = [:] }
        }
        let requestedCatalog = combinedCatalog
        let listings = (combinedCatalog?.listings ?? []) + state.watched.compactMap(\.lastListing) + extraListings
        let requested = InstallationMetadata(listings)
        let needsCapture = installationCapture.map { !$0.replacement && !$0.metadata.covers(requested) } ?? true
        if needsCapture {
            let replacing = installationCapture != nil
            let installed = self.installed; let catalog = self.combinedCatalog
            let capture = InstallationCapture(metadata: requested, revision: installationRevision,
                catalogIdentity: catalog?.identity, replacement: replacing, task: Task.detached {
                    let snapshot = installed?.snapshot(listings: listings) ?? InstalledSnapshot()
                    let updates = catalog.map { otherUpdates(catalog: $0, snapshot: snapshot, watched: []) } ?? []
                    return (snapshot, updates)
                })
            installationCapture = capture
            latestInstallationCaptureID = capture.id
        }
        var capture = installationCapture!
        var result = await capture.task.value
        // Adopt newer work instead of restarting the scan that superseded us.
        if let newer = installationCapture, newer.id != capture.id {
            capture = newer
            result = await newer.task.value
        }
        var snapshot = result.0
        // A third caller may need a different cask's app artifacts. Resolve
        // just that metadata rather than beginning a third full receipt scan.
        let missing = requested.listings.values.flatMap { $0.values }.filter { !capture.metadata.contains($0) }
        if !missing.isEmpty {
            let targeted = await lookupInstalled(missing)
            for listing in missing {
                snapshot.versions[listing.kind, default: [:]][listing.name] = targeted.installed(listing.name, kind: listing.kind)
            }
        }
        var updates = result.1
        if capture.catalogIdentity != requestedCatalog?.identity {
            let adjusted = snapshot
            updates = await Task.detached {
                requestedCatalog.map { otherUpdates(catalog: $0, snapshot: adjusted, watched: []) } ?? []
            }.value
        }
        // Reconcile only after the last suspension. A missing-metadata read or
        // derived-list calculation may have yielded to a newer named lookup.
        var changedListings: [Listing] = []
        for versions in targetedVersions.values {
            for value in versions.values where value.revision > capture.revision && requested.contains(value.listing) {
                if snapshot.installed(value.listing.name, kind: value.listing.kind) != value.version,
                   let listing = requestedCatalog?.listing(for: value.listing.name, kind: value.listing.kind) {
                    changedListings.append(listing)
                }
                snapshot.versions[value.listing.kind, default: [:]][value.listing.name] = value.version
            }
        }
        if !changedListings.isEmpty {
            // Repair only affected names and the retained update rows, without
            // another full catalog calculation or a third filesystem scan.
            let changed = InstallationMetadata(changedListings)
            let retained = updates.filter { !changed.contains($0.listing) }.map(\.listing)
            updates = otherUpdates(catalog: Catalog(listings: retained + changedListings), snapshot: snapshot, watched: [])
        }
        if installationCapture?.id == capture.id, combinedCatalog?.identity == requestedCatalog?.identity {
            installedNames = snapshot.versions.mapValues { Set($0.keys) }
            installedUpdates = updates
            let watched = Set(state.watched.map(\.name))
            for (name, installed) in snapshot.versions[.cask] ?? [:] where !watched.contains(name) {
                if let listing = requestedCatalog?.listing(for: name, kind: .cask) {
                    versionDiagnostics.observe(listing, previous: installed.source == .appBundle ? nil : installed.version, log: log)
                }
            }
            recomputeOthers()
        }
        snapshot.captureID = capture.id
        return snapshot
    }

    private func lookupInstalled(_ listings: [Listing]) async -> InstalledSnapshot {
        let installed = self.installed
        // Order observations when they start, so an older blocked read cannot
        // replace the newer value already observed by another caller.
        installationRevision += 1
        let revision = installationRevision
        let snapshot = await Task.detached {
            var snapshot = InstalledSnapshot()
            for listing in listings {
                snapshot.versions[listing.kind, default: [:]][listing.name] = installed?.installed(
                    listing.name, kind: listing.kind, listing: listing)
            }
            return snapshot
        }.value
        if installedCallers > 0 {
            for listing in listings where (targetedVersions[listing.kind]?[listing.name]?.revision ?? -1) < revision {
                targetedVersions[listing.kind, default: [:]][listing.name] = TargetedInstallation(
                    listing: listing, version: snapshot.installed(listing.name, kind: listing.kind), revision: revision)
            }
        }
        return snapshot
    }

    public func hydrateCatalog() async {
        guard let catalogClient else { return }
        let cached = try? await catalogClient.cached()
        // A refresh may have completed while disk hydration was suspended.
        if catalog == nil { catalog = cached; rebuildCombinedCatalog() }
        await refreshInstalled()
    }

    /// Automatic refresh: once per launch, then on the Other updates interval.
    public func refreshCatalogIfDue() async { await refreshCatalog(manual: false) }

    /// The refresh button: checks watched packages and, when the catalog is older
    /// than Homebrew's API cache lifetime, Other updates too. It skips the network
    /// gate, since a path monitor can report offline while HTTP works.
    public func refreshNow() async {
        let taps = self.taps
        tapIndex = await Task.detached { taps() }.value
        async let watches: Void = checkNow()
        async let catalog: Void = refreshCatalog(manual: true, tapsAlreadyRefreshed: true)
        _ = await (watches, catalog)
    }

    private func catalogRefreshDue(manual: Bool) -> Bool {
        if catalog == nil { return true }
        guard let fetched = state.lastCatalogFetch else { return true }
        if manual {
            let current = now()
            return fetched > current || current.timeIntervalSince(fetched) >= CheckInterval.manualCatalogFreshness
        }
        return !launchCatalogRefreshDone || CheckSchedule.isDue(lastCheck: fetched, interval: state.catalogInterval, now: now())
    }

    private func refreshCatalog(manual: Bool, tapsAlreadyRefreshed: Bool = false) async {
        // Failed automatic attempts retry no sooner than the shortest check interval.
        let retryFloor = CheckInterval(minutes: CheckInterval.allowedMinutes.lowerBound)!
        guard canSave, !isRefreshingCatalog, !upgradeBusy, !upgradeRecoveryPending,
              manual || (automaticRequestsAllowed && CheckSchedule.isDue(lastCheck: lastCatalogAttempt, interval: retryFloor, now: now()))
        else { return }
        isRefreshingCatalog = true
        defer { isRefreshingCatalog = false }
        if catalog == nil { await hydrateCatalog() }
        guard manual || automaticRequestsAllowed, catalogRefreshDue(manual: manual) else { return }
        if !tapsAlreadyRefreshed {
            let taps = self.taps
            tapIndex = await Task.detached { taps() }.value
        }
        let started = Date()
        var revalidated = false
        defer { if catalogClient != nil || (installed != nil && !tapIndex.taps.isEmpty) { log.record("catalog.refresh", ["ms": .int(Int(Date().timeIntervalSince(started) * 1000)), "revalidated": .bool(revalidated), "error": .string(catalogRefreshError ?? catalogWriteError ?? ""), "others": .int(others.count), "tapFailures": .int(tapCheckFailures), "tapUncheckable": .int(tapUncheckable)]) } }
        lastCatalogAttempt = now()
        // Keep the discovery snapshot and its metadata replacement in the same
        // overlap group as watched checks, including across the tap HTTP awaits.
        installedCallers += 1
        defer {
            installedCallers -= 1
            if installedCallers == 0 { installationCapture = nil; targetedVersions = [:] }
        }
        if let catalogClient {
            do {
                let result = try await catalogClient.load()
                revalidated = result.revalidated
                catalogWriteError = result.cacheWriteError
                catalogRefreshError = result.refreshError
                // Merge only after the final await, preserving watch/settings commits made in flight.
                if result.revalidated {
                    var candidate = state
                    candidate.lastCatalogFetch = now()
                    // The other source still refreshes when saving the official timestamp fails.
                    if commit(candidate) {
                        launchCatalogRefreshDone = true
                        catalog = result.catalog
                        rebuildCombinedCatalog()
                    }
                } else {
                    catalog = result.catalog
                    rebuildCombinedCatalog()
                }
            } catch {
                // Existing content survives an offline or invalid first refresh. The attempt
                // clock bounds retries; only a successful persisted fetch advances the fetch time.
                catalogRefreshError = catalogRefreshMessage(error)
            }
        }
        await refreshTapListings()
        await refreshInstalled()
    }

    private func rebuildCombinedCatalog() {
        let values = (catalog?.listings ?? []) + tapListings.values.flatMap { $0.values }
        let combined = Catalog(listings: values)
        if combinedCatalog == nil || combined.listings != combinedCatalog?.listings {
            combinedCatalog = combined
        }
    }

    private func refreshTapListings() async {
        guard installed != nil, !tapIndex.taps.isEmpty || !tapListings.isEmpty else { return }
        let snapshot = await refreshInstalled()
        let resolver = self.resolver; let scheduler = self.scheduler
        let outcomes = await withTaskGroup(of: (PackageKind, PackageName, Result<Listing, LookupError>).self) { group in
            for (kind, values) in snapshot.versions {
                for name in values.keys where name.tap != nil {
                    group.addTask {
                        do {
                            let listing = try await scheduler.run { try await resolver.lookup(name, kinds: KindPreference(kind)) }
                            return (kind, name, .success(listing))
                        } catch { return (kind, name, .failure((error as? LookupError) ?? .tapUnreachable(name))) }
                    }
                }
            }
            var outcomes: [(PackageKind, PackageName, Result<Listing, LookupError>)] = []
            for await outcome in group { outcomes.append(outcome) }
            return outcomes
        }
        tapCheckFailures = 0; tapUncheckable = 0
        // Drop uninstalled rows, but retain the last listing for each failed source.
        for kind in [PackageKind.formula, .cask] {
            tapListings[kind] = tapListings[kind]?.filter { snapshot.versions[kind]?[$0.key] != nil }
        }
        for (kind, name, outcome) in outcomes {
            switch outcome {
            case .success(let listing): tapListings[kind, default: [:]][name] = listing
            case .failure(.tapUnreachable), .failure(.tapHTTP): tapCheckFailures += 1
            case .failure(.unreadableTapVersion), .failure(.unsupportedTapRemote), .failure(.notFoundInTap): tapUncheckable += 1
            case .failure: break
            }
        }
        rebuildCombinedCatalog()
    }

    public func suggestions(prefix: String, limit: Int = 8) -> [Suggestion] {
        guard limit > 0 else { return [] }
        let official = (catalog?.suggestions(prefix: prefix, limit: Int.max) ?? []).map {
            Suggestion(name: $0.name, kind: $0.kind, installed: installedNames[$0.kind]?.contains($0.name) == true)
        }
        let tapEntries = prefix.contains("/")
            ? tapIndex.suggestions(prefix: "").filter { $0.name.rawValue.hasPrefix(prefix) }
            : tapIndex.suggestions(prefix: prefix)
        var seen: [PackageKind: Set<PackageName>] = [:]
        let entries = (official + tapEntries.map {
            Suggestion(name: $0.name, kind: $0.kind, installed: installedNames[$0.kind]?.contains($0.name) == true)
        }).filter { seen[$0.kind, default: []].insert($0.name).inserted }
        return Array(entries.sorted {
            if $0.installed != $1.installed { return $0.installed }
            let a = $0.name.shortName == prefix, b = $1.name.shortName == prefix
            if a != b { return a }
            if ($0.name.tap == nil) != ($1.name.tap == nil) { return $0.name.tap == nil }
            if $0.name != $1.name { return $0.name.rawValue < $1.name.rawValue }
            return $0.kind.rawValue < $1.kind.rawValue
        }.prefix(limit))
    }

    public func scheduledTick() async {
        async let watches: Void = checkIfDue()
        async let catalog: Void = refreshCatalogIfDue()
        _ = await (watches, catalog)
    }

    public func setShowOtherUpdates(_ on: Bool) {
        guard state.showOtherUpdates != on else { return }
        var candidate = state; candidate.showOtherUpdates = on
        guard commit(candidate) else { return }
        log.record("setting", ["key": "showOtherUpdates", "value": .bool(on)])
        if on {
            Task { await self.hydrateCatalog(); await self.refreshCatalogIfDue() }
        } else {
            others = []
        }
    }

    public func setOtherUpdatesCollapsed(_ collapsed: Bool) {
        var candidate = state; candidate.otherUpdatesCollapsed = collapsed; if commit(candidate) { log.record("setting", ["key": "otherUpdatesCollapsed", "value": .bool(collapsed)]) }
    }

    private func refreshSearchWatchState() {
        results = results.map { result in
            guard case .found(let listing, let installed, _) = result else { return result }
            return .found(listing, installed: installed, watched: state.watched.contains { $0.name == listing.name })
        }
    }
    public func clearSearch() { searchGeneration = UUID(); results = [] }
    public func search(_ text: String, kind: PackageKind? = nil) async {
        await search(tokens: tokenize(text), kind: kind, exactSource: false)
    }
    /// Explicit UI choices already carry normalized source identity.
    public func search(_ name: PackageName, kind: PackageKind? = nil) async {
        await search(tokens: [.valid(name)], kind: kind, exactSource: true)
    }
    private func search(tokens: [SearchToken], kind: PackageKind?, exactSource: Bool) async {
        guard !Task.isCancelled else { return }
        let generation = UUID(); searchGeneration = generation
        let resolver = self.resolver; let scheduler = self.scheduler
        let knownKinds = Dictionary(uniqueKeysWithValues: state.watched.compactMap { entry in
            entry.kind.map { (entry.name, $0) }
        })
        let found = await withTaskGroup(of: (Int, [LookupResult]).self, returning: [LookupResult].self) { group in
            for (index, token) in tokens.enumerated() {
                group.addTask {
                    guard case .valid(let name) = token else {
                        if case .invalid(let value) = token { return (index, [.invalid(value)]) }
                        preconditionFailure()
                    }
                    let kinds = (exactSource ? (kind ?? knownKinds[name]) : (knownKinds[name] ?? (tokens.count == 1 ? kind : nil))).map(KindPreference.init) ?? .auto
                    var rows: [LookupResult] = []
                    var officialMissing = false
                    do {
                        let listing = try await scheduler.run { try await resolver.lookup(name, kinds: kinds) }
                        rows.append(.found(listing, installed: nil, watched: false))
                    } catch LookupError.notFound { officialMissing = true }
                    catch { rows.append(.failed(name, (error as? LookupError)?.rowMessage ?? "Couldn't reach Homebrew.")) }
                    if name.tap == nil && !exactSource {
                        for match in resolver.tapMatches(name, kinds: kinds) {
                            do {
                                let listing = try await scheduler.run { try await resolver.lookup(match.name, kinds: KindPreference(match.kind)) }
                                rows.append(.found(listing, installed: nil, watched: false))
                            } catch { rows.append(.failed(match.name, (error as? LookupError)?.rowMessage ?? "Couldn't reach GitHub.")) }
                        }
                    }
                    if officialMissing && rows.isEmpty { rows = [.notFound(name)] }
                    return (index, rows)
                }
            }
            var rows: [(Int, [LookupResult])] = []
            for await row in group { rows.append(row) }
            return rows.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
        guard !Task.isCancelled, searchGeneration == generation else { return }
        let listings = found.compactMap { result -> Listing? in
            if case .found(let listing, _, _) = result { return listing }; return nil
        }
        let installation = await lookupInstalled(listings)
        guard !Task.isCancelled, searchGeneration == generation else { return }
        results = found.map { result in
            guard case .found(let listing, _, _) = result else { return result }
            return .found(listing, installed: installation.installed(listing.name, kind: listing.kind), watched: state.watched.contains { $0.name == listing.name })
        }
    }

    public func checkNow(trigger: String = "manual") async {
        guard canSave, !isChecking, !upgradeBusy, !upgradeRecoveryPending else { return }
        let started = Date()
        log.record("check.start", ["trigger": .string(trigger), "watched": .int(state.watched.count)])
        var saved = false, announced = 0, alerted = 0, ok = 0, failed = 0, unreachable = 0
        defer { log.record("check.end", ["ms": .int(Int(Date().timeIntervalSince(started) * 1000)), "ok": .int(ok), "failed": .int(failed), "unreachable": .int(unreachable), "announced": .int(announced), "alerted": .int(alerted), "saved": .bool(saved)]) }
        isChecking = true
        lastCheckAttempt = now()
        defer { isChecking = false }
        let resolver = self.resolver
        let scheduler = self.scheduler
        let requested = state.watched.map { ($0, generations[$0.name]) }
        let results = await withTaskGroup(of: CheckResult.self, returning: [CheckResult].self) { group in
            for item in requested {
                group.addTask {
                    let (entry, generation) = item
                    do {
                        let listing = try await scheduler.run {
                            try await resolver.lookup(entry.name, kinds: entry.kind.map(KindPreference.init) ?? .auto)
                        }
                        return CheckResult(name: entry.name, generation: generation, result: .success(listing))
                    } catch {
                        return CheckResult(name: entry.name, generation: generation,
                                           result: .failure((error as? LookupError) ?? .unreachable(entry.name)))
                    }
                }
            }
            var results: [CheckResult] = []
            for await result in group {
                results.append(result)
            }
            return results
        }
        let listings = results.compactMap { try? $0.result.get() }
        let installation = await refreshInstalled(extraListings: listings)
        let requestedByName = Dictionary(uniqueKeysWithValues: requested.map { ($0.0.name, $0.0) })
        let candidates = listings.filter { listing in
            guard let entry = requestedByName[listing.name] else { return false }
            return evaluate(entry, listing: listing, installed: installation.installed(listing.name, kind: listing.kind)).1 != nil
        }
        var confirmation = BrewConfirmation()
        if gateActive, !candidates.isEmpty, let brewGate { confirmation = await brewGate.confirm(candidates) }
        await alertQueue?.value
        let alertCleared = state.watched.contains { $0.alertPendingSince != nil } ? await notifier.alertWasCleared() : false
        let snapshot = cache.snapshot()
        // No suspension from here through commit: merge into the latest committed state.
        var candidate = state
        if alertCleared { for index in candidate.watched.indices { candidate.watched[index].alertPendingSince = nil } }
        let previousDigest = alertDigest(for: candidate.watched)
        let listWasEmpty = previousDigest == nil
        let stamp = now()
        var hasNotices = false
        var confirmedEvents: [[String: LogValue]] = []
        for result in results {
            guard generations[result.name] == result.generation,
                  let index = candidate.watched.firstIndex(where: { $0.name == result.name }) else { continue }
            switch result.result {
            case .success(let listing):
                ok += 1
                let local = installation.installed(result.name, kind: listing.kind)
                let previous = candidate.watched[index]
                if previous.lastListing.map(ReleaseID.init) != ReleaseID(listing) {
                    announced += 1
                    log.record("release.seen", ["name": .string(result.name.rawValue), "kind": .string(listing.kind.rawValue), "from": .string(previous.lastListing.map { ReleaseID($0).displayVersion } ?? "none"), "to": .string(ReleaseID(listing).displayVersion), "installed": .string(local?.version ?? "none")])
                }
                if previous.installed?.version != local?.version { log.record("installed.changed", ["name": .string(result.name.rawValue), "from": .string(previous.installed?.version ?? "none"), "to": .string(local?.version ?? "none")]) }
                let confirmed = !gateActive || (confirmation.listings[result.name].map { brewCovers($0, announced: listing) } ?? false)
                var (entry, notice) = evaluate(candidate.watched[index], listing: listing, installed: local, confirmed: confirmed, now: stamp)
                if notice != nil && gateActive, let since = previous.announcedSince, previous.pendingRelease == ReleaseID(listing) {
                    confirmedEvents.append(["name": .string(result.name.rawValue), "version": .string(ReleaseID(listing).displayVersion), "waitedSeconds": .int(max(0, Int(stamp.timeIntervalSince(since))))])
                }
                if notice != nil { entry.alertPendingSince = stamp; hasNotices = true; alerted += 1 }
                else if !entry.isAmber { entry.alertPendingSince = nil }
                candidate.watched[index] = entry
            case .failure(let error): failed += 1; if case .unreachable = error { unreachable += 1 }; if case .tapUnreachable = error { unreachable += 1 }; candidate.watched[index].lastError = error.rowMessage
            }
        }
        retryWatchesOnReconnect = results.contains {
            if case .failure(.unreachable) = $0.result { return true }
            if case .failure(.tapUnreachable) = $0.result { return true }
            return false
        }
        if !retryWatchesOnReconnect { candidate.lastCheck = now() }
        candidate.listingCache = snapshot
        guard commit(candidate) else { return }
        for fields in confirmedEvents { log.record("release.confirmed", fields) }
        saved = true
        brewCheckProblem = state.watched.contains(where: \.isAnnounced) ? confirmation.problem : nil
        if alertCleared { log.record("alert.ack", ["how": "cleared"]) }
        let currentDigest = alertDigest(for: state.watched)
        if hasNotices { await enqueueAlert(listWasEmpty ? .withSound : .silent).value }
        else if previousDigest != currentDigest { await enqueueAlert(.keepCurrent).value }
    }
}

private struct CheckResult: Sendable {
    let name: PackageName
    let generation: UUID?
    let result: Result<Listing, LookupError>
}

private struct InstallationMetadata: Sendable {
    var listings: [PackageKind: [PackageName: Listing]] = [:]
    init(_ values: [Listing]) {
        for listing in values { listings[listing.kind, default: [:]][listing.name] = listing }
    }
    func contains(_ listing: Listing) -> Bool { listings[listing.kind]?[listing.name] == listing }
    func covers(_ other: Self) -> Bool { other.listings.values.allSatisfy { $0.values.allSatisfy(contains) } }
}

private struct InstallationCapture {
    let id = UUID()
    let metadata: InstallationMetadata
    let revision: Int
    let catalogIdentity: UUID?
    let replacement: Bool
    let task: Task<(InstalledSnapshot, [OtherUpdate]), Never>
}

private struct TargetedInstallation {
    let listing: Listing
    let version: InstalledVersion?
    let revision: Int
}
