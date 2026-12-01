import SwiftUI
import Observation
import PrimeMonitorCore

@MainActor @Observable final class ChargeThresholdEditor {
    var draft: String { didSet { if draft == syncedDraft { invalid = false } } }
    var invalid = false
    private var skipFocusLoss = false
    private var syncedDraft: String
    private var pendingRetry = false
    private let save: (Int) -> ChargeAlertSaveResult
    init(value: Int, save: @escaping (Int) -> ChargeAlertSaveResult) {
        draft = Self.format(value); syncedDraft = Self.format(value); self.save = save
    }
    static func format(_ value: Int) -> String { String(format: "%d.%02d", value / 100, value % 100) }
    static func parse(_ text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count), !pieces[0].isEmpty,
              pieces.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              pieces.count == 1 || pieces[1].count <= 2,
              let whole = Int(pieces[0]), whole <= 10 else { return nil }
        let fraction = pieces.count == 2 ? Int(pieces[1])! * (pieces[1].count == 1 ? 10 : 1) : 0
        let value = whole * 100 + fraction
        return ChargeAlertSettings.thresholdRange.contains(value) ? value : nil
    }
    private func commit() {
        if draft == syncedDraft && !pendingRetry { invalid = false; return }
        guard let value = Self.parse(draft) else { invalid = true; return }
        invalid = false
        switch save(value) {
        case .saved:
            syncedDraft = Self.format(value); pendingRetry = false; draft = syncedDraft
        case .failed:
            syncedDraft = Self.format(value); pendingRetry = true
        case .rejected: break
        }
    }
    func sync(_ value: Int) {
        let clean = draft == syncedDraft && !pendingRetry
        syncedDraft = Self.format(value)
        if clean { draft = syncedDraft }
        if draft == syncedDraft { invalid = false }
    }
    func submit() { commit(); skipFocusLoss = true }
    func focusLost() { if skipFocusLoss { skipFocusLoss = false } else { commit() } }
    func focusGained() { skipFocusLoss = false }
}

@MainActor struct ChargeAlertTarget: Hashable {
    let connection: UUID?
    let device: DeviceKey?
    func matches(_ port: PortID, monitor: MonitorController) -> Bool {
        guard let connection else { return false }
        return monitor.chargeAlertPresent(port) && monitor.chargeAlertConnectionID(for: port) == connection
            && monitor.chargeAlertDevice(for: port) == device
    }
    static func current(_ port: PortID, monitor: MonitorController) -> Self {
        Self(connection: monitor.chargeAlertConnectionID(for: port), device: monitor.chargeAlertDevice(for: port))
    }
}

@MainActor @Observable final class ChargeRuleEditors {
    struct Identity: Hashable {
        let connection: UUID?
        let device: DeviceKey?
        let generation: UUID
    }
    func identity(_ port: PortID, monitor: MonitorController) -> Identity {
        Identity(connection: monitor.chargeAlertConnectionID(for: port), device: monitor.chargeAlertDevice(for: port),
                 generation: monitor.chargeAlertEditorGeneration(for: port))
    }
    func save(_ port: PortID, monitor: MonitorController) -> (Int) -> ChargeAlertSaveResult {
        let bound = identity(port, monitor: monitor)
        return { [weak self] value in
            guard let self, ChargeAlertTarget(connection: bound.connection, device: bound.device).matches(port, monitor: monitor),
                  self.identity(port, monitor: monitor) == bound,
                  monitor.chargeAlertResolution(for: port).mode == .custom else { return .rejected }
            return monitor.setChargeAlertRule(.custom(value), for: port)
        }
    }
}

private struct ChargeThresholdField: View {
    let label: String
    let value: Int
    @State private var editor: ChargeThresholdEditor
    @FocusState private var focused: Bool
    init(label: String, value: Int, save: @escaping (Int) -> ChargeAlertSaveResult) {
        self.label = label; self.value = value; _editor = State(initialValue: ChargeThresholdEditor(value: value, save: save))
    }
    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                TextField(label, text: $editor.draft).focused($focused)
                    .onSubmit { editor.submit(); focused = false }
                    .onChange(of: focused) { _, value in if value { editor.focusGained() } else { editor.focusLost() } }
                Text("W")
            }
            if editor.invalid { InlineWarning(message: "Enter a value from 0.01 to 10.00 W, with at most two decimal places.") }
        }.onChange(of: value) { _, value in editor.sync(value) }
    }
}

