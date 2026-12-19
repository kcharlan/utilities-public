import Foundation
import Testing
@testable import BrewVersionCore

@Test func commandPolicyRejectsBootstrapOverridesInPrecedenceOrder() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-policy-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let system = root.appendingPathComponent("system/brew.env")
    let prefix = root.appendingPathComponent("prefix")
    let user = root.appendingPathComponent("user/homebrew/brew.env")
    for dir in [system.deletingLastPathComponent(), prefix.appendingPathComponent("etc/homebrew"), user.deletingLastPathComponent()] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try Data("HOMEBREW_NO_SUDO=1\n".utf8).write(to: system)
    try Data("HOMEBREW_NO_SUDO=\n".utf8).write(to: user)
    let policy = BrewCommandPolicy(prefix: prefix, systemConfig: system)
    let env = ["HOME": root.path, "XDG_CONFIG_HOME": root.appendingPathComponent("user").path]
    #expect(throws: (any Error).self) { try policy.environment(inheriting: env, afterUpdate: true, silent: true) }
    try Data("HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY=1\nHOMEBREW_NO_SUDO=1\n".utf8).write(to: system)
    let result = try policy.environment(inheriting: env, afterUpdate: true, silent: true)
    #expect(result["HOMEBREW_NO_SUDO"] == "1")
    #expect(result["HOMEBREW_NO_AUTO_UPDATE"] == "1")
}

@Test func commandPolicyRejectsNonregularConfigurationWithoutBlocking() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-policy-fifo-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let fifo = root.appendingPathComponent("brew.env")
    #expect(mkfifo(fifo.path, 0o600) == 0)
    let policy = BrewCommandPolicy(prefix: root, systemConfig: fifo)
    #expect(throws: (any Error).self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: true, silent: true) }
}

@Test func outcomePrioritizesInterruptionFailureAndVerifiedEvidence() {
    let old = UpgradeObservation.verified(version: "1")
    #expect(UpgradeOutcome.classify(started: true, interrupted: true, terminal: false, exitCode: 0, diagnostic: nil, before: old, after: .verified(version: "2")) == .failed("Upgrade stopped"))
    #expect(UpgradeOutcome.classify(started: false, interrupted: false, terminal: false, exitCode: nil, diagnostic: nil, before: old, after: old) == .notAttempted)
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: false, exitCode: 1, diagnostic: "sudo is unavailable or disabled by HOMEBREW_NO_SUDO.", before: old, after: .verified(version: "2")) == .needsPassword)
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: false, exitCode: 1, diagnostic: "Error: synthetic failure", before: old, after: .verified(version: "2")) == .failed("Error: synthetic failure"))
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: false, exitCode: 0, diagnostic: nil, before: old, after: .absent) == .failed("The installation is absent."))
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: false, exitCode: 0, diagnostic: nil, before: old, after: .differentIdentity) == .failed("The installation has a different identity."))
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: false, exitCode: 0, diagnostic: nil, before: old, after: .identityUnverified) == .completedUnverified)
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: false, exitCode: 0, diagnostic: nil, before: old, after: .verified(version: "2")) == .upgraded(to: "2"))
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: false, exitCode: 0, diagnostic: "Warning: synthetic warning", before: old, after: old) == .nothingToUpgrade("Warning: synthetic warning"))
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: true, exitCode: nil, diagnostic: nil, before: old, after: old) == .failed("The Terminal run ended early"))
}

@Test func commandPolicyRejectsDanglingConfigSymlink() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-policy-link-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let config = root.appendingPathComponent("brew.env")
    try FileManager.default.createSymbolicLink(atPath: config.path, withDestinationPath: "missing")
    let policy = BrewCommandPolicy(prefix: root, systemConfig: config)
    #expect(throws: (any Error).self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: true, silent: true) }
}

@Test func upgradeCommandPreservesKindAndCanonicalTarget() {
    let tap = PackageName("synthetic-owner/synthetic-tap/synthetic-tool")!
    #expect(BrewCommandPolicy.upgradeArguments(kind: .formula, name: tap) == ["upgrade", "--yes", "--formula", "synthetic-owner/synthetic-tap/synthetic-tool"])
    #expect(BrewCommandPolicy.upgradeArguments(kind: .cask, name: PackageName("synthetic-app")!) == ["upgrade", "--yes", "--cask", "synthetic-app"])
}

@Test func ownedRunnerCreatesSessionDrainsBothStreamsAndWaitsForExit() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owned-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf 'synthetic out'\nprintf 'synthetic err' >&2\nexit 7\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let runner = OwnedBrewRunner()
    let result = try await runner.run(executable: script, arguments: [], environment: [:], sink: { _, _ in })
    #expect(result.exitCode == 7 && !result.interrupted)
    #expect(String(decoding: result.stdout, as: UTF8.self) == "synthetic out")
    #expect(String(decoding: result.stderr, as: UTF8.self) == "synthetic err")
}

@Test func ownedRunnerEscalatesAfterLeaderExitsAndDrainsDescendant() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owned-stop-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\ntrap 'exit 130' INT\n/bin/sh -c 'trap \"\" INT TERM; printf child-ready; while :; do sleep 1; done' &\nwait\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let runner = OwnedBrewRunner(termDelay: 0.2, killDelay: 0.4)
    let start = Date()
    let result = try await runner.run(executable: script, arguments: [], environment: [:], sink: { _, data in
        if String(decoding: data, as: UTF8.self).contains("child-ready") { runner.interrupt() }
    })
    #expect(result.interrupted)
    #expect(String(decoding: result.stdout, as: UTF8.self).contains("child-ready"))
    #expect(Date().timeIntervalSince(start) >= 0.4 && Date().timeIntervalSince(start) < 5)
}

@Test func ownedRunnerCancelledBeforeLaunchNeverExecutes() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owned-cancel-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = root.appendingPathComponent("started")
    let script = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf started > \"$1\"\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let runner = OwnedBrewRunner()
    runner.interrupt()
    do {
        _ = try await runner.run(executable: script, arguments: [marker.path], environment: [:], sink: { _, _ in })
        Issue.record("Expected cancellation")
    } catch { #expect(!FileManager.default.fileExists(atPath: marker.path)) }
}

@Test func concurrentOwnedValidationDoesNotExhaustCooperativeWorkers() async {
    let total = 32, started = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
    let tasks = (0..<total).map { _ in
        Task {
            let runner = OwnedBrewRunner()
            _ = try? await runner.run(executable: URL(fileURLWithPath: "/synthetic-never-run"), arguments: [], environment: [:], validateEnvironment: { _ in
                started.signal()
                _ = release.wait(timeout: .now() + 10)
                throw BrewCommandPolicyError("Synthetic validation stop")
            }, sink: { _, _ in })
        }
    }
    let allStarted = await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            let deadline = DispatchTime.now() + 5
            var complete = true
            for _ in 0..<total where started.wait(timeout: deadline) != .success { complete = false; break }
            for _ in 0..<total { release.signal() }
            continuation.resume(returning: complete)
        }
    }
    for task in tasks { await task.value }
    #expect(allStarted)
}

private final class SessionProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var values: (pid_t, pid_t, pid_t)?
    func observe(_ data: Data) {
        guard let pid = Int32(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        lock.withLock { values = (pid, getsid(pid), getpgid(pid)) }
    }
    func isSessionLeader() -> Bool { lock.withLock { values.map { $0.0 > 0 && $0.0 == $0.1 && $0.0 == $0.2 } ?? false } }
}
@Test func ownedRunnerStartsNewSession() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owned-session-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf '%s\\n' \"$$\"\nexec sleep 1\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let probe = SessionProbe()
    _ = try await OwnedBrewRunner().run(executable: script, arguments: [], environment: [:], sink: { _, data in probe.observe(data) })
    #expect(probe.isSessionLeader())
}

@Test func passwordRefusalRecognizesBothHomebrewFormsOnlyForSilentFailure() {
    let old = UpgradeObservation.verified(version: "1")
    let cask = "Error: The app artifact requires sudo, but sudo is unavailable or HOMEBREW_NO_SUDO is set."
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: false, exitCode: 1, diagnostic: cask, before: old, after: old) == .needsPassword)
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: true, exitCode: 1, diagnostic: cask, before: old, after: old) == .failed(cask))
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: false, exitCode: 1, diagnostic: "Error: synthetic HOMEBREW_NO_SUDO mention", before: old, after: old) == .failed("Error: synthetic HOMEBREW_NO_SUDO mention"))
}

@Test func ownedRunnerTimeoutReturnsBothStreams() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owned-timeout-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf 'synthetic out'\nprintf 'synthetic err' >&2\nexec sleep 5\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let start = Date()
    let result = try await OwnedBrewRunner().run(executable: script, arguments: [], environment: [:], timeout: 1, sink: { _, _ in })
    #expect(result.timedOut && !result.interrupted)
    #expect(String(decoding: result.stdout, as: UTF8.self) == "synthetic out")
    #expect(String(decoding: result.stderr, as: UTF8.self) == "synthetic err")
    #expect(Date().timeIntervalSince(start) >= 1 && Date().timeIntervalSince(start) < 4)
}

private final class OwnedStreamCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var out = 0, err = 0
    func add(_ stream: ProcessBrewRunner.Stream, _ data: Data) { lock.withLock { if stream == .stdout { out += data.count } else { err += data.count } } }
    var counts: (Int, Int) { lock.withLock { (out, err) } }
}
@Test func ownedRunnerStreamsBeyondBoundedCaptureOnBothChannels() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owned-large-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nhead -c 400000 /dev/zero\nhead -c 400000 /dev/zero >&2\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let counts = OwnedStreamCounts()
    let result = try await OwnedBrewRunner().run(executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"], sink: { stream, data in counts.add(stream, data) })
    #expect(result.exitCode == 0 && !result.stdoutComplete && !result.stderrComplete)
    #expect(result.stdout.count == 256 * 1024 && result.stderr.count == 256 * 1024)
    #expect(counts.counts.0 == 400_000 && counts.counts.1 == 400_000)
}

private struct SyntheticLogFailure: Error {}
@Test func ownedRunnerStopsAndReportsLogWriteFailure() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owned-write-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf 'synthetic output'\nexec sleep 5\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let start = Date()
    do {
        _ = try await OwnedBrewRunner(termDelay: 0.2, killDelay: 0.4).run(executable: script, arguments: [], environment: [:], sink: { _, _ in throw SyntheticLogFailure() })
        Issue.record("Expected log failure")
    } catch is SyntheticLogFailure { } catch { Issue.record("Unexpected error: \(error)") }
    #expect(Date().timeIntervalSince(start) < 4)
}

@Test func ownedRunnerRejectsMissingExecutable() async {
    let missing = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-missing-\(UUID())")
    do {
        _ = try await OwnedBrewRunner().run(executable: missing, arguments: [], environment: [:], sink: { _, _ in })
        Issue.record("Expected launch failure")
    } catch { #expect(!FileManager.default.fileExists(atPath: missing.path)) }
}

@Test func caskClassifierRejectsUnknownArtifactsAndRollbackHooks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-classifier-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let saved = Data("{\"artifacts\":[]}".utf8)
    let receipt = Data("{\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[]}".utf8)
    let safe = Data("{\"old_tokens\":[],\"artifacts\":[],\"depends_on\":{}}".utf8)
    let unknown = Data("{\"old_tokens\":[],\"artifacts\":[{\"pkg\":[\"synthetic.pkg\"]}],\"depends_on\":{}}".utf8)
    let rollback = Data("{\"old_tokens\":[],\"artifacts\":[{\"uninstall\":[{\"script\":\"synthetic\"}]}],\"depends_on\":{}}".utf8)
    let classifier = SudoClassifier()
    #expect(classifier.reason(newDefinition: safe, savedDefinition: saved, receipt: receipt, stagedDirectory: root, destinations: [:]) == nil)
    #expect(classifier.reason(newDefinition: unknown, savedDefinition: saved, receipt: receipt, stagedDirectory: root, destinations: [:]) != nil)
    #expect(classifier.reason(newDefinition: rollback, savedDefinition: saved, receipt: receipt, stagedDirectory: root, destinations: [:]) != nil)
}

@Test func caskClassifierAdmitsOwnedLinkWithinSelectedStageAndRejectsOtherStage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-classifier-link-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage"), destination = root.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let payload = stage.appendingPathComponent("synthetic-tool")
    try Data().write(to: payload)
    let link = destination.appendingPathComponent("synthetic-tool")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: payload)
    let artifact: [[String: Any]] = [["binary": ["synthetic-tool"]]]
    let safe = try JSONSerialization.data(withJSONObject: ["old_tokens": [], "artifacts": artifact, "depends_on": [:]])
    let saved = try JSONSerialization.data(withJSONObject: ["artifacts": artifact])
    let receipt = try JSONSerialization.data(withJSONObject: ["uninstall_flight_blocks": false, "uninstall_artifacts": artifact])
    let classifier = SudoClassifier()
    #expect(classifier.reason(newDefinition: safe, savedDefinition: saved, receipt: receipt, stagedDirectory: stage, destinations: ["binary": destination]) == nil)
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("elsewhere"))
    #expect(classifier.reason(newDefinition: safe, savedDefinition: saved, receipt: receipt, stagedDirectory: stage, destinations: ["binary": destination]) != nil)
}

@Test func caskClassifierRejectsMalformedDirectiveAndFlightFlag() {
    let root = FileManager.default.temporaryDirectory
    let saved = Data("{\"artifacts\":[]}".utf8)
    let receipt = Data("{\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[]}".utf8)
    let malformed = Data("{\"old_tokens\":[],\"artifacts\":[{\"uninstall\":[{\"quit\":42}]}],\"depends_on\":{}}".utf8)
    let badFlight = Data("{\"uninstall_flight_blocks\":0,\"uninstall_artifacts\":[]}".utf8)
    let safe = Data("{\"old_tokens\":[],\"artifacts\":[],\"depends_on\":{}}".utf8)
    #expect(SudoClassifier().reason(newDefinition: malformed, savedDefinition: saved, receipt: receipt, stagedDirectory: root, destinations: [:]) != nil)
    #expect(SudoClassifier().reason(newDefinition: safe, savedDefinition: saved, receipt: badFlight, stagedDirectory: root, destinations: [:]) != nil)
}

@Test func caskInfoMatchesExactCanonicalIdentityAndRejectsDuplicates() throws {
    let official = PackageName("synthetic-app")!, tapped = PackageName("synthetic-owner/synthetic-tap/synthetic-app")!
    let bytes = Data("{\"casks\":[{\"token\":\"synthetic-app\",\"full_token\":\"synthetic-app\",\"tap\":\"homebrew/cask\"},{\"token\":\"synthetic-app\",\"full_token\":\"synthetic-owner/synthetic-tap/synthetic-app\",\"tap\":\"synthetic-owner/synthetic-tap\"}]}".utf8)
    let result = CaskInfoMatcher.match(bytes, requested: [official, tapped], complete: true)
    #expect(result[official] != nil && result[tapped] != nil)
    let duplicates = Data("{\"casks\":[{\"token\":\"synthetic-app\",\"full_token\":\"synthetic-app\",\"tap\":\"homebrew/cask\"},{\"token\":\"synthetic-app\",\"full_token\":\"synthetic-app\",\"tap\":\"homebrew/cask\"}]}".utf8)
    #expect(CaskInfoMatcher.match(duplicates, requested: [official], complete: true)[official] == nil)
    #expect(CaskInfoMatcher.match(bytes, requested: [official, tapped], complete: false).isEmpty)
}

@Test func upgradeSummaryUsesRunProblemAndCountsOutcomes() {
    let a = PackageName("synthetic-a")!, b = PackageName("synthetic-b")!
    #expect(UpgradeSummary.format([(a, .upgraded(to: "2"))], problem: nil) == "Upgraded synthetic-a to 2.")
    #expect(UpgradeSummary.format([(a, .upgraded(to: "2")), (b, .needsPassword)], problem: nil) == "Upgraded 1 of 2. 1 needs your password.")
    #expect(UpgradeSummary.format([(a, .failed("synthetic"))], problem: "Synthetic run problem.") == "Synthetic run problem.")
}

