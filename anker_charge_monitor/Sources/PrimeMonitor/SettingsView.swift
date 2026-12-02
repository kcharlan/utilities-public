import SwiftUI
import AppKit
import Observation
import PrimeMonitorCore

@MainActor final class ThresholdFocusSessions {
    private var current: UUID?
    private var latest: UUID?
    var isActive: Bool { current != nil }
    func begin() -> UUID { let token = UUID(); current = token; latest = token; return token }
    func retire() { current = nil; latest = nil }
    func matches(_ token: UUID) -> Bool { current == token }
    func isLatest(_ token: UUID) -> Bool { latest == token }
    func end(_ token: UUID) -> Bool { guard matches(token) else { return false }; current = nil; return true }
}

@MainActor @Observable final class SettingsFeedback {
    typealias Key = SettingsEditCommits.Key
    private var shown: [Key: UUID] = [:]
    private var validity: [Key: () -> Bool] = [:]
    private var cancellations: [Key: () -> Void] = [:]
    private struct RuleFailure {
        let identity: ChargeRuleEditors.Identity
        let resolution: ChargeAlertResolution
        let revision: Int
    }
    private var ruleFailures: [PortID: RuleFailure] = [:]
    private var savedFailures: [DeviceKey: (SavedRuleTarget, Int, ChargeAlertRule)] = [:]
    private let announce: @MainActor (String) -> Void
    private let schedule: @MainActor (@escaping @MainActor () -> Void) -> () -> Void
    init(announce: @escaping @MainActor (String) -> Void = PanelView.postAnnouncement,
         schedule: @escaping @MainActor (@escaping @MainActor () -> Void) -> () -> Void = { action in
             let task = Task { @MainActor in try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled { action() } }
             return { task.cancel() }
         }) { self.announce = announce; self.schedule = schedule }
    func visible(_ key: Key) -> Bool { shown[key] != nil && (validity[key]?() ?? false) }
    func clear(_ key: Key) {
        cancellations[key]?(); cancellations[key] = nil; shown[key] = nil; validity[key] = nil
        switch key { case .row(.port(let port)): ruleFailures[port] = nil; case .row(.saved(let device)): savedFailures[device] = nil; default: break }
    }
    func show(_ key: Key, while valid: @escaping () -> Bool = { true }) {
        guard valid() else { return }
        cancellations[key]?()
        let token = UUID(); shown[key] = token; validity[key] = valid; announce("Updated")
        cancellations[key] = schedule { [weak self] in
            guard let self, self.shown[key] == token else { return }
            self.shown[key] = nil; self.validity[key] = nil; self.cancellations[key] = nil
        }
    }
    func ruleResult(_ result: ChargeAlertSaveResult, port: PortID, identity: ChargeRuleEditors.Identity,
                    resolution: ChargeAlertResolution, revision: Int, valid: @escaping () -> Bool) {
        switch result {
        case .saved: ruleFailures[port] = nil; show(.port(port), while: valid)
        case .failed: clear(.port(port)); ruleFailures[port] = RuleFailure(identity: identity, resolution: resolution, revision: revision)
        case .rejected: break
        }
    }
    func ruleFailed(_ port: PortID, identity: ChargeRuleEditors.Identity, resolution: ChargeAlertResolution, revision: Int) -> Bool {
        guard let failure = ruleFailures[port] else { return false }
        return failure.identity == identity && failure.resolution == resolution && failure.revision == revision
    }
    func clearRuleFailure(_ port: PortID, identity: ChargeRuleEditors.Identity) {
        if ruleFailures[port]?.identity == identity { ruleFailures[port] = nil }
    }
    func savedResult(_ result: ChargeAlertSaveResult, target: SavedRuleTarget, rule: ChargeAlertRule, revision: Int, valid: @escaping () -> Bool) {
        switch result {
        case .saved: clearSavedFailure(target); show(.saved(target.key), while: valid)
        case .failed: clear(.saved(target.key)); savedFailures[target.key] = (target, revision, rule)
        case .rejected: break
        }
    }
    func savedFailed(_ target: SavedRuleTarget, rule: ChargeAlertRule, revision: Int) -> Bool {
        guard let failure = savedFailures[target.key] else { return false }
        return failure.0 == target && failure.1 == revision && failure.2 == rule
    }
    func clearSavedFailure(_ target: SavedRuleTarget) { if savedFailures[target.key]?.0 == target { savedFailures[target.key] = nil } }
}

