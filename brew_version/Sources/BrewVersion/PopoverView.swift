import SwiftUI
import BrewVersionCore

func sortedWatches(_ watches: [WatchEntry]) -> [WatchEntry] {
    watches.sorted { a, b in
        let ar = a.isAmber ? 0 : (a.isAnnounced ? 1 : 2)
        let br = b.isAmber ? 0 : (b.isAnnounced ? 1 : 2)
        return ar == br ? a.name.rawValue < b.name.rawValue : ar < br
    }
}
func watchTitle(_ watches: [WatchEntry]) -> String {
    let updates = watches.filter(\.isAmber).count
    if updates > 0 { return updates == 1 ? "1 update" : "\(updates) updates" }
    let announced = watches.filter(\.isAnnounced).count
    if announced > 0 { return announced == 1 ? "1 announced" : "\(announced) announced" }
    return watches.isEmpty ? "Nothing watched yet" : "All up to date"
}

struct PopoverView: View {
    let controller: WatchController
    let notifier: UserNotifier
    let openSettings: () -> Void
    let focusGeneration: UUID
    var openCustomInterval: (() -> Void)? = nil
    var showUpgradeOutput: (URL?) -> Void = { _ in }
    @State var search = SearchInput()
    @State var selection = WatchRowSelection()
    @State private var undo = WatchUndoAction()
    @State private var warningHeight: CGFloat = 0
    @State private var upgradeHeight: CGFloat = 0
    private var watches: [WatchEntry] { sortedWatches(controller.state.watched) }
    private var title: String { watchTitle(watches) }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(controller.state.lastCheck.map { "Checked \($0.formatted(date: .omitted, time: .shortened))" } ?? "Not checked yet")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    if let problem = controller.brewCheckProblem { Text("Couldn't confirm with brew: \(problem)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                if controller.upgradeAvailable && !controller.upgradeTargets.isEmpty {
                    Button("Upgrade all") { Task { await controller.upgrade(.all) } }
                        .disabled(!controller.canStartUpgrade)
                        .help("Upgrade \(controller.upgradeTargets.count) packages with brew")
                }
                Button { Task { await controller.refreshNow() } } label: {
                    if controller.isChecking || controller.isRefreshingCatalog { ProgressView().controlSize(.small).frame(width: 16, height: 16) }
                    else { Image(systemName: "arrow.clockwise") }
                }.buttonStyle(.borderless).help("Check now, including other updates")
                    .accessibilityLabel("Check now").disabled(!controller.canSave || controller.isChecking || controller.brewBusy)
            }
            if controller.upgradeRun != nil || !controller.terminalRecoveries.isEmpty {
                UpgradeStatusView(controller: controller, showOutput: showUpgradeOutput)
                    .background(GeometryReader { geometry in Color.clear.preference(key: UpgradeHeight.self, value: geometry.size.height) })
                    .onPreferenceChange(UpgradeHeight.self) { upgradeHeight = $0 }
            }
            if hasWarnings {
                VStack(alignment: .leading, spacing: 10) {
                    if let error = controller.persistenceError {
                        InlineWarning(message: error)
                        if !controller.canSave { Button("Retry") { controller.retryLoad(); Task { await controller.hydrateCatalog(); await controller.scheduledTick() } } }
                        else if let hint = PersistencePresentation(issue: controller.persistenceIssue).saveHint { Text(hint).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true) }
                    }
                    if let error = controller.catalogWriteError { InlineWarning(message: error) }
                    if let error = controller.terminalRecoveryProblem { InlineWarning(message: error) }
                    NotificationIssueView(notifier: notifier)
                }.background(GeometryReader { geometry in Color.clear.preference(key: WarningHeight.self, value: geometry.size.height) })
                    .onPreferenceChange(WarningHeight.self) { warningHeight = $0 }
            }
            SearchSection(controller: controller, undo: undo, input: search, focusGeneration: focusGeneration, maximumHeight: listMaximum)
            if let removed = undo.removed {
                HStack {
                    Text("Stopped watching \(removed.entry.name.rawValue)").font(.system(size: 11))
                    Button("Undo") { undo.restore(controller: controller) }.disabled(!controller.canSave)
                }
                if undo.retryRequired { Text("Undo couldn't be saved. Retry Undo before stopping another watch.").font(.system(size: 11)).foregroundStyle(.red) }
            }
            if search.text.isEmpty {
                ContentSizedScroll(maximum: listMaximum, initial: watches.isEmpty ? 112 : min(listMaximum, CGFloat(watches.count * 52 + 24))) {
                    // Each section's title stays pinned while its own rows scroll beneath it.
                    LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                        Section {
                            if watches.isEmpty {
                                VStack(spacing: 5) {
                                    Image(systemName: "mug").font(.system(size: 28)).foregroundStyle(.tertiary)
                                    Text("Nothing watched yet").fontWeight(.medium)
                                    Text("Search above to add a formula or cask.").font(.system(size: 11)).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity).padding(.vertical, 12)
                            }
                            ForEach(watches, id: \.name) { entry in
                                WatchRowView(entry: entry, controller: controller, canRemove: undo.canRemove, selected: selection.name == entry.name) { remove(entry.name) }
                                    .background(WatchRowKeyboard(focusRequest: selection.name == entry.name ? selection.focusRequest : nil) { remove(entry.name) })
                                    .contentShape(Rectangle()).onTapGesture { selection.select(entry.name) }
                                    .accessibilityElement(children: .contain).accessibilityLabel("Watching \(entry.name.rawValue)\(entry.isAnnounced ? ", announced" : "")")
                                    .accessibilityAddTraits(selection.name == entry.name ? .isSelected : [])
                                    .accessibilityAction { selection.select(entry.name) }
                            }
                        } header: {
                            PinnedSectionHeader {
                                HStack { Text("Watching"); Spacer(); Text("\(watches.count)") }
                                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                    .help("Checked every \(controller.state.interval.label), with update alerts")
                            }
                        }
                        if controller.state.showOtherUpdates {
                            Section {
                                OtherUpdatesSection(controller: controller, undo: undo)
                            } header: {
                                PinnedSectionHeader { OtherUpdatesHeader(controller: controller) }
                            }
                        }
                    }
                }
            }
            Divider()
            // Schedule on top; version, Settings and Quit below, as in Telltale's bottom row.
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    IntervalMenu(controller: controller, openCustom: openCustomInterval ?? openSettings)
                    Spacer(minLength: 0)
                    Text(nextCheckText).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).help(nextCheckText)
                }
                HStack(spacing: 8) {
                    Text(BrewVersionRelease.versionLine).font(.system(size: 11)).foregroundStyle(.tertiary)
                        .help(AppBundle.buildHelp(info: Bundle.main.infoDictionary) ?? "").accessibilityIdentifier("version")
                    Spacer(minLength: 0)
                    Button(action: openSettings) { Image(systemName: "gearshape") }.help("Settings…").accessibilityLabel("Settings…")
                    Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help("Quit Brew Version").accessibilityLabel("Quit Brew Version")
                }
            }.buttonStyle(.borderless)
        }.font(.system(size: 13)).padding(12).frame(width: 340)
    }
    var hasWarnings: Bool { controller.persistenceError != nil || controller.catalogWriteError != nil || controller.terminalRecoveryProblem != nil || notifier.lastError != nil }
    private var listMaximum: CGFloat {
        // Measure wrapped warning copy rather than assuming a single-line label.
        // Reserve a positive initial budget before the first geometry update.
        let warnings = hasWarnings ? (warningHeight > 0 ? warningHeight : 120) + 10 : 0
        let upgrade = controller.upgradeRun != nil || !controller.terminalRecoveries.isEmpty ? (upgradeHeight > 0 ? upgradeHeight : 80) + 10 : 0
        return max(100, 390 - warnings - upgrade - (undo.removed == nil ? 0 : 40))
    }
    private var nextCheckText: String {
        switch controller.nextAutomaticCheck {
        case .blocked: "Checks paused"
        case .checking: "Checking now"
        case .ready: "Next check due"
        case .scheduled(let next): "Next check \(next.formatted(date: .omitted, time: .shortened))"
        case .waitingForNetwork: "Waiting for network"
        }
    }
    private func remove(_ name: PackageName) {
        if undo.remove(name, controller: controller) { selection.clear() }
    }
}
private struct UpgradeHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
private struct WarningHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