@Test @MainActor func terminalClosesOnlyAfterEveryResultIsSuccessful() {
    let targets = ["synthetic-first", "synthetic-last"].map {
        UpgradeTarget(listing: Listing(name: PackageName($0)!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    }
    let run = UpgradeRun(scope: .all, targets: targets)
    run.phase = .finished
    run.terminalState = .completed
    run.outcomes[targets[1].id] = .upgraded(to: "2")
    for outcome: UpgradeOutcome in [.failed("synthetic failure"), .notAttempted, .needsPassword, .completedUnverified] {
        run.outcomes[targets[0].id] = outcome
        #expect(!run.shouldCloseTerminal)
    }
    for outcome: UpgradeOutcome in [.upgraded(to: "2"), .alreadyCurrent, .nothingToUpgrade(nil)] {
        run.outcomes[targets[0].id] = outcome
        #expect(run.shouldCloseTerminal)
    }
    run.problem = "Synthetic transcript read failure"
    #expect(!run.shouldCloseTerminal)
    run.problem = nil
    run.cancelled = true
    #expect(!run.shouldCloseTerminal)
    run.cancelled = false
    for state: TerminalHandoffState in [.pending, .busy, .stopped, .cancelled, .incomplete, .unresolved] {
        run.terminalState = state
        #expect(!run.shouldCloseTerminal)
    }
}

@Test @MainActor func upgradeRunPreservesKindQualifiedTargetsAndAdmissionFailures() {
    let name = PackageName("synthetic-tool")!
    let formula = Listing(name: name, kind: .formula, version: "2")
    let cask = Listing(name: name, kind: .cask, version: "3")
    let selected = [UpgradeTarget(listing: formula, baseline: .verified(version: "1")), UpgradeTarget(listing: cask, baseline: .identityUnverified)]
    let run = UpgradeRun(scope: .all, targets: selected)
    #expect(run.targets.map(\.id) == [PackageID(kind: .formula, name: name), PackageID(kind: .cask, name: name)])
    #expect(run.targets[1].baseline == .identityUnverified)
    #expect(run.phase == .preparing && run.outcomes.count == 2)
    #expect(run.outcomes[PackageID(kind: .cask, name: name)] == .notAttempted)
}

@Test @MainActor func liveFormulaRunUpdatesThenUpgradesAndLogsUncappedOutput() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-live-formula-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf 'command:%s\\n' \"$*\"\n/usr/bin/head -c 300000 /dev/zero\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let name = PackageName("synthetic-formula")!
    let target = UpgradeTarget(listing: Listing(name: name, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let upgrader = LiveBrewUpgrader(executable: script, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target])
    let preparation = try await upgrader.update(run)
    #expect(preparation.exitCode == 0 && preparation.started)
    #expect(try await upgrader.route(run) == .silent)
    let step = try await upgrader.upgrade(target, in: run)
    #expect(step.exitCode == 0 && step.started)
    let log = try Data(contentsOf: #require(run.logURL))
    #expect(log.count > 600_000)
    #expect(log.range(of: Data("command:update".utf8)) != nil)
    #expect(log.range(of: Data("command:upgrade --yes --formula synthetic-formula".utf8)) != nil)
}

@Test func commandPolicyRejectsNULInConfiguration() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-policy-nul-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let config = root.appendingPathComponent("brew.env")
    try Data("HOMEBREW_NO_SU\u{0}DO=\n".utf8).write(to: config)
    let policy = BrewCommandPolicy(prefix: root, systemConfig: config)
    #expect(throws: (any Error).self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: true, silent: true) }
}

@Test func ownedRunnerRejectsEnvironmentImmediatelyBeforeSpawn() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owned-env-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = root.appendingPathComponent("started"), script = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf started > \"$1\"\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    do {
        _ = try await OwnedBrewRunner().run(executable: script, arguments: [marker.path], environment: [:], validateEnvironment: { _ in throw BrewCommandPolicyError("Synthetic rejected configuration.") }, sink: { _, _ in })
        Issue.record("Expected environment rejection")
    } catch is BrewCommandPolicyError { #expect(!FileManager.default.fileExists(atPath: marker.path)) }
}

@Test func commandPolicyResolvesRelativeHomeFromCommandRoot() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-policy-relative-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let configDir = root.appendingPathComponent(".homebrew")
    try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
    try Data("HOMEBREW_NO_SUDO=\n".utf8).write(to: configDir.appendingPathComponent("brew.env"))
    let policy = BrewCommandPolicy(prefix: root, systemConfig: root.appendingPathComponent("missing"))
    let relative = String(root.path.dropFirst())
    #expect(throws: (any Error).self) { try policy.environment(inheriting: ["HOME": relative], afterUpdate: true, silent: true) }
}

@Test @MainActor func liveUpgradePreservesLaunchFailureAndFrozenAdmission() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-live-launch-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let listing = Listing(name: PackageName("synthetic-tool")!, kind: .formula, version: "2")
    let selected = UpgradeTarget(listing: listing, baseline: .identityUnverified)
    let forged = UpgradeTarget(listing: listing, baseline: .verified(version: "1"))
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .identityUnverified) })
    let admitted = UpgradeTarget(listing: Listing(name: PackageName("synthetic-other")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let run = try await upgrader.beginRun(scope: .all, targets: [selected, admitted])
    _ = try await upgrader.update(run)
    _ = try await upgrader.route(run)
    do { _ = try await upgrader.upgrade(forged, in: run); Issue.record("Expected unverified target rejection") } catch {}
    let valid = UpgradeTarget(listing: listing, baseline: .verified(version: "1"))
    let second = try await upgrader.beginRun(scope: .all, targets: [valid])
    _ = try await upgrader.update(second)
    _ = try await upgrader.route(second)
    try FileManager.default.removeItem(at: executable)
    let result = try await upgrader.upgrade(valid, in: second)
    #expect(!result.started && result.exitCode == nil && result.diagnostic != nil)
}

@Test @MainActor func liveRouteRejectsFailedPreparation() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-live-prep-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 1\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let listing = Listing(name: PackageName("synthetic-tool")!, kind: .formula, version: "2")
    let target = UpgradeTarget(listing: listing, baseline: .verified(version: "1"))
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target])
    #expect(try await upgrader.update(run).exitCode == 1)
    do { _ = try await upgrader.route(run); Issue.record("Expected failed preparation to stop routing") } catch {}
}

@Test @MainActor func liveRouteQueriesAdmittedCaskAndUsesTerminalForUnsafeArtifact() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-live-cask-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew")
    let script = """
    #!/bin/sh
    if [ "$1" = info ]; then
      printf '%s' '{"casks":[{"token":"synthetic-app","full_token":"synthetic-app","tap":"homebrew/cask","old_tokens":[],"artifacts":[{"pkg":["synthetic.pkg"]}],"depends_on":{}}]}'
    fi
    """
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let caskfile = root.appendingPathComponent("synthetic-app.json")
    try Data("{\"artifacts\":[]}".utf8).write(to: caskfile)
    let listing = Listing(name: PackageName("synthetic-app")!, kind: .cask, version: "2")
    let target = UpgradeTarget(listing: listing, baseline: .verified(version: "1"), caskfile: caskfile)
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target])
    _ = try await upgrader.update(run)
    let route = try await upgrader.route(run)
    if case .terminal(let id, _) = route { #expect(id == target.id) } else { Issue.record("Expected Terminal route") }
    let log = try String(contentsOf: #require(run.logURL), encoding: .utf8)
    #expect(log.contains("brew info --json=v2 --cask synthetic-app"))
}

@Test @MainActor func liveCaskInfoFailureRoutesTerminal() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-cask-info-fail-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nif [ \"$1\" = info ]; then printf 'synthetic failure' >&2; exit 1; fi\nexit 0\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let caskfile = root.appendingPathComponent("synthetic-app.json")
    try Data("{}".utf8).write(to: caskfile)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-app")!, kind: .cask, version: "2"), baseline: .verified(version: "1"), caskfile: caskfile)
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run)
    if case .terminal(let id, _) = try await upgrader.route(run) { #expect(id == target.id) } else { Issue.record("Expected Terminal route") }
}

@Test @MainActor func runLevelEnvironmentFailureStopsRemainingQueue() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-live-policy-stop-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-brew"), config = root.appendingPathComponent("brew.env")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let first = UpgradeTarget(listing: Listing(name: PackageName("synthetic-a")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let second = UpgradeTarget(listing: Listing(name: PackageName("synthetic-b")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let upgrader = LiveBrewUpgrader(executable: script, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path], systemConfig: config, observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [first, second]); _ = try await upgrader.update(run); _ = try await upgrader.route(run)
    try Data("HOMEBREW_NO_SUDO=\n".utf8).write(to: config)
    do { _ = try await upgrader.upgrade(first, in: run); Issue.record("Expected policy failure") } catch {}
    let log = try String(contentsOf: #require(run.logURL), encoding: .utf8)
    #expect(log.contains("[command failed:"))
    try FileManager.default.removeItem(at: config)
    do { _ = try await upgrader.upgrade(second, in: run); Issue.record("Expected the queue to remain stopped") } catch {}
}

@Test func upgradeOutcomeTreatsLaunchFailureAsFailedNotUnattempted() {
    let before = UpgradeObservation.verified(version: "1")
    #expect(UpgradeOutcome.classify(started: false, interrupted: false, terminal: false, exitCode: nil, diagnostic: "Synthetic launch failure", before: before, after: before) == .failed("Synthetic launch failure"))
    #expect(UpgradeOutcome.classify(started: false, interrupted: false, terminal: false, exitCode: nil, diagnostic: nil, before: before, after: before) == .notAttempted)
}

@Test func caskConfigurationAcceptsOrdinaryDefaultsAndRejectsOverrides() throws {
    let defaults = ["appdir": "/Applications", "fontdir": "/synthetic-home/Library/Fonts"]
    let ordinary = Data("{\"default\":{\"appdir\":\"/Applications\",\"fontdir\":\"/synthetic-home/Library/Fonts\",\"languages\":[]},\"env\":{},\"explicit\":{}}".utf8)
    #expect(CaskConfiguration.reason(saved: ordinary, options: "--appdir='/Applications'", defaults: defaults) == nil)
    let changed = Data("{\"default\":{\"appdir\":\"/Applications\"},\"env\":{},\"explicit\":{\"appdir\":\"/synthetic-custom\"}}".utf8)
    #expect(CaskConfiguration.reason(saved: changed, options: "", defaults: defaults) != nil)
    #expect(CaskConfiguration.reason(saved: ordinary, options: "--appdir=/synthetic-custom", defaults: defaults) != nil)
    #expect(CaskConfiguration.reason(saved: ordinary, options: "--appdir='unterminated", defaults: defaults) != nil)
}

@Test func caskOptionsDoNotDiscardLiteralBackslashesInsideDoubleQuotes() {
    let options = "--appdir=\"/Applica\\tions\""
    #expect(CaskConfiguration.reason(saved: nil, options: options, defaults: ["appdir": "/Applications"]) != nil)
}

@Test @MainActor func liveRouteAdmitsVerifiedCaskWithEmptyArtifactsAndDefaultConfig() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-live-safe-cask-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew")
    let script = """
    #!/bin/sh
    if [ "$1" = info ]; then
      printf '%s' '{"casks":[{"token":"synthetic-app","full_token":"synthetic-app","tap":"homebrew/cask","old_tokens":[],"artifacts":[],"depends_on":{}}]}'
    fi
    """
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let rack = root.appendingPathComponent("Caskroom/synthetic-app"), metadata = rack.appendingPathComponent(".metadata")
    let stage = rack.appendingPathComponent("1"), casks = metadata.appendingPathComponent("1/20261208000000.000/Casks")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: casks, withIntermediateDirectories: true)
    let caskfile = casks.appendingPathComponent("synthetic-app.json")
    try Data("{\"artifacts\":[]}".utf8).write(to: caskfile)
    try Data("{\"source\":{\"tap\":\"homebrew/cask\"},\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[]}".utf8).write(to: metadata.appendingPathComponent("INSTALL_RECEIPT.json"))
    try Data("{\"default\":{\"appdir\":\"/Applications\"},\"env\":{},\"explicit\":{}}".utf8).write(to: metadata.appendingPathComponent("config.json"))
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-app")!, kind: .cask, version: "2"), baseline: .verified(version: "1"), caskfile: caskfile)
    let reader = InstalledReader(prefixes: [HomebrewPrefix(root: root)], applicationDirectories: [])
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), observe: { id in reader.upgradeObservation(id.name, kind: id.kind, prefix: HomebrewPrefix(root: root)) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run)
    #expect(try await upgrader.route(run) == .silent)
    try upgrader.finishRun(run)
    try Data("synthetic unreadable definition".utf8).write(to: caskfile)
    let second = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(second)
    if case .terminal(let id, _) = try await upgrader.route(second) { #expect(id == target.id) }
    else { Issue.record("Expected unreadable admitted cask definition to use Terminal") }
    try upgrader.finishRun(second)
}

@Test func caskPreflightRejectsStageSymlinkOutsideAdmittedRack() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-cask-stage-link-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let rack = root.appendingPathComponent("Caskroom/synthetic-app"), metadata = rack.appendingPathComponent(".metadata"), casks = metadata.appendingPathComponent("1/20261208000000.000/Casks")
    try FileManager.default.createDirectory(at: casks, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: rack.appendingPathComponent("9"), withIntermediateDirectories: true)
    let outside = root.appendingPathComponent("other-stage")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: rack.appendingPathComponent("1"), withDestinationURL: outside)
    let file = casks.appendingPathComponent("synthetic-app.json")
    try Data("{\"artifacts\":[]}".utf8).write(to: file)
    try Data("{\"source\":{\"tap\":\"homebrew/cask\"},\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[]}".utf8).write(to: metadata.appendingPathComponent("INSTALL_RECEIPT.json"))
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-app")!, kind: .cask, version: "2"), baseline: .verified(version: "1"), caskfile: file)
    let definition = Data("{\"old_tokens\":[],\"artifacts\":[],\"depends_on\":{}}".utf8)
    let observation = UpgradeInstallationEvidence(observation: .verified(version: "1"), caskfile: file)
    #expect(CaskPreflight.reason(target: target, definition: definition, prefix: HomebrewPrefix(root: root), effectiveEnvironment: ["HOME": root.path], observation: observation) != nil)
}

@Test func caskOptionsDoNotSplitUnicodeSpaceAsShellWhitespace() {
    let options = "--appdir=/Applications\u{00a0}--fontdir=/synthetic-home/Library/Fonts"
    #expect(CaskConfiguration.reason(saved: nil, options: options, defaults: ["appdir": "/Applications", "fontdir": "/synthetic-home/Library/Fonts"]) != nil)
}

private final class RecordedGroupProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var observed: OwnedBrewRunner.RecordedGroupStatus?
    func capture(_ data: Data, runner: OwnedBrewRunner) {
        guard let pid = Int32(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              let identity = try? OwnedBrewRunner.captureOwnedLeader(pid) else { return }
        let state = OwnedBrewRunner.observeRecordedGroup(leader: identity)
        lock.withLock { observed = state }
        runner.interrupt()
    }
    var status: OwnedBrewRunner.RecordedGroupStatus? { lock.withLock { observed } }
}
@Test func recordedGroupObservationSeesLiveSessionWithoutSignaling() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-recorded-group-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf '%s\\n' \"$$\"\nexec sleep 5\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let runner = OwnedBrewRunner(termDelay: 0.2, killDelay: 0.4), probe = RecordedGroupProbe()
    let result = try await runner.run(executable: script, arguments: [], environment: [:], sink: { _, data in probe.capture(data, runner: runner) })
    #expect(probe.status == .live && result.interrupted)
}

@Test @MainActor func liveCaskRouteAdmitsOwnedLinkAndRechecksBootstrapBeforeSpawn() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-live-link-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew"), info = root.appendingPathComponent("synthetic-info.json"), config = root.appendingPathComponent("brew.env"), marker = root.appendingPathComponent("upgrade-started")
    let script = "#!/bin/sh\nif [ \"$1\" = info ]; then /bin/cat \"$SYNTHETIC_INFO\"; fi\nif [ \"$1\" = upgrade ]; then printf started > \"$SYNTHETIC_MARKER\"; fi\n"
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let rack = root.appendingPathComponent("Caskroom/synthetic-app"), metadata = rack.appendingPathComponent(".metadata"), stage = rack.appendingPathComponent("1"), casks = metadata.appendingPathComponent("1/20261208000000.000/Casks"), bin = root.appendingPathComponent("bin")
    for directory in [stage, casks, bin] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    let fonts = root.appendingPathComponent("Library/Fonts")
    try FileManager.default.createDirectory(at: fonts, withIntermediateDirectories: true)
    let stagedBinary = stage.appendingPathComponent("synthetic-tool"), link = bin.appendingPathComponent("synthetic-tool")
    try Data().write(to: stagedBinary); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: stagedBinary)
    let artifact: [[String: Any]] = [["binary": ["synthetic-tool"]], ["font": ["synthetic-font.otf"]]]
    let caskfile = casks.appendingPathComponent("synthetic-app.json")
    try JSONSerialization.data(withJSONObject: ["artifacts": artifact]).write(to: caskfile)
    try JSONSerialization.data(withJSONObject: ["source": ["tap": "homebrew/cask"], "uninstall_flight_blocks": false, "uninstall_artifacts": artifact]).write(to: metadata.appendingPathComponent("INSTALL_RECEIPT.json"))
    try Data("{\"default\":{\"appdir\":\"/Applications\"},\"env\":{},\"explicit\":{}}".utf8).write(to: metadata.appendingPathComponent("config.json"))
    let record: [String: Any] = ["token": "synthetic-app", "full_token": "synthetic-app", "tap": "homebrew/cask", "old_tokens": [], "artifacts": [["binary": ["synthetic-tool"], "target": link.path], ["font": ["synthetic-font.otf"], "target": fonts.appendingPathComponent("synthetic-font.otf").path]], "depends_on": [:]]
    try JSONSerialization.data(withJSONObject: ["casks": [record]]).write(to: info)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-app")!, kind: .cask, version: "2"), baseline: .verified(version: "1"), caskfile: caskfile)
    let reader = InstalledReader(prefixes: [HomebrewPrefix(root: root)], applicationDirectories: [])
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path, "SYNTHETIC_INFO": info.path, "SYNTHETIC_MARKER": marker.path], systemConfig: config, observe: { id in reader.upgradeObservation(id.name, kind: id.kind, prefix: HomebrewPrefix(root: root)) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run)
    #expect(try await upgrader.route(run) == .silent)
    try Data("HOMEBREW_CASK_OPTS=--fontdir=/synthetic-custom\n".utf8).write(to: config)
    do { _ = try await upgrader.upgrade(target, in: run); Issue.record("Expected launch guard") } catch {}
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    try FileManager.default.removeItem(at: config)
    let second = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(second)
    #expect(try await upgrader.route(second) == .silent)
    try Data("HOMEBREW_CASK_OPTS=--language=synthetic\n".utf8).write(to: config)
    do { _ = try await upgrader.upgrade(target, in: second); Issue.record("Expected changed cask options to require new preflight") } catch {}
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    try FileManager.default.removeItem(at: config)
    let changing = SequencedCaskEnvironment(["HOME": root.path, "SYNTHETIC_INFO": info.path, "SYNTHETIC_MARKER": marker.path])
    let other = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("other-logs")), environmentProvider: { changing.current }, systemConfig: config, observe: { id in reader.upgradeObservation(id.name, kind: id.kind, prefix: HomebrewPrefix(root: root)) })
    let third = try await other.beginRun(scope: .all, targets: [target]); _ = try await other.update(third)
    if case .terminal = try await other.route(third) {} else { Issue.record("Expected changed info environment to require Terminal") }
}