@MainActor final class SettingsEditCommits {
    enum Key: Hashable {
        case defaultThreshold, row(DeviceRuleRowID), deviceSection
        static func port(_ port: PortID) -> Self { .row(.port(port)) }
        static func saved(_ device: DeviceKey) -> Self { .row(.saved(device)) }
    }
    final class Header {
        weak var view: NSView?
        var scope: Set<Key>
        var activate: () -> Void
        init(view: NSView, scope: Set<Key>, activate: @escaping () -> Void) {
            self.view = view; self.scope = scope; self.activate = activate
        }
    }
    private var editors: [Key: (UUID, (Bool) -> ChargeThresholdEditor.Outcome, (() -> String)?)] = [:]
    private var headers: [UUID: Header] = [:]
    let feedback: SettingsFeedback
    private var pending: [Key: (UUID, () -> Bool)] = [:]
    private var reserved: Set<Key> = []
    private var silent: Set<Key> = []
    private let enqueue: @MainActor (@escaping @MainActor () -> Void) -> Void
    init(feedback: SettingsFeedback = SettingsFeedback(), enqueue: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { action in
        Task { @MainActor in await Task.yield(); action() }
    }) { self.feedback = feedback; self.enqueue = enqueue }
    func register(_ key: Key, draft: (() -> String)? = nil, settle: @escaping (Bool) -> ChargeThresholdEditor.Outcome) -> UUID {
        let mount = UUID(); editors[key] = (mount, settle, draft); return mount
    }
    func unregister(_ key: Key, mount: UUID) { if isCurrent(key, mount: mount) { editors[key] = nil } }
    func isCurrent(_ key: Key, mount: UUID) -> Bool { editors[key]?.0 == mount }
    func currentDraft(_ key: Key) -> String? { editors[key]?.2?() }
    @discardableResult func settle(_ key: Key, discardInvalid: Bool = false) -> ChargeThresholdEditor.Outcome {
        editors[key]?.1(discardInvalid) ?? .clean
    }
    func settleAll() { for key in Array(editors.keys) { settle(key, discardInvalid: true) } }
    @discardableResult func settleScope(_ keys: Set<Key>) -> Bool {
        settleScope(Array(keys))
    }
    @discardableResult func settleScope(_ keys: [Key]) -> Bool {
        let scope = Set(keys)
        beginBoundary(scope); defer { endBoundary(scope) }
        var outcomes = keys.map { settle($0) }
        // A later whole-state write can persist an earlier failed draft. Recheck
        // only pending editors after a later success; settle never retries a
        // pending value and retires it if the shared save revision advanced.
        for index in outcomes.indices where outcomes[index] == .pending && outcomes[(index + 1)...].contains(.applied) {
            outcomes[index] = settle(keys[index])
        }
        return !outcomes.contains(.invalid) && !outcomes.contains(.pending)
    }
    func retire(_ keys: [Key]) { for key in keys { editors[key] = nil; pending[key] = nil; feedback.clear(key) } }
    func queueConfirmation(_ key: Key, while valid: @escaping () -> Bool = { true }) {
        guard !silent.contains(key) else { return }
        let token = UUID(); pending[key] = (token, valid)
        enqueue { [weak self] in
            self?.publishPending(key, token: token)
        }
    }
    private func publishPending(_ key: Key, token: UUID) {
        guard let item = pending[key], item.0 == token, !reserved.contains(key), !silent.contains(key) else { return }
        pending[key] = nil; feedback.show(key, while: item.1)
    }
    func reserve(_ keys: Set<Key>) { reserved.formUnion(keys) }
    func release(_ keys: Set<Key>) {
        reserved.subtract(keys)
        for key in keys { if let token = pending[key]?.0 { publishPending(key, token: token) } }
    }
    func beginBoundary(_ keys: Set<Key>) { silent.formUnion(keys); for key in keys { pending[key] = nil } }
    func endBoundary(_ keys: Set<Key>) { silent.subtract(keys) }
    func invalidateConfirmation(_ key: Key) { pending[key] = nil }
    func hasPendingConfirmation(_ key: Key) -> Bool { pending[key] != nil }
    var keys: Set<Key> { Set(editors.keys) }
    func registerHeader(_ view: NSView, scope: Set<Key>, activate: @escaping () -> Void) -> UUID {
        let token = UUID(); headers[token] = Header(view: view, scope: scope, activate: activate); return token
    }
    func unregisterHeader(_ token: UUID) { headers[token] = nil }
    func updateHeader(_ token: UUID, scope: Set<Key>, activate: @escaping () -> Void) {
        headers[token]?.scope = scope; headers[token]?.activate = activate
    }
    static func visibleArea(_ view: NSView) -> NSRect { view.visibleRect.intersection(view.bounds) }
    static func hit(_ view: NSView, at point: NSPoint) -> Bool {
        visibleArea(view).contains(view.convert(point, from: nil))
    }
    func header(at point: NSPoint, in window: NSWindow) -> Header? {
        headers.values.first { header in
            guard let view = header.view, view.window === window, !view.isHiddenOrHasHiddenAncestor,
                  (view as? NSControl)?.isEnabled != false else { return false }
            return Self.hit(view, at: point)
        }
    }
    func containsHeader(_ header: Header) -> Bool { headers.values.contains { $0 === header } }
}

