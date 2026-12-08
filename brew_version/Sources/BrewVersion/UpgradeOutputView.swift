import SwiftUI
import AppKit
import BrewVersionCore

private func canonicalLogURL(_ url: URL) -> URL {
    url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent)
}
@MainActor func shouldFollowUpgradeOutput(selected: URL?, run: UpgradeRun?, recoveries: [TerminalRecovery]) -> Bool {
    guard let selected = selected.map(canonicalLogURL) else { return false }
    if let run, run.phase != .finished, run.logURL.map(canonicalLogURL) == selected { return true }
    return recoveries.contains { [.pending, .busy, .unresolved].contains($0.state) && $0.logURL.map(canonicalLogURL) == selected }
}
struct UpgradeTailTracker {
    private var activeSelection: URL?
    mutating func update(selected: URL?, active: URL?, visible: Bool) -> Bool {
        guard visible, let selected else { activeSelection = nil; return false }
        let settled = activeSelection == selected && active != selected
        activeSelection = active == selected ? selected : nil
        return settled
    }
    mutating func reset() { activeSelection = nil }
}

@MainActor @Observable final class UpgradeOutputModel {
    let store: UpgradeLogStore
    let controller: WatchController
    var selected: URL?
    var logs: [URL] = []
    var text = ""
    var visible = false
    var unavailable = false
    var followGeneration = UUID()
    var tailTarget: URL?
    private var tailTracker = UpgradeTailTracker()
    private var wantsLatest = true
    init(controller: WatchController, store: UpgradeLogStore) { self.controller = controller; self.store = store }
    func refresh() {
        logs = ((try? store.inventory()) ?? []).map(canonicalLogURL)
        selected = selected.map(canonicalLogURL)
        if wantsLatest, let latest = logs.first { selected = latest; wantsLatest = false }
        unavailable = selected.map { !logs.contains($0) } ?? false
        text = unavailable ? "Upgrade output is unavailable." : selected.map { (try? store.displayText(at: $0)) ?? "Couldn't read upgrade output." } ?? ""
        let active = activeSelectedLog
        if tailTracker.update(selected: selected, active: active, visible: visible) { requestTail(selected) }
    }
    private var activeSelectedLog: URL? {
        shouldFollowUpgradeOutput(selected: selected, run: controller.upgradeRun, recoveries: controller.terminalRecoveries) ? selected : nil
    }
    private func requestTail(_ url: URL?) { tailTarget = url; followGeneration = UUID() }
    func requestActiveTail() { if visible, let active = activeSelectedLog { requestTail(active) } }
    func setVisible(_ value: Bool) {
        visible = value
        if value { refresh(); requestActiveTail() } else { tailTracker.reset(); tailTarget = nil }
    }
    func select(_ url: URL) { tailTracker.reset(); tailTarget = nil; wantsLatest = false; selected = canonicalLogURL(url); refresh(); requestActiveTail() }
    func selectLatest() { tailTracker.reset(); tailTarget = nil; selected = nil; wantsLatest = true; refresh(); requestActiveTail() }
    func finderURL() -> URL? {
        guard let selected, let entries = try? store.inventory() else { return nil }
        return entries.first { canonicalLogURL($0) == selected }
    }
    func label(_ url: URL) -> String {
        let name = url.lastPathComponent
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = String(name.dropFirst(8).prefix(16))
        let date = formatter.date(from: stamp)?.formatted(date: .abbreviated, time: .standard) ?? name
        let suffix = String(name.dropFirst(24).dropLast(4))
        return suffix.isEmpty ? date : "\(date) (\(suffix.dropFirst()))"
    }
}

struct UpgradeOutputView: View {
    @Bindable var model: UpgradeOutputModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.logs.isEmpty && !model.unavailable { Text("No upgrade runs yet").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                HStack {
                    Picker("Run", selection: Binding(get: { model.selected }, set: { if let url = $0 { model.select(url) } })) {
                        if model.unavailable, let selected = model.selected { Text("Unavailable").tag(Optional(selected)) }
                        ForEach(model.logs, id: \.self) { url in Text(model.label(url)).tag(Optional(url)) }
                    }.frame(maxWidth: 330)
                    Spacer()
                    Button("Copy") { copyText(model.text) }.disabled(model.unavailable)
                    Button("Show in Finder") { if let url = model.finderURL() { NSWorkspace.shared.activateFileViewerSelecting([url]) } }.disabled(model.unavailable)
                }
                if model.unavailable { Text("Upgrade output is unavailable.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if let run = model.controller.upgradeRun, run.logURL.map(canonicalLogURL) == model.selected {
                    Text(upgradeStripText(run)).font(.caption)
                    UpgradeResultsView(run: run)
                }
                if !model.unavailable { ScrollViewReader { proxy in
                    ScrollView { Text(model.text).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading); Color.clear.frame(height: 1).id("tail") }
                        .onChange(of: model.text) { _, _ in
                            if model.visible && shouldFollowUpgradeOutput(selected: model.selected, run: model.controller.upgradeRun, recoveries: model.controller.terminalRecoveries) { proxy.scrollTo("tail", anchor: .bottom) }
                        }
                        .onChange(of: model.followGeneration) { _, _ in
                            if model.visible, model.tailTarget != nil, model.tailTarget == model.selected { proxy.scrollTo("tail", anchor: .bottom) }
                        }
                        .onAppear {
                            if model.visible && shouldFollowUpgradeOutput(selected: model.selected, run: model.controller.upgradeRun, recoveries: model.controller.terminalRecoveries) { proxy.scrollTo("tail", anchor: .bottom) }
                        }
                } }
            }
        }.padding(12).onAppear { model.refresh() }
            .onChange(of: model.selected) { _, _ in model.refresh() }
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in if model.visible { model.refresh() } }
    }
}

struct UpgradeResultsView: View {
    let run: UpgradeRun
    struct DisplayRow: Identifiable { let id: PackageID; let label: String; let text: String }
    var displayRows: [DisplayRow] {
        let values = run.targets.enumerated().compactMap { index, target in upgradeRowText(run, index: index).map { (target.id, $0) } }
        var kinds: [PackageName: Set<PackageKind>] = [:]
        for (id, _) in values { kinds[id.name, default: []].insert(id.kind) }
        return values.map { id, text in
            DisplayRow(id: id, label: id.name.rawValue + ((kinds[id.name]?.count ?? 0) > 1 ? " (\(id.kind.rawValue))" : ""), text: text)
        }
    }
    var rows: [(PackageID, String)] { displayRows.map { ($0.id, $0.text) } }
    var labels: [String] { displayRows.map(\.label) }
    var body: some View {
        let values = displayRows
        return ScrollView {
            VStack(alignment: .leading) {
                ForEach(values) { row in Text("\(row.label): \(row.text)").font(.caption) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 100)
    }
}