private final class SequencedCaskEnvironment: @unchecked Sendable {
    private let lock = NSLock()
    private let initial: [String: String]
    private var calls = 0
    init(_ initial: [String: String]) { self.initial = initial }
    var current: [String: String] {
        lock.withLock {
            calls += 1
            var result = initial
            if calls >= 3 { result["HOMEBREW_CASK_OPTS"] = "--language=synthetic" }
            return result
        }
    }
}

@Test func caskClassifierUsesArtifactSpecificCompletionAndManpageDestinations() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-cask-destinations-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let bash = root.appendingPathComponent("bash"), fish = root.appendingPathComponent("fish"), zsh = root.appendingPathComponent("zsh"), man = root.appendingPathComponent("man")
    for directory in [bash, fish, zsh, man.appendingPathComponent("man1")] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    let artifacts: [[String: Any]] = [
        ["bash_completion": ["synthetic.bash"], "target": bash.appendingPathComponent("synthetic").path],
        ["fish_completion": ["synthetic"], "target": fish.appendingPathComponent("synthetic.fish").path],
        ["zsh_completion": ["synthetic.zsh"], "target": zsh.appendingPathComponent("_synthetic").path],
        ["manpage": ["synthetic.1"], "target": man.appendingPathComponent("man1/synthetic.1").path]
    ]
    let definition = try JSONSerialization.data(withJSONObject: ["old_tokens": [], "artifacts": artifacts, "depends_on": [:]])
    let saved = Data("{\"artifacts\":[]}".utf8), receipt = Data("{\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[]}".utf8)
    #expect(SudoClassifier().reason(newDefinition: definition, savedDefinition: saved, receipt: receipt, stagedDirectory: root, destinations: ["bash_completion": bash, "fish_completion": fish, "zsh_completion": zsh, "manpage": man]) == nil)
}

@Test func caskClassifierRejectsMalformedSavedStubFields() {
    let safe = Data("{\"old_tokens\":[],\"artifacts\":[],\"depends_on\":{}}".utf8)
    let receipt = Data("{\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[]}".utf8)
    let invalidVersion = Data("{\"version\":42,\"artifacts\":[]}".utf8)
    let invalidURL = Data("{\"url_specs\":\"not a map\",\"artifacts\":[]}".utf8)
    #expect(SudoClassifier().reason(newDefinition: safe, savedDefinition: invalidVersion, receipt: receipt, stagedDirectory: FileManager.default.temporaryDirectory, destinations: [:]) != nil)
    #expect(SudoClassifier().reason(newDefinition: safe, savedDefinition: invalidURL, receipt: receipt, stagedDirectory: FileManager.default.temporaryDirectory, destinations: [:]) != nil)
}

@Test func noSudoDetectionScansWholeStepEvenAfterEarlierError() {
    let text = "Error: synthetic installer failed\nsudo is unavailable or disabled by HOMEBREW_NO_SUDO.\n"
    #expect(BrewCommandSupport.isNoSudoRefusal(text))
    let old = UpgradeObservation.verified(version: "1")
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: false, exitCode: 1, diagnostic: "Error: synthetic installer failed", before: old, after: old, noSudoRefusal: true) == .needsPassword)
    #expect(UpgradeOutcome.classify(started: true, interrupted: false, terminal: true, exitCode: 1, diagnostic: "Error: synthetic installer failed", before: old, after: old, noSudoRefusal: true) == .failed("Error: synthetic installer failed"))
}

@Test @MainActor func runCanBePublishedBeforeLogCreationFailure() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-log-create-fail-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let blocked = root.appendingPathComponent("not-a-directory")
    try Data("synthetic".utf8).write(to: blocked)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-tool")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let run = UpgradeRun(scope: .all, targets: [target])
    let upgrader = LiveBrewUpgrader(executable: root.appendingPathComponent("synthetic-brew"), prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: blocked), environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    do { try await upgrader.beginRun(run); Issue.record("Expected log creation failure") } catch {}
    #expect(run.targets.count == 1 && run.logURL == nil && run.phase == .preparing)
}

@Test func upgradeOutcomeFormatsEachRowConsistently() {
    #expect(UpgradeOutcome.upgraded(to: "2").rowText == "Upgraded to 2")
    #expect(UpgradeOutcome.completedUnverified.rowText == "Command finished. Version change couldn't be verified.")
    #expect(UpgradeOutcome.needsPassword.rowText == "Needs your password")
    #expect(UpgradeOutcome.failed("synthetic failure").rowText == "Upgrade failed: synthetic failure")
    #expect(UpgradeOutcome.failed("Upgrade stopped").rowText == "Upgrade stopped")
    #expect(UpgradeOutcome.failed("The Terminal run ended early").rowText == "The Terminal run ended early")
    #expect(UpgradeOutcome.nothingToUpgrade(nil).rowText == "Nothing to upgrade")
    #expect(UpgradeOutcome.notAttempted.rowText == "Not attempted")
}

@Test func noSudoDetectionRejectsUnrelatedSimilarWording() {
    let message = "Warning: A synthetic artifact requires sudo, but sudo is unavailable or HOMEBREW_NO_SUDO is set."
    #expect(!BrewCommandSupport.isNoSudoRefusal(message))
}


@Test func ownedScannerDiscardsAHelperThatChangesGroups() async throws {
    try await runBlockingPTY {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-roster-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("fixture.c"), binary = root.appendingPathComponent("fixture")
        try Data("""
        #include <stdio.h>
        #include <unistd.h>
        #include <sys/wait.h>
        int main(int argc, char **argv) {
            if (chdir(argv[1]) || getpgrp() != getpid()) return 1;
            pid_t child = fork();
            if (child < 0) return 2;
            if (child == 0) {
                alarm(15);
                while (access("move", F_OK)) usleep(10000);
                if (setpgid(0, 0) || !fopen("moved", "w")) _exit(3);
                while (access("release", F_OK)) usleep(10000);
                _exit(0);
            }
            alarm(20);
            FILE *file = fopen("ready", "w");
            if (file) { fprintf(file, "%d", child); fclose(file); }
            int status;
            return waitpid(child, &status, 0) != child || status != 0;
        }
        """.utf8).write(to: source)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
        compiler.arguments = [source.path, "-o", binary.path]
        try compiler.run(); compiler.waitUntilExit(); try #require(compiler.terminationStatus == 0)
        var attr: posix_spawnattr_t?
        try #require(posix_spawnattr_init(&attr) == 0)
        defer { posix_spawnattr_destroy(&attr) }
        try #require(posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0)
        var pid: pid_t = 0, args = [strdup(binary.path), strdup(root.path), nil]
        defer { args.compactMap { $0 }.forEach { free($0) } }
        let spawn = posix_spawn(&pid, binary.path, nil, &attr, &args, nil)
        try #require(spawn == 0)
        let move = root.appendingPathComponent("move"), ready = root.appendingPathComponent("ready")
        defer {
            try? Data().write(to: move)
            try? Data().write(to: root.appendingPathComponent("release"))
            var status: Int32 = 0, collected: pid_t
            repeat { collected = waitpid(pid, &status, 0) } while collected < 0 && errno == EINTR
            #expect(collected == pid && status == 0)
        }
        func awaitMarker(_ check: () -> Bool) throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !check() && ContinuousClock.now < deadline { usleep(10_000) }
            try #require(check())
        }
        try awaitMarker { (try? Data(contentsOf: ready).isEmpty) == false }
        let helper = try #require(pid_t(try String(contentsOf: ready, encoding: .utf8)))
        let leader = try OwnedBrewRunner.captureOwnedLeader(pid)
        let stale = try OwnedBrewRunner.scan(leader: leader, roster: {
            let pids = try OwnedBrewRunner.groupPIDs(pid)
            try #require(pids.contains(helper))
            try Data().write(to: move)
            try awaitMarker { FileManager.default.fileExists(atPath: root.appendingPathComponent("moved").path) }
            return pids
        })
        #expect(stale == .inconsistent(pid: helper, group: UInt32(helper)))
        #expect(try OwnedBrewRunner.scan(leader: leader) == .complete([leader]))
        #expect(getpgid(helper) == helper)
    }
}

private typealias Leader = OwnedBrewRunner.OwnedProcessIdentity
private let bound = Leader(pid: 11, seconds: 10, micros: 3)

private func record(_ pid: pid_t, group: UInt32 = 11, zombie: Bool = false) -> proc_bsdinfo {
    var info = proc_bsdinfo()
    info.pbi_pid = UInt32(pid); info.pbi_pgid = group
    info.pbi_start_tvsec = 10; info.pbi_start_tvusec = 3
    info.pbi_status = zombie ? UInt32(SZOMB) : UInt32(SRUN)
    return info
}

@Test func ownedScannerRejectsMixedAndInvalidSamples() throws {
    for roster: [pid_t] in [[12, 13, 14, 11], [14, 13, 11], [12, 13]] {
        var reads: [pid_t] = []
        #expect(throws: OwnedBrewError.self) {
            try OwnedBrewRunner.scan(leader: bound, roster: { roster }, read: { pid in
                reads.append(pid)
                if pid == 14 { throw OwnedBrewError("denied") }
                return record(pid, group: pid == 13 ? 77 : 11)
            })
        }
        #expect(reads.first == (roster.contains(11) ? 11 : nil))
        if roster.contains(14) { #expect(reads.last == 14) }
    }
    var invalid = record(12, group: 77)
    invalid.pbi_start_tvsec = 0; invalid.pbi_start_tvusec = 0
    for bad in [invalid, record(13, group: 77)] {
        #expect(throws: OwnedBrewError.self) {
            try OwnedBrewRunner.scan(leader: bound, roster: { [11, 12] }, read: { $0 == 11 ? record(11) : bad })
        }
    }
    var replaced = record(11); replaced.pbi_start_tvusec += 1
    #expect(throws: OwnedBrewError.self) {
        try OwnedBrewRunner.scan(leader: bound, roster: { [11] }, read: { _ in replaced })
    }
    #expect(try OwnedBrewRunner.scan(leader: bound, roster: { [11, 12, 13] }, read: {
        $0 == 12 ? nil : record($0, zombie: $0 == 13)
    }) == .complete([bound]))
    #expect(try OwnedBrewRunner.scan(leader: bound, roster: { [11, 12, 13, 14] }, read: {
        record($0, group: $0 < 13 ? 11 : 99)
    }) == .inconsistent(pid: 14, group: 99))
}

@Test func ownedProofRequiresTheSameZombieThroughout() throws {
    for pass in [1, 2] {
        for bad: [pid_t] in [[], [12]] {
            var calls = 0
            #expect(throws: OwnedBrewError.self) {
                try OwnedBrewRunner.ownedProof(leader: bound, roster: { calls += 1; return calls == pass ? bad : [11] },
                                               read: { record($0, zombie: true) })
            }
        }
    }
    for index in 1...4 {
        var calls = 0
        #expect(throws: OwnedBrewError.self) {
            try OwnedBrewRunner.ownedProof(leader: bound, roster: { [11] }, read: { pid in
                calls += 1
                var info = record(pid, zombie: true)
                if calls == index { info.pbi_start_tvsec += 1 }
                return info
            })
        }
    }
    var pass = 0
    #expect(try !OwnedBrewRunner.ownedProof(leader: bound, roster: { pass += 1; return pass == 1 ? [11] : [12, 11] },
                                            read: { record($0, zombie: $0 == 11) }))
    pass = 0
    #expect(try OwnedBrewRunner.ownedProof(leader: bound, roster: { pass += 1; return pass == 1 ? [12, 11] : [11] },
                                           read: { record($0, zombie: true) }))
}

// Each trace is confined to its runner's synchronous callbacks until both runs finish.
private final class MonitorTrace: @unchecked Sendable {
    var scans = 0, problems = 0
    var summaries: [String] = []
    var signals: [Int32] = []
    var pid: pid_t = 0

    func run(_ operations: OwnedMonitorOperations, executable: String, arguments: [String]) async throws -> OwnedBrewRunner.Result {
        let runner = OwnedBrewRunner(operations: operations)
        return try await runner.run(executable: URL(fileURLWithPath: executable), arguments: arguments,
                                    environment: [:], timeout: nil, validateEnvironment: { $0 },
                                    onProblem: { _ in self.problems += 1 }, progress: { event in
            switch event {
            case .started: runner.interrupt()
            case .monitoring(let summary): self.summaries.append(summary)
            case .exited: break
            }
        }, sink: { _, _ in })
    }
}