@MainActor @Observable final class ChargeThresholdEditor {
    enum Outcome: Equatable { case clean, applied, invalid, pending, obsolete }
    var draft: String { didSet { if draft == syncedDraft { invalid = false } } }
    var invalid = false
    private var skipFocusLoss = false
    private var cancelled = false
    private var syncedDraft: String
    private var pendingRetry = false
    private var failedRevision: Int?
    private var failedValue: Int?
    private let save: (Int) -> ChargeAlertSaveResult
    private let currentValue: (() -> Int)?
    private let revision: (() -> Int)?
    private let retry: (() -> ChargeAlertSaveResult)?
    var hasFailure: Bool {
        pendingRetry && (currentValue == nil || currentValue?() == failedValue) && (revision == nil || revision?() == failedRevision)
    }
    init(value: Int, save: @escaping (Int) -> ChargeAlertSaveResult) {
        draft = Self.format(value); syncedDraft = Self.format(value); self.save = save
        currentValue = nil; revision = nil; retry = nil
    }
    init(value: Int, currentValue: @escaping () -> Int, revision: @escaping () -> Int,
         retry: @escaping () -> ChargeAlertSaveResult, save: @escaping (Int) -> ChargeAlertSaveResult) {
        draft = Self.format(value); syncedDraft = Self.format(value); self.save = save
        self.currentValue = currentValue; self.revision = revision; self.retry = retry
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
    private func retireRetryIfSuperseded(by value: Int) {
        if pendingRetry, let revision, (value != failedValue || revision() != failedRevision) {
            let clean = draft == syncedDraft || Self.parse(draft) == failedValue
            pendingRetry = false; failedRevision = nil; failedValue = nil
            syncedDraft = Self.format(value)
            if clean { draft = syncedDraft }
        }
    }
    @discardableResult private func commit(allowRetry: Bool = false) -> Outcome {
        if let currentValue { retireRetryIfSuperseded(by: currentValue()) }
        if draft == syncedDraft && !pendingRetry {
            if let currentValue { syncedDraft = Self.format(currentValue()); draft = syncedDraft }
            invalid = false; return .clean
        }
        guard let value = Self.parse(draft) else { invalid = true; return .invalid }
        invalid = false
        if pendingRetry && value == failedValue && !allowRetry { return .pending }
        if !pendingRetry && value == (currentValue?() ?? Self.parse(syncedDraft)) {
            syncedDraft = Self.format(value)
            draft = syncedDraft
            return .clean
        }
        let submitted = draft
        let result = pendingRetry && value == Self.parse(syncedDraft) ? (retry?() ?? save(value)) : save(value)
        switch result {
        case .saved:
            syncedDraft = Self.format(value); pendingRetry = false; failedRevision = nil; failedValue = nil
            if draft == submitted { draft = syncedDraft }
            return .applied
        case .failed:
            syncedDraft = Self.format(value); pendingRetry = true; failedRevision = revision?(); failedValue = value
            return .pending
        case .rejected: abandon(); return .obsolete
        }
    }
    func sync(_ value: Int) {
        retireRetryIfSuperseded(by: value)
        let clean = draft == syncedDraft && !pendingRetry
        syncedDraft = Self.format(value)
        if clean { draft = syncedDraft }
        if draft == syncedDraft { invalid = false }
    }
    @discardableResult func submit() -> Outcome { let result = commit(allowRetry: true); skipFocusLoss = true; return result }
    @discardableResult func settle(discardInvalid: Bool = true) -> Outcome {
        let result = commit()
        if invalid && discardInvalid { cancel() }
        skipFocusLoss = true
        return result
    }
    @discardableResult func focusLost() -> Outcome { if skipFocusLoss { skipFocusLoss = false; return .clean }; return commit() }
    func focusGained() { skipFocusLoss = false; cancelled = false }
    func edit(_ text: String) { if !cancelled { draft = text } }
    func cancel() {
        cancelled = true; skipFocusLoss = true; invalid = false
        if let currentValue { syncedDraft = Self.format(currentValue()) }
        draft = syncedDraft
    }
    func abandon() { pendingRetry = false; failedRevision = nil; failedValue = nil; cancel() }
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
    func save(_ port: PortID, monitor: MonitorController, feedback: SettingsFeedback? = nil) -> (Int) -> ChargeAlertSaveResult {
        let bound = identity(port, monitor: monitor)
        return { [weak self] value in
            guard let self, self.valid(bound, port: port, monitor: monitor) else { return .rejected }
            let previous = Dictionary(uniqueKeysWithValues: PortID.allCases.map {
                ($0, (self.identity($0, monitor: monitor), monitor.chargeAlertResolution(for: $0)))
            })
            let result = monitor.setChargeAlertRule(.custom(value), for: port)
            if result != .rejected {
                for affected in PortID.allCases where previous[affected]?.1 != monitor.chargeAlertResolution(for: affected) {
                    if let identity = previous[affected]?.0 { feedback?.clearRuleFailure(affected, identity: identity) }
                }
            }
            return result
        }
    }
    func valid(_ bound: Identity, port: PortID, monitor: MonitorController) -> Bool {
        ChargeAlertTarget(connection: bound.connection, device: bound.device).matches(port, monitor: monitor)
            && identity(port, monitor: monitor) == bound && monitor.chargeAlertResolution(for: port).mode == .custom
    }
    func retry(_ port: PortID, monitor: MonitorController) -> () -> ChargeAlertSaveResult {
        let bound = identity(port, monitor: monitor)
        return { [weak self] in
            guard let self, self.valid(bound, port: port, monitor: monitor) else { return .rejected }
            return monitor.retryChargeAlertSettingsSave()
        }
    }
}

@MainActor struct SavedRuleEditors {
    let target: SavedRuleTarget
    let monitor: MonitorController
    let feedback: SettingsFeedback
    var valid: Bool {
        guard monitor.validSavedRuleTarget(target), case .custom = monitor.chargeAlertSettings.devices[target.key] else { return false }
        return true
    }
    func save(_ value: Int) -> ChargeAlertSaveResult {
        guard valid else { return .rejected }
        let result = monitor.setChargeAlertProfile(.custom(value), for: target.key)
        if result != .rejected { feedback.clearSavedFailure(target) }
        return result
    }
    func retry() -> ChargeAlertSaveResult { valid ? monitor.retryChargeAlertSettingsSave() : .rejected }
}

@MainActor private final class ThresholdFieldReference {
    weak var field: NSTextField?
    var displayedText = ""
    func changedText(_ text: String) -> String? { text == displayedText ? nil : text }
}

/// Native callbacks carry the focus session that produced them. SwiftUI's
/// delayed focus changes cannot distinguish a retired session from a refocus.
private struct ThresholdNativeField: NSViewRepresentable {
    let label: String
    let text: String
    let reference: ThresholdFieldReference
    let begin: () -> UUID?
    let change: (UUID, String) -> Void
    let end: (UUID) -> Void
    let submit: (UUID) -> Void
    let cancel: (UUID) -> String
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        reference.displayedText = text
        field.setAccessibilityLabel(label)
        field.delegate = context.coordinator; reference.field = field
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if field.currentEditor() == nil {
            if field.stringValue != text { field.stringValue = text }
            reference.displayedText = text
        }
    }
    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ThresholdNativeField?
        var session: UUID?
        func controlTextDidBeginEditing(_ notification: Notification) { session = parent?.begin() }
        func controlTextDidChange(_ notification: Notification) {
            guard let session, let field = notification.object as? NSTextField, let parent else { return }
            parent.change(session, field.stringValue)
            parent.reference.displayedText = field.stringValue
        }
        func controlTextDidEndEditing(_ notification: Notification) {
            guard let session else { return }; self.session = nil; parent?.end(session)
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let parent, let field = control as? NSTextField else { return false }
            guard commandSelector == #selector(NSResponder.cancelOperation(_:)) || commandSelector == #selector(NSResponder.insertNewline(_:)) else { return false }
            guard let session = session ?? parent.begin() else { return false }
            self.session = session
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                let restored = parent.cancel(session)
                field.stringValue = restored; parent.reference.displayedText = restored; self.session = nil
                _ = field.window?.makeFirstResponder(nil); return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if let changed = parent.reference.changedText(textView.string) { parent.change(session, changed) }
                parent.submit(session); self.session = nil
                _ = field.window?.makeFirstResponder(nil); return true
            }
            return false
        }
    }
}

