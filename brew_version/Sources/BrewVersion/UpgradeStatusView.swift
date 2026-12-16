import SwiftUI
import BrewVersionCore

@MainActor func upgradeRetryTitle(_ run: UpgradeRun) -> String {
    run.problem != nil && run.steps.isEmpty ? "Try again" : "Run in Terminal"
}
@MainActor func upgradeShowsOutput(_ run: UpgradeRun) -> Bool { run.phase != .preparing && run.logURL != nil }
@MainActor func recoveryOutputAction(_ recovery: TerminalRecovery, show: @escaping (URL?) -> Void) -> (() -> Void)? {
    guard let log = recovery.logURL else { return nil }
    return { show(log) }
}
@MainActor func recoveryOutputAction(_ recoveries: [TerminalRecovery], show: @escaping (URL?) -> Void) -> (() -> Void)? {
    guard let recovery = recoveries.first(where: { $0.logURL != nil }) else { return nil }
    return recoveryOutputAction(recovery, show: show)
}

// Format a copy so upgrade evidence and event logs keep the verified version.
@MainActor private func displayedOutcome(_ run: UpgradeRun, target: UpgradeTarget) -> UpgradeOutcome? {
    let outcome = run.outcomes[target.id]
    guard case .upgraded(let version) = outcome, case .verified(let before) = target.baseline else { return outcome }
    let display = VersionPresentation(version: version, kind: target.id.kind, previous: before)
    return .upgraded(to: display.available)
}

@MainActor func upgradeStripText(_ run: UpgradeRun) -> String {
    switch run.phase {
    case .preparing: return "Checking with brew…"
    case .running:
        if let index = run.currentIndex, run.targets.indices.contains(index) {
            return "Upgrading \(index + 1) of \(run.targets.count): \(run.targets[index].id.name.rawValue)"
        }
        return "Checking with brew…"
    case .inTerminal:
        if case .terminal(let package?, let reason?) = run.route {
            let punctuation = reason.hasSuffix(".") ? "" : "."
            return "Running in Terminal because \(package.name.rawValue) may need your password: \(reason)\(punctuation) Close the Terminal window to stop."
        }
        return "Running in Terminal. Close the Terminal window to stop."
    case .finished:
        return UpgradeSummary.format(run.targets.map { ($0.id.name, displayedOutcome(run, target: $0) ?? .notAttempted) }, problem: run.problem)
    }
}

@MainActor func upgradeRowText(_ run: UpgradeRun?, id: PackageID) -> String? {
    guard let run, let index = run.targets.firstIndex(where: { $0.id == id }) else { return nil }
    return upgradeRowText(run, index: index)
}
@MainActor func upgradeRowText(_ run: UpgradeRun, index: Int) -> String? {
    guard run.targets.indices.contains(index) else { return nil }
    let id = run.targets[index].id
    if let outcome = displayedOutcome(run, target: run.targets[index]), outcome != .notAttempted { return outcome.rowText }
    if run.phase == .finished { return run.outcomes[id]?.rowText }
    if run.phase == .inTerminal, let step = run.steps[id] {
        if !step.started, let diagnostic = step.diagnostic { return UpgradeOutcome.failed(diagnostic).rowText }
        if step.exitCode != nil || step.interrupted { return "Checking installed version…" }
    }
    return run.currentIndex == index ? "Upgrading…" : "Waiting…"
}
@MainActor func upgradeRowFailed(_ run: UpgradeRun?, id: PackageID) -> Bool {
    if let outcome = run?.outcomes[id], case .failed = outcome { return true }
    if run?.phase == .inTerminal, let step = run?.steps[id], !step.started, step.diagnostic != nil { return true }
    return false
}

struct UpgradeStatusView: View {
    let controller: WatchController
    var showOutput: (URL?) -> Void
    var body: some View {
        if let run = controller.upgradeRun {
            VStack(alignment: .leading, spacing: 5) {
                Text(upgradeStripText(run)).fixedSize(horizontal: false, vertical: true)
                HStack {
                    if upgradeShowsOutput(run) { Button("Show output") { showOutput(run.logURL) } }
                    if run.phase == .running { Button("Stop") { controller.stopUpgrade() } }
                    if run.phase == .finished {
                        if let scope = controller.retryScope { Button(upgradeRetryTitle(run)) { Task { await controller.upgrade(scope) } }.disabled(!controller.canStartUpgrade) }
                        Button("Dismiss") { controller.dismissUpgradeResult() }
                    }
                }.controlSize(.small)
            }.font(.system(size: 11)).frame(maxWidth: .infinity, alignment: .leading)
        } else if !controller.terminalRecoveries.isEmpty {
            VStack(alignment: .leading) {
                Text("A Brew Version upgrade is pending or running in Terminal.").fixedSize(horizontal: false, vertical: true)
                if let action = recoveryOutputAction(controller.terminalRecoveries, show: showOutput) { Button("Show output", action: action).controlSize(.small) }
            }.font(.system(size: 11))
        }
    }
}