@Test func ownedMonitorIsolatesOverlappingCancellationAndFaults() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-overlap-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let release = root.appendingPathComponent("release")
    let stale = DispatchSemaphore(value: 0), denied = DispatchSemaphore(value: 0)
    let failing = MonitorTrace(), recovering = MonitorTrace()
    var first = OwnedMonitorOperations(), second = OwnedMonitorOperations()
    first.scan = { leader in
        failing.scans += 1
        if failing.scans == 1 {
            failing.pid = leader.pid
            #expect(stale.wait(timeout: .now() + 5) == .success)
            throw OwnedBrewError("Synthetic concurrent denial")
        }
        let sample = try OwnedBrewRunner.scan(leader: leader)
        if failing.scans == 2 {
            #expect(failing.problems == 1)
            if case .complete(let members) = sample { #expect(members.contains(leader)) }
            else { Issue.record("Expected a fresh live roster after denial") }
            denied.signal()
        }
        return sample
    }
    first.signal = { _, _, signal in failing.signals.append(signal) }
    second.scan = { leader in
        recovering.scans += 1
        if recovering.scans == 1 {
            recovering.pid = leader.pid
            stale.signal()
            return .inconsistent(pid: 77, group: 88)
        }
        if recovering.scans == 2 { #expect(denied.wait(timeout: .now() + 5) == .success) }
        return try OwnedBrewRunner.scan(leader: leader)
    }
    second.signal = { members, leader, signal in
        recovering.signals.append(signal)
        #expect(members == [leader])
        try OwnedBrewRunner.signalMembers(members, leader: leader, signal: signal)
    }
    let hold = #"n=0; while [ ! -e "$1" ] && [ "$n" -lt 600 ]; do /bin/sleep 0.02; n=$((n + 1)); done"#
    let firstOps = first, secondOps = second
    let held = Task {
        try await failing.run(firstOps, executable: "/bin/sh", arguments: ["-c", hold, "fixture", release.path])
    }
    let other = Task { try await recovering.run(secondOps, executable: "/bin/sleep", arguments: ["12"]) }
    let recovered = await other.result
    // Keep the denied command alive through the other command's complete recovery.
    try? Data().write(to: release)
    let failure = await held.result
    #expect(failing.pid != recovering.pid && failing.pid > 0 && recovering.pid > 0)
    #expect(failing.problems == 1 && failing.signals.isEmpty && failing.scans > 1)
    #expect(failing.summaries == ["[monitor fatal category=membership leader=\(failing.pid) discarded=0 recovered=0 max=0]"])
    if case .failure(let error) = failure { #expect(error.localizedDescription == "Synthetic concurrent denial") }
    else { Issue.record("Expected the held command's inspection failure") }
    let result = try recovered.get()
    #expect(result.interrupted && result.exitCode == 128 + SIGINT)
    #expect(recovering.problems == 0 && recovering.signals == [SIGINT])
    #expect(recovering.summaries == ["[monitor recovered leader=\(recovering.pid) discarded=1 recovered=1 max=1 member=77 expected=\(recovering.pid) observed=88 phase=cancelling]"])
}

// Confined to one synchronous monitor. The script supplies each poll's monotonic time.
private final class PollScript: @unchecked Sendable {
    var exited = true, proved = true, denied = "", scans = 0
    var sample = OwnedMembership.complete([])
    var signals: [Int32] = []
    var problems: [String] = []
    func check(_ phase: String) throws {
        if denied == phase { throw OwnedBrewError("synthetic fault") }
    }
    func monitor(deadline: TimeInterval? = nil) -> OwnedCommandMonitor {
        var ops = OwnedMonitorOperations()
        ops.capture = { _ in try self.check("capture"); return bound }
        ops.probe = { _ in try self.check("leader"); return self.exited }
        ops.scan = { _ in self.scans += 1; try self.check("membership"); return self.sample }
        ops.proof = { _ in try self.check("proof"); return self.proved }
        ops.signal = { members, _, signal in
            self.signals.append(signal)
            #expect(members.first == bound)
            try self.check("signal")
        }
        return OwnedCommandMonitor(pid: 11, deadline: deadline, operations: ops)
    }
    func poll(_ monitor: inout OwnedCommandMonitor, _ now: Double, stop: Bool = false) -> Bool {
        monitor.poll(now: now, cancelling: stop) { self.problems.append($0.localizedDescription) }
    }
}

@Test func ownedMonitorTracksConsecutiveScansAndDeadline() throws {
    for times in [[0.0, 0.5, 1], [0, 0.1, 0.2, 1.1], [0, 1.1, 1.2]] {
        let s = PollScript()
        var monitor = s.monitor(deadline: times.last)
        s.exited = false
        #expect(!s.poll(&monitor, 0) && s.scans == 0)
        for (i, t) in times.enumerated() {
            if i == 1 {
                s.exited = false
                #expect(!s.poll(&monitor, t / 2) && s.scans == 1)
            }
            s.exited = true
            s.sample = .inconsistent(pid: pid_t(20 + i), group: 88)
            #expect(monitor.failure == nil)
            #expect(!s.poll(&monitor, t))
        }
        #expect(monitor.timedOut && s.signals.isEmpty && s.problems.count == 1)
        let summary = try #require(monitor.summary)
        #expect(summary == "[monitor fatal category=unstable leader=11 discarded=\(times.count) recovered=0 max=\(times.count) member=\(19 + times.count) expected=11 observed=88 phase=cancelling]")
        s.sample = .complete([bound])
        #expect(!s.poll(&monitor, 20))
        s.sample = .complete([])
        #expect(s.poll(&monitor, 21))
        monitor.collectionFailed(OwnedBrewError("later"))
        #expect(monitor.summary == summary && s.signals.isEmpty)
    }
}

@Test func ownedMonitorRecoversAndEscalatesOnlyFromFreshSamples() {
    let s = PollScript()
    var monitor = s.monitor()
    for t in [0.0, 4] {
        s.sample = .inconsistent(pid: 12, group: 88)
        for delta in [0.0, 0.1, 0.2] { #expect(!s.poll(&monitor, t + delta, stop: true)) }
        s.sample = .complete([bound])
        #expect(!s.poll(&monitor, t + 0.3))
    }
    #expect(monitor.summary == "[monitor recovered leader=11 discarded=6 recovered=2 max=3 member=12 expected=11 observed=88 phase=cancelling]")
    s.sample = .inconsistent(pid: 18, group: 88)
    #expect(!s.poll(&monitor, 10))
    #expect(s.signals == [SIGINT])
    s.sample = .complete([bound])
    #expect(!s.poll(&monitor, 10.1))
    #expect(!s.poll(&monitor, 15))
    #expect(s.signals == [SIGINT, SIGTERM, SIGKILL])
}

@Test func ownedMonitorPrioritizesProofAtDeadlineAndLatchesFirstFault() {
    let s = PollScript()
    var monitor = s.monitor(deadline: 1)
    #expect(s.poll(&monitor, 1))
    #expect(!monitor.timedOut && monitor.summary == nil)
    monitor.collectionFailed(OwnedBrewError("synthetic"))
    #expect(monitor.summary == "[monitor fatal category=collection leader=11 discarded=0 recovered=0 max=0]")
    monitor = s.monitor(deadline: 1)
    s.proved = false
    #expect(!s.poll(&monitor, 1) && monitor.timedOut)
    s.proved = true
    #expect(s.poll(&monitor, 2) && monitor.timedOut)
    for phase in ["capture", "leader", "membership", "proof", "signal"] {
        let script = PollScript()
        var command = script.monitor(deadline: 1)
        script.denied = phase
        if phase == "signal" { script.sample = .complete([bound, Leader(pid: 12, seconds: 1, micros: 0)]) }
        #expect(!script.poll(&command, 1))
        #expect(command.timedOut && script.problems.count == 1)
        let category = phase == "capture" ? "leader" : phase
        #expect(command.summary == "[monitor fatal category=\(category) leader=11 discarded=0 recovered=0 max=0]")
        script.denied = ""
        script.sample = .complete([bound])
        #expect(!script.poll(&command, 20))
        #expect(script.signals == (phase == "signal" ? [SIGINT] : []))
        script.sample = .complete([])
        #expect(script.poll(&command, 21))
    }
}

private final class SyntheticInspectionDenial: @unchecked Sendable {
    private let lock = NSLock()
    private var first = true
    func inspect(_ leader: OwnedBrewRunner.OwnedProcessIdentity) throws -> Bool {
        let deny = lock.withLock { let current = first; first = false; return current }
        if deny { throw OwnedBrewError("Synthetic inspection denied.") }
        return try OwnedBrewRunner.probe(leader)
    }
}
private final class ProblemTime: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval?
    func record() { lock.withLock { time = ProcessInfo.processInfo.systemUptime } }
    var value: TimeInterval? { lock.withLock { time } }
}
@Test func ownedRunnerKeepsBusyAndDisablesSignalsAfterInspectionDenial() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owned-denied-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf 'ready'\nexec sleep 1\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let denial = SyntheticInspectionDenial()
    var operations = OwnedMonitorOperations()
    operations.probe = { try denial.inspect($0) }
    let runner = OwnedBrewRunner(termDelay: 0.1, killDelay: 0.2, operations: operations)
    let start = Date()
    let uptime = ProcessInfo.processInfo.systemUptime, problem = ProblemTime()
    do { _ = try await runner.run(executable: executable, arguments: [], environment: [:], onProblem: { _ in problem.record() }, sink: { _, _ in runner.interrupt() }); Issue.record("Expected inspection failure") }
    catch { #expect(error.localizedDescription.contains("Synthetic inspection denied")) }
    #expect(Date().timeIntervalSince(start) >= 1)
    #expect(problem.value.map { $0 - uptime < 0.8 } == true)
}

@Test @MainActor func formulaWithoutManagedBaselineCannotStartSilentCommand() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-formula-no-version-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew"), marker = root.appendingPathComponent("started")
    try Data("#!/bin/sh\nif [ \"$1\" = upgrade ]; then printf started > \"$SYNTHETIC_MARKER\"; fi\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-tool")!, kind: .formula, version: "2"), baseline: .verified(version: nil))
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path, "SYNTHETIC_MARKER": marker.path], systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: nil)) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target])
    do { _ = try await upgrader.update(run); Issue.record("Expected missing version rejection before preparation") } catch {}
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}

@Test func caskConfigurationIgnoresDestinationOverridesForInactiveArtifacts() {
    let saved = Data("{\"default\":{\"appdir\":\"/synthetic-custom\"},\"env\":{},\"explicit\":{}}".utf8)
    #expect(CaskConfiguration.reason(saved: saved, options: "--appdir=/synthetic-custom", defaults: [:]) == nil)
}

@Test func caskClassifierChecksBothDefinitionsDependenciesAndFlightBlocks() {
    let savedEmpty = "{\"artifacts\":[]}", receiptEmpty = "{\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[]}", safe = "{\"old_tokens\":[],\"artifacts\":[],\"depends_on\":{}}"
    let cases: [(String, String, String, Bool)] = [
        ("{\"old_tokens\":[],\"artifacts\":[{\"stage_only\":[true]}],\"depends_on\":{}}", savedEmpty, receiptEmpty, true),
        ("{\"old_tokens\":[],\"artifacts\":[{\"uninstall\":[{\"quit\":\"synthetic.bundle\",\"signal\":[[\"TERM\",\"synthetic.bundle\"]],\"login_item\":\"synthetic\",\"trash\":\"synthetic\",\"on_upgrade\":[\"signal\"]}]}],\"depends_on\":{}}", savedEmpty, receiptEmpty, true),
        ("{\"old_tokens\":[\"synthetic-old\"],\"artifacts\":[],\"depends_on\":{}}", savedEmpty, receiptEmpty, false),
        ("{\"old_tokens\":[],\"artifacts\":[],\"depends_on\":{\"cask\":[\"synthetic-dependency\"]}}", savedEmpty, receiptEmpty, false),
        ("{\"old_tokens\":[],\"artifacts\":[{\"preflight\":null}],\"depends_on\":{}}", savedEmpty, receiptEmpty, false),
        ("{\"old_tokens\":[],\"artifacts\":[{\"stage_only\":[false]}],\"depends_on\":{}}", savedEmpty, receiptEmpty, false),
        (safe, savedEmpty, "{\"uninstall_flight_blocks\":true,\"uninstall_artifacts\":[]}", false),
        (safe, savedEmpty, "{\"uninstall_artifacts\":[]}", false),
        (safe, "{}", receiptEmpty, false),
        (safe, "{}", "{\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[{\"uninstall\":[{\"script\":\"synthetic\"}]}]}", false),
        ("{\"old_tokens\":[],\"artifacts\":[{\"uninstall\":[{\"on_upgrade\":[\"script\"]}]}],\"depends_on\":{}}", savedEmpty, receiptEmpty, false)
    ]
    for (definition, saved, receipt, allowed) in cases {
        let reason = SudoClassifier().reason(newDefinition: Data(definition.utf8), savedDefinition: Data(saved.utf8), receipt: Data(receipt.utf8), stagedDirectory: FileManager.default.temporaryDirectory, destinations: [:])
        #expect((reason == nil) == allowed, "Unexpected result for synthetic fixture: \(definition)")
    }
}

private final class LaunchGate: @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let interrupted = DispatchSemaphore(value: 0)
    func waitEntered() -> Bool { entered.wait(timeout: .now() + 5) == .success }
    func waitInterrupted() -> Bool { interrupted.wait(timeout: .now() + 1) == .success }
}
@Test func ownedRunnerLatchesStopDuringLaunchValidationBeforeSpawning() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owned-launch-race-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-brew"), marker = root.appendingPathComponent("started")
    try Data("#!/bin/sh\nprintf started > \"$1\"\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let runner = OwnedBrewRunner(), gate = LaunchGate()
    let command = Task.detached { try await runner.run(executable: script, arguments: [marker.path], environment: [:], validateEnvironment: { env in
        gate.entered.signal(); gate.release.wait(); return env
    }, sink: { _, _ in }) }
    let entered = gate.waitEntered()
    let stopper = Task.detached { runner.interrupt(); gate.interrupted.signal() }
    let latched = gate.waitInterrupted()
    gate.release.signal()
    _ = await stopper.value
    do { _ = try await command.value } catch {}
    #expect(entered && latched)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}

@Test func ownedRunnerDisablesFurtherSignalsAfterSignalingDenial() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-owned-signal-denied-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nprintf ready\nexec sleep 1\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    var operations = OwnedMonitorOperations()
    operations.signal = { _, _, _ in throw OwnedBrewError("Synthetic signal denied.") }
    let runner = OwnedBrewRunner(termDelay: 0.1, killDelay: 0.2, operations: operations)
    let start = Date(), problem = ProblemTime()
    do { _ = try await runner.run(executable: executable, arguments: [], environment: [:], onProblem: { _ in problem.record() }, sink: { _, _ in runner.interrupt() }); Issue.record("Expected signaling failure") }
    catch { #expect(error.localizedDescription.contains("Synthetic signal denied")) }
    #expect(Date().timeIntervalSince(start) >= 1 && problem.value != nil)
}

@Test @MainActor func ownedMonitorKeepsDrainedBytesWhenFailureTrailerCannotBeWritten() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-failed-trailer-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let script = root.appendingPathComponent("synthetic-brew"), saved = root.appendingPathComponent("saved")
    try Data("""
    #!/bin/sh
    if [ "$1" = upgrade ]; then
      n=0
      while [ ! -e "$HOME/release" ] && [ "$n" -lt 500 ]; do /bin/sleep 0.02; n=$((n + 1)); done
      [ -e "$HOME/release" ] || exit 1
      printf 'recorded after denial'
      exit 7
    fi
    """.utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    let state = SyntheticEnvironment([:]), denial = SyntheticInspectionDenial()
    var operations = OwnedMonitorOperations()
    operations.probe = { leader in
        if state.current["log"] != nil {
            do { return try denial.inspect(leader) }
            catch { try Data().write(to: root.appendingPathComponent("release")); throw error }
        }
        return try OwnedBrewRunner.probe(leader)
    }
    let runner = OwnedBrewRunner(operations: operations, collect: { pid, status in
        let collected = waitpid(pid, &status, 0)
        if collected == pid, let log = state.current["log"] {
            try? FileManager.default.moveItem(at: URL(fileURLWithPath: log), to: saved)
        }
        return collected
    })
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let upgrader = LiveBrewUpgrader(executable: script, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(home: root),
                                    environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"),
                                    runnerFactory: { runner }, observe: { _ in .init(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target])
    _ = try await upgrader.update(run); _ = try await upgrader.route(run)
    state.set("log", try #require(run.logURL).path)
    do { _ = try await upgrader.upgrade(target, in: run); Issue.record("Expected missing transcript") }
    catch { #expect((error as? POSIXError)?.code == .ENOENT) }
    let step = try #require(run.steps[target.id])
    #expect(step.exitCode == 7 && step.diagnostic == "Synthetic inspection denied.")
    let range = try #require(step.outputRange)
    #expect(try Data(contentsOf: saved).subdata(in: range) == Data("recorded after denial".utf8))
}

@Test @MainActor func missingRunLogStopsBeforeHomebrewLaunch() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-live-log-error-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew"), marker = root.appendingPathComponent("started")
    try Data("#!/bin/sh\nprintf started > \"$SYNTHETIC_MARKER\"\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-tool")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path, "SYNTHETIC_MARKER": marker.path], systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target])
    try FileManager.default.removeItem(at: #require(run.logURL))
    do { _ = try await upgrader.update(run); Issue.record("Expected log append failure") } catch {}
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}

@Test func caskInfoRejectsMismatchedFieldsAndMalformedRecords() {
    let name = PackageName("synthetic-owner/synthetic-tap/synthetic-app")!
    let inconsistent = Data("{\"casks\":[{\"token\":\"synthetic-app\",\"full_token\":\"synthetic-app\",\"tap\":\"synthetic-owner/synthetic-tap\"}]}".utf8)
    let missing = Data("{\"casks\":[{\"token\":\"synthetic-app\",\"full_token\":\"synthetic-owner/synthetic-tap/synthetic-app\"}]}".utf8)
    #expect(CaskInfoMatcher.match(inconsistent, requested: [name], complete: true).isEmpty)
    #expect(CaskInfoMatcher.match(missing, requested: [name], complete: true).isEmpty)
    #expect(CaskInfoMatcher.match(Data("not JSON".utf8), requested: [name], complete: true).isEmpty)
}

@Test @MainActor func noAdmittedTargetsDoNotStartPreparation() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-no-admitted-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew"), marker = root.appendingPathComponent("started")
    try Data("#!/bin/sh\nprintf started > \"$SYNTHETIC_MARKER\"\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-tool")!, kind: .formula, version: "2"), baseline: .identityUnverified)
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path, "SYNTHETIC_MARKER": marker.path], systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .identityUnverified) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target])
    do { _ = try await upgrader.update(run); Issue.record("Expected no admissible targets") } catch {}
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}

private final class SyntheticEnvironment: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]
    init(_ values: [String: String]) { self.values = values }
    func set(_ key: String, _ value: String) { lock.withLock { values[key] = value } }
    var current: [String: String] { lock.withLock { values } }
}
@Test @MainActor func liveRunnerReadsLaunchingEnvironmentForEachCommand() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-live-env-refresh-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("synthetic-brew"), marker = root.appendingPathComponent("started"), xdg = root.appendingPathComponent("xdg/homebrew")
    try FileManager.default.createDirectory(at: xdg, withIntermediateDirectories: true)
    try Data("HOMEBREW_NO_SUDO=\n".utf8).write(to: xdg.appendingPathComponent("brew.env"))
    try Data("#!/bin/sh\nif [ \"$1\" = upgrade ]; then printf started > \"$SYNTHETIC_MARKER\"; fi\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let source = SyntheticEnvironment(["HOME": root.path, "SYNTHETIC_MARKER": marker.path])
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-tool")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environmentProvider: { source.current }, systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run); _ = try await upgrader.route(run)
    source.set("XDG_CONFIG_HOME", root.appendingPathComponent("xdg").path)
    do { _ = try await upgrader.upgrade(target, in: run); Issue.record("Expected changed launch environment to be rejected") } catch {}
    #expect(!FileManager.default.fileExists(atPath: marker.path))
}