private struct ChargeThresholdField: View {
    let label: String
    let value: Int
    let key: SettingsEditCommits.Key
    let commits: SettingsEditCommits
    let valid: () -> Bool
    @State private var editor: ChargeThresholdEditor
    @State private var mount: UUID?
    @State private var sessions = ThresholdFocusSessions()
    @State private var reference = ThresholdFieldReference()
    init(label: String, value: Int, key: SettingsEditCommits.Key, commits: SettingsEditCommits,
         currentValue: @escaping () -> Int, revision: @escaping () -> Int,
         valid: @escaping () -> Bool = { true }, retry: @escaping () -> ChargeAlertSaveResult, save: @escaping (Int) -> ChargeAlertSaveResult) {
        self.label = label; self.value = value; self.key = key; self.commits = commits; self.valid = valid
        _editor = State(initialValue: ChargeThresholdEditor(value: value, currentValue: currentValue, revision: revision, retry: retry, save: save))
    }
    private var current: Bool { mount.map { commits.isCurrent(key, mount: $0) && valid() } ?? false }
    var body: some View {
        VStack(alignment: .leading) {
            LabeledContent(label) {
                HStack {
                    ThresholdNativeField(label: label, text: editor.draft, reference: reference, begin: {
                        guard current else { return nil }; editor.focusGained(); return sessions.begin()
                    }, change: { token, text in
                        if current && sessions.matches(token) { editor.edit(text) }
                    }, end: { token in
                        if current && sessions.end(token) {
                            let result = editor.focusLost()
                            commits.invalidateConfirmation(key)
                            if result == .applied { commits.queueConfirmation(key, while: { current && sessions.isLatest(token) }) }
                            else if result == .pending { commits.feedback.clear(key) }
                        }
                    }, submit: { token in
                        if current && sessions.end(token) {
                            commits.invalidateConfirmation(key)
                            let result = editor.submit()
                            if result == .applied { commits.feedback.show(key, while: { current }) }
                            else if result == .pending { commits.feedback.clear(key) }
                        }
                    }, cancel: { token in
                        if current && sessions.end(token) { editor.cancel() }; return editor.draft
                    })
                    Text("W")
                    if key == .defaultThreshold && commits.feedback.visible(key) { Label("Updated", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary) }
                }
            }
            if editor.invalid { InlineWarning(message: "Enter a value from 0.01 to 10.00 W, with at most two decimal places.") }
            if editor.hasFailure { InlineWarning(message: "Couldn't save. Focus the threshold and press Return to try again.") }
        }.onChange(of: value) { _, value in if current { editor.sync(value) } }
            .onAppear { mount = commits.register(key, draft: { editor.draft }) { discardInvalid in
                if valid() {
                    let native = reference.field?.currentEditor()
                    if let native {
                        if !sessions.isActive { editor.focusGained(); _ = sessions.begin() }
                        if let changed = reference.changedText(native.string) { editor.edit(changed) }
                    }
                    sessions.retire()
                    let result = editor.settle(discardInvalid: discardInvalid)
                    if native != nil { _ = reference.field?.window?.makeFirstResponder(nil) }
                    return result
                } else { sessions.retire(); editor.abandon(); return .obsolete }
            } }
            .onDisappear {
                if current { sessions.retire(); commits.invalidateConfirmation(key) }
                if let mount { commits.unregister(key, mount: mount) }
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
// Threshold fields additionally require target-bound drafts and native focus
// sessions because device rules and window settlement can replace their model.
@MainActor struct NotificationControls {
    let error: () -> String?
    let sendTest: () -> Void
    let retry: () -> Void
}

enum DeviceRuleRowID: Hashable { case port(PortID), saved(DeviceKey) }
struct DeviceRuleRow: Identifiable {
    let id: DeviceRuleRowID
    let name: String
    let secondary: String?
    let badge: String?
    let summary: String
    let caption: String?
    let canPromote: Bool
}

private struct DisclosureHeaderRegistration: NSViewRepresentable {
    let commits: SettingsEditCommits
    let scope: Set<SettingsEditCommits.Key>
    let activate: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        if let token = context.coordinator.token { commits.updateHeader(token, scope: scope, activate: activate) }
        else { context.coordinator.token = commits.registerHeader(view, scope: scope, activate: activate) }
        context.coordinator.commits = commits
    }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let token = coordinator.token { coordinator.commits?.unregisterHeader(token) }
    }
    @MainActor final class Coordinator { var token: UUID?; weak var commits: SettingsEditCommits? }
}

private struct DeviceDisclosureStyle: DisclosureGroupStyle {
    let commits: SettingsEditCommits
    let scope: Set<SettingsEditCommits.Key>
    var testKeyboardShortcut = false
    @Environment(\.isEnabled) private var isEnabled
    init(commits: SettingsEditCommits, scope: Set<SettingsEditCommits.Key>, testKeyboardShortcut: Bool = false) {
        self.commits = commits; self.scope = scope; self.testKeyboardShortcut = testKeyboardShortcut
    }
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading) {
            Button { configuration.isExpanded.toggle() } label: {
                HStack {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                    configuration.label
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .modifier(DisclosureTestShortcut(enabled: testKeyboardShortcut))
                .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
                .background {
                    if configuration.isExpanded && isEnabled {
                        DisclosureHeaderRegistration(commits: commits, scope: scope, activate: { configuration.isExpanded.toggle() })
                    }
                }
            if configuration.isExpanded { configuration.content.padding(.leading, 18) }
        }
    }
}

private struct DisclosureTestShortcut: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.keyboardShortcut(.space, modifiers: []) } else { content }
    }
}