/// Settings interpret provider keys; the controller/cache compare opaque selections.
/// No credential values enter the form.
@MainActor @Observable final class CredentialSettings {
    let monitor: MonitorController
    private(set) var item = "Anker"
    private(set) var vault = ""
    private(set) var country = "US"
    private(set) var busy = false
    init(monitor: MonitorController) { self.monitor = monitor; sync() }
    var configuration: OnePasswordConfiguration {
        .init(item: item,
              vault: vault.isEmpty ? nil : vault, country: country.uppercased())
    }
    var valid: Bool { !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && country.count == 2 }
    func sync() {
        // Our own edit already updated the saved selection. Keep the in-progress
        // text (including a space before the next word) when observation echoes it.
        guard monitor.appState.credentials != configuration.selection else { return }
        let saved = monitor.appState.credentials.flatMap(OnePasswordConfiguration.init(selection:))
        item = saved?.item ?? "Anker"; vault = saved?.vault ?? ""; country = saved?.country ?? "US"
    }
    func edit(item: String, vault: String, country: String) {
        self.item = item; self.vault = vault; self.country = country
        // Invalidate synchronously before an action can await credential retrieval.
        monitor.setCredentialSelection(configuration.selection)
    }
    func connect(reload: Bool = false) async {
        guard valid, !busy else { return }
        monitor.setCredentialSelection(configuration.selection)
        busy = true; defer { busy = false }
        await monitor.connect(using: configuration.selection, reload: reload)
    }
    func signOut() async { await monitor.signOut(); sync() }
}

// Port: BV SettingsView.swift, SettingsView, 579ebb7. Retain grouped native Form,
// injected LoginItem and fixed footer; substitute account/charger/cadence fields.
@MainActor struct NotificationControls {
    let error: () -> String?
    let sendTest: () -> Void
    let retry: () -> Void
}