@Test(arguments: [false, true]) @MainActor func logFailureAfterCommandExitRetainsObservedStepEvidence(_ duringDrain: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-log-failure-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew"), marker = root.appendingPathComponent("started")
    let script = "#!/bin/sh\nif [ \"$1\" = upgrade ]; then printf started > \"$SYNTHETIC_MARKER\"; /bin/rm \"$SYNTHETIC_LOG\"; \(duringDrain ? "printf synthetic-output" : ":"); fi\nexit 0\n"
    try Data(script.utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let env = SyntheticEnvironment(["HOME": root.path, "SYNTHETIC_MARKER": marker.path])
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environmentProvider: { env.current }, systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run); _ = try await upgrader.route(run)
    env.set("SYNTHETIC_LOG", try #require(run.logURL).path)
    do { _ = try await upgrader.upgrade(target, in: run); Issue.record("Expected log failure") } catch {}
    #expect(FileManager.default.fileExists(atPath: marker.path))
    #expect(run.steps[target.id]?.started == true)
    #expect(run.steps[target.id]?.exitCode == 0)
    #expect(run.steps[target.id]?.seconds != nil)
    #expect(run.steps[target.id]?.outputRange?.isEmpty == true)
}

@Test @MainActor func runningPackagePublishesStartedEvidenceBeforeExit() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-start-evidence-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew"), marker = root.appendingPathComponent("started"), release = root.appendingPathComponent("release")
    let script = "#!/bin/sh\nif [ \"$1\" = upgrade ]; then printf started > \"$SYNTHETIC_MARKER\"; n=0; while [ ! -e \"$SYNTHETIC_RELEASE\" ] && [ \"$n\" -lt 600 ]; do /bin/sleep 0.05; n=$((n + 1)); done; [ -e \"$SYNTHETIC_RELEASE\" ] || exit 1; fi\n"
    try Data(script.utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path, "SYNTHETIC_MARKER": marker.path, "SYNTHETIC_RELEASE": release.path], systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run); _ = try await upgrader.route(run)
    let command = Task { try await upgrader.upgrade(target, in: run) }
    do {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while (run.steps[target.id]?.started != true || !FileManager.default.fileExists(atPath: marker.path)) && ContinuousClock.now < deadline { await Task.yield() }
        #expect(run.steps[target.id]?.started == true && run.steps[target.id]?.exitCode == nil)
        try Data().write(to: release)
        #expect(try await command.value.exitCode == 0)
    } catch {
        try? Data().write(to: release); _ = try? await command.value; throw error
    }
    try upgrader.finishRun(run)
}

@Test func caskPreflightRejectsSavedVersionThatConflictsWithSelectedMetadata() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-cask-version-conflict-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let rack = root.appendingPathComponent("Caskroom/synthetic-app"), metadata = rack.appendingPathComponent(".metadata"), casks = metadata.appendingPathComponent("1/20261208000000.000/Casks")
    try FileManager.default.createDirectory(at: rack.appendingPathComponent("1"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: casks, withIntermediateDirectories: true)
    let file = casks.appendingPathComponent("synthetic-app.json")
    try Data("{\"version\":\"9\",\"artifacts\":[]}".utf8).write(to: file)
    try Data("{\"source\":{\"tap\":\"homebrew/cask\"},\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[]}".utf8).write(to: metadata.appendingPathComponent("INSTALL_RECEIPT.json"))
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-app")!, kind: .cask, version: "2"), baseline: .verified(version: "1"), caskfile: file)
    let definition = Data("{\"old_tokens\":[],\"artifacts\":[],\"depends_on\":{}}".utf8)
    #expect(CaskPreflight.reason(target: target, definition: definition, prefix: HomebrewPrefix(root: root), effectiveEnvironment: ["HOME": root.path], observation: UpgradeInstallationEvidence(observation: .verified(version: "1"), caskfile: file)) != nil)
}

@Test @MainActor func finishRunRefusesActiveChildThenReleasesSettledState() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-live-finish-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let executable = root.appendingPathComponent("synthetic-brew"), marker = root.appendingPathComponent("started")
    let release = root.appendingPathComponent("release"), acknowledged = root.appendingPathComponent("acknowledged")
    defer { try? FileManager.default.removeItem(at: root) }
    let script = "#!/bin/sh\nprintf started > \"$SYNTHETIC_MARKER\"\nn=0\nwhile [ ! -e \"$SYNTHETIC_RELEASE\" ] && [ \"$n\" -lt 600 ]; do /bin/sleep 0.05; n=$((n + 1)); done\n[ -e \"$SYNTHETIC_RELEASE\" ] || exit 1\nprintf done > \"$SYNTHETIC_ACK\"\n"
    try Data(script.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-tool")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path, "SYNTHETIC_MARKER": marker.path, "SYNTHETIC_RELEASE": release.path, "SYNTHETIC_ACK": acknowledged.path], systemConfig: root.appendingPathComponent("missing"), observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target])
    let command = Task { try await upgrader.update(run) }
    do {
        for _ in 0..<500 where !FileManager.default.fileExists(atPath: marker.path) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(FileManager.default.fileExists(atPath: marker.path))
        do { try upgrader.finishRun(run); Issue.record("Expected active run to remain owned") } catch {}
        try Data().write(to: release)
        let result = try await command.value
        #expect(result.exitCode == 0)
        #expect(FileManager.default.fileExists(atPath: acknowledged.path))
    } catch {
        try? Data().write(to: release)
        _ = try? await command.value
        throw error
    }
    try upgrader.finishRun(run)
    #expect(run.phase == .finished)
    do { _ = try await upgrader.update(run); Issue.record("Expected released run to reject work") } catch {}
}

@Test func caskClassifierRejectsMovedArtifactSymlinkAndExplicitTarget() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-cask-moved-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage"), apps = root.appendingPathComponent("apps")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
    let source = stage.appendingPathComponent("Synthetic.app")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    let target = apps.appendingPathComponent("Synthetic.app")
    try FileManager.default.createSymbolicLink(at: target, withDestinationURL: source)
    let saved = Data("{\"artifacts\":[]}".utf8), receipt = Data("{\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[]}".utf8)
    let moved = try JSONSerialization.data(withJSONObject: ["old_tokens": [], "artifacts": [["app": ["Synthetic.app"], "target": target.path]], "depends_on": [:]])
    #expect(SudoClassifier().reason(newDefinition: moved, savedDefinition: saved, receipt: receipt, stagedDirectory: stage, destinations: ["app": apps]) != nil)
    try FileManager.default.removeItem(at: target)
    let explicit = try JSONSerialization.data(withJSONObject: ["old_tokens": [], "artifacts": [["app": ["Synthetic.app", ["target": "Synthetic.app"]]]], "depends_on": [:]])
    #expect(SudoClassifier().reason(newDefinition: explicit, savedDefinition: saved, receipt: receipt, stagedDirectory: stage, destinations: ["app": apps]) != nil)
}

private final class ScriptedOwnedRunner: OwnedCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var next = 0
    func interrupt() {}
    func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval?, validateEnvironment: @escaping @Sendable ([String: String]) throws -> [String: String], onProblem: @escaping @Sendable (String) -> Void, sink: @escaping @Sendable (ProcessBrewRunner.Stream, Data) throws -> Void) async throws -> OwnedBrewRunner.Result {
        let expected = lock.withLock { let i = next; next += 1; return i == 0 ? ["update"] : ["upgrade", "--yes", "--formula", "synthetic-tool"] }
        guard arguments == expected else { throw OwnedBrewError("Unexpected synthetic command.") }
        _ = try validateEnvironment(environment)
        try sink(.stdout, Data("synthetic streamed output\n".utf8))
        return OwnedBrewRunner.Result(exitCode: 0, stdout: Data("synthetic streamed output\n".utf8), stderr: Data(), stdoutComplete: true, stderrComplete: true, interrupted: false, timedOut: false)
    }
}
@Test @MainActor func liveUpgraderSupportsInjectedCommandRunner() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-injected-runner-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-tool")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let runner = ScriptedOwnedRunner()
    let upgrader = LiveBrewUpgrader(executable: root.appendingPathComponent("synthetic-brew"), prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), runnerFactory: { runner }, observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run); _ = try await upgrader.route(run)
    #expect(try await upgrader.upgrade(target, in: run).exitCode == 0)
    let log = try String(contentsOf: #require(run.logURL), encoding: .utf8)
    #expect(log.components(separatedBy: "synthetic streamed output").count == 3)
}

@Test @MainActor func liveUpgraderUsesSameFirstExecutableAndSelectedPrefixAsGate() async throws {
    let fixture = try InstallationFixture()
    try fixture.install("first/Cellar/synthetic-tool/1", kind: .formula)
    try fixture.directory("second/Cellar")
    let bin = try fixture.directory("second/bin"), executable = bin.appendingPathComponent("brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let prefixes = [HomebrewPrefix(root: fixture.root.appendingPathComponent("first")), HomebrewPrefix(root: fixture.root.appendingPathComponent("second"))]
    let gate = try #require(BrewGate.live(prefixes: prefixes, home: fixture.root, log: NoEventLog()))
    let upgrader = try #require(LiveBrewUpgrader.live(prefixes: prefixes, home: fixture.root, reader: fixture.reader(["first", "second"])))
    #expect(gate.executablePath == executable.path)
    let evidence = await upgrader.observe(PackageID(kind: .formula, name: PackageName("synthetic-tool")!))
    #expect(evidence.observation == .absent)
    #expect(evidence.installedInOtherPrefix)
    try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("first/Cellar/synthetic-tool/1/INSTALL_RECEIPT.json"))
    let unreadable = await upgrader.observe(PackageID(kind: .formula, name: PackageName("synthetic-tool")!))
    #expect(unreadable.observation == .absent && !unreadable.installedInOtherPrefix)
    try fixture.install("first/Cellar/synthetic-tool/1", kind: .formula)
    try fixture.install("second/Cellar/synthetic-tool/1", kind: .formula, tap: "synthetic-owner/synthetic-tap")
    let reader = InstalledReader(prefixes: prefixes, applicationDirectories: [], tappedTaps: { [TapName("synthetic-owner/synthetic-tap")!] })
    let mismatched = try #require(LiveBrewUpgrader.live(prefixes: prefixes, home: fixture.root, reader: reader))
    let alternate = await mismatched.observe(PackageID(kind: .formula, name: PackageName("synthetic-tool")!))
    #expect(alternate.observation == .differentIdentity && alternate.installedInOtherPrefix)
}

@Test func noSudoAndAutoUpdateRejectRubyBlankCRLF() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-policy-crlf-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let config = root.appendingPathComponent("brew.env")
    let policy = BrewCommandPolicy(prefix: root, systemConfig: config)
    try Data("HOMEBREW_NO_SUDO=\r\n".utf8).write(to: config)
    #expect(throws: (any Error).self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: true, silent: true) }
    try Data("HOMEBREW_NO_AUTO_UPDATE=\r\n".utf8).write(to: config)
    #expect(throws: (any Error).self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: true, silent: true) }
}

@Test func noSudoRecognizesCaskUpgradePackageContext() {
    let first = "Error: synthetic-app: sudo is unavailable or disabled by HOMEBREW_NO_SUDO."
    let second = "Error: synthetic-owner/synthetic-tap/synthetic-app: The pkg artifact requires sudo, but sudo is unavailable or HOMEBREW_NO_SUDO is set."
    #expect(BrewCommandSupport.isNoSudoRefusal(first))
    #expect(BrewCommandSupport.isNoSudoRefusal(second))
    #expect(!BrewCommandSupport.isNoSudoRefusal("Error: synthetic-app: a generic HOMEBREW_NO_SUDO mention"))
}

@Test func caskInfoPreservesIndependentValidRecordWhenOtherRecordMalformed() {
    let a = PackageName("synthetic-a")!, b = PackageName("synthetic-b")!
    let data = Data("{\"casks\":[{\"token\":\"synthetic-a\",\"full_token\":\"synthetic-a\",\"tap\":\"homebrew/cask\"},{\"token\":\"synthetic-b\",\"tap\":\"homebrew/cask\"}]}".utf8)
    let result = CaskInfoMatcher.match(data, requested: [a, b], complete: true)
    #expect(result[a] != nil && result[b] == nil)
}

@Test func settlementProofRejectsRosterChurnAndChangedZombieIdentity() throws {
    typealias Identity = OwnedBrewRunner.OwnedProcessIdentity
    let one = Identity(pid: 101, seconds: 1, micros: 1)
    for _ in 0..<2 { // The same proof is used by the owned and read-only paths.
        var pass = 0
        #expect(try !OwnedBrewRunner.settlementProof(roster: { pass += 1; return pass == 1 ? [101, 102] : [101, 103] }, zombie: { $0 == 101 ? one : nil }))
        pass = 0
        #expect(try OwnedBrewRunner.settlementProof(roster: { pass += 1; return [101] }, zombie: { _ in one }))
        pass = 0
        #expect(try !OwnedBrewRunner.settlementProof(roster: { pass += 1; return [101] }, zombie: { _ in pass == 1 ? one : Identity(pid: 101, seconds: 2, micros: 1) }))
    }
}

@Test func removalAuditRejectsUnwritableNestedDirectoryWithoutFollowingLinks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-removal-audit-\(UUID())")
    let nested = root.appendingPathComponent("Synthetic.app/Contents")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { chmod(nested.path, 0o700); try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Synthetic.app/link"), withDestinationURL: URL(fileURLWithPath: "/nonexistent-synthetic"))
    #expect(SudoClassifier.removableTree(root))
    chmod(nested.path, 0o500)
    #expect(!SudoClassifier.removableTree(root))
}

@Test func caskPreflightRejectsUnwritableNestedStage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-cask-stage-mode-\(UUID())")
    let rack = root.appendingPathComponent("Caskroom/synthetic-app"), metadata = rack.appendingPathComponent(".metadata"), casks = metadata.appendingPathComponent("1/20261208000000.000/Casks"), nested = rack.appendingPathComponent("1/Synthetic.app/Contents")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: casks, withIntermediateDirectories: true)
    defer { chmod(nested.path, 0o700); try? FileManager.default.removeItem(at: root) }
    let file = casks.appendingPathComponent("synthetic-app.json")
    try Data("{\"version\":\"1\",\"artifacts\":[]}".utf8).write(to: file)
    try Data("{\"source\":{\"tap\":\"homebrew/cask\"},\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[]}".utf8).write(to: metadata.appendingPathComponent("INSTALL_RECEIPT.json"))
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-app")!, kind: .cask, version: "2"), baseline: .verified(version: "1"), caskfile: file)
    let definition = Data("{\"old_tokens\":[],\"artifacts\":[],\"depends_on\":{}}".utf8)
    let evidence = UpgradeInstallationEvidence(observation: .verified(version: "1"), caskfile: file)
    #expect(CaskPreflight.reason(target: target, definition: definition, prefix: HomebrewPrefix(root: root), effectiveEnvironment: ["HOME": root.path], observation: evidence) == nil)
    chmod(nested.path, 0o500)
    #expect(CaskPreflight.reason(target: target, definition: definition, prefix: HomebrewPrefix(root: root), effectiveEnvironment: ["HOME": root.path], observation: evidence) != nil)
}

@Test func caskInfoAttributesMalformedSameTokenToItsTap() {
    let a = PackageName("synthetic-a/synthetic-tap/synthetic-app")!, b = PackageName("synthetic-b/synthetic-tap/synthetic-app")!
    let data = Data("{\"casks\":[{\"token\":\"synthetic-app\",\"full_token\":\"synthetic-a/synthetic-tap/synthetic-app\",\"tap\":\"synthetic-a/synthetic-tap\"},{\"token\":\"synthetic-app\",\"full_token\":\"wrong\",\"tap\":\"synthetic-b/synthetic-tap\"}]}".utf8)
    let result = CaskInfoMatcher.match(data, requested: [a, b], complete: true)
    #expect(result[a] != nil && result[b] == nil)
    let unattributable = Data("{\"casks\":[{\"token\":\"synthetic-app\",\"full_token\":\"synthetic-a/synthetic-tap/synthetic-app\",\"tap\":\"synthetic-a/synthetic-tap\"},{}]}".utf8)
    #expect(CaskInfoMatcher.match(unattributable, requested: [a, b], complete: true).isEmpty)
}

@Test func forceApiAutoUpdateHonorsEffectiveBooleanOnlyAfterPreparation() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-force-api-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let config = root.appendingPathComponent("brew.env"), policy = BrewCommandPolicy(prefix: root, systemConfig: config)
    for value in ["1", "true", "yes", "something"] {
        try Data("HOMEBREW_FORCE_API_AUTO_UPDATE=\(value)\n".utf8).write(to: config)
        #expect(throws: (any Error).self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: true, silent: true) }
        #expect(throws: Never.self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: false, silent: true) }
    }
    for value in ["", "0", "FALSE", "no", "off", "nil", "\r"] {
        try Data("HOMEBREW_FORCE_API_AUTO_UPDATE=\(value)\n".utf8).write(to: config)
        #expect(throws: Never.self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: true, silent: true) }
    }
}

@Test func removalAuditRejectsUnreadableRegularFile() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-unreadable-artifact-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("synthetic-file")
    try Data("synthetic".utf8).write(to: file)
    defer { chmod(file.path, 0o600); try? FileManager.default.removeItem(at: root) }
    #expect(SudoClassifier.removableTree(root))
    chmod(file.path, 0o000)
    #expect(!SudoClassifier.removableTree(root))
}

@Test func conflictingCaskRecordInvalidatesBothImplicatedTargets() {
    let a = PackageName("synthetic-a")!, b = PackageName("synthetic-b")!, c = PackageName("synthetic-c")!
    let data = Data("{\"casks\":[{\"token\":\"synthetic-a\",\"full_token\":\"synthetic-a\",\"tap\":\"homebrew/cask\"},{\"token\":\"synthetic-c\",\"full_token\":\"synthetic-c\",\"tap\":\"homebrew/cask\"},{\"token\":\"synthetic-b\",\"full_token\":\"synthetic-a\",\"tap\":\"homebrew/cask\"}]}".utf8)
    let result = CaskInfoMatcher.match(data, requested: [a, b, c], complete: true)
    #expect(result[a] == nil && result[b] == nil && result[c] != nil)
}

