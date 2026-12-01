import SwiftUI
import Observation
import PrimeMonitorCore

@MainActor @Observable final class ChargeThresholdEditor {
    var draft: String
    var invalid = false
    private var skipFocusLoss = false
    private let save: (Int) -> ChargeAlertSaveResult
    init(value: Int, save: @escaping (Int) -> ChargeAlertSaveResult) {
        draft = Self.format(value); self.save = save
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
        guard let value = Self.parse(draft) else { invalid = true; return }
        invalid = false
        if save(value) == .saved { draft = Self.format(value) }
    }
    func submit() { commit(); skipFocusLoss = true }
    func focusLost() { if skipFocusLoss { skipFocusLoss = false } else { commit() } }
    func focusGained() { skipFocusLoss = false }
}

@MainActor @Observable final class ChargeRuleEditors {
    private var generations = Dictionary(uniqueKeysWithValues: PortID.allCases.map { ($0, UUID()) })
    func identity(_ port: PortID) -> UUID { generations[port]! }
    func invalidate(_ port: PortID) { generations[port] = UUID() }
    func save(_ port: PortID, monitor: MonitorController) -> (Int) -> ChargeAlertSaveResult {
        let id = identity(port)
        return { [weak self] value in
            guard self?.generations[port] == id, case .custom = monitor.chargeAlertSettings.ports[port] else { return .rejected }
            var settings = monitor.chargeAlertSettings; settings.ports[port] = .custom(value)
            return monitor.setChargeAlertSettings(settings)
        }
    }
}

private struct ChargeThresholdField: View {
    let label: String
    @State private var editor: ChargeThresholdEditor
    @FocusState private var focused: Bool
    init(label: String, value: Int, save: @escaping (Int) -> ChargeAlertSaveResult) {
        self.label = label; _editor = State(initialValue: ChargeThresholdEditor(value: value, save: save))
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
        }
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
    let notifications: NotificationControls?
    @State private var account: CredentialSettings
    @State private var ruleEditors: ChargeRuleEditors
    static let intervals = ClosedInterval.allCases
    static let textSizes = MenuBarTextSize.allCases
    static func textSizeLabel(_ size: MenuBarTextSize) -> String { "\(size.rawValue) pt" + (size == .default ? " (standard)" : "") }
    static let countryOptions = Locale.Region.isoRegions.map(\.identifier).sorted()
    static func supportedChargers(_ chargers: [ChargerInfo]) -> [ChargerInfo] { chargers.filter { $0.model == "A2345" } }
    init(monitor: MonitorController, login: LoginItem, ruleEditors: ChargeRuleEditors = ChargeRuleEditors(), notifications: NotificationControls? = nil) {
        self.monitor = monitor; self.login = login; self.notifications = notifications
        _account = State(initialValue: CredentialSettings(monitor: monitor))
        _ruleEditors = State(initialValue: ruleEditors)
    }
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
                    Text("Per port").font(.headline)
                    ForEach(PortID.allCases, id: \.self) { port in
                        Picker(port.label, selection: Binding(get: { ruleMode(port) }, set: { setRuleMode($0, port: port) })) {
                            Text("Default (\(DisplayFormatter.watts(centi: monitor.chargeAlertSettings.thresholdCentiwatts)))").tag("default")
                            Text("Custom").tag("custom")
                            Text("Off").tag("off")
                        }.pickerStyle(.menu)
                        if case .custom(let value) = monitor.chargeAlertSettings.ports[port] {
                            ChargeThresholdField(label: "\(port.label) threshold", value: value, save: ruleEditors.save(port, monitor: monitor)).id(ruleEditors.identity(port))
                        }
                    }
                    Text("A port is watched only while it reports a connected device. Unplugging clears its alert without notifying.")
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
    private func ruleMode(_ port: PortID) -> String {
        switch monitor.chargeAlertSettings.ports[port] ?? .default { case .default: "default"; case .custom: "custom"; case .off: "off" }
    }
    func setRuleMode(_ mode: String, port: PortID) {
        guard mode != ruleMode(port) else { return }
        ruleEditors.invalidate(port)
        updateAlerts { settings in
            switch mode {
            case "custom": settings.ports[port] = .custom(settings.thresholdCentiwatts)
            case "off": settings.ports[port] = .off
            default: settings.ports[port] = nil
            }
        }
    }
    static func alertHint(hold: Int, closed: ClosedInterval) -> String {
        let cadence = closed.rawValue, count = (hold + cadence - 1) / cadence + 1
        return "About \(count) readings at the \(DisplayFormatter.duration(seconds: cadence)) interval. With regular readings, allow about \(DisplayFormatter.duration(seconds: count * cadence)) to mark a device done or charging again. While the status panel is open: every \(DisplayFormatter.duration(seconds: Int(PollPolicy.openInterval)))."
    }
}