struct SettingsView: View {
    let monitor: MonitorController
    let login: LoginItem
    let catalog: DeviceCatalogStore
    let notifications: NotificationControls?
    @State private var account: CredentialSettings
    @State private var ruleEditors: ChargeRuleEditors
    static let intervals = ClosedInterval.allCases
    static let textSizes = MenuBarTextSize.allCases
    static func textSizeLabel(_ size: MenuBarTextSize) -> String { "\(size.rawValue) pt" + (size == .default ? " (standard)" : "") }
    static let countryOptions = Locale.Region.isoRegions.map(\.identifier).sorted()
    static func supportedChargers(_ chargers: [ChargerInfo]) -> [ChargerInfo] { chargers.filter { $0.model == "A2345" } }
    init(monitor: MonitorController, login: LoginItem, catalog: DeviceCatalogStore = DeviceCatalogStore(), ruleEditors: ChargeRuleEditors = ChargeRuleEditors(), notifications: NotificationControls? = nil) {
        self.monitor = monitor; self.login = login; self.catalog = catalog; self.notifications = notifications
        _account = State(initialValue: CredentialSettings(monitor: monitor))
        _ruleEditors = State(initialValue: ruleEditors)
    }
    var connectedPorts: [PortID] { PortID.allCases.filter { monitor.chargeAlertPresent($0) } }
    var profileKeys: [DeviceKey] { monitor.chargeAlertSettings.devices.keys.sorted { $0.catalogKey < $1.catalogKey } }
    var emptyConnectedMessage: String? { connectedPorts.isEmpty ? "No devices connected." : nil }
    var emptyProfilesMessage: String? { profileKeys.isEmpty ? "No saved device rules." : nil }
    private var chargers: [ChargerInfo] {
        var values = Self.supportedChargers(monitor.chargers)
        if let saved = monitor.appState.charger, saved.model == "A2345", !values.contains(where: { $0.serial == saved.serial }) { values.append(saved) }
        return values
    }
    private var statusText: String {
        StatusPresentation.make(status: monitor.status, snapshot: nil, isStale: false, now: Date()).tooltip
    }
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Anker account") {
                    LabeledContent("Credential provider", value: "1Password")
                    TextField("1Password item name", text: Binding(get: { account.item }, set: { account.edit(item: $0, vault: account.vault, country: account.country) }))
                    TextField("Vault (optional)", text: Binding(get: { account.vault }, set: { account.edit(item: account.item, vault: $0, country: account.country) }))
                        .help("Vault name or ID, to distinguish items with the same name")
                    Picker("Country / region", selection: Binding(get: { account.country }, set: { account.edit(item: account.item, vault: account.vault, country: $0) })) {
                        ForEach(Self.countryOptions, id: \.self) { Text($0).tag($0) }
                    }
                    Button("Sign In using 1Password / Retry") { Task { await account.connect() } }
                        .disabled(account.busy || !account.valid)
                    HStack {
                        Button("Reload Credentials") { Task { await account.connect(reload: true) } }.disabled(account.busy || !account.valid)
                        Button("Sign Out") { Task { await account.signOut() } }
                    }.controlSize(.small)
                    Text(statusText).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if case .error(let message) = monitor.status { InlineWarning(message: message) }
                    Text("Credentials and sessions stay in memory until \(PrimeMonitorRelease.displayName) quits, even if 1Password closes. If retrieval fails, open and unlock 1Password, then Retry.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Section("Charger") {
                    Picker("Monitor", selection: Binding<String?>(get: { monitor.appState.charger?.serial }, set: { serial in
                        if let charger = chargers.first(where: { $0.serial == serial }) { Task { await monitor.select(charger) } }
                    })) {
                        Text("Choose a charger").tag(String?.none)
                        ForEach(chargers, id: \.serial) { charger in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(charger.label) (\(charger.model))")
                                Text(charger.serial).font(.caption).foregroundStyle(.secondary)
                            }.tag(Optional(charger.serial))
                        }
                    }
                    Button("Refresh list") { Task { await monitor.reloadChargers() } }
                }
                Section("Updates") {
                    Picker("While panel is closed", selection: Binding(get: { monitor.appState.closedInterval }, set: { monitor.setClosedInterval($0) })) {
                        ForEach(Self.intervals, id: \.self) { interval in Text(DisplayFormatter.duration(seconds: interval.rawValue)).tag(interval) }
                    }.pickerStyle(.menu)
                }
                Section("Charging alerts") {
                    Toggle("Notify when a device finishes charging", isOn: Binding(get: { monitor.chargeAlertSettings.notify }, set: { value in updateAlerts { $0.notify = value } }))
                    ChargeThresholdField(label: "Done at or below", value: monitor.chargeAlertSettings.thresholdCentiwatts) { value in
                        saveAlerts { $0.thresholdCentiwatts = value }
                    }
                    Picker("Hold for", selection: Binding(get: { monitor.chargeAlertSettings.holdSeconds }, set: { value in updateAlerts { $0.holdSeconds = value } })) {
                        ForEach(ChargeAlertSettings.holdChoices, id: \.self) { seconds in Text(DisplayFormatter.duration(seconds: seconds)).tag(seconds) }
                    }.pickerStyle(.menu)
                    Text(Self.alertHint(hold: monitor.chargeAlertSettings.holdSeconds, closed: monitor.appState.closedInterval))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let problem = monitor.alertSettingsProblem { InlineWarning(message: problem) }
                    Text("Connected devices").font(.headline)
                    let ports = connectedPorts
                    if let message = emptyConnectedMessage { Text(message).foregroundStyle(.secondary) }
                    ForEach(ports, id: \.self) { port in
                        let resolution = monitor.chargeAlertResolution(for: port)
                        Picker(connectedLabel(port), selection: ruleModeBinding(port: port)) {
                            Text("Default (\(DisplayFormatter.watts(centi: monitor.chargeAlertSettings.thresholdCentiwatts)))").tag(ChargeAlertResolution.Mode.default)
                            Text("Custom").tag(ChargeAlertResolution.Mode.custom)
                            Text("Off").tag(ChargeAlertResolution.Mode.off)
                        }.pickerStyle(.menu).id(ChargeAlertTarget.current(port, monitor: monitor))
                        if resolution.mode == .custom, let value = resolution.thresholdCentiwatts {
                            ChargeThresholdField(label: "\(port.label) threshold", value: value, save: ruleEditors.save(port, monitor: monitor))
                                .id(ruleEditors.identity(port, monitor: monitor))
                        }
                        if let caption = rowCaption(port) {
                            Text(caption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if monitor.chargeAlertDevice(for: port) != nil && resolution.source == .plugIn {
                            let connection = monitor.chargeAlertConnectionID(for: port)
                            let device = monitor.chargeAlertDevice(for: port)
                            Button("Save for this device") { promoteRule(port, connection: connection, device: device) }
                        }
                    }
                    Text("Saved device rules").font(.headline)
                    let keys = profileKeys
                    if let message = emptyProfilesMessage { Text(message).foregroundStyle(.secondary) }
                    ForEach(keys, id: \.self) { key in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(profileLabel(key))
                                if let rule = monitor.chargeAlertSettings.devices[key] {
                                    Text(ruleLabel(rule)).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("Remove") { monitor.removeChargeAlertProfile(key) }
                        }
                    }
                    Text("Rules for devices that identify themselves are saved and follow them to any port. Other devices keep a rule until unplugged. An empty port uses the default. Unplugging clears an alert without notifying.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let notifications {
                        Button("Send test notification", action: notifications.sendTest)
                        if let error = notifications.error() {
                            InlineWarning(message: error)
                            Button("Retry notifications", action: notifications.retry)
                        }
                    }
                }
                Section("Menu bar") {
                    Picker("Text size", selection: Binding(get: { monitor.appState.menuBarTextSize ?? .default }, set: { monitor.setMenuBarTextSize($0) })) {
                        ForEach(Self.textSizes, id: \.self) { size in Text(Self.textSizeLabel(size)).tag(size) }
                    }.pickerStyle(.menu)
                    Text("The icon scales with the text. Changes apply right away.").font(.caption).foregroundStyle(.secondary)
                }
                Section("General") {
                    Toggle("Launch at login", isOn: Binding(get: { login.enabled }, set: { login.setEnabled($0) }))
                    Text(login.description).font(.caption).foregroundStyle(.secondary)
                    if login.requiresApproval { Button("Open Login Items Settings") { login.openSettings() } }
                    if let error = login.error { InlineWarning(message: error) }
                }
            }.formStyle(.grouped).toggleStyle(.switch)
            VStack(spacing: 3) {
                Text(PrimeMonitorRelease.versionLine)
                Text("anker-solix-api 8a5222b, 9e72894")
            }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 12)
        }.frame(width: 460)
            .onAppear { login.refresh(); account.sync() }
            .onChange(of: monitor.appState.credentials) { _, _ in account.sync() }
    }
    private func saveAlerts(_ edit: (inout ChargeAlertSettings) -> Void) -> ChargeAlertSaveResult {
        var settings = monitor.chargeAlertSettings; edit(&settings); return monitor.setChargeAlertSettings(settings)
    }
    private func updateAlerts(_ edit: (inout ChargeAlertSettings) -> Void) { _ = saveAlerts(edit) }
    func ruleModeBinding(port: PortID) -> Binding<ChargeAlertResolution.Mode> {
        let target = ChargeAlertTarget.current(port, monitor: monitor)
        return Binding(get: { monitor.chargeAlertResolution(for: port).mode }, set: { mode in
            guard target.matches(port, monitor: monitor) else { return }
            setRuleMode(mode, port: port)
        })
    }
    func setRuleMode(_ mode: ChargeAlertResolution.Mode, port: PortID) {
        guard mode != monitor.chargeAlertResolution(for: port).mode else { return }
        switch mode {
        case .default: monitor.setChargeAlertRule(nil, for: port)
        case .custom: monitor.setChargeAlertRule(.custom(monitor.chargeAlertSettings.thresholdCentiwatts), for: port)
        case .off: monitor.setChargeAlertRule(.off, for: port)
        }
    }
    func promoteRule(_ port: PortID, connection: UUID?, device: DeviceKey?) {
        guard let device, ChargeAlertTarget(connection: connection, device: device).matches(port, monitor: monitor) else { return }
        let current = monitor.chargeAlertResolution(for: port)
        guard current.source == .plugIn else { return }
        switch current.mode {
        case .off: monitor.setChargeAlertRule(.off, for: port)
        case .custom:
            if let value = current.thresholdCentiwatts { monitor.setChargeAlertRule(.custom(value), for: port) }
        case .default: break
        }
    }
    func connectedLabel(_ port: PortID) -> String {
        let name = monitor.chargeAlertIdentity(for: port).flatMap { catalog.catalog.label(for: $0) } ?? "Connected device"
        return "\(port.label) · \(name)"
    }
    func rowCaption(_ port: PortID) -> String? {
        if monitor.chargeAlertDevice(for: port) == nil { return "Until this device is unplugged." }
        switch monitor.chargeAlertResolution(for: port).source {
        case .device: return "Saved for this device on any port."
        case .plugIn: return "Set until unplugged."
        case .default: return nil
        }
    }
    func profileLabel(_ key: DeviceKey) -> String {
        let label = catalog.catalog.label(for: .identified(vendorID: key.vendorID, productID: key.productID, brandClass: nil, modelCode: nil)) ?? key.catalogKey
        return label == key.catalogKey ? label : "\(label) (\(key.catalogKey))"
    }
    func ruleLabel(_ rule: ChargeAlertRule) -> String {
        switch rule { case .off: return "Off"; case .custom(let value): return "Custom \(DisplayFormatter.watts(centi: value))" }
    }
    static func alertHint(hold: Int, closed: ClosedInterval) -> String {
        let cadence = closed.rawValue, count = (hold + cadence - 1) / cadence + 1
        return "About \(count) readings at the \(DisplayFormatter.duration(seconds: cadence)) interval. With regular readings, allow about \(DisplayFormatter.duration(seconds: count * cadence)) to mark a device done or charging again. While the status panel is open: every \(DisplayFormatter.duration(seconds: Int(PollPolicy.openInterval)))."
    }
}