@Test func homebrewGuardsMatchRubyUnicodeBlankSemantics() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-unicode-policy-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let config = root.appendingPathComponent("brew.env"), policy = BrewCommandPolicy(prefix: root, systemConfig: config)
    for key in ["HOMEBREW_NO_SUDO", "HOMEBREW_NO_AUTO_UPDATE"] {
        try Data("\(key)=\u{200B}\n".utf8).write(to: config)
        #expect(throws: Never.self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: true, silent: true) }
        for whitespace in ["\u{00A0}", "\u{2003}"] {
            try Data("\(key)=\(whitespace)\n".utf8).write(to: config)
            #expect(throws: (any Error).self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: true, silent: true) }
        }
    }
    try Data("HOMEBREW_FORCE_API_AUTO_UPDATE=\u{200B}\n".utf8).write(to: config)
    #expect(throws: (any Error).self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: true, silent: true) }
    for whitespace in ["\u{00A0}", "\u{2003}"] {
        try Data("HOMEBREW_FORCE_API_AUTO_UPDATE=\(whitespace)\n".utf8).write(to: config)
        #expect(throws: Never.self) { try policy.environment(inheriting: ["HOME": root.path], afterUpdate: true, silent: true) }
    }
}

@Test @MainActor func terminalOpenFailureCancelsAndRemovesUnclaimedHandoff() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-open-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"))
    let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: root), logStore: logs, environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), terminalOpener: { _ in throw OwnedBrewError("synthetic open failure") }, observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run)
    do { try await upgrader.startInTerminal(run); Issue.record("Expected Terminal open failure") } catch {}
    let entries = try FileManager.default.contentsOfDirectory(atPath: logs.directory.path)
    #expect(!entries.contains { $0.hasPrefix("handoff-") })
    #expect(run.terminalState == .cancelled)
}

@Test @MainActor func terminalOpenFailureWithUnreadableClaimKeepsHandoffOwned() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-ambiguous-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"))
    let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: root), logStore: logs, environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), terminalOpener: { command in
        let resolution = command.deletingLastPathComponent().appendingPathComponent("resolution.json")
        try Data("synthetic corrupt resolution".utf8).write(to: resolution)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: resolution.path)
        throw OwnedBrewError("synthetic open failure")
    }, observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run)
    try await upgrader.startInTerminal(run)
    #expect(run.phase == .inTerminal && run.terminalState == .unresolved)
    #expect(run.problem != nil)
    #expect(throws: (any Error).self) { try upgrader.finishRun(run) }
    #expect(try logs.terminalHandoffs().count == 1)
}

@Test @MainActor func terminalProgressProjectsStepEvidenceAndRejectsPrematureFinish() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-progress-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"))
    let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: root), logStore: logs, environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), terminalOpener: { command in
        let store = TerminalHandoffStore(logStore: logs, name: command.deletingLastPathComponent().lastPathComponent)
        let process = try TerminalProcessProbe.current(), boot = try TerminalProcessProbe.bootSession()
        _ = try store.resolve(.helper(pid: process.pid, seconds: process.seconds + 1, micros: process.micros), at: Date(), boot: boot)
        try store.appendStatus(.started(index: 0, pid: process.pid, seconds: process.seconds + 1, micros: process.micros))
        try store.appendStatus(.launchFailed(index: 0, reason: "synthetic exec failure", from: 0, to: 0))
        try store.appendStatus(.completed)
    }, observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run)
    try await upgrader.startInTerminal(run)
    try await upgrader.terminalProgress(run)
    #expect(run.terminalState == .completed)
    let evidence = try #require(run.steps[target.id])
    #expect(!evidence.started && evidence.exitCode == nil && evidence.diagnostic == "synthetic exec failure")
    try await upgrader.finishTerminal(run)
    #expect(run.phase == .finished)
}

@Test @MainActor func terminalProgressRetainsSettledExitWhenDiagnosticRangeIsUnavailable() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-diagnostic-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"))
    let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: root), logStore: logs, environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), terminalOpener: { command in
        let store = TerminalHandoffStore(logStore: logs, name: command.deletingLastPathComponent().lastPathComponent)
        let process = try TerminalProcessProbe.current(), boot = try TerminalProcessProbe.bootSession()
        _ = try store.resolve(.helper(pid: process.pid, seconds: process.seconds + 1, micros: process.micros), at: Date(), boot: boot)
        try store.appendStatus(.started(index: 0, pid: process.pid, seconds: process.seconds + 1, micros: process.micros))
        try store.appendStatus(.exited(index: 0, code: 0, from: 0, to: 1_000_000))
        try store.appendStatus(.completed)
    }, observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run)
    try await upgrader.startInTerminal(run)
    try await upgrader.terminalProgress(run)
    #expect(run.terminalState == .completed)
    #expect(run.steps[target.id]?.exitCode == 0)
    #expect(run.problem != nil)
    try await upgrader.finishTerminal(run)
    #expect(run.phase == .finished)
}

@Test @MainActor func terminalRecoveryFindsPendingHandoffAndProtectsItsLog() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-recovery-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs")), log = try logs.reserve(at: Date(timeIntervalSince1970: 0)), store = try logs.createTerminalHandoff()
    try store.writeManifest(TerminalManifest(executable: "/synthetic/brew", prefix: "/synthetic", systemConfig: "/synthetic/env", log: log.path, arguments: [["upgrade", "--yes", "--formula", "synthetic-package"]]))
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: try TerminalProcessProbe.bootSession()))
    let upgrader = LiveBrewUpgrader(executable: root.appendingPathComponent("synthetic-brew"), prefix: HomebrewPrefix(root: root), logStore: logs, observe: { _ in UpgradeInstallationEvidence(observation: .identityUnverified) })
    let recovered = try await upgrader.recoverTerminalHandoffs()
    #expect(recovered.count == 1)
    #expect(recovered.first?.state == .pending)
    #expect(recovered.first?.logURL == log)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    do { _ = try await upgrader.beginRun(scope: .all, targets: [target]); Issue.record("An unfinished handoff must block a new run") } catch {}
    #expect(FileManager.default.fileExists(atPath: log.path))
}

@Test @MainActor func terminalRecoveryRetainsInvalidHandoffAsUnresolved() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-invalid-recovery-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs")); _ = try logs.reserve()
    let outside = root.appendingPathComponent("outside")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try FileManager.default.createSymbolicLink(at: logs.directory.appendingPathComponent("handoff-\(UUID().uuidString)"), withDestinationURL: outside)
    let upgrader = LiveBrewUpgrader(executable: root.appendingPathComponent("synthetic-brew"), prefix: HomebrewPrefix(root: root), logStore: logs, observe: { _ in UpgradeInstallationEvidence(observation: .identityUnverified) })
    let recovered = try await upgrader.recoverTerminalHandoffs()
    #expect(recovered.count == 1 && recovered[0].state == .unresolved)
}

@Test func ownedSignalSessionProbeSkipsVanishedButRejectsDeniedProcesses() throws {
    #expect(try OwnedBrewRunner.sessionProbeVanished(session: -1, sessionError: ESRCH, group: -1, groupError: ESRCH))
    #expect(!(try OwnedBrewRunner.sessionProbeVanished(session: 42, sessionError: 0, group: 42, groupError: 0)))
    #expect(throws: (any Error).self) { try OwnedBrewRunner.sessionProbeVanished(session: -1, sessionError: EPERM, group: -1, groupError: ESRCH) }
}

@Test @MainActor func terminalRecoveryRemovesAbandonedUnpublishedHandoff() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-unpublished-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs")), store = try logs.createTerminalHandoff()
    _ = try store.writeCommand(helper: URL(fileURLWithPath: "/synthetic/helper"))
    let upgrader = LiveBrewUpgrader(executable: root.appendingPathComponent("synthetic-brew"), prefix: HomebrewPrefix(root: root), logStore: logs, observe: { _ in UpgradeInstallationEvidence(observation: .identityUnverified) })
    #expect(try await upgrader.recoverTerminalHandoffs().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: store.directory.path))
}

@Test func ownedCancellationRepeatsKillForNewMembersAndStopsAfterDenial() throws {
    typealias Identity = OwnedBrewRunner.OwnedProcessIdentity
    let leader = Identity(pid: 11, seconds: 1, micros: 1), first = Identity(pid: 12, seconds: 1, micros: 2), late = Identity(pid: 13, seconds: 1, micros: 3)
    var sent: [(Int32, [Identity])] = [], schedule = OwnedCancellationSchedule(termDelay: 10, killDelay: 15)
    let record: ([Identity], Identity, Int32) throws -> Void = { members, _, signal in sent.append((signal, members)) }
    try schedule.apply(elapsed: 0, members: [first], leader: leader, signal: record)
    try schedule.apply(elapsed: 10, members: [first], leader: leader, signal: record)
    try schedule.apply(elapsed: 15, members: [first], leader: leader, signal: record)
    try schedule.apply(elapsed: 16, members: [late], leader: leader, signal: record)
    #expect(sent.map(\.0) == [SIGINT, SIGTERM, SIGKILL, SIGKILL])
    #expect(sent.last?.1 == [late])
    #expect(throws: (any Error).self) { try schedule.apply(elapsed: 17, members: [late], leader: leader, signal: { _, _, _ in throw OwnedBrewError("synthetic denial") }) }
    try schedule.apply(elapsed: 18, members: [late], leader: leader, signal: { _, _, _ in Issue.record("Signaling continued after denial") })
}

@Test @MainActor func terminalStopBetweenStepsPreservesCompletedStep() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-stop-between-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let first = UpgradeTarget(listing: Listing(name: PackageName("synthetic-first")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let second = UpgradeTarget(listing: Listing(name: PackageName("synthetic-second")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"))
    let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: root), logStore: logs, environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), terminalOpener: { command in
        let store = TerminalHandoffStore(logStore: logs, name: command.deletingLastPathComponent().lastPathComponent)
        let process = try TerminalProcessProbe.current(), boot = try TerminalProcessProbe.bootSession()
        _ = try store.resolve(.helper(pid: process.pid, seconds: process.seconds + 1, micros: process.micros), at: Date(), boot: boot)
        try store.appendStatus(.started(index: 0, pid: process.pid, seconds: process.seconds + 1, micros: process.micros))
        try store.appendStatus(.exited(index: 0, code: 0, from: 0, to: 0))
        try store.appendStatus(.started(index: 1, pid: process.pid, seconds: process.seconds + 1, micros: process.micros))
        try store.appendStatus(.notReleased(index: 1))
        try store.appendStatus(.stopped)
    }, observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [first, second]); _ = try await upgrader.update(run)
    try await upgrader.startInTerminal(run); try await upgrader.terminalProgress(run)
    let evidence = try #require(run.steps[first.id])
    #expect(evidence.exitCode == 0 && !evidence.interrupted)
    #expect(run.steps[second.id] == nil)
}

@Test @MainActor func terminalOwnershipNoticeIsVisibleWhileHelperRemainsBusy() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-ownership-notice-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"))
    let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: root), logStore: logs, environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), terminalOpener: { command in
        let store = TerminalHandoffStore(logStore: logs, name: command.deletingLastPathComponent().lastPathComponent)
        let process = try TerminalProcessProbe.current(), boot = try TerminalProcessProbe.bootSession()
        _ = try store.resolve(.helper(pid: process.pid, seconds: process.seconds, micros: process.micros), at: Date(), boot: boot)
        try store.appendStatus(.started(index: 0, pid: process.pid, seconds: process.seconds, micros: process.micros))
        try store.appendStatus(.notice("synthetic inspection denied"))
    }, observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run)
    try await upgrader.startInTerminal(run); try await upgrader.terminalProgress(run)
    #expect(run.terminalState == .busy)
    #expect(run.problem == "synthetic inspection denied")
}

@Test @MainActor func terminalInterruptedExitProjectsInterruptedEvidence() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-interrupted-evidence-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"))
    let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: root), logStore: logs, environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), terminalOpener: { command in
        let store = TerminalHandoffStore(logStore: logs, name: command.deletingLastPathComponent().lastPathComponent)
        let process = try TerminalProcessProbe.current(), boot = try TerminalProcessProbe.bootSession()
        _ = try store.resolve(.helper(pid: process.pid, seconds: process.seconds, micros: process.micros), at: Date(), boot: boot)
        try store.appendStatus(.started(index: 0, pid: process.pid, seconds: process.seconds, micros: process.micros))
        try store.appendStatus(.interrupted(index: 0, code: 130, from: 0, to: 0))
    }, observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run)
    try await upgrader.startInTerminal(run); try await upgrader.terminalProgress(run)
    let evidence = try #require(run.steps[target.id])
    #expect(evidence.started && evidence.interrupted && evidence.exitCode == 130)
}

@Test @MainActor func terminalRecoveryExpiresOldBootDespiteCorruptManifestAndStatus() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-oldboot-recovery-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs")), store = try logs.createTerminalHandoff()
    try store.publish(TerminalHandoffPending(createdAt: Date(), boot: "synthetic-old-boot"))
    for name in ["resolution.json", "status.jsonl", "manifest.json"] {
        let file = store.directory.appendingPathComponent(name)
        try Data("synthetic invalid".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    let recovery = LiveTerminalRecovery(logStore: logs)
    let recovered = try await recovery.recoverTerminalHandoffs()
    #expect(recovered.count == 1 && recovered[0].state == .incomplete && recovered[0].logURL == nil)
    try await recovery.finishTerminalRecovery(recovered[0])
    #expect(!FileManager.default.fileExists(atPath: store.directory.path))
}

@Test @MainActor func openerFailureAfterCompletedHelperProjectsEvidenceBeforeReturning() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-open-completed-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"))
    let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: root), logStore: logs, environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), terminalOpener: { command in
        let store = TerminalHandoffStore(logStore: logs, name: command.deletingLastPathComponent().lastPathComponent)
        let process = try TerminalProcessProbe.current(), boot = try TerminalProcessProbe.bootSession()
        _ = try store.resolve(.helper(pid: process.pid, seconds: process.seconds + 1, micros: process.micros), at: Date(), boot: boot)
        try store.appendStatus(.started(index: 0, pid: process.pid, seconds: process.seconds + 1, micros: process.micros))
        try store.appendStatus(.exited(index: 0, code: 0, from: 0, to: 0))
        try store.appendStatus(.completed)
        throw OwnedBrewError("synthetic open failure")
    }, observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run)
    try await upgrader.startInTerminal(run)
    #expect(run.terminalState == .completed)
    #expect(run.steps[target.id]?.exitCode == 0)
    #expect(try logs.terminalHandoffs().count == 1)
    try await upgrader.finishTerminal(run)
}

private final class LateProgressRunner: OwnedCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (@Sendable (OwnedCommandProgress) -> Void)?
    private var continuation: CheckedContinuation<Void, Never>?
    var waiting: Bool { lock.withLock { continuation != nil } }
    func late() { let cb = lock.withLock { callback }; cb?(.started) }
    func release() { let c = lock.withLock { let c = continuation; continuation = nil; return c }; c?.resume() }
    func interrupt() { release() }
    func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval?, validateEnvironment: @escaping @Sendable ([String: String]) throws -> [String: String], onProblem: @escaping @Sendable (String) -> Void, sink: @escaping @Sendable (ProcessBrewRunner.Stream, Data) throws -> Void) async throws -> OwnedBrewRunner.Result {
        fatalError("progress overload expected")
    }
    func run(executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval?, validateEnvironment: @escaping @Sendable ([String: String]) throws -> [String: String], onProblem: @escaping @Sendable (String) -> Void, progress: @escaping @Sendable (OwnedCommandProgress) -> Void, sink: @escaping @Sendable (ProcessBrewRunner.Stream, Data) throws -> Void) async throws -> OwnedBrewRunner.Result {
        _ = try validateEnvironment(environment)
        if arguments.last == "synthetic-a" { lock.withLock { callback = progress }; progress(.started); try sink(.stderr, Data("Error: synthetic diagnostic\n".utf8)) }
        if arguments.last == "synthetic-b" { await withCheckedContinuation { c in lock.withLock { continuation = c } } }
        return .init(exitCode: 0, stdout: Data(), stderr: Data(), stdoutComplete: true, stderrComplete: true, interrupted: false, timedOut: false)
    }
}