@MainActor @Observable final class HistoryClearConfirmation {
    private let history: ChargeHistoryRecorder?
    private(set) var presented = false
    init(history: ChargeHistoryRecorder?) { self.history = history }
    func request() { if history?.available == true && history?.clearing == false { presented = true } }
    func cancel() { presented = false }
    func confirm() { presented = false; history?.clear() }
}

struct SettingsView: View {
    let monitor: MonitorController
    let login: LoginItem
    let catalog: DeviceCatalogStore
    let history: ChargeHistoryRecorder?
    let notifications: NotificationControls?
    let commits: SettingsEditCommits
    let reduceMotionOverride: Bool?
    let testShortcutRow: DeviceRuleRowID?
    let testShortcutSavedGroup: Bool
    @State private var account: CredentialSettings
    @State private var ruleEditors: ChargeRuleEditors
    @State private var expanded: Set<DeviceRuleRowID> = []
    @State private var savedExpanded = false
    @State private var forgetting: SavedRuleTarget?
    @State private var clearConfirmation: HistoryClearConfirmation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let intervals = ClosedInterval.allCases
    static let textSizes = MenuBarTextSize.allCases
    static func textSizeLabel(_ size: MenuBarTextSize) -> String { "\(size.rawValue) pt" + (size == .default ? " (standard)" : "") }
    static let countryOptions = Locale.Region.isoRegions.map(\.identifier).sorted()
    static func supportedChargers(_ chargers: [ChargerInfo]) -> [ChargerInfo] { chargers.filter { $0.model == "A2345" } }
    init(monitor: MonitorController, login: LoginItem, catalog: DeviceCatalogStore = DeviceCatalogStore(), ruleEditors: ChargeRuleEditors = ChargeRuleEditors(), history: ChargeHistoryRecorder? = nil, notifications: NotificationControls? = nil, commits: SettingsEditCommits = SettingsEditCommits(), expanded: Set<DeviceRuleRowID> = [], savedExpanded: Bool = false, reduceMotionOverride: Bool? = nil, testShortcutRow: DeviceRuleRowID? = nil, testShortcutSavedGroup: Bool = false) {
        self.monitor = monitor; self.login = login; self.catalog = catalog; self.history = history; self.notifications = notifications; self.commits = commits
        self.reduceMotionOverride = reduceMotionOverride
        self.testShortcutRow = testShortcutRow
        self.testShortcutSavedGroup = testShortcutSavedGroup
        _account = State(initialValue: CredentialSettings(monitor: monitor))
        _clearConfirmation = State(initialValue: HistoryClearConfirmation(history: history))
        _ruleEditors = State(initialValue: ruleEditors)
        _expanded = State(initialValue: expanded); _savedExpanded = State(initialValue: savedExpanded)
    }
    var connectedPorts: [PortID] { PortID.allCases.filter { monitor.chargeAlertPresent($0) } }
    var profileKeys: [DeviceKey] { monitor.eligibleSavedRuleKeys.sorted {
        let a = profileName($0), b = profileName($1)
        let order = a.localizedStandardCompare(b)
        return order == .orderedSame ? $0.catalogKey < $1.catalogKey : order == .orderedAscending
    } }
    var emptyConnectedMessage: String? { connectedPorts.isEmpty ? "No devices connected." : nil }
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
                    ChargeThresholdField(label: "Done at or below", value: monitor.chargeAlertSettings.thresholdCentiwatts, key: .defaultThreshold, commits: commits,
                                         currentValue: { monitor.chargeAlertSettings.thresholdCentiwatts }, revision: { monitor.saveRevision }, retry: { monitor.retryChargeAlertSettingsSave() }) { value in
                        saveAlerts { $0.thresholdCentiwatts = value }
                    }
                    Picker("Hold for", selection: Binding(get: { monitor.chargeAlertSettings.holdSeconds }, set: { value in updateAlerts { $0.holdSeconds = value } })) {
                        ForEach(ChargeAlertSettings.holdChoices, id: \.self) { seconds in Text(DisplayFormatter.duration(seconds: seconds)).tag(seconds) }
                    }.pickerStyle(.menu)
                    Text(Self.alertHint(hold: monitor.chargeAlertSettings.holdSeconds, closed: monitor.appState.closedInterval))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let problem = monitor.alertSettingsProblem { InlineWarning(message: problem) }
                    if let notifications {
                        Button("Send test notification", action: notifications.sendTest)
                        if let error = notifications.error() {
                            InlineWarning(message: error)
                            Button("Retry notifications", action: notifications.retry)
                        }
                    }
                }
                Section("Device alert rules") {
                    let ports = connectedPorts
                    if let message = emptyConnectedMessage { Text(message).foregroundStyle(.secondary) }
                    ForEach(ports, id: \.self) { port in
                        let resolution = monitor.chargeAlertResolution(for: port)
                        let row = connectedRow(port)
                        DisclosureGroup(isExpanded: rowExpansion(.port(port), keys: [.port(port)])) {
                        Picker("Alert", selection: ruleModeBinding(port: port)) {
                            Text("Default (\(DisplayFormatter.watts(centi: monitor.chargeAlertSettings.thresholdCentiwatts)))").tag(ChargeAlertResolution.Mode.default)
                            Text("Custom").tag(ChargeAlertResolution.Mode.custom)
                            Text("Off").tag(ChargeAlertResolution.Mode.off)
                        }.pickerStyle(.menu).id(ChargeAlertTarget.current(port, monitor: monitor))
                        if resolution.mode == .custom, let value = resolution.thresholdCentiwatts {
                            let identity = ruleEditors.identity(port, monitor: monitor)
                            ChargeThresholdField(label: "Threshold", value: value, key: .port(port), commits: commits,
                                                 currentValue: { monitor.chargeAlertResolution(for: port).thresholdCentiwatts ?? value }, revision: { monitor.saveRevision },
                                                 valid: { ruleEditors.valid(identity, port: port, monitor: monitor) },
                                                 retry: ruleEditors.retry(port, monitor: monitor), save: ruleEditors.save(port, monitor: monitor, feedback: commits.feedback))
                                .id(ruleEditors.identity(port, monitor: monitor))
                        }
                        if let caption = row.caption {
                            Text(caption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if let device = monitor.chargeAlertDevice(for: port) { Text(device.catalogKey).font(.caption).foregroundStyle(.secondary) }
                        if row.canPromote {
                            let connection = monitor.chargeAlertConnectionID(for: port)
                            let device = monitor.chargeAlertDevice(for: port)
                            Button("Save for this device") { promoteRule(port, connection: connection, device: device) }.buttonStyle(.link)
                        }
                        if commits.feedback.visible(.port(port)) { Label("Updated", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary) }
                        if commits.feedback.ruleFailed(port, identity: ruleEditors.identity(port, monitor: monitor), resolution: resolution, revision: monitor.saveRevision) {
                            InlineWarning(message: "Couldn't save. The rule is in effect for now.")
                        }
                        } label: { rowLabel(row) }
                            .disclosureGroupStyle(DeviceDisclosureStyle(commits: commits, scope: [.port(port)], testKeyboardShortcut: testShortcutRow == .port(port)))
                    }
                    let keys = profileKeys
                    if !keys.isEmpty {
                        let scopes = keys.map { SettingsEditCommits.Key.saved($0) }
                        DisclosureGroup(isExpanded: savedGroupExpansion(scopes)) {
                            ForEach(keys, id: \.self) { key in
                                if let target = monitor.savedRuleTarget(key), let rule = monitor.chargeAlertSettings.devices[key] {
                                    savedRow(target, rule: rule)
                                }
                            }
                        } label: { Text("Other saved devices (\(keys.count))") }
                            .disclosureGroupStyle(DeviceDisclosureStyle(commits: commits, scope: Set(scopes), testKeyboardShortcut: testShortcutSavedGroup))
                        }
                    if commits.feedback.visible(.deviceSection) { Label("Updated", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary) }
                    Text("You can save rules for identified devices and use them on any port. Unplugging clears an alert without notifying.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Section("Charging history") {
                    Toggle("Record charging history", isOn: Binding(get: { monitor.recordHistory }, set: { monitor.setRecordHistory($0) }))
                        .disabled(history?.clearing == true || history?.isFinishing == true)
                    if let problem = monitor.historySettingsProblem { InlineWarning(message: problem) }
                    if let warning = history?.warning { InlineWarning(message: warning) }
                    if let problem = history?.compactionProblem { InlineWarning(message: problem) }
                    Button("Clear history…") { clearConfirmation.request() }
                        .disabled(history?.available != true || history?.clearing == true || history?.isFinishing == true)
                        .confirmationDialog("Clear all charging history?", isPresented: Binding(get: { clearConfirmation.presented }, set: { if !$0 { clearConfirmation.cancel() } })) {
                            Button("Clear history", role: .destructive) { clearConfirmation.confirm() }
                            Button("Cancel", role: .cancel) { clearConfirmation.cancel() }
                        } message: { Text("This deletes every recorded session and your device names.") }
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
    private func rowExpansion(_ id: DeviceRuleRowID, keys: [SettingsEditCommits.Key]) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) }, set: { open in
            if !open {
                guard commits.settleScope(keys) else { return }
                commits.retire(keys)
            }
            PanelMotion.perform(reduceMotion: reduceMotionOverride ?? reduceMotion) { if open { expanded.insert(id) } else { expanded.remove(id) } }
        })
    }
    private func savedGroupExpansion(_ keys: [SettingsEditCommits.Key]) -> Binding<Bool> {
        Binding(get: { savedExpanded }, set: { open in
            if !open { guard commits.settleScope(keys) else { return }; commits.retire(keys) }
            PanelMotion.perform(reduceMotion: reduceMotionOverride ?? reduceMotion) { savedExpanded = open }
        })
    }
    @ViewBuilder private func rowLabel(_ row: DeviceRuleRow) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(row.name)
                if let secondary = row.secondary { Text(secondary).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if let badge = row.badge { Text(badge).font(.caption).foregroundStyle(.secondary) }
            Text(row.summary).foregroundStyle(.secondary)
        }
    }
    func profileName(_ key: DeviceKey) -> String {
        catalog.catalog.label(for: .identified(vendorID: key.vendorID, productID: key.productID, brandClass: nil, modelCode: nil)) ?? key.catalogKey
    }
    func connectedRow(_ port: PortID) -> DeviceRuleRow {
        let resolution = monitor.chargeAlertResolution(for: port)
        let device = monitor.chargeAlertDevice(for: port)
        let name = monitor.chargeAlertIdentity(for: port).flatMap { catalog.catalog.label(for: $0) } ?? "Connected device"
        let badge: String? = resolution.source == .plugIn ? "Until unplugged" : resolution.source == .device ? (device.flatMap { monitor.chargeAlertSettings.devices[$0] } == device.flatMap { monitor.persistedAlertProfiles[$0] } ? "Saved" : "Save pending") : nil
        let summary = resolution.mode == .default ? "Default (\(DisplayFormatter.watts(centi: monitor.chargeAlertSettings.thresholdCentiwatts)))" : resolution.mode == .off ? "Off" : "Custom \(DisplayFormatter.watts(centi: resolution.thresholdCentiwatts ?? 0))"
        return DeviceRuleRow(id: .port(port), name: name, secondary: port.label, badge: badge, summary: summary, caption: rowCaption(port), canPromote: device != nil && resolution.source == .plugIn)
    }
    func savedRowPresentation(_ key: DeviceKey, rule: ChargeAlertRule) -> DeviceRuleRow {
        let name = profileName(key)
        return DeviceRuleRow(id: .saved(key), name: name, secondary: name == key.catalogKey ? nil : key.catalogKey,
                             badge: monitor.persistedAlertProfiles[key] == rule ? "Saved" : "Save pending", summary: ruleLabel(rule), caption: nil, canPromote: false)
    }
    private func savedRow(_ target: SavedRuleTarget, rule: ChargeAlertRule) -> some View {
        let key = target.key, fieldKey = SettingsEditCommits.Key.saved(target.key)
        let editors = SavedRuleEditors(target: target, monitor: monitor, feedback: commits.feedback)
        let mode: ChargeAlertResolution.Mode = { if case .off = rule { return .off }; return .custom }()
        return DisclosureGroup(isExpanded: rowExpansion(.saved(key), keys: [fieldKey])) {
            Picker("Alert", selection: Binding(get: { mode }, set: { selection in
                setSavedMode(selection, target: target)
            })) { Text("Custom").tag(ChargeAlertResolution.Mode.custom); Text("Off").tag(ChargeAlertResolution.Mode.off) }.pickerStyle(.menu)
            if case .custom(let value) = rule {
                ChargeThresholdField(label: "Threshold", value: value, key: fieldKey, commits: commits,
                    currentValue: { if case .custom(let value) = monitor.chargeAlertSettings.devices[key] { return value }; return value },
                    revision: { monitor.saveRevision }, valid: { editors.valid }, retry: editors.retry, save: editors.save).id(target)
            }
            Button("Forget rule…") { forgetting = target }
            if commits.feedback.visible(fieldKey) { Label("Updated", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary) }
            if commits.feedback.savedFailed(target, rule: rule, revision: monitor.saveRevision) { InlineWarning(message: "Couldn't save. The rule is in effect for now.") }
        } label: { rowLabel(savedRowPresentation(key, rule: rule)) }
            .disclosureGroupStyle(DeviceDisclosureStyle(commits: commits, scope: [fieldKey], testKeyboardShortcut: testShortcutRow == .saved(key)))
            .confirmationDialog("Forget the alert rule for \(profileName(key))?", isPresented: Binding(get: { forgetting == target && monitor.validSavedRuleTarget(target) }, set: { if !$0 { forgetting = nil } })) {
                Button("Forget rule", role: .destructive) {
                    forgetSavedRule(target); forgetting = nil
                }
                Button("Cancel", role: .cancel) { forgetting = nil }
            } message: { Text("It can only be set again while the device is plugged in.") }
    }
    func setSavedMode(_ mode: ChargeAlertResolution.Mode, target: SavedRuleTarget) {
        guard monitor.validSavedRuleTarget(target), let current = monitor.chargeAlertSettings.devices[target.key], mode != .default else { return }
        let next: ChargeAlertRule = mode == .off ? .off : .custom(monitor.chargeAlertSettings.thresholdCentiwatts)
        switch (current, mode) { case (.off, .off), (.custom, .custom): return; default: break }
        commits.invalidateConfirmation(.saved(target.key))
        commits.feedback.clear(.saved(target.key))
        let result = monitor.setChargeAlertProfile(next, for: target.key)
        if let live = monitor.savedRuleTarget(target.key) {
            commits.feedback.savedResult(result, target: live, rule: next, revision: monitor.saveRevision, valid: { monitor.validSavedRuleTarget(live) })
        }
    }
    func forgetSavedRule(_ target: SavedRuleTarget) {
        guard monitor.validSavedRuleTarget(target) else { return }
        let result = monitor.removeChargeAlertProfile(target.key)
        if result == .saved { commits.feedback.show(.deviceSection) }
    }
    func ruleModeBinding(port: PortID) -> Binding<ChargeAlertResolution.Mode> {
        let target = ChargeAlertTarget.current(port, monitor: monitor)
        return Binding(get: { monitor.chargeAlertResolution(for: port).mode }, set: { mode in
            guard target.matches(port, monitor: monitor) else { return }
            setRuleMode(mode, port: port)
        })
    }
    func setRuleMode(_ mode: ChargeAlertResolution.Mode, port: PortID) {
        guard mode != monitor.chargeAlertResolution(for: port).mode else { return }
        let result: ChargeAlertSaveResult
        switch mode {
        case .default: result = monitor.setChargeAlertRule(nil, for: port)
        case .custom: result = monitor.setChargeAlertRule(.custom(monitor.chargeAlertSettings.thresholdCentiwatts), for: port)
        case .off: result = monitor.setChargeAlertRule(.off, for: port)
        }
        recordRuleResult(result, port: port)
    }
    func promoteRule(_ port: PortID, connection: UUID?, device: DeviceKey?) {
        guard let device, ChargeAlertTarget(connection: connection, device: device).matches(port, monitor: monitor) else { return }
        let current = monitor.chargeAlertResolution(for: port)
        guard current.source == .plugIn else { return }
        let result: ChargeAlertSaveResult
        switch current.mode {
        case .off: result = monitor.setChargeAlertRule(.off, for: port)
        case .custom:
            guard let value = current.thresholdCentiwatts else { return }
            result = monitor.setChargeAlertRule(.custom(value), for: port)
        case .default: return
        }
        recordRuleResult(result, port: port)
    }
    private func recordRuleResult(_ result: ChargeAlertSaveResult, port: PortID) {
        commits.invalidateConfirmation(.port(port))
        let identity = ruleEditors.identity(port, monitor: monitor)
        let target = ChargeAlertTarget(connection: identity.connection, device: identity.device)
        commits.feedback.ruleResult(result, port: port, identity: identity, resolution: monitor.chargeAlertResolution(for: port), revision: monitor.saveRevision,
                                    valid: { target.matches(port, monitor: monitor) && ruleEditors.identity(port, monitor: monitor) == identity })
    }
    func rowCaption(_ port: PortID) -> String? {
        guard let device = monitor.chargeAlertDevice(for: port) else { return "This device hasn't identified itself. A custom or Off rule lasts until it's unplugged." }
        switch monitor.chargeAlertResolution(for: port).source {
        case .device:
            guard monitor.chargeAlertSettings.devices[device] == monitor.persistedAlertProfiles[device] else { return "The rule is in effect. Saving it is pending." }
            let others = connectedPorts.filter { $0 != port && monitor.chargeAlertDevice(for: $0) == device && monitor.chargeAlertResolution(for: $0).source == .device }
            let suffix = others.isEmpty ? "" : " Also applies to \(others.map(\.label).joined(separator: ", ")), the same model."
            return "Saved for this device on any port." + suffix
        case .plugIn: return "Applies until unplugged."
        case .default: return "Choosing Custom or Off saves a rule for this device."
        }
    }
    func ruleLabel(_ rule: ChargeAlertRule) -> String {
        switch rule { case .off: return "Off"; case .custom(let value): return "Custom \(DisplayFormatter.watts(centi: value))" }
    }
    static func alertHint(hold: Int, closed: ClosedInterval) -> String {
        let cadence = closed.rawValue, count = (hold + cadence - 1) / cadence + 1
        return "About \(count) readings at the \(DisplayFormatter.duration(seconds: cadence)) interval. With regular readings, allow about \(DisplayFormatter.duration(seconds: count * cadence)) to mark a device done or charging again. While the status panel is open: every \(DisplayFormatter.duration(seconds: Int(PollPolicy.openInterval)))."
    }
}
