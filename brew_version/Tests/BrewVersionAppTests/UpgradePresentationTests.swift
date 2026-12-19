import Foundation
import AppKit
import SwiftUI
import Testing
@testable import BrewVersionCore
@testable import BrewVersion

@MainActor struct UpgradePresentationTests {
    @Test func currentCaskResultsAndRetryUseTheCommittedStep() {
        let listing = Listing(name: PackageName("synthetic-cask")!, kind: .cask, version: "2,42")
        let target = UpgradeTarget(listing: listing, baseline: .verified(version: "2,900"))
        let run = UpgradeRun(scope: .all, targets: [target])
        run.phase = .finished
        var step = UpgradeStepEvidence(started: false, exitCode: nil, seconds: nil, outputRange: nil, interrupted: false, timedOut: false, diagnostic: nil)
        step.cask = CaskStep(listing: listing, before: .init(managed: target.baseline, app: nil, valid: true), after: nil, skipped: true)
        run.steps[target.id] = step
        run.outcomes[target.id] = .alreadyCurrent
        #expect(upgradeRowText(run, id: target.id) == "Already up to date")
        #expect(upgradeStripText(run) == "synthetic-cask is already up to date.")
        run.problem = "Synthetic log failure"
        #expect(upgradeRetryTitle(run) == "Try again")
        run.problem = nil
        run.decisionReasons[target.id] = "app-build"
        run.outcomes[target.id] = .upgraded(to: "2 (build 42)")
        #expect(upgradeRowText(run, id: target.id) == "Upgraded to 2 (build 42)")
        #expect(upgradeStripText(run) == "Upgraded synthetic-cask to 2 (build 42).")
    }
    @Test func caskResultsKeepVerifiedVersions() {
        let listing = Listing(name: PackageName("synthetic-app")!, kind: .cask, version: "2.1,42")
        let target = UpgradeTarget(listing: listing, baseline: .verified(version: "2.1,41"))
        let run = UpgradeRun(scope: .all, targets: [target])
        run.phase = .finished
        run.outcomes[target.id] = .upgraded(to: "2.1,42")
        #expect(upgradeRowText(run, id: target.id) == "Upgraded to 2.1 (41 → 42)")
        #expect(upgradeStripText(run) == "Upgraded synthetic-app to 2.1 (41 → 42).")
        #expect(run.outcomes[target.id] == .upgraded(to: "2.1,42"))
        run.outcomes[target.id] = .upgraded(to: "2.2,9999999999999999")
        #expect(upgradeRowText(run, id: target.id) == "Upgraded to 2.2")
    }
    @Test func presentsPhasesAndRowResults() {
        let listing = Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2-synthetic")
        let target = UpgradeTarget(listing: listing, baseline: .verified(version: "1-synthetic"))
        let run = UpgradeRun(scope: .all, targets: [target])
        #expect(upgradeStripText(run) == "Checking with brew…")
        run.logURL = URL(fileURLWithPath: "/synthetic/upgrade-19700101T000000Z.log")
        #expect(!upgradeShowsOutput(run))
        #expect(upgradeRowText(run, id: target.id) == "Waiting…")
        #expect(upgradeRowText(run, id: PackageID(kind: .cask, name: listing.name)) == nil)
        run.phase = .running; run.currentIndex = 0
        #expect(upgradeShowsOutput(run))
        #expect(upgradeStripText(run) == "Upgrading 1 of 1: synthetic-package")
        #expect(upgradeRowText(run, id: target.id) == "Upgrading…")
        run.phase = .inTerminal; run.route = .terminal(package: target.id, reason: "Synthetic reason")
        #expect(upgradeStripText(run) == "Running in Terminal because synthetic-package may need your password: Synthetic reason. Close the Terminal window to stop.")
        run.route = .terminal(package: target.id, reason: "Synthetic reason.")
        #expect(upgradeStripText(run) == "Running in Terminal because synthetic-package may need your password: Synthetic reason. Close the Terminal window to stop.")
        run.route = .terminal(package: nil, reason: nil)
        #expect(upgradeStripText(run) == "Running in Terminal. Close the Terminal window to stop.")
        run.phase = .finished; run.outcomes[target.id] = .upgraded(to: "2-synthetic")
        #expect(upgradeRowText(run, id: target.id) == "Upgraded to 2-synthetic")
        #expect(upgradeRetryTitle(run) == "Run in Terminal")
        run.problem = "Synthetic preparation failure"
        #expect(upgradeRetryTitle(run) == "Try again")
        #expect(upgradeStripText(run) == "Synthetic preparation failure")
        run.outcomes[target.id] = .failed("Synthetic failure")
        #expect(upgradeRowText(run, id: target.id) == "Upgrade failed: Synthetic failure")
        #expect(upgradeRowFailed(run, id: target.id))
        #expect(!upgradeRowFailed(run, id: PackageID(kind: .cask, name: listing.name)))
    }
    @Test func followsTheSelectedActiveRecovery() {
        let log = URL(fileURLWithPath: "/synthetic/upgrade-19700101T000000Z.log")
        let active = TerminalRecovery(name: "synthetic", logURL: log, state: .busy)
        let finished = TerminalRecovery(name: "synthetic", logURL: log, state: .completed)
        #expect(shouldFollowUpgradeOutput(selected: log, run: nil, recoveries: [active]))
        #expect(!shouldFollowUpgradeOutput(selected: log, run: nil, recoveries: [finished]))
        #expect(!shouldFollowUpgradeOutput(selected: nil, run: nil, recoveries: [active]))
        let missing = TerminalRecovery(name: "synthetic", logURL: nil, state: .pending)
        #expect(recoveryOutputAction(missing, show: { _ in }) == nil)
        var opened: URL?
        recoveryOutputAction(active, show: { opened = $0 })?()
        #expect(opened == log)
        let later = TerminalRecovery(name: "synthetic-later", logURL: log, state: .busy)
        #expect(recoveryOutputAction([missing, later], show: { opened = $0 }) != nil)
        opened = nil; recoveryOutputAction([missing, later], show: { opened = $0 })?()
        #expect(opened == log)
    }
    @Test func tailTrackerFollowsOnlyTheSettledSelectedRun() {
        let a = URL(fileURLWithPath: "/synthetic/a.log"), b = URL(fileURLWithPath: "/synthetic/b.log")
        var tracker = UpgradeTailTracker()
        let results = [tracker.update(selected: a, active: a, visible: true),
            tracker.update(selected: a, active: nil, visible: true), tracker.update(selected: a, active: nil, visible: true),
            tracker.update(selected: a, active: a, visible: true), tracker.update(selected: b, active: nil, visible: true),
            tracker.update(selected: a, active: a, visible: true), tracker.update(selected: a, active: nil, visible: false),
            tracker.update(selected: a, active: nil, visible: true)]
        #expect(results == [false, true, false, false, false, false, false, false])
    }
    @Test func defaultEmptySelectionAdoptsFirstLogAndKeepsIt() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-late-log-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = UpgradeLogStore(directory: home.appendingPathComponent("logs"))
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: home.appendingPathComponent("state.json")), notifier: QuietUpgradeNotifier())
        let model = UpgradeOutputModel(controller: controller, store: logs)
        model.selectLatest(); #expect(model.selected == nil)
        let first = try logs.reserve(at: Date(timeIntervalSince1970: 0)); model.refresh()
        #expect(model.selected?.lastPathComponent == first.lastPathComponent)
        _ = try logs.reserve(at: Date(timeIntervalSince1970: 1)); model.refresh()
        #expect(model.selected?.lastPathComponent == first.lastPathComponent)
        let missing = home.appendingPathComponent("synthetic-missing.log")
        model.select(missing); model.refresh()
        #expect(model.selected?.lastPathComponent == missing.lastPathComponent && model.unavailable)
    }
    @Test func settingsClearsOldSelectionWhenStoreIsEmpty() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-empty-reopen-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = UpgradeLogStore(directory: home.appendingPathComponent("logs"))
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: home.appendingPathComponent("state.json")), notifier: QuietUpgradeNotifier())
        let model = UpgradeOutputModel(controller: controller, store: logs)
        let old = try logs.reserve(at: Date(timeIntervalSince1970: 0))
        model.select(old); try FileManager.default.removeItem(at: old); model.refresh()
        #expect(model.unavailable && model.selected != nil)
        model.selectLatest()
        #expect(model.selected == nil && !model.unavailable && model.logs.isEmpty)
        let first = try logs.reserve(at: Date(timeIntervalSince1970: 1)); model.refresh()
        #expect(model.selected?.lastPathComponent == first.lastPathComponent)
        try FileManager.default.removeItem(at: first)
        let missing = home.appendingPathComponent("synthetic-missing.log")
        model.select(missing); #expect(model.unavailable && model.selected != nil)
        model.selectLatest()
        #expect(model.selected == nil && !model.unavailable && model.logs.isEmpty)
        let later = try logs.reserve(at: Date(timeIntervalSince1970: 2)); model.refresh()
        #expect(model.selected?.lastPathComponent == later.lastPathComponent)
    }
    @Test func selectedRunSettlementRefreshesFinalOutputAndRequestsTail() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-final-tail-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = UpgradeLogStore(directory: home.appendingPathComponent("logs")), upgrader = TailUpgrader()
        upgrader.store = logs
        let listing = Listing(name: PackageName("synthetic-tail")!, kind: .formula, version: "2-synthetic")
        var state = AppState.initial
        state.watched = [WatchEntry(name: listing.name, kind: .formula, lastListing: listing, installed: .init(version: "1-synthetic", source: .cellar))]
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json")); try store.save(state)
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: store, notifier: QuietUpgradeNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        let task = Task { await controller.upgrade(.all) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !upgrader.entered, ContinuousClock.now < deadline { await Task.yield() }
        try #require(upgrader.entered)
        let model = UpgradeOutputModel(controller: controller, store: logs)
        model.select(try #require(controller.upgradeRun?.logURL)); model.setVisible(true)
        let generation = model.followGeneration
        upgrader.release(); await task.value
        model.refresh()
        #expect(model.text.contains("Synthetic final bytes"))
        #expect(model.followGeneration != generation && model.tailTarget == model.selected)
        let settled = model.followGeneration
        model.select(try #require(controller.upgradeRun?.logURL))
        #expect(model.followGeneration == settled)
    }
    @Test func selectedRecoverySettlementRefreshesFinalOutputAndRequestsTail() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-recovered-tail-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = UpgradeLogStore(directory: home.appendingPathComponent("logs"))
        let log = try logs.reserve(at: Date(timeIntervalSince1970: 0))
        _ = try logs.append(Data("Synthetic start\n".utf8), to: log)
        let recovery = HeldRecovery(logURL: log)
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: home.appendingPathComponent("state.json")), notifier: QuietUpgradeNotifier(), terminalRecovery: recovery)
        let task = Task { await controller.recoverTerminalHandoffs() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !recovery.entered, ContinuousClock.now < deadline { await Task.yield() }
        try #require(recovery.entered)
        let model = UpgradeOutputModel(controller: controller, store: logs)
        model.select(log); model.setVisible(true)
        let generation = model.followGeneration
        _ = try logs.append(Data("Synthetic recovered final bytes\n".utf8), to: log)
        recovery.release(); await task.value
        model.refresh()
        #expect(model.text.contains("Synthetic recovered final bytes"))
        #expect(model.followGeneration != generation && model.tailTarget == model.selected)
    }
    @Test func terminalRecordedStepsAreNotWaiting() {
        let listing = Listing(name: PackageName("synthetic-first")!, kind: .formula, version: "2-synthetic")
        let target = UpgradeTarget(listing: listing, baseline: .verified(version: "1-synthetic"))
        let run = UpgradeRun(scope: .all, targets: [target]); run.phase = .inTerminal
        run.steps[target.id] = .init(started: true, exitCode: 0, seconds: nil, outputRange: nil, interrupted: false, timedOut: false, diagnostic: nil)
        #expect(upgradeRowText(run, id: target.id) == "Checking installed version…")
        run.steps[target.id] = .init(started: false, exitCode: nil, seconds: nil, outputRange: nil, interrupted: false, timedOut: false, diagnostic: "Synthetic launch failure")
        #expect(upgradeRowText(run, id: target.id) == "Upgrade failed: Synthetic launch failure")
        #expect(upgradeRowFailed(run, id: target.id))
        run.outcomes[target.id] = .upgraded(to: "2-synthetic")
        #expect(upgradeRowText(run, id: target.id) == "Upgraded to 2-synthetic")
    }
    @Test func resultsDisambiguateSameNameAcrossKinds() {
        let name = PackageName("synthetic-shared")!
        let targets = [PackageKind.formula, .cask].map { UpgradeTarget(listing: Listing(name: name, kind: $0, version: "2-synthetic"), baseline: .verified(version: "1-synthetic")) }
        let run = UpgradeRun(scope: .all, targets: targets); run.phase = .finished
        let labels = UpgradeResultsView(run: run).labels
        #expect(labels == ["synthetic-shared (formula)", "synthetic-shared (cask)"])
        #expect(UpgradeResultsView(run: run).displayRows.map(\.id) == targets.map(\.id))
    }
    @Test func outputSelectionNeverFallsBackFromMissingRun() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-selection-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = UpgradeLogStore(directory: home.appendingPathComponent("logs"))
        let old = try logs.reserve(at: Date(timeIntervalSince1970: 0))
        let newer = try logs.reserve(at: Date(timeIntervalSince1970: 0))
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: home.appendingPathComponent("state.json")), notifier: QuietUpgradeNotifier())
        let model = UpgradeOutputModel(controller: controller, store: logs)
        model.select(old); model.refresh()
        #expect(model.selected?.lastPathComponent == old.lastPathComponent)
        #expect(model.label(old) != model.label(newer))
        try FileManager.default.removeItem(at: old)
        model.refresh()
        #expect(model.selected?.lastPathComponent == old.lastPathComponent)
        #expect(model.unavailable)
        #expect(model.finderURL() == nil)
        let outside = home.appendingPathComponent("synthetic-outside.log")
        model.select(outside)
        #expect(model.selected?.lastPathComponent == outside.lastPathComponent && model.unavailable)
        model.selectLatest(); model.refresh()
        #expect(model.selected?.lastPathComponent == newer.lastPathComponent)
        #expect(!model.unavailable)
        #expect(model.finderURL()?.lastPathComponent == newer.lastPathComponent)
        try FileManager.default.removeItem(at: newer)
        try FileManager.default.createSymbolicLink(at: newer, withDestinationURL: home.appendingPathComponent("synthetic-target"))
        #expect(model.finderURL() == nil)
    }
    @Test func outputResultsRemainBoundedAndRetainRemovedTargets() {
        _ = NSApplication.shared
        let targets = (0..<35).map { index in
            UpgradeTarget(listing: Listing(name: PackageName("synthetic-other-\(index)")!, kind: .formula, version: "2-synthetic"), baseline: .verified(version: "1-synthetic"))
        }
        let run = UpgradeRun(scope: .all, targets: targets); run.phase = .finished
        run.outcomes[targets[0].id] = .upgraded(to: "2-synthetic")
        let results = UpgradeResultsView(run: run)
        #expect(results.rows.first?.1 == "Upgraded to 2-synthetic")
        #expect(results.rows.count == 35)
        let host = NSHostingView(rootView: results.frame(width: 616))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height <= 100)
    }
    @Test func outputWindowReusesWindowAndSelectsRequestedOrLatest() throws {
        _ = NSApplication.shared
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-output-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let logs = UpgradeLogStore(directory: home.appendingPathComponent("logs"))
        let first = try logs.reserve(at: Date(timeIntervalSince1970: 1_700_000_000))
        let second = try logs.reserve(at: Date(timeIntervalSince1970: 1_700_000_001))
        _ = try logs.append(Data("Synthetic first\n".utf8), to: first)
        _ = try logs.append(Data("Synthetic second\n".utf8), to: second)
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: home.appendingPathComponent("state.json")), notifier: QuietUpgradeNotifier())
        let output = UpgradeOutputWindowController(controller: controller, store: logs, activate: {}, present: { _ in })
        output.show(first)
        let window = try #require(output.ownedWindow)
        #expect(output.model.selected == first.resolvingSymlinksInPath())
        #expect(output.model.text == "Synthetic first\n")
        output.show()
        #expect(output.ownedWindow === window)
        #expect(output.model.selected == second.resolvingSymlinksInPath())
        #expect(output.model.text == "Synthetic second\n")
        let generation = output.model.followGeneration
        output.show(second)
        #expect(output.model.followGeneration == generation)
        output.model.visible = true
        output.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification, object: window))
        #expect(!output.model.visible)
        output.windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification, object: window))
        #expect(!output.model.visible)
        output.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification, object: window))
        #expect(!output.model.visible)
        window.close()
    }
    @Test func outputActionDismissesPopoverAndSettingsUsesSameAction() {
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-unused-" + UUID().uuidString)), notifier: QuietUpgradeNotifier())
        let notifier = UserNotifier(service: NotificationServiceStub())
        let settings = SettingsWindowController(controller: controller, notifier: notifier, activate: {}, present: { _ in })
        var events: [String] = []
        let content = StatusContent(controller: controller, notifier: notifier, settings: settings, focus: PopoverFocus(), accessory: nil,
                                    showUpgradeOutput: { _ in events.append("output") }, dismiss: { events.append("dismiss") })
        content.openUpgradeOutput(nil)
        #expect(events == ["dismiss", "output"])
        settings.showUpgradeOutput = { events.append("settings output") }
        settings.makeView().upgradeOutputAction.perform()
        #expect(events.last == "settings output")
    }
    @Test func watchedUpgradeIsHiddenWhenEngineUnavailable() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-row-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let listing = Listing(name: PackageName("synthetic-row")!, kind: .formula, version: "2-synthetic")
        let entry = WatchEntry(name: listing.name, kind: .formula, lastListing: listing, installed: .init(version: "1-synthetic", source: .cellar))
        var state = AppState.initial; state.watched = [entry]
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json")); try store.save(state)
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: store, notifier: QuietUpgradeNotifier())
        #expect(controller.upgradeTargets.count == 1)
        #expect(!WatchRowView(entry: entry, controller: controller, remove: {}).showsUpgrade)
    }
    @Test func sharedUpgradeControlGuardsButtonAndMenuAction() throws {
        var calls = 0
        let name = PackageName("synthetic-control")!
        let disabled = PackageRow(name: name, kind: .formula, upgrade: { calls += 1 }, upgradeEnabled: false)
        let control = try #require(disabled.upgradeControl)
        #expect(!control.enabled)
        control.perform()
        #expect(calls == 0)
        let enabled = PackageRow(name: name, kind: .formula, upgrade: { calls += 1 }, upgradeEnabled: true)
        try #require(enabled.upgradeControl).perform()
        #expect(calls == 1)
    }
    @Test func reinstallRowUsesFullReceiptAndComparableAppVersions() throws {
        let name = PackageName("synthetic-repair")!
        let listing = Listing(name: name, kind: .cask, version: "8.7.6,4", autoUpdates: true, appNames: ["Synthetic.app"])
        var installed = InstalledVersion(version: "8.7.2+3", source: .appBundle)
        #expect(!installed.needsReinstall(for: listing))
        installed.caskVersion = "8.7.6,3"
        #expect(!installed.needsReinstall(for: listing))
        installed.caskVersion = listing.version
        let row = PackageRow(name: name, kind: .cask, listing: listing, installed: installed, upgrade: {})
        #expect(row.reinstall && row.upgradeControl?.enabled == true)
        #expect(packageCommand(listing, installed: installed) == "brew reinstall --cask synthetic-repair")
        for value in ["8.7.6+4", "8.7.7+1", "8.7", "8.7.2+preview"] {
            installed.version = value
            #expect(!installed.needsReinstall(for: listing))
        }
    }

    @Test func watchedActionTargetsItsPackageAndHidesDuringRun() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-row-action-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let listing = Listing(name: PackageName("synthetic-row")!, kind: .formula, version: "2-synthetic")
        let entry = WatchEntry(name: listing.name, kind: .formula, lastListing: listing, installed: .init(version: "1-synthetic", source: .cellar))
        var state = AppState.initial; state.watched = [entry]
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json")); try store.save(state)
        let upgrader = HeldRowUpgrader()
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: store, notifier: QuietUpgradeNotifier(), upgrader: upgrader)
        await controller.recoverTerminalHandoffs()
        let row = WatchRowView(entry: entry, controller: controller, remove: {})
        #expect(row.showsUpgrade && controller.canStartUpgrade)
        #expect(row.packageRow.upgradeControl?.enabled == true)
        let action = try #require(row.upgradeAction); action()
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !upgrader.entered, ContinuousClock.now < deadline { await Task.yield() }
        #expect(upgrader.entered)
        #expect(controller.upgradeRun?.scope == .package(PackageID(kind: .formula, name: listing.name)))
        #expect(!row.showsUpgrade && !controller.canStartUpgrade)
        #expect(row.packageRow.upgradeControl == nil)
        upgrader.release()
        while controller.upgradeRun?.phase != .finished, ContinuousClock.now < deadline { await Task.yield() }
        #expect(controller.upgradeRun?.phase == .finished)
    }
    @Test func recoveredHandoffHidesBothWatchedActions() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-recovered-row-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let listing = Listing(name: PackageName("synthetic-row")!, kind: .formula, version: "2-synthetic")
        let entry = WatchEntry(name: listing.name, kind: .formula, lastListing: listing, installed: .init(version: "1-synthetic", source: .cellar))
        var state = AppState.initial; state.watched = [entry]
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json")); try store.save(state)
        let recovery = HeldRecovery(), upgrader = HeldRowUpgrader()
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: store, notifier: QuietUpgradeNotifier(), upgrader: upgrader, terminalRecovery: recovery)
        let task = Task { await controller.recoverTerminalHandoffs() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !recovery.entered, ContinuousClock.now < deadline { await Task.yield() }
        #expect(recovery.entered)
        let row = WatchRowView(entry: entry, controller: controller, remove: {})
        #expect(row.packageRow.upgradeControl == nil)
        recovery.release(); await task.value
    }
    @Test func recoveryProblemAppearsAmongPopoverWarnings() async {
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil,
            store: WatchStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-recovery-" + UUID().uuidString)),
            notifier: QuietUpgradeNotifier(), terminalRecovery: OneFailedRecovery(), upgradePoll: { await Task.yield() })
        await controller.recoverTerminalHandoffs()
        #expect(controller.terminalRecoveryProblem != nil)
        let view = PopoverView(controller: controller, notifier: UserNotifier(service: NotificationServiceStub()), openSettings: {}, focusGeneration: UUID())
        #expect(view.hasWarnings)
    }
}
private struct QuietUpgradeNotifier: Notifier {}
@MainActor private final class TailUpgrader: BrewUpgrading {
    var store: UpgradeLogStore!
    var entered = false
    var continuation: CheckedContinuation<Void, Never>?
    func observe(_ id: PackageID) async -> UpgradeInstallationEvidence { .init(observation: .verified(version: "1-synthetic")) }
    func beginRun(_ run: UpgradeRun) async throws { run.logURL = try store.reserve(); _ = try store.append(Data("Synthetic start\n".utf8), to: run.logURL!) }
    func update(_ run: UpgradeRun) async throws -> UpgradeStepEvidence { entered = true; await withCheckedContinuation { continuation = $0 }; return evidence() }
    func release() { continuation?.resume(); continuation = nil }
    func route(_ run: UpgradeRun) async throws -> UpgradeRoute { .silent }
    func upgrade(_ target: UpgradeTarget, in run: UpgradeRun) async throws -> UpgradeStepEvidence { evidence() }
    func interrupt(_ run: UpgradeRun) {}
    func finishRun(_ run: UpgradeRun) throws { _ = try store.append(Data("Synthetic final bytes\n".utf8), to: run.logURL!); run.phase = .finished }
    func startInTerminal(_ run: UpgradeRun) async throws {}
    func terminalProgress(_ run: UpgradeRun) async throws {}
    func finishTerminal(_ run: UpgradeRun) async throws {}
    private func evidence() -> UpgradeStepEvidence { .init(started: true, exitCode: 0, seconds: 0, outputRange: nil, interrupted: false, timedOut: false, diagnostic: nil) }
}
@MainActor private final class HeldRecovery: TerminalRecovering {
    var entered = false
    let logURL: URL?
    init(logURL: URL? = nil) { self.logURL = logURL }
    var continuation: CheckedContinuation<Void, Never>?
    func recoverTerminalHandoffs() async throws -> [TerminalRecovery] { [TerminalRecovery(name: "synthetic", logURL: logURL, state: .pending)] }
    func terminalRecoveryProgress(_ recovery: TerminalRecovery) async throws -> TerminalRecovery {
        entered = true; await withCheckedContinuation { continuation = $0 }
        return TerminalRecovery(name: "synthetic", logURL: logURL, state: .completed)
    }
    func release() { continuation?.resume(); continuation = nil }
}
@MainActor private final class OneFailedRecovery: TerminalRecovering {
    var first = true
    func recoverTerminalHandoffs() async throws -> [TerminalRecovery] {
        if first { first = false; throw BrewCommandPolicyError("Synthetic recovery failure") }
        return []
    }
}
@MainActor private final class HeldRowUpgrader: BrewUpgrading {
    var entered = false
    var continuation: CheckedContinuation<Void, Never>?
    func observe(_ id: PackageID) async -> UpgradeInstallationEvidence { .init(observation: .verified(version: "1-synthetic")) }
    func beginRun(_ run: UpgradeRun) async throws { entered = true; await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
    func update(_ run: UpgradeRun) async throws -> UpgradeStepEvidence { evidence() }
    func route(_ run: UpgradeRun) async throws -> UpgradeRoute { .silent }
    func upgrade(_ target: UpgradeTarget, in run: UpgradeRun) async throws -> UpgradeStepEvidence { evidence() }
    func interrupt(_ run: UpgradeRun) {}
    func finishRun(_ run: UpgradeRun) throws { run.phase = .finished }
    func startInTerminal(_ run: UpgradeRun) async throws {}
    func terminalProgress(_ run: UpgradeRun) async throws {}
    func finishTerminal(_ run: UpgradeRun) async throws {}
    private func evidence() -> UpgradeStepEvidence { .init(started: true, exitCode: 0, seconds: 0, outputRange: nil, interrupted: false, timedOut: false, diagnostic: nil) }
}