@Test @MainActor func lateProgressFromFirstStepCannotOverwriteItsFinishedEvidence() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-late-progress-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let targets = ["synthetic-a", "synthetic-b"].map { UpgradeTarget(listing: Listing(name: PackageName($0)!, kind: .formula, version: "2"), baseline: .verified(version: "1")) }
    let runner = LateProgressRunner(); defer { runner.release() }
    let upgrader = LiveBrewUpgrader(executable: root.appendingPathComponent("synthetic-brew"), prefix: HomebrewPrefix(root: root), logStore: UpgradeLogStore(directory: root.appendingPathComponent("logs")), environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), runnerFactory: { runner }, observe: { _ in .init(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: targets); _ = try await upgrader.update(run); _ = try await upgrader.route(run)
    let first = try await upgrader.upgrade(targets[0], in: run)
    let second = Task { try await upgrader.upgrade(targets[1], in: run) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !runner.waiting && ContinuousClock.now < deadline { await Task.yield() }
    #expect(runner.waiting)
    runner.late()
    for _ in 0..<100 { await Task.yield() }
    #expect(run.steps[targets[0].id]?.outputRange == first.outputRange)
    #expect(run.steps[targets[0].id]?.diagnostic == first.diagnostic)
    #expect(run.steps[targets[0].id]?.exitCode == first.exitCode)
    runner.release(); _ = try await second.value
}

@Test @MainActor func recoveryRetiresUnclaimedPartialPendingButKeepsAmbiguousClaim() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-partial-recovery-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"))
    let partial = try logs.createTerminalHandoff(), ambiguous = try logs.createTerminalHandoff()
    for store in [partial, ambiguous] {
        let pending = store.directory.appendingPathComponent("pending.json")
        try Data("{".utf8).write(to: pending)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pending.path)
    }
    let resolution = ambiguous.directory.appendingPathComponent("resolution.json")
    try Data("{".utf8).write(to: resolution)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: resolution.path)
    let recovered = try await LiveTerminalRecovery(logStore: logs).recoverTerminalHandoffs()
    #expect(!FileManager.default.fileExists(atPath: partial.directory.path))
    #expect(recovered.count == 1 && recovered.first?.state == .unresolved)
    #expect(FileManager.default.fileExists(atPath: ambiguous.directory.path))
}

@Test @MainActor func startupRetentionProtectsKnownPendingLogAndDefersUnknown() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-retention-recovery-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"), retained: 2)
    let old = try logs.reserve(at: Date(timeIntervalSince1970: 0))
    let pending = try logs.createTerminalHandoff()
    try pending.writeManifest(TerminalManifest(executable: "/synthetic/brew", prefix: "/synthetic", systemConfig: "/synthetic/env", log: old.path, arguments: [["upgrade", "--yes", "--formula", "synthetic-package"]]))
    try pending.publish(TerminalHandoffPending(createdAt: Date(), boot: try TerminalProcessProbe.bootSession()))
    for i in 1...3 { _ = try logs.reserve(at: Date(timeIntervalSince1970: Double(i)), protecting: [old]) }
    let stale = logs.directory.appendingPathComponent("upgrade-19680101T000000Z.log")
    try Data().write(to: stale)
    let recovery = LiveTerminalRecovery(logStore: logs)
    _ = try await recovery.recoverTerminalHandoffs()
    #expect(!FileManager.default.fileExists(atPath: stale.path))
    #expect(try logs.inventory().count == 3)
    #expect(FileManager.default.fileExists(atPath: old.path))
    let unknown = try logs.createTerminalHandoff()
    try unknown.publish(TerminalHandoffPending(createdAt: Date(), boot: try TerminalProcessProbe.bootSession()))
    let extra = logs.directory.appendingPathComponent("upgrade-19690101T000000Z.log")
    try Data().write(to: extra)
    _ = try await recovery.recoverTerminalHandoffs()
    #expect(FileManager.default.fileExists(atPath: extra.path))
}

@Test @MainActor func unclaimedTerminalExpiryExplainsRetryableFailure() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-terminal-expiry-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let brew = root.appendingPathComponent("synthetic-brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: brew.path)
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-package")!, kind: .formula, version: "2"), baseline: .verified(version: "1"))
    let logs = UpgradeLogStore(directory: root.appendingPathComponent("logs"))
    let upgrader = LiveBrewUpgrader(executable: brew, prefix: HomebrewPrefix(root: root), logStore: logs, environment: ["HOME": root.path], systemConfig: root.appendingPathComponent("missing"), terminalOpener: { command in
        let pending = command.deletingLastPathComponent().appendingPathComponent("pending.json")
        try JSONEncoder().encode(TerminalHandoffPending(createdAt: Date(timeIntervalSinceNow: -61), boot: try TerminalProcessProbe.bootSession())).write(to: pending)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pending.path)
    }, observe: { _ in UpgradeInstallationEvidence(observation: .verified(version: "1")) })
    let run = try await upgrader.beginRun(scope: .all, targets: [target]); _ = try await upgrader.update(run)
    try await upgrader.startInTerminal(run)
    try await upgrader.terminalProgress(run)
    try await upgrader.finishTerminal(run)
    #expect(run.phase == .finished && run.steps.isEmpty)
    #expect(run.problem?.localizedCaseInsensitiveContains("terminal") == true)
    #expect(run.problem?.localizedCaseInsensitiveContains("timed out") == true)
}

/// Classifies `artifacts` as the new definition and `installed` (default: the same entries) as both the saved definition and the receipt.
private func syntheticCaskReason(_ artifacts: [[String: Any]], installed: [[String: Any]]? = nil, stage: URL, destinations: [String: URL]) throws -> String? {
    let old = installed ?? artifacts
    let definition = try JSONSerialization.data(withJSONObject: ["old_tokens": [], "artifacts": artifacts, "depends_on": [:]])
    let saved = try JSONSerialization.data(withJSONObject: ["artifacts": old])
    let receipt = try JSONSerialization.data(withJSONObject: ["uninstall_flight_blocks": false, "uninstall_artifacts": old])
    return SudoClassifier().reason(newDefinition: definition, savedDefinition: saved, receipt: receipt, stagedDirectory: stage, destinations: destinations)
}

@Test func caskClassifierIgnoresZapDirectives() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-classifier-zap-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let directives: [[String: Any]] = [["rmdir": "~/Library/Synthetic", "delete": ["/Library/Synthetic"], "pkgutil": "com.example.synthetic"]]
    #expect(try syntheticCaskReason([["zap": directives]], stage: root, destinations: [:]) == nil)
    #expect(try syntheticCaskReason([["zap": directives]], installed: [], stage: root, destinations: [:]) == nil)
    #expect(try syntheticCaskReason([["uninstall": directives]], stage: root, destinations: [:]) == "An uninstall directive may require elevated access.")
    #expect(try syntheticCaskReason([["zap": directives, "target": root.path]], stage: root, destinations: [:]) == "An uninstall directive may require elevated access.")
}

@Test func caskClassifierAdmitsBinaryInsideStageSubdirectory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-classifier-staged-binary-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage"), bin = root.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: stage.appendingPathComponent("bin"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let payload = stage.appendingPathComponent("bin/synthetic-tool")
    try Data().write(to: payload)
    try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("synthetic-tool"), withDestinationURL: payload)
    #expect(try syntheticCaskReason([["binary": ["bin/synthetic-tool"]]], stage: stage, destinations: ["binary": bin]) == nil)
    for source in ["../synthetic-tool", "bin//synthetic-tool", "./synthetic-tool", "~/synthetic-tool", "bin/", ""] {
        #expect(try syntheticCaskReason([["binary": [source]]], stage: stage, destinations: ["binary": bin]) == "An artifact destination couldn't be verified.", "source \(source)")
    }
}

@Test func caskClassifierAdmitsRenamedBinary() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-classifier-renamed-binary-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage"), bin = root.appendingPathComponent("bin"), man = root.appendingPathComponent("man")
    try FileManager.default.createDirectory(at: stage.appendingPathComponent("bin"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: man.appendingPathComponent("man1"), withIntermediateDirectories: true)
    let renamed: [[String: Any]] = [["binary": ["bin/synthetic-tool", ["target": "synthetic"]]]]
    #expect(try syntheticCaskReason(renamed, stage: stage, destinations: ["binary": bin]) == nil)
    // The rename names the checked destination: a link there resolving outside the stage is refused.
    try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent("synthetic"), withDestinationURL: root.appendingPathComponent("elsewhere"))
    #expect(try syntheticCaskReason(renamed, stage: stage, destinations: ["binary": bin]) == "An existing link points outside this cask.")
    let reported: [[String: Any]] = [["binary": ["bin/synthetic-tool", ["target": "synthetic"]], "target": bin.appendingPathComponent("synthetic-tool").path]]
    #expect(try syntheticCaskReason(reported, installed: [], stage: stage, destinations: ["binary": bin]) == "An artifact has a custom destination.")
    for target in ["/usr/local/bin/synthetic", "sub/synthetic", "~/synthetic", "..", ""] {
        #expect(try syntheticCaskReason([["binary": ["bin/synthetic-tool", ["target": target]]]], stage: stage, destinations: ["binary": bin]) == "An artifact destination couldn't be verified.", "target \(target)")
    }
    #expect(try syntheticCaskReason([["binary": ["bin/synthetic-tool", ["target": "synthetic", "mode": "synthetic"]]]], stage: stage, destinations: ["binary": bin]) == "An artifact destination couldn't be verified.")
    #expect(try syntheticCaskReason([["binary": ["bin/synthetic-tool", ["source": "synthetic"]]]], stage: stage, destinations: ["binary": bin]) == "An artifact destination couldn't be verified.")
    #expect(try syntheticCaskReason([["binary": ["bin/synthetic-tool", ["target": "synthetic"], ["target": "synthetic"]]]], stage: stage, destinations: ["binary": bin]) == "An artifact destination couldn't be verified.")
    #expect(try syntheticCaskReason([["manpage": ["synthetic.1", ["target": "synthetic.1"]]]], stage: stage, destinations: ["manpage": man]) == "An artifact destination couldn't be verified.")
    #expect(try syntheticCaskReason([["manpage": ["share/synthetic.1"]]], stage: stage, destinations: ["manpage": man]) == nil)
}

@Test func caskClassifierAdmitsBinaryInsideOwnApp() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-classifier-app-binary-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage"), bin = root.appendingPathComponent("bin"), apps = root.appendingPathComponent("apps")
    let app = apps.appendingPathComponent("Synthetic.app"), source = app.appendingPathComponent("Contents/Resources/synthetic-tool")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: source)
    let link = bin.appendingPathComponent("synthetic-tool")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
    let destinations = ["binary": bin, "app": apps]
    #expect(try syntheticCaskReason([["app": ["Synthetic.app"]], ["binary": [source.path]]], stage: stage, destinations: destinations) == nil)
    #expect(try syntheticCaskReason([["binary": [source.path]]], stage: stage, destinations: destinations) == "An artifact destination couldn't be verified.")
    // Each list needs its own app: an app only in the installed definition doesn't admit the new definition's binary.
    #expect(try syntheticCaskReason([["binary": [source.path]]], installed: [["app": ["Synthetic.app"]], ["binary": [source.path]]], stage: stage, destinations: destinations) == "An artifact destination couldn't be verified.")
    let other = apps.appendingPathComponent("Other.app/Contents/Resources/synthetic-tool").path
    #expect(try syntheticCaskReason([["app": ["Synthetic.app"]], ["binary": [other]]], stage: stage, destinations: destinations) == "An artifact destination couldn't be verified.")
    let escaping = app.path + "/../Other.app/synthetic-tool"
    #expect(try syntheticCaskReason([["app": ["Synthetic.app"]], ["binary": [escaping]]], stage: stage, destinations: destinations) == "An artifact destination couldn't be verified.")
    #expect(try syntheticCaskReason([["app": ["Synthetic.app"]], ["binary": [app.path]]], stage: stage, destinations: destinations) == "An artifact destination couldn't be verified.")
    // Homebrew uses an absolute source as written, so a `.` or `..` component is refused rather than standardized away.
    for raw in [app.path + "/Contents/Resources/synthetic-tool/.", app.path + "/Contents/x/../MacOS/synthetic-tool"] {
        #expect(try syntheticCaskReason([["app": ["Synthetic.app"]], ["binary": [raw]]], stage: stage, destinations: destinations) == "An artifact destination couldn't be verified.", "source \(raw)")
    }
    try FileManager.default.removeItem(at: link)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("elsewhere"))
    #expect(try syntheticCaskReason([["app": ["Synthetic.app"]], ["binary": [source.path]]], stage: stage, destinations: destinations) == "An existing link points outside this cask.")
}

@Test func caskClassifierNamesAppManagementDenial() throws {
    let appManagement = "macOS App Management permission is needed to replace this app. Allow Brew Version in System Settings, Privacy & Security, App Management."
    let me = getuid(), directory = S_IFDIR | 0o755
    #expect(SudoClassifier.appManagementReason(owner: me, mode: directory, accessError: { EPERM }) == appManagement)
    #expect(SudoClassifier.appManagementReason(owner: me, mode: directory, accessError: { EACCES }) == nil)
    #expect(SudoClassifier.appManagementReason(owner: me &+ 1, mode: directory, accessError: { EPERM }) == nil)
    #expect(SudoClassifier.appManagementReason(owner: me, mode: S_IFDIR | 0o555, accessError: { EPERM }) == nil)
    #expect(SudoClassifier.appManagementReason(owner: me, mode: directory, accessError: { 0 }) == nil)
    // End to end: an app the owner can't write fails access with EACCES, so the generic reason stands.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-classifier-app-management-\(UUID())")
    let stage = root.appendingPathComponent("stage"), apps = root.appendingPathComponent("apps"), app = apps.appendingPathComponent("Synthetic.app")
    defer { chmod(app.path, 0o700); try? FileManager.default.removeItem(at: root) }
    for directory in [stage, app] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    #expect(chmod(app.path, 0o500) == 0)
    #expect(try syntheticCaskReason([["app": ["Synthetic.app"]]], stage: stage, destinations: ["app": apps]) == "An existing artifact can't be removed without elevated access.")
}

@Test func caskClassifierAdmitsGeneratedCompletions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-classifier-generated-\(UUID())")
    let locked = root.appendingPathComponent("locked")
    defer { chmod(locked.path, 0o700); try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage"), apps = root.appendingPathComponent("apps")
    let bash = root.appendingPathComponent("bash"), zsh = root.appendingPathComponent("zsh"), fish = root.appendingPathComponent("fish"), pwsh = root.appendingPathComponent("pwsh")
    for directory in [stage, apps, bash, zsh, fish, pwsh, locked] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    for file in [bash.appendingPathComponent("synthetic-tool"), zsh.appendingPathComponent("_synthetic-tool"), fish.appendingPathComponent("synthetic-tool.fish"), pwsh.appendingPathComponent("_synthetic-tool.ps1"),
                 bash.appendingPathComponent("synthetic"), zsh.appendingPathComponent("_synthetic"), fish.appendingPathComponent("synthetic.fish"), pwsh.appendingPathComponent("_synthetic.ps1")] {
        try Data("synthetic completion".utf8).write(to: file)
    }
    var destinations = ["bash_completion": bash, "zsh_completion": zsh, "fish_completion": fish, "pwsh_completion": pwsh, "app": apps]
    func generated(_ executable: String, _ options: Any) -> [[String: Any]] { [["generate_completions_from_executable": [executable, "completion", options]]] }
    let shells = ["bash", "zsh", "fish", "pwsh"]
    #expect(try syntheticCaskReason(generated("bin/synthetic-tool", ["shells": shells]), stage: stage, destinations: destinations) == nil)
    #expect(try syntheticCaskReason(generated("bin/synthetic-tool", ["shells": shells, "base_name": NSNull(), "shell_parameter_format": NSNull()]), stage: stage, destinations: destinations) == nil)
    #expect(try syntheticCaskReason(generated("bin/synthetic-tool", ["shells": shells, "base_name": "synthetic", "shell_parameter_format": "arg"]), stage: stage, destinations: destinations) == nil)
    #expect(try syntheticCaskReason([["generate_completions_from_executable": ["synthetic-tool", ["shells": ["zsh"]]]]], stage: stage, destinations: destinations) == nil)
    let inApp = apps.appendingPathComponent("Synthetic.app/Contents/MacOS/synthetic-tool").path
    #expect(try syntheticCaskReason([["app": ["Synthetic.app"]]] + generated(inApp, ["shells": shells]), stage: stage, destinations: destinations) == nil)
    destinations["pwsh_completion"] = root.appendingPathComponent("share/pwsh/completions")
    #expect(try syntheticCaskReason(generated("bin/synthetic-tool", ["shells": ["pwsh"]]), stage: stage, destinations: destinations) == nil)
    destinations["pwsh_completion"] = locked.appendingPathComponent("share/pwsh/completions")
    #expect(chmod(locked.path, 0o500) == 0)
    #expect(try syntheticCaskReason(generated("bin/synthetic-tool", ["shells": ["pwsh"]]), stage: stage, destinations: destinations) == "An artifact destination isn't writable.")
    destinations["pwsh_completion"] = pwsh
    let invalid: [[[String: Any]]] = [
        generated("bin/synthetic-tool", ["shells": ["bash", "synthetic-shell"]]),
        generated("bin/synthetic-tool", ["shells": NSNull()]),
        generated("bin/synthetic-tool", [:]),
        generated("bin/synthetic-tool", ["shells": []]),
        generated("bin/synthetic-tool", ["shells": ["bash"], "base_name": "sub/synthetic"]),
        generated("bin/synthetic-tool", ["shells": ["bash"], "synthetic_option": true]),
        generated("bin/synthetic-tool", ["shells": ["bash"], "shell_parameter_format": 1]),
        [["generate_completions_from_executable": ["bin/synthetic-tool", "completion"]]],
        [["generate_completions_from_executable": ["bin/synthetic-tool", 1, ["shells": ["bash"]]]]],
        [["generate_completions_from_executable": [["shells": ["bash"]]]]],
        [["generate_completions_from_executable": [1, ["shells": ["bash"]]]]],
        [["generate_completions_from_executable": ["bin/synthetic-tool", ["shells": ["bash"]]], "target": bash.path]]
    ]
    for artifacts in invalid {
        #expect(try syntheticCaskReason(artifacts, stage: stage, destinations: destinations) == "An artifact has invalid metadata.", "\(artifacts)")
    }
    let outside = root.appendingPathComponent("other/synthetic-tool").path
    #expect(try syntheticCaskReason([["app": ["Synthetic.app"]]] + generated(outside, ["shells": ["bash"]]), stage: stage, destinations: destinations) == "An artifact destination couldn't be verified.")
    #expect(try syntheticCaskReason(generated("../synthetic-tool", ["shells": ["bash"]]), stage: stage, destinations: destinations) == "An artifact destination couldn't be verified.")
    try FileManager.default.removeItem(at: bash.appendingPathComponent("synthetic-tool"))
    try FileManager.default.createSymbolicLink(at: bash.appendingPathComponent("synthetic-tool"), withDestinationURL: root.appendingPathComponent("elsewhere"))
    #expect(try syntheticCaskReason(generated("bin/synthetic-tool", ["shells": ["bash"]]), stage: stage, destinations: destinations) == "An existing link points outside this cask.")
}

@Test func caskPreflightProvidesPwshCompletionDestination() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-cask-pwsh-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let rack = root.appendingPathComponent("Caskroom/synthetic-app"), metadata = rack.appendingPathComponent(".metadata"), casks = metadata.appendingPathComponent("1/20261208000000.000/Casks")
    try FileManager.default.createDirectory(at: rack.appendingPathComponent("1"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: casks, withIntermediateDirectories: true)
    let file = casks.appendingPathComponent("synthetic-app.json")
    try Data("{\"version\":\"1\",\"artifacts\":[]}".utf8).write(to: file)
    try Data("{\"source\":{\"tap\":\"homebrew/cask\"},\"uninstall_flight_blocks\":false,\"uninstall_artifacts\":[]}".utf8).write(to: metadata.appendingPathComponent("INSTALL_RECEIPT.json"))
    let target = UpgradeTarget(listing: Listing(name: PackageName("synthetic-app")!, kind: .cask, version: "2"), baseline: .verified(version: "1"), caskfile: file)
    let definition = try JSONSerialization.data(withJSONObject: ["old_tokens": [], "depends_on": [:], "artifacts": [["generate_completions_from_executable": ["synthetic-tool", "completion", ["shells": ["pwsh"], "base_name": NSNull()]]]]])
    let evidence = UpgradeInstallationEvidence(observation: .verified(version: "1"), caskfile: file)
    // A missing completions directory under the writable prefix is eligible.
    #expect(CaskPreflight.reason(target: target, definition: definition, prefix: HomebrewPrefix(root: root), effectiveEnvironment: ["HOME": root.path], observation: evidence) == nil)
    // The checked output is share/pwsh/completions/_synthetic-tool.ps1 under the prefix.
    let completions = root.appendingPathComponent("share/pwsh/completions")
    try FileManager.default.createDirectory(at: completions, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: completions.appendingPathComponent("_synthetic-tool.ps1"), withDestinationURL: root.appendingPathComponent("elsewhere"))
    #expect(CaskPreflight.reason(target: target, definition: definition, prefix: HomebrewPrefix(root: root), effectiveEnvironment: ["HOME": root.path], observation: evidence) == "An existing link points outside this cask.")
    try FileManager.default.removeItem(at: completions.appendingPathComponent("_synthetic-tool.ps1"))
    try Data("synthetic completion".utf8).write(to: completions.appendingPathComponent("_synthetic-tool.ps1"))
    #expect(CaskPreflight.reason(target: target, definition: definition, prefix: HomebrewPrefix(root: root), effectiveEnvironment: ["HOME": root.path], observation: evidence) == nil)
}

@Test func caskClassifierAcceptsCommonCommandLineCaskShapes() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-classifier-shapes-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let stage = root.appendingPathComponent("stage"), prefix = root.appendingPathComponent("prefix"), apps = root.appendingPathComponent("apps")
    for directory in [stage, prefix.appendingPathComponent("bin"), apps] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    let destinations = ["app": apps, "binary": prefix.appendingPathComponent("bin"),
                        "bash_completion": prefix.appendingPathComponent("etc/bash_completion.d"), "zsh_completion": prefix.appendingPathComponent("share/zsh/site-functions"),
                        "fish_completion": prefix.appendingPathComponent("share/fish/vendor_completions.d"), "pwsh_completion": prefix.appendingPathComponent("share/pwsh/completions")]
    let plainBinary: [[String: Any]] = [
        ["binary": ["synthetic-cli"]],
        ["zap": [["trash": ["~/Library/Preferences/com.example.synthetic.plist", "~/.synthetic"], "rmdir": "~/.synthetic-cache"]]]
    ]
    #expect(try syntheticCaskReason(plainBinary, stage: stage, destinations: destinations) == nil)
    let completed: [[String: Any]] = [
        ["binary": ["bin/synthetic-cli"]],
        ["generate_completions_from_executable": ["bin/synthetic-cli", "completion", ["base_name": NSNull(), "shell_parameter_format": NSNull(), "shells": ["bash", "zsh", "fish", "pwsh"]]]],
        ["zap": [["rmdir": "~/.synthetic-cli"]]]
    ]
    #expect(try syntheticCaskReason(completed, stage: stage, destinations: destinations) == nil)
    let appBinary = apps.appendingPathComponent("Synthetic.app/Contents/Resources/bin/synthetic-cli").path
    let bundled: [[String: Any]] = [
        ["uninstall": [["quit": "com.example.synthetic"]]],
        ["app": ["Synthetic.app"]],
        ["binary": [appBinary, ["target": "synthetic"]]],
        ["zap": [["trash": ["~/Library/Application Support/Synthetic"]]]]
    ]
    var reported = bundled
    reported[1]["target"] = apps.appendingPathComponent("Synthetic.app").path
    reported[2]["target"] = prefix.appendingPathComponent("bin/synthetic").path
    #expect(try syntheticCaskReason(reported, installed: bundled, stage: stage, destinations: destinations) == nil)
}

@Test func boundCaskUsesOnlySimpleUnambiguousAppArtifacts() throws {
    func artifact(_ entries: [[String: Any]]) throws -> String? {
        CaskBinding.artifact(try JSONSerialization.data(withJSONObject: ["artifacts": entries]), key: "artifacts",
                             applications: URL(fileURLWithPath: "/Applications"))
    }
    let good = ["app": ["Synthetic.app"]]
    #expect(try artifact([good, ["binary": ["example"]]]) == "Synthetic.app")
    #expect(try artifact([["app": ["Synthetic.app"], "target": "/Applications/Synthetic.app"]]) == "Synthetic.app")
    #expect(try artifact([good, good]) == nil)
    #expect(try artifact([good, ["app": 1]]) == nil)
    #expect(try artifact([["app": ["Synthetic.app", ["target": "Other.app"]]]]) == nil)
    #expect(try artifact([["app": ["Synthetic.app"], "target": "/Applications/Other.app"]]) == nil)
    for name in ["", ".app", "Synthetic", "~/Synthetic.app", "../Synthetic.app", "Synthetic\n.app", "Synthetic\0.app"] {
        #expect(try artifact([["app": [name]]]) == nil)
    }
}

@Test func boundCaskCurrencyRequiresComparableComponents() throws {
    let app = try #require(try syntheticAppVersion("2.1", build: "20"))
    func compare(_ version: String, aligned: Bool = false) -> AppVersion.Currency {
        app.currency(Listing(name: PackageName("synthetic")!, kind: .cask, version: version), managedAfter: aligned ? version : nil)
    }
    for value in ["2.1", "2.0,hash", "2.1,20", "2.1,21,19"] { #expect(compare(value) == .reached) }
    for value in ["2.2,hash", "2.1,21,22"] { #expect(compare(value) == .behind) }
    for value in ["2.1,", "2.1,20,", "2.1,19,abc", "2.1,10.0", "2.1.0", "2.１", "2..1", "v2.1"] {
        #expect(compare(value, aligned: true) == .unknown)
    }
    #expect(compare("2.1,opaque") == .unknown)
    #expect(compare("2.1,opaque", aligned: true) == .reached)
}

@Test func reinstallRecognizesNumericPlusBuilds() throws {
    let listing = Listing(name: PackageName("synthetic")!, kind: .cask, version: "8.7.6,4", autoUpdates: true, appNames: ["Synthetic.app"])
    let old = try #require(try syntheticAppVersion("8.7.2+3", build: "8.7.2+3"))
    let new = try #require(try syntheticAppVersion("8.7.6+4", build: "8.7.6+4"))
    #expect(old.currency(listing) == .behind)
    #expect(new.currency(listing) == .reached)
    let proof = UpgradeInstallationEvidence(observation: .verified(version: listing.version), caskfile: URL(fileURLWithPath: "/synthetic.json"))
    let target = UpgradeTarget(listing: listing, baseline: proof.observation, caskfile: proof.caskfile)
    var step = UpgradeStepEvidence(started: true, exitCode: 0, seconds: nil, outputRange: nil, interrupted: false, timedOut: false, diagnostic: nil)
    step.cask = CaskStep(listing: listing, before: .init(managed: proof.observation, app: old, valid: true),
                         after: .init(managed: proof.observation, app: new, valid: true), skipped: false)
    #expect(UpgradeDecision.decide(target: target, step: step, final: proof, terminal: true).outcome == .upgraded(to: new.short))
}

@Test func boundCaskDecisionFreezesBothObservations() throws {
    let file = URL(fileURLWithPath: "/synthetic.json")
    let name = PackageName("synthetic")!
    let listing = Listing(name: name, kind: .cask, version: "2")
    let target = UpgradeTarget(listing: listing, baseline: .verified(version: "1"), caskfile: file)
    let final = UpgradeInstallationEvidence(observation: .verified(version: "9"), caskfile: file)
    let one = try syntheticAppVersion("1"), two = try syntheticAppVersion("2")
    func step(_ before: AppVersion?, _ after: AppVersion?, managed: UpgradeObservation = .verified(version: "2"),
              valid: Bool = true, exit: Int32 = 0, timeout: Bool = false, skipped: Bool = false) -> UpgradeStepEvidence {
        var evidence = UpgradeStepEvidence(started: !skipped, exitCode: skipped ? nil : exit, seconds: nil, outputRange: nil,
                                           interrupted: false, timedOut: timeout, diagnostic: nil)
        evidence.cask = CaskStep(listing: listing, before: .init(managed: target.baseline, app: before, valid: valid),
                                 after: .init(managed: managed, app: after, valid: valid), skipped: skipped)
        return evidence
    }
    func outcome(_ evidence: UpgradeStepEvidence, _ proof: UpgradeInstallationEvidence? = nil) -> UpgradeOutcome {
        UpgradeDecision.decide(target: target, step: evidence, final: proof ?? final, terminal: false).outcome
    }
    for changed in [true, false] {
        let managed = UpgradeObservation.verified(version: changed ? "2" : "1")
        let expected = changed ? UpgradeOutcome.upgraded(to: "2") : .nothingToUpgrade(nil)
        #expect(outcome(step(nil, two, managed: managed)) == expected)
        #expect(outcome(step(one, nil, managed: managed)) == expected)
        #expect(outcome(step(nil, nil, managed: managed)) == expected)
        #expect(outcome(step(nil, one, managed: managed)) == .completedUnverified)
    }
    #expect(outcome(step(two, two)) == .alreadyCurrent)
    #expect(outcome(step(one, one)) == .completedUnverified)
    #expect(step(one, one).logFields()["managedOnly"] == .bool(true))
    #expect(step(one, one, valid: false).logFields()["managedOnly"] == nil)
    #expect(outcome(step(one, two)) == .upgraded(to: "2"))
    #expect(outcome(step(one, two, valid: false)) == .completedUnverified)
    #expect(outcome(step(one, two, timeout: true)) == .failed("Upgrade stopped"))
    #expect(outcome(step(one, two, exit: 4)) == .failed("Homebrew exited with status 4."))
    #expect(outcome(step(one, two, managed: .absent, valid: false)) == .failed("The installation is absent."))
    #expect(outcome(step(one, two, managed: .differentIdentity, valid: false)) == .failed("The installation has a different identity."))
    #expect(outcome(step(one, two), .init(observation: .verified(version: "9"))) == .completedUnverified)
    #expect(outcome(step(two, nil, skipped: true), .init(observation: .absent)) == .alreadyCurrent)
    #expect(outcome(step(one, try syntheticAppVersion("2", id: "example.other"))) == .completedUnverified)
    #expect(outcome(step(try syntheticAppVersion("3"), two)) == .completedUnverified)
    #expect(outcome(step(try syntheticAppVersion("1.0"), two)) == .completedUnverified)
    #expect(outcome(step(one, try syntheticAppVersion("opaque"))) == .completedUnverified)
    let build = try syntheticAppVersion("2", build: "42"), prior = try syntheticAppVersion("2", build: "41")
    #expect(outcome(step(prior, build)) == .upgraded(to: "2 (build 42)"))
    #expect(outcome(step(build, prior)) == .completedUnverified)
    #expect(outcome(step(build, build)) == .alreadyCurrent)
    #expect(outcome(step(two, build)) == .completedUnverified)
    let opaque = try syntheticAppVersion("2", build: "opaque")
    #expect(outcome(step(opaque, opaque)) == .alreadyCurrent)
    #expect(outcome(step(opaque, build)) == .completedUnverified)
}

@Test @MainActor func boundCaskKeepsAlternatePrefixLookupAtAdmission() async throws {
    let fixture = try InstallationFixture()
    try fixture.install("other/Caskroom/synthetic-app/1", kind: .cask)
    let executable = try fixture.directory("selected/bin").appendingPathComponent("brew")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let prefixes = ["selected", "other"].map { HomebrewPrefix(root: fixture.root.appendingPathComponent($0)) }
    let consulted = SyntheticEnvironment([:])
    // Only the alternate prefix has an installed rack that would need a tap lookup.
    let reader = InstalledReader(prefixes: prefixes, applicationDirectories: [], tappedTaps: { consulted.set("other", "yes"); return [] })
    let live = try #require(LiveBrewUpgrader.live(prefixes: prefixes, home: fixture.root, reader: reader))
    let id = PackageID(kind: .cask, name: PackageName("synthetic-app")!)
    #expect(await live.observe(id).installedInOtherPrefix)
    #expect(consulted.current["other"] == "yes")
    consulted.set("other", "no")
    let run = try await live.beginRun(scope: .all, targets: [])
    let proof = await live.observe(id)
    #expect(proof.observation == .absent && !proof.installedInOtherPrefix)
    #expect(consulted.current["other"] == "no")
    try live.finishRun(run)
}

@Test(arguments: [false, true]) @MainActor func terminalCaskRetryPreparesFreshContextWithoutRoute(_ options: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-retry-context-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try TerminalCaskFixture(root: root)
    let executable = root.appendingPathComponent("synthetic-brew")
    try Data(#"""
    #!/bin/sh
    echo "$1" >> "$HOME/calls"
    if [ "$1" = info ]; then
      echo '{"casks":[{"token":"synthetic-app","full_token":"synthetic-app","tap":"homebrew/cask","auto_updates":true,"version":"1","artifacts":[{"app":["Synthetic.app"]}]}]}'
    fi
    """#.utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let logs = UpgradeLogStore(home: root)
    let prefix = HomebrewPrefix(root: root)
    let reader = InstalledReader(prefixes: [prefix], applicationDirectories: [])
    var env = ["HOME": root.path]
    if options { env["HOMEBREW_CASK_OPTS"] = "--no-binaries" }
    let upgrader = LiveBrewUpgrader(executable: executable, prefix: prefix, logStore: logs,
                                   applications: root.appendingPathComponent("Applications"), environment: env,
                                   systemConfig: root.appendingPathComponent("missing"), terminalOpener: { command in
        let store = TerminalHandoffStore(logStore: logs, name: command.deletingLastPathComponent().lastPathComponent)
        let manifest = try store.readManifest()
        if options { #expect(manifest.contexts == nil) }
        else { #expect(manifest.contexts?.first.flatMap { $0 }?.targetVersion == "1") }
        try await runSyntheticCaskHelper(store: store, root: root)
    }, observe: { reader.upgradeObservation($0.name, kind: $0.kind, prefix: prefix) })
    let omitted = UpgradeTarget(listing: Listing(name: PackageName("synthetic-absent")!, kind: .formula, version: "1"), baseline: .absent)
    let run = try await upgrader.beginRun(scope: .retry(UUID()), targets: [omitted, fixture.target])
    _ = try await upgrader.update(run)
    try await upgrader.startInTerminal(run)
    for _ in 0..<2 {
        try await upgrader.terminalProgress(run)
        #expect(run.terminalState == .completed)
        #expect(run.steps.count == 1 && run.steps[omitted.id] == nil)
        if options { #expect(run.steps[fixture.target.id]?.exitCode == 0) }
        else { #expect(run.outcomes[fixture.target.id] == .alreadyCurrent && run.currentIndex == 1) }
    }
    #expect(try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8) == (options ? "update\ninfo\nupgrade\n" : "update\ninfo\n"))
    #expect(try logs.terminalHandoffs().count == 1)
    try await upgrader.finishTerminal(run)
    #expect(try logs.terminalHandoffs().isEmpty)
}
