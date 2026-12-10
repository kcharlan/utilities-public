import AppKit
import ServiceManagement
import Testing
import PrimeMonitorCore
@testable import PrimeMonitor

private struct SettingsProvider: CredentialProvider {
    func retrieve() async throws -> AnkerCredentials { appCredentials }
}
private final class SyntheticStateWrites {
    var attempts = 0
    func write(_ url: URL, _ data: Data) throws {
        attempts += 1
        try PrivateFile.replace(url, with: data, temporaryPrefix: ".state-")
    }
}
@MainActor private struct SnapshotLoginForSettingsTests: LoginService {
    var status: SMAppService.Status { .notRegistered }
    func register() throws {}
    func unregister() throws {}
    func openSettings() {}
}
@Suite @MainActor struct SettingsTests {
    @Test func historyClearConfirmationCancelsOrQueuesClear() async throws {
        let history = ChargeHistoryRecorder(makeStore: { try HistoryStore.memory() })
        history.start(recording: true); await history.idle()
        let base = Date(timeIntervalSinceReferenceDate: 1000)
        let port = HistoryPortInput(port: .c1, connectionID: UUID(), device: nil, switchedOn: true, powerCenti: 250, threshold: 20)
        history.receive(.snapshot(charger: "synthetic-charger", at: base, gapLimit: 60, ports: [port]))
        let confirmation = HistoryClearConfirmation(history: history)
        confirmation.request(); #expect(confirmation.presented)
        confirmation.cancel(); await history.idle()
        let before = try await history.read { try $0.sessions(charger: "synthetic-charger", before: nil) }
        #expect(before.count == 1)
        confirmation.request(); confirmation.confirm()
        history.receive(.snapshot(charger: "synthetic-charger", at: base.addingTimeInterval(1), gapLimit: 60, ports: [port]))
        await history.idle()
        let after = try await history.read { try $0.sessions(charger: "synthetic-charger", before: nil) }
        #expect(!confirmation.presented && after.count == 1 && after[0].started == base.addingTimeInterval(1))
        await history.finish()
    }
    @Test func prematureReservationReleasePublishesDrainedConfirmation() {
        var announcements: [String] = [], publishers: [@MainActor () -> Void] = []
        let feedback = SettingsFeedback(announce: { announcements.append($0) }, schedule: { _ in {} })
        let commits = SettingsEditCommits(feedback: feedback, enqueue: { publishers.append($0) })
        commits.reserve([.defaultThreshold]); commits.queueConfirmation(.defaultThreshold)
        publishers.forEach { $0() }
        #expect(commits.hasPendingConfirmation(.defaultThreshold) && announcements.isEmpty)
        commits.release([.defaultThreshold])
        #expect(announcements == ["Updated"] && feedback.visible(.defaultThreshold))
    }
    @Test func savedProfileKeysSortByNameThenKey() async throws {
        let rig = try ControllerRig(); await rig.start()
        let keys = (1...4).map { DeviceKey(vendorID: 1, productID: UInt16($0)) }
        var rules = rig.controller.chargeAlertSettings
        for key in keys { rules.devices[key] = .off }
        #expect(rig.controller.setChargeAlertSettings(rules) == .saved)
        let path = rig.directory.appending(path: "devices.json")
        try Data(#"{"schema":1,"brands":{},"vendors":{},"devices":{"0001:0001":"Synthetic Zulu","0001:0002":"Synthetic Alpha","0001:0003":"Synthetic Alpha","0001:0004":"Synthetic Beta"}}"#.utf8).write(to: path)
        let catalog = DeviceCatalogStore(fileURL: path, seedURL: nil, scheduler: ManualScheduler()); catalog.load()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()), catalog: catalog)
        #expect(view.profileKeys == [keys[1], keys[2], keys[3], keys[0]])
        await rig.finish()
    }
    @Test(arguments: [false, true]) func forgetShowsSectionStatusOrGlobalWarning(_ fail: Bool) async throws {
        let rig = try ControllerRig(); await rig.start()
        let key = DeviceKey(vendorID: 1, productID: 2), monitor = rig.controller
        var rules = monitor.chargeAlertSettings; rules.devices[key] = .off
        #expect(monitor.setChargeAlertSettings(rules) == .saved)
        let view = SettingsView(monitor: monitor, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        let target = try #require(monitor.savedRuleTarget(key))
        let path = rig.directory.appending(path: "state.json")
        if fail { try FileManager.default.removeItem(at: path); try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false) }
        view.forgetSavedRule(target)
        #expect(monitor.chargeAlertSettings.devices[key] == nil && view.profileKeys.isEmpty)
        #expect(view.commits.feedback.visible(.deviceSection) == !fail)
        #expect((monitor.alertSettingsProblem != nil) == fail)
        if fail { try FileManager.default.removeItem(at: path) }
        await rig.finish()
    }
    @Test func savedFallbackNamesDoNotCollide() async throws {
        let rig = try ControllerRig(); await rig.start()
        let path = rig.directory.appending(path: "devices.json")
        try Data(#"{"schema":1,"brands":{},"vendors":{"0001":"Synthetic Vendor"},"devices":{}}"#.utf8).write(to: path)
        let catalog = DeviceCatalogStore(fileURL: path, seedURL: nil, scheduler: ManualScheduler()); catalog.load()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()), catalog: catalog)
        let first = DeviceKey(vendorID: 1, productID: 1), second = DeviceKey(vendorID: 1, productID: 2)
        let a = view.savedRowPresentation(first, rule: .off), b = view.savedRowPresentation(second, rule: .off)
        #expect(a.name == "Synthetic Vendor" && a.name == b.name && a.id != b.id)
        #expect(a.secondary == first.catalogKey && b.secondary == second.catalogKey)
        await rig.finish()
    }
    @Test func sameKeyCaptionExcludesPortUsingPlugInRule() async throws {
        let rig = try ControllerRig(); await rig.start()
        let monitor = rig.controller, view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        let first = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 10 : 0) }
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: first)); await settle()
        #expect(monitor.setChargeAlertRule(.custom(30), for: .c1) == .saved)
        let key = DeviceKey(vendorID: 1, productID: 2)
        let identity = PortIdentity.identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)
        let identified = ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: identity], rawFields: [:])
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: first, details: identified)); await settle()
        var rules = monitor.chargeAlertSettings; rules.devices[key] = .off
        #expect(monitor.setChargeAlertSettings(rules) == .saved)
        let both = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1 || $0 == .c2, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 || $0 == .c2 ? 10 : 0) }
        let details = ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: identity, .c2: identity], rawFields: [:])
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: both, details: details)); await settle()
        #expect(monitor.chargeAlertResolution(for: .c1).source == .plugIn)
        #expect(monitor.chargeAlertResolution(for: .c2).source == .device)
        #expect(view.connectedRow(.c2).caption == "Saved for this device on any port.")
        await rig.finish()
    }
    @Test(arguments: [0, 1, 2]) func savedThresholdCallbacksRejectReplacedTargets(_ scenario: Int) async throws {
        let writes = SyntheticStateWrites(), rig = try ControllerRig(write: writes.write); await rig.start()
        let monitor = rig.controller, key = DeviceKey(vendorID: 1, productID: 2)
        var rules = monitor.chargeAlertSettings; rules.devices[key] = .custom(42)
        #expect(monitor.setChargeAlertSettings(rules) == .saved)
        let target = try #require(monitor.savedRuleTarget(key))
        let mounted = SavedRuleEditors(target: target, monitor: monitor, feedback: SettingsFeedback())
        let save = mounted.save, retry = mounted.retry
        let view = SettingsView(monitor: monitor, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        if scenario == 0 {
            let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 10 : 0) }
            let details = ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: .identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)], rawFields: [:])
            rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details)); await settle()
            let empty = PortID.allCases.map { PortReading(port: $0, active: false, voltageMilli: 0, currentMilli: 0, powerCenti: 0) }
            rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: empty)); await settle()
        } else if scenario == 1 {
            #expect(monitor.removeChargeAlertProfile(key) == .saved)
            rules = monitor.chargeAlertSettings; rules.devices[key] = .custom(42)
            #expect(monitor.setChargeAlertSettings(rules) == .saved)
        } else {
            #expect(monitor.setChargeAlertProfile(.off, for: key) == .saved)
            #expect(monitor.setChargeAlertProfile(.custom(42), for: key) == .saved)
        }
        let replacement = try #require(monitor.savedRuleTarget(key))
        #expect(replacement != target)
        let path = rig.directory.appending(path: "state.json")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        rules = monitor.chargeAlertSettings; rules.notify.toggle()
        #expect(monitor.setChargeAlertSettings(rules) == .failed)
        try FileManager.default.removeItem(at: path)
        let before = writes.attempts
        #expect(save(80) == .rejected)
        #expect(retry() == .rejected)
        view.setSavedMode(.off, target: target)
        #expect(writes.attempts == before && monitor.chargeAlertSettings.devices[key] == .custom(42))
        view.forgetSavedRule(target)
        #expect(writes.attempts == before && monitor.chargeAlertSettings.devices[key] == .custom(42))
        await rig.finish()
    }
    @Test(arguments: [false, true]) func failedConnectedPickerWarningDoesNotReturnAfterThresholdChangesBack(_ otherPort: Bool) async throws {
        let rig = try ControllerRig(); await rig.start()
        let monitor = rig.controller, fields = ChargeRuleEditors()
        let view = SettingsView(monitor: monitor, login: LoginItem(service: SnapshotLoginForSettingsTests()), ruleEditors: fields)
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1 || $0 == .c2, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 || $0 == .c2 ? 10 : 0) }
        let identityValue = PortIdentity.identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)
        let details = ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: identityValue, .c2: identityValue], rawFields: [:])
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details)); await settle()
        let path = rig.directory.appending(path: "state.json")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        view.setRuleMode(.custom, port: .c1)
        let identity = fields.identity(.c1, monitor: monitor)
        func failureVisible() -> Bool { view.commits.feedback.ruleFailed(.c1, identity: identity, resolution: monitor.chargeAlertResolution(for: .c1), revision: monitor.saveRevision) }
        #expect(failureVisible())
        let editedPort: PortID = otherPort ? .c2 : .c1
        let editor = ChargeThresholdEditor(value: 20, currentValue: { monitor.chargeAlertResolution(for: editedPort).thresholdCentiwatts ?? 20 }, revision: { monitor.saveRevision }, retry: fields.retry(editedPort, monitor: monitor), save: fields.save(editedPort, monitor: monitor, feedback: view.commits.feedback))
        editor.edit("0.30"); #expect(editor.settle(discardInvalid: false) == .pending)
        #expect(!failureVisible())
        editor.focusGained(); editor.edit("0.20"); #expect(editor.settle(discardInvalid: false) == .pending)
        #expect(!failureVisible())
        let replacement = ChargeRuleEditors.Identity(connection: UUID(), device: identity.device, generation: UUID())
        view.commits.feedback.ruleResult(.failed, port: .c1, identity: replacement, resolution: monitor.chargeAlertResolution(for: .c1), revision: monitor.saveRevision, valid: { true })
        view.commits.feedback.clearRuleFailure(.c1, identity: identity)
        #expect(view.commits.feedback.ruleFailed(.c1, identity: replacement, resolution: monitor.chargeAlertResolution(for: .c1), revision: monitor.saveRevision))
        try FileManager.default.removeItem(at: path)
        await rig.finish()
    }
    @Test func savedPresentationsUseStableKeysAndPersistedBadges() async throws {
        let rig = try ControllerRig(); await rig.start()
        let monitor = rig.controller, first = DeviceKey(vendorID: 1, productID: 1), second = DeviceKey(vendorID: 1, productID: 2)
        var settings = monitor.chargeAlertSettings; settings.devices[first] = .off; settings.devices[second] = .custom(42)
        #expect(monitor.setChargeAlertSettings(settings) == .saved)
        let view = SettingsView(monitor: monitor, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        #expect(view.profileKeys == [first, second])
        let a = view.savedRowPresentation(first, rule: .off), b = view.savedRowPresentation(second, rule: .custom(42))
        #expect(a.id != b.id && a.secondary == nil && a.badge == "Saved" && a.summary == "Off")
        #expect(b.badge == "Saved" && b.summary == "Custom 0.42 W")
        let path = rig.directory.appending(path: "state.json")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(monitor.setChargeAlertProfile(.custom(60), for: second) == .failed)
        #expect(view.savedRowPresentation(second, rule: .custom(60)).badge == "Save pending")
        try FileManager.default.removeItem(at: path)
        await rig.finish()
    }
    @Test func savedGroupSettlesInDisplayOrderAndKeepsPendingMounts() {
        let commits = SettingsEditCommits()
        let first = SettingsEditCommits.Key.saved(.init(vendorID: 1, productID: 1))
        let second = SettingsEditCommits.Key.saved(.init(vendorID: 1, productID: 2))
        var order: [SettingsEditCommits.Key] = []
        _ = commits.register(first) { _ in order.append(first); return .applied }
        _ = commits.register(second) { _ in order.append(second); return .pending }
        #expect(!commits.settleScope([first, second]))
        #expect(order == [first, second] && commits.keys == [first, second])
    }
    @Test func laterWholeStateSaveRetiresEarlierPendingDraftWithoutRetry() {
        let commits = SettingsEditCommits()
        let first = SettingsEditCommits.Key.saved(.init(vendorID: 1, productID: 1))
        let second = SettingsEditCommits.Key.saved(.init(vendorID: 1, productID: 2))
        var revision = 0, attempts = 0, current = 20
        let editor = ChargeThresholdEditor(value: 20, currentValue: { current }, revision: { revision }, retry: { attempts += 1; return .saved }, save: { value in attempts += 1; current = value; return .failed })
        editor.edit("0.42")
        _ = commits.register(first) { editor.settle(discardInvalid: $0) }
        _ = commits.register(second) { _ in revision += 1; return .applied }
        #expect(commits.settleScope([first, second]))
        #expect(attempts == 1 && !editor.hasFailure)
    }
    @Test func savedFailureDoesNotSurviveAChangedRuleAtSameRevision() {
        let feedback = SettingsFeedback(announce: { _ in }, schedule: { _ in {} })
        let target = SavedRuleTarget(key: .init(vendorID: 1, productID: 2), generation: UUID())
        feedback.savedResult(.failed, target: target, rule: .custom(20), revision: 3, valid: { true })
        #expect(feedback.savedFailed(target, rule: .custom(20), revision: 3))
        #expect(!feedback.savedFailed(target, rule: .custom(40), revision: 3))
        #expect(!feedback.savedFailed(target, rule: .custom(20), revision: 4))
        let replacement = SavedRuleTarget(key: target.key, generation: UUID())
        feedback.savedResult(.failed, target: replacement, rule: .off, revision: 3, valid: { true })
        feedback.clearSavedFailure(target)
        #expect(feedback.savedFailed(replacement, rule: .off, revision: 3))
        feedback.clear(.saved(target.key))
        #expect(!feedback.savedFailed(replacement, rule: .off, revision: 3))
    }
    @Test func updatingHeaderKeepsTrackedRegistrationIdentity() {
        let commits = SettingsEditCommits(), view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 30))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 30), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView?.addSubview(view)
        var calls = 0
        let token = commits.registerHeader(view, scope: [.defaultThreshold]) { calls = 1 }
        let original = commits.header(at: NSPoint(x: 10, y: 10), in: window)
        commits.updateHeader(token, scope: [.port(.c1)]) { calls = 2 }
        #expect(original != nil && commits.containsHeader(original!))
        #expect(original?.scope == [.port(.c1)])
        original?.activate()
        #expect(calls == 2)
        commits.unregisterHeader(token)
        #expect(!commits.containsHeader(original!))
    }
    @Test func savedTargetsRejectRecreatedAndModeChangedRules() async throws {
        let rig = try ControllerRig(); await rig.start()
        let monitor = rig.controller
        let view = SettingsView(monitor: monitor, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        let key = DeviceKey(vendorID: 0xcafe, productID: 0xbeef)
        var settings = monitor.chargeAlertSettings; settings.devices[key] = .custom(30)
        #expect(monitor.setChargeAlertSettings(settings) == .saved)
        let first = try #require(monitor.savedRuleTarget(key))
        #expect(monitor.setChargeAlertProfile(.custom(40), for: key) == .saved)
        #expect(monitor.savedRuleTarget(key) == first)
        view.setSavedMode(.off, target: first)
        let second = try #require(monitor.savedRuleTarget(key))
        #expect(second != first)
        view.setSavedMode(.custom, target: first); view.forgetSavedRule(first)
        #expect(monitor.chargeAlertSettings.devices[key] == .off)
        view.setSavedMode(.custom, target: second)
        let third = try #require(monitor.savedRuleTarget(key))
        #expect(monitor.chargeAlertSettings.devices[key] == .custom(monitor.chargeAlertSettings.thresholdCentiwatts))
        view.forgetSavedRule(third)
        settings = monitor.chargeAlertSettings; settings.devices[key] = .off
        #expect(monitor.setChargeAlertSettings(settings) == .saved)
        view.forgetSavedRule(third)
        #expect(monitor.chargeAlertSettings.devices[key] == .off)
        #expect(monitor.setChargeAlertProfile(.custom(0), for: key) == .rejected)
        #expect(monitor.setChargeAlertProfile(.off, for: DeviceKey(vendorID: 1, productID: 1)) == .rejected)
        await rig.finish()
    }
    @Test(arguments: [0, 1, 2]) func failedConnectedThresholdRetryIsBoundToLiveWriteAndDevice(_ scenario: Int) async throws {
        let writes = SyntheticStateWrites()
        let rig = try ControllerRig(write: writes.write); await rig.start()
        let monitor = rig.controller, fields = ChargeRuleEditors()
        let view = SettingsView(monitor: monitor, login: LoginItem(service: SnapshotLoginForSettingsTests()), ruleEditors: fields)
        let incoming = DeviceKey(vendorID: 1, productID: 3)
        var seed = monitor.chargeAlertSettings; seed.devices[incoming] = .custom(30)
        #expect(monitor.setChargeAlertSettings(seed) == .saved)
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 10 : 0) }
        func details(_ product: UInt16) -> ChargerDetails {
            ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: .identified(vendorID: 1, productID: product, brandClass: nil, modelCode: nil)], rawFields: [:])
        }
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details(2))); await settle()
        view.setRuleMode(.custom, port: .c1)
        func editor(_ value: Int) -> ChargeThresholdEditor {
            ChargeThresholdEditor(value: value, currentValue: { monitor.chargeAlertResolution(for: .c1).thresholdCentiwatts ?? value },
                                  revision: { monitor.saveRevision }, retry: fields.retry(.c1, monitor: monitor), save: fields.save(.c1, monitor: monitor))
        }
        let old = editor(20)
        let path = rig.directory.appending(path: "state.json")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        old.edit("0.42"); old.submit()
        #expect(old.hasFailure && monitor.alertSettingsProblem != nil)
        let afterFailure = writes.attempts
        if scenario == 0 {
            view.ruleModeBinding(port: .c1).wrappedValue = .custom
            #expect(old.hasFailure && writes.attempts == afterFailure)
            try FileManager.default.removeItem(at: path)
            old.submit()
            #expect(writes.attempts == afterFailure + 1 && !old.hasFailure)
        } else {
            var replacement: ChargeThresholdEditor?
            if scenario == 2 {
                rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details(3))); await settle()
                replacement = editor(30)
                old.focusLost(); old.submit(); replacement?.submit()
                #expect(replacement?.draft == "0.30" && replacement?.hasFailure == false)
                #expect(writes.attempts == afterFailure)
            }
            try FileManager.default.removeItem(at: path)
            var settings = monitor.chargeAlertSettings; settings.notify.toggle()
            #expect(monitor.setChargeAlertSettings(settings) == .saved && monitor.alertSettingsProblem == nil)
            try FileManager.default.removeItem(at: path)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
            settings = monitor.chargeAlertSettings; settings.holdSeconds = ChargeAlertSettings.holdChoices.first { $0 != settings.holdSeconds }!
            #expect(monitor.setChargeAlertSettings(settings) == .failed && monitor.alertSettingsProblem != nil)
            let beforeReturn = writes.attempts
            old.submit(); replacement?.submit()
            #expect(!old.hasFailure && replacement?.hasFailure != true && writes.attempts == beforeReturn)
        }
        await rig.finish()
    }
    @Test func customPickerStartsAtDefaultAndPreservesReselection() async throws {
        let rig = try ControllerRig(); await rig.start()
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 100 : 0) }
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings)); await settle()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        view.setRuleMode(.custom, port: .c1)
        #expect(rig.controller.chargeAlertResolution(for: .c1).thresholdCentiwatts == 20)
        #expect(rig.controller.setChargeAlertRule(.custom(50), for: .c1) == .saved)
        view.setRuleMode(.custom, port: .c1)
        #expect(rig.controller.chargeAlertResolution(for: .c1).thresholdCentiwatts == 50)
        view.setRuleMode(.off, port: .c1)
        view.setRuleMode(.custom, port: .c1)
        #expect(rig.controller.chargeAlertResolution(for: .c1).thresholdCentiwatts == 20)
        await rig.finish()
    }
    @Test func staleDraftsCannotOverwriteReconnectedOrChangedRules() async throws {
        let rig = try ControllerRig(); await rig.start()
        let fields = ChargeRuleEditors()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()), ruleEditors: fields)
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1 || $0 == .c2, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 || $0 == .c2 ? 10 : 0) }
        let empty = PortID.allCases.map { PortReading(port: $0, active: false, voltageMilli: 0, currentMilli: 0, powerCenti: 0) }
        let identity = PortIdentity.identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)
        let details = ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: identity, .c2: identity], rawFields: [:])
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details)); await settle()
        view.setRuleMode(.custom, port: .c1)
        #expect(view.rowCaption(.c1) == "Saved for this device on any port. Also applies to C2, the same model.")
        #expect(view.connectedRow(.c1).badge == "Saved")
        let initialID = fields.identity(.c1, monitor: rig.controller)
        let old = ChargeThresholdEditor(value: 20, save: fields.save(.c1, monitor: rig.controller)); old.draft = "0.75"
        view.setRuleMode(.off, port: .c1); old.focusLost()
        #expect(fields.identity(.c1, monitor: rig.controller) != initialID)
        #expect(rig.controller.chargeAlertResolution(for: .c1).mode == .off)
        view.setRuleMode(.default, port: .c1); old.focusLost()
        #expect(rig.controller.chargeAlertResolution(for: .c1).mode == .default)
        let defaultID = fields.identity(.c1, monitor: rig.controller)
        view.setRuleMode(.custom, port: .c1); old.focusLost()
        #expect(fields.identity(.c1, monitor: rig.controller) != defaultID)
        #expect(rig.controller.chargeAlertResolution(for: .c1).thresholdCentiwatts == 20)
        let fresh = ChargeThresholdEditor(value: 20, save: fields.save(.c1, monitor: rig.controller))
        fresh.draft = "0.60"; fresh.focusLost()
        #expect(rig.controller.chargeAlertResolution(for: .c1).thresholdCentiwatts == 60)
        #expect(rig.controller.setChargeAlertRule(.custom(20), for: .c1) == .saved)
        let shared = ChargeThresholdEditor(value: 20, save: fields.save(.c1, monitor: rig.controller)); shared.draft = "0.60"
        view.setRuleMode(.off, port: .c2); view.setRuleMode(.custom, port: .c2); shared.focusLost()
        #expect(rig.controller.chargeAlertResolution(for: .c1).thresholdCentiwatts == 20)
        let removed = ChargeThresholdEditor(value: 20, save: fields.save(.c1, monitor: rig.controller)); removed.draft = "0.80"
        #expect(rig.controller.removeChargeAlertProfile(DeviceKey(vendorID: 1, productID: 2)) == .saved)
        view.setRuleMode(.custom, port: .c2); removed.focusLost()
        #expect(rig.controller.chargeAlertResolution(for: .c1).thresholdCentiwatts == 20)
        let disconnected = ChargeThresholdEditor(value: 20, save: fields.save(.c1, monitor: rig.controller)); disconnected.draft = "0.90"
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: empty)); await settle()
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details)); await settle()
        disconnected.focusLost()
        #expect(rig.controller.chargeAlertResolution(for: .c1).thresholdCentiwatts == 20)
        await rig.finish()
    }
    @Test func cleanThresholdTracksSharedEditsButKeepsDraftAndRetry() {
        let editor = ChargeThresholdEditor(value: 20) { _ in .failed }
        editor.sync(40); #expect(editor.draft == "0.40")
        editor.draft = "0.60"; editor.sync(50); #expect(editor.draft == "0.60")
        editor.submit(); editor.sync(60); #expect(editor.draft == "0.60")
    }
    @Test func promotionUsesCurrentRuleAndRejectsAnOldConnection() async throws {
        let rig = try ControllerRig(); await rig.start()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 10 : 0) }
        let empty = PortID.allCases.map { PortReading(port: $0, active: false, voltageMilli: 0, currentMilli: 0, powerCenti: 0) }
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings)); await settle()
        view.setRuleMode(.off, port: .c1)
        let key = DeviceKey(vendorID: 1, productID: 2)
        let identity = PortIdentity.identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)
        let details = ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: identity], rawFields: [:])
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details)); await settle()
        let connection = rig.controller.chargeAlertConnectionID(for: .c1)
        #expect(view.rowCaption(.c1) == "Applies until unplugged.")
        #expect(view.connectedRow(.c1).canPromote)
        view.promoteRule(.c1, connection: connection, device: key)
        #expect(rig.controller.chargeAlertSettings.devices[key] == .off)
        #expect(view.rowCaption(.c1) == "Saved for this device on any port.")
        #expect(!view.connectedRow(.c1).canPromote && view.commits.feedback.visible(.port(.c1)))
        #expect(rig.controller.removeChargeAlertProfile(key) == .saved)
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: empty)); await settle()
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings)); await settle()
        view.setRuleMode(.custom, port: .c1)
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details)); await settle()
        view.promoteRule(.c1, connection: connection, device: key)
        #expect(rig.controller.chargeAlertSettings.devices[key] == nil)
        await rig.finish()
    }
    @Test func identifyingAndSwitchedOffPortKeepsLabelAndRemainsEditable() async throws {
        let rig = try ControllerRig(); await rig.start()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        let key = DeviceKey(vendorID: 1, productID: 2)
        let identity = PortIdentity.identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 10 : 0) }
        let identified = ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: identity], rawFields: [:])
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: identified)); await settle()
        #expect(view.connectedRow(.c1).name == "0001:0002" && view.connectedRow(.c1).secondary == "C1")
        let identifying = ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: .identifying], rawFields: [:], switches: [.c1: false])
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: identifying)); await settle()
        #expect(view.connectedRow(.c1).name == "0001:0002" && view.connectedRow(.c1).secondary == "C1")
        #expect(rig.controller.chargeAlertPresent(.c1))
        view.setRuleMode(.off, port: .c1)
        #expect(rig.controller.chargeAlertSettings.devices[key] == .off)
        await rig.finish()
    }
    @Test func unidentifiedReconnectionRejectsOldDraft() async throws {
        let rig = try ControllerRig(); await rig.start()
        let fields = ChargeRuleEditors()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()), ruleEditors: fields)
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 10 : 0) }
        let empty = PortID.allCases.map { PortReading(port: $0, active: false, voltageMilli: 0, currentMilli: 0, powerCenti: 0) }
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings)); await settle()
        view.setRuleMode(.custom, port: .c1)
        let old = ChargeThresholdEditor(value: 20, save: fields.save(.c1, monitor: rig.controller)); old.draft = "0.80"
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: empty)); await settle()
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings)); await settle()
        view.setRuleMode(.custom, port: .c1); old.focusLost()
        #expect(rig.controller.chargeAlertResolution(for: .c1).thresholdCentiwatts == 20)
        await rig.finish()
    }
    @Test func failedPromotionAndRemovalRetainWarningUntilLaterSave() async throws {
        let rig = try ControllerRig(); await rig.start()
        let fields = ChargeRuleEditors()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()), ruleEditors: fields)
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 10 : 0) }
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings)); await settle()
        view.setRuleMode(.off, port: .c1)
        let key = DeviceKey(vendorID: 1, productID: 2)
        let identity = PortIdentity.identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)
        let details = ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: identity], rawFields: [:])
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details)); await settle()
        let path = rig.directory.appending(path: "state.json")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        view.promoteRule(.c1, connection: rig.controller.chargeAlertConnectionID(for: .c1), device: key)
        #expect(rig.controller.alertSettingsProblem != nil && view.rowCaption(.c1) == "The rule is in effect. Saving it is pending.")
        #expect(view.commits.feedback.ruleFailed(.c1, identity: fields.identity(.c1, monitor: rig.controller), resolution: rig.controller.chargeAlertResolution(for: .c1), revision: rig.controller.saveRevision))
        try FileManager.default.removeItem(at: path)
        #expect(rig.controller.setChargeAlertSettings(rig.controller.chargeAlertSettings) == .saved)
        #expect(!view.commits.feedback.ruleFailed(.c1, identity: fields.identity(.c1, monitor: rig.controller), resolution: rig.controller.chargeAlertResolution(for: .c1), revision: rig.controller.saveRevision))
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(rig.controller.removeChargeAlertProfile(key) == .failed)
        #expect(rig.controller.alertSettingsProblem != nil && rig.controller.chargeAlertSettings.devices[key] == nil)
        try FileManager.default.removeItem(at: path)
        #expect(rig.controller.setChargeAlertSettings(rig.controller.chargeAlertSettings) == .saved)
        #expect(rig.controller.alertSettingsProblem == nil)
        await rig.finish()
    }
    @Test func changedDeviceKeyRejectsOldThresholdDraft() async throws {
        let rig = try ControllerRig(); await rig.start()
        let fields = ChargeRuleEditors()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()), ruleEditors: fields)
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 10 : 0) }
        func details(_ product: UInt16) -> ChargerDetails {
            ChargerDetails(faultBits: nil, identitySupport: nil,
                           identities: [.c1: .identified(vendorID: 1, productID: product, brandClass: nil, modelCode: nil)], rawFields: [:])
        }
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details(2))); await settle()
        view.setRuleMode(.custom, port: .c1)
        let old = ChargeThresholdEditor(value: 20, save: fields.save(.c1, monitor: rig.controller)); old.draft = "0.80"
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details(3))); await settle()
        view.setRuleMode(.custom, port: .c1); old.focusLost()
        #expect(rig.controller.chargeAlertSettings.devices[DeviceKey(vendorID: 1, productID: 3)] == .custom(20))
        #expect(rig.controller.chargeAlertSettings.devices[DeviceKey(vendorID: 1, productID: 2)] == .custom(20))
        await rig.finish()
    }
    @Test func untouchedLateIdentifiedCustomDoesNotPromote() async throws {
        let rig = try ControllerRig(); await rig.start()
        let fields = ChargeRuleEditors()
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 10 : 0) }
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings)); await settle()
        #expect(rig.controller.setChargeAlertRule(.custom(42), for: .c1) == .saved)
        let key = DeviceKey(vendorID: 1, productID: 2)
        let details = ChargerDetails(faultBits: nil, identitySupport: nil,
                                     identities: [.c1: .identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)], rawFields: [:])
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details)); await settle()
        let editor = ChargeThresholdEditor(value: 42, save: fields.save(.c1, monitor: rig.controller))
        editor.focusLost(); editor.submit()
        #expect(rig.controller.chargeAlertResolution(for: .c1).source == .plugIn)
        #expect(rig.controller.chargeAlertSettings.devices[key] == nil)
        editor.draft = "bad"; editor.submit(); #expect(editor.invalid)
        editor.draft = "0.42"; #expect(!editor.invalid); editor.submit()
        #expect(rig.controller.chargeAlertSettings.devices[key] == nil)
        editor.draft = "0.60"; editor.submit()
        #expect(rig.controller.chargeAlertSettings.devices[key] == .custom(60))
        await rig.finish()
    }
    @Test func emptyMessagesFollowConnectedAndSavedRows() async throws {
        let rig = try ControllerRig(); await rig.start()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        #expect(view.emptyConnectedMessage == "No devices connected.")
        #expect(view.profileKeys.isEmpty)
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 10 : 0) }
        let key = DeviceKey(vendorID: 1, productID: 2)
        let details = ChargerDetails(faultBits: nil, identitySupport: nil,
                                     identities: [.c1: .identified(vendorID: 1, productID: 2, brandClass: nil, modelCode: nil)], rawFields: [:])
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details)); await settle()
        #expect(view.emptyConnectedMessage == nil)
        #expect(view.profileKeys.isEmpty)
        #expect(rig.controller.setChargeAlertRule(.off, for: .c1) == .saved)
        #expect(rig.controller.chargeAlertSettings.devices[key] == .off)
        #expect(view.profileKeys.isEmpty)
        await rig.finish()
    }
    @Test func failedDraftRetryAndRestoringOriginalUseLatestSynchronizedValue() {
        var attempts: [Int] = []
        let editor = ChargeThresholdEditor(value: 20) { value in
            attempts.append(value); return attempts.count == 1 ? .failed : .saved
        }
        editor.draft = "0.42"; editor.submit(); editor.sync(42)
        editor.submit()
        #expect(attempts == [42, 42])
        var secondAttempts: [Int] = []
        let second = ChargeThresholdEditor(value: 20) { value in
            secondAttempts.append(value); return secondAttempts.count == 1 ? .failed : .saved
        }
        second.draft = "0.42"; second.submit()
        second.draft = "0.20"; second.submit()
        #expect(secondAttempts == [42, 20])
        var sharedAttempts: [Int] = []
        let shared = ChargeThresholdEditor(value: 20) { value in sharedAttempts.append(value); return .saved }
        shared.draft = "0.42"; shared.sync(50)
        #expect(shared.draft == "0.42")
        shared.draft = "0.20"; shared.submit()
        #expect(sharedAttempts == [20])
    }
    @Test func stalePickerCannotChangeReplacementOrLateIdentifiedDevice() async throws {
        let rig = try ControllerRig(); await rig.start()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        let readings = PortID.allCases.map { PortReading(port: $0, active: $0 == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: $0 == .c1 ? 10 : 0) }
        func details(_ product: UInt16) -> ChargerDetails {
            ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: .identified(vendorID: 1, productID: product, brandClass: nil, modelCode: nil)], rawFields: [:])
        }
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings)); await settle()
        let unidentified = view.ruleModeBinding(port: .c1)
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details(2))); await settle()
        unidentified.wrappedValue = .off
        #expect(rig.controller.chargeAlertResolution(for: .c1).mode == .default)
        #expect(rig.controller.chargeAlertSettings.devices[DeviceKey(vendorID: 1, productID: 2)] == nil)
        let original = view.ruleModeBinding(port: .c1)
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details(3))); await settle()
        original.wrappedValue = .custom
        #expect(rig.controller.chargeAlertResolution(for: .c1).mode == .default)
        #expect(rig.controller.chargeAlertSettings.devices[DeviceKey(vendorID: 1, productID: 3)] == nil)
        let current = view.ruleModeBinding(port: .c1)
        current.wrappedValue = .off
        #expect(rig.controller.chargeAlertSettings.devices[DeviceKey(vendorID: 1, productID: 3)] == .off)
        await rig.finish()
    }
    @Test func alertWarningDoesNotMaskConnectionChanges() async throws {
        for initiallyOnline in [true, false] {
            let rig = try ControllerRig(); await rig.start()
            if !initiallyOnline { await rig.events.send(.network(false)) }
            let path = rig.directory.appending(path: "state.json", directoryHint: .notDirectory)
            try FileManager.default.removeItem(at: path)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
            var settings = rig.controller.chargeAlertSettings; settings.thresholdCentiwatts = 42
            #expect(rig.controller.setChargeAlertSettings(settings) == .failed)
            await rig.events.send(.network(!initiallyOnline)); await settle()
            #expect(rig.controller.status == (initiallyOnline ? .networkUnavailable : .connected))
            try FileManager.default.removeItem(at: path)
            #expect(rig.controller.setChargeAlertSettings(settings) == .saved)
            #expect(rig.controller.status == (initiallyOnline ? .networkUnavailable : .connected))
            await rig.finish()
        }
    }
    @Test func updatePickerUsesLegacyLabels() {
        #expect(SettingsView.intervals.map { DisplayFormatter.duration(seconds: $0.rawValue) } == ["30 seconds", "1 minute", "2 minutes", "5 minutes"])
    }
    @Test func alertHintCountsFirstReadingAndFractionalIntervals() {
        #expect(SettingsView.alertHint(hold: 30, closed: .m1).contains("About 2 readings"))
        #expect(SettingsView.alertHint(hold: 60, closed: .m1).contains("About 2 readings"))
        #expect(SettingsView.alertHint(hold: 90, closed: .m1).contains("About 3 readings"))
        #expect(SettingsView.alertHint(hold: 90, closed: .m1).contains("about 3 minutes"))
    }
    @Test func thresholdDraftValidationAndRetry() throws {
        #expect(ChargeThresholdEditor.parse(" 0.01 ") == 1)
        #expect(ChargeThresholdEditor.parse("10") == 1000)
        for invalid in ["0", "10.01", "1.001", "1.", "-1", "abc"] { #expect(ChargeThresholdEditor.parse(invalid) == nil) }
        var writes = 0
        let editor = ChargeThresholdEditor(value: 20) { _ in writes += 1; return writes == 1 ? .failed : .saved }
        editor.draft = "0.42"
        editor.submit()
        editor.focusLost()
        #expect(writes == 1 && editor.draft == "0.42")
        editor.submit()
        #expect(writes == 2 && editor.draft == "0.42")
    }
    @Test func equivalentThresholdDraftDoesNotWrite() {
        var writes = 0
        let editor = ChargeThresholdEditor(value: 20) { _ in writes += 1; return .saved }
        editor.draft = "0.2"
        editor.submit()
        #expect(writes == 0)
        #expect(editor.draft == "0.20")
    }
    @Test func cancelledThresholdIgnoresLateBindingAndFocusLoss() {
        var writes = 0
        let editor = ChargeThresholdEditor(value: 20) { _ in writes += 1; return .saved }
        editor.focusGained()
        editor.edit("0.45")
        editor.cancel()
        editor.edit("0.45")
        editor.focusLost()
        #expect(editor.draft == "0.20")
        #expect(writes == 0)
        editor.focusGained()
        editor.edit("0.50")
        editor.focusLost()
        #expect(writes == 1)
    }
    @Test func successfulOtherWriteRetiresThresholdRetryEvenIfAnotherWriteFails() {
        var effective = 20
        var revision = 0
        var attempts = 0
        let editor = ChargeThresholdEditor(value: 20, currentValue: { effective }, revision: { revision }, retry: {
            attempts += 1; return .saved
        }, save: { value in
            attempts += 1; effective = value; return .failed
        })
        editor.edit("0.42"); editor.submit()
        #expect(attempts == 1)
        revision += 1 // another whole-state save succeeded before a later failure
        editor.submit()
        #expect(attempts == 1)
    }
    @Test func replacedEffectiveValueRetiresRetryAfterSynchronization() {
        var effective = 20
        var attempts = 0
        let editor = ChargeThresholdEditor(value: 20, currentValue: { effective }, revision: { 0 }, retry: {
            attempts += 1; return .saved
        }, save: { value in attempts += 1; effective = value; return .failed })
        editor.edit("0.42"); editor.submit()
        effective = 50
        editor.sync(50)
        editor.submit()
        #expect(attempts == 1)
        #expect(editor.draft == "0.50")
    }
    @Test func replacementAndReturnToFailedValueCannotReviveRetry() {
        var effective = 20, attempts = 0
        let editor = ChargeThresholdEditor(value: 20, currentValue: { effective }, revision: { 0 }, retry: { attempts += 1; return .saved }, save: { value in attempts += 1; effective = value; return .failed })
        editor.edit("0.42"); editor.submit()
        effective = 50; editor.sync(50)
        effective = 42; editor.sync(42)
        editor.submit()
        #expect(attempts == 1 && !editor.hasFailure)
    }
    @Test func newerTypingSurvivesAnInterveningSuccessfulWrite() {
        var effective = 20, revision = 0, attempts: [Int] = []
        let editor = ChargeThresholdEditor(value: 20, currentValue: { effective }, revision: { revision }, retry: { .saved }, save: { value in
            attempts.append(value); effective = value; return attempts.count == 1 ? .failed : .saved
        })
        editor.edit("0.42"); editor.submit()
        editor.focusGained(); editor.edit("0.60")
        effective = 50; revision += 1; editor.sync(50)
        #expect(editor.draft == "0.60" && !editor.hasFailure)
        editor.submit()
        #expect(attempts == [42, 60] && effective == 60)
    }
    @Test func automaticSettleDoesNotRetryFailedThresholdWrite() {
        var attempts = 0
        let editor = ChargeThresholdEditor(value: 20) { _ in attempts += 1; return .failed }
        editor.edit("0.42"); editor.submit()
        editor.focusGained(); editor.focusLost()
        editor.settle()
        #expect(attempts == 1)
    }
    @Test func thresholdUsesLiveValueBeforeViewSynchronization() {
        var effective = 20
        var writes = 0
        let editor = ChargeThresholdEditor(value: 20, currentValue: { effective }, revision: { 0 }, retry: { .saved }, save: { _ in writes += 1; return .saved })
        effective = 50
        editor.submit()
        #expect(writes == 0 && editor.draft == "0.50")
        editor.edit("0.7"); effective = 70; editor.submit()
        #expect(writes == 0 && editor.draft == "0.70")
        editor.focusGained(); editor.edit("0.9"); effective = 80; editor.cancel()
        #expect(editor.draft == "0.80")
    }
    @Test func editorRegistryKeepsReplacementWhenOldMountDisappears() {
        let commits = SettingsEditCommits()
        var settled: [Int] = []
        let old = commits.register(.defaultThreshold) { _ in settled.append(1); return .clean }
        let replacement = commits.register(.defaultThreshold) { _ in settled.append(2); return .clean }
        commits.unregister(.defaultThreshold, mount: old)
        #expect(!commits.isCurrent(.defaultThreshold, mount: old))
        #expect(commits.isCurrent(.defaultThreshold, mount: replacement))
        commits.settle(.defaultThreshold)
        #expect(settled == [2])
        commits.unregister(.defaultThreshold, mount: replacement)
        let later = commits.register(.defaultThreshold) { _ in settled.append(3); return .clean }
        commits.unregister(.defaultThreshold, mount: replacement)
        #expect(commits.isCurrent(.defaultThreshold, mount: later))
        commits.settle(.defaultThreshold)
        #expect(settled == [2, 3])
    }
    @Test func scopedSettleKeepsInvalidAndPendingDraftsOpen() {
        let commits = SettingsEditCommits()
        let editor = ChargeThresholdEditor(value: 20) { _ in .failed }
        _ = commits.register(.defaultThreshold) { discard in editor.settle(discardInvalid: discard) }
        editor.edit("invalid")
        #expect(!commits.settleScope([.defaultThreshold]) && editor.invalid && editor.draft == "invalid")
        #expect(commits.settle(.defaultThreshold, discardInvalid: true) == .invalid)
        #expect(!editor.invalid && editor.draft == "0.20")
        editor.focusGained(); editor.edit("0.42")
        #expect(!commits.settleScope([.defaultThreshold]) && editor.hasFailure)
    }
    @Test func feedbackExpiryCannotClearNewerConfirmation() {
        var scheduled: [@MainActor () -> Void] = []
        var announcements: [String] = []
        let feedback = SettingsFeedback(announce: { announcements.append($0) }, schedule: { action in
            scheduled.append(action); return {}
        })
        feedback.show(.defaultThreshold)
        feedback.show(.defaultThreshold)
        scheduled[0]()
        #expect(feedback.visible(.defaultThreshold))
        scheduled[1]()
        #expect(!feedback.visible(.defaultThreshold))
        #expect(announcements == ["Updated", "Updated"])
    }
    @Test func reservedFeedbackReleasesOnCancelAndBoundaryRetiresQueuedFeedback() async {
        var announcements: [String] = []
        let feedback = SettingsFeedback(announce: { announcements.append($0) }, schedule: { _ in {} })
        let commits = SettingsEditCommits(feedback: feedback)
        commits.reserve([.defaultThreshold]); commits.queueConfirmation(.defaultThreshold)
        await Task.yield()
        #expect(announcements.isEmpty)
        commits.release([.defaultThreshold])
        #expect(announcements == ["Updated"])
        commits.queueConfirmation(.port(.c1))
        commits.beginBoundary([.port(.c1)]); commits.endBoundary([.port(.c1)])
        await Task.yield()
        #expect(announcements == ["Updated"])
        commits.queueConfirmation(.port(.c2), while: { false })
        await Task.yield()
        #expect(announcements == ["Updated"] && !feedback.visible(.port(.c2)))
    }
    @Test func retiredFocusCallbackCannotEndRefocusedSession() {
        let sessions = ThresholdFocusSessions()
        let commits = SettingsEditCommits()
        var writes = 0
        let mount = commits.register(.defaultThreshold) { _ in sessions.retire(); return .clean }
        let old = sessions.begin()
        commits.beginBoundary([.defaultThreshold]); commits.settleAll(); commits.endBoundary([.defaultThreshold])
        let current = sessions.begin()
        if commits.isCurrent(.defaultThreshold, mount: mount) && sessions.end(old) { writes += 1 }
        #expect(writes == 0)
        #expect(commits.isCurrent(.defaultThreshold, mount: mount))
        #expect(sessions.end(current))
    }
    @Test func failedThresholdSaveRetriesSameDraftAfterFocusLoss() throws {
        let rig = try ControllerRig(configured: false)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let path = rig.directory.appending(path: "state.json", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        var writes = 0
        let editor = ChargeThresholdEditor(value: 20) { value in
            writes += 1
            var settings = rig.controller.chargeAlertSettings; settings.thresholdCentiwatts = value
            return rig.controller.setChargeAlertSettings(settings)
        }
        editor.draft = "0.42"; editor.submit(); editor.focusLost()
        #expect(writes == 1 && editor.draft == "0.42")
        #expect(rig.controller.alertSettingsProblem == "Couldn't save settings.")
        #expect(rig.controller.status == .notConfigured)
        try FileManager.default.removeItem(at: path)
        editor.submit()
        #expect(writes == 2 && rig.controller.status == .notConfigured)
        #expect(StateStore(fileURL: path).load().state.chargeAlerts?.thresholdCentiwatts == 42)
    }
    @Test func alertSaveRetryRestoresExistingNetworkFailure() async throws {
        let rig = try ControllerRig(); await rig.start()
        await rig.events.send(.network(false))
        #expect(rig.controller.status == .networkUnavailable)
        let path = rig.directory.appending(path: "state.json", directoryHint: .notDirectory)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        var settings = rig.controller.chargeAlertSettings; settings.thresholdCentiwatts = 42
        #expect(rig.controller.setChargeAlertSettings(settings) == .failed)
        try FileManager.default.removeItem(at: path)
        #expect(rig.controller.setChargeAlertSettings(settings) == .saved)
        #expect(rig.controller.status == .networkUnavailable)
        await rig.finish()
    }
    @Test func alertSaveRetryRetainsExistingConnectionError() async throws {
        let rig = try ControllerRig(); await rig.start()
        rig.backend.output.yield(.status(.error("Synthetic connection error"))); await settle()
        #expect(rig.controller.status == .error("Synthetic connection error"))
        let path = rig.directory.appending(path: "state.json", directoryHint: .notDirectory)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        var settings = rig.controller.chargeAlertSettings; settings.thresholdCentiwatts = 42
        #expect(rig.controller.setChargeAlertSettings(settings) == .failed)
        try FileManager.default.removeItem(at: path)
        #expect(rig.controller.setChargeAlertSettings(settings) == .saved)
        #expect(rig.controller.status == .error("Synthetic connection error"))
        await rig.finish()
    }
    @Test func signInStoresOnlyNonsecretProviderSettings() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(fileURL: directory.appending(path: "state.json", directoryHint: .notDirectory))
        let backend = AppBackend(), cache = MemorySessionStore(), clock = ManualScheduler()
        let monitor = MonitorController(backend: backend, secrets: cache, state: store, events: SystemEvents(sources: []), now: { clock.date }, scheduler: clock, makeProvider: { _ in SettingsProvider() })
        monitor.start(); await settle()
        let form = CredentialSettings(monitor: monitor)
        form.edit(item: "Synthetic Login", vault: "Synthetic Vault", country: "ca")
        #expect(monitor.appState.credentials == form.configuration.selection)
        #expect(try await cache.load()?.credentials == appCredentials)
        form.edit(item: "Replacement", vault: "", country: "US")
        #expect(monitor.snapshot == nil)
        await form.connect()
        #expect(await backend.log.contains("login"))
        let saved = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!saved.contains(appCredentials.email) && !saved.contains(appCredentials.password) && !saved.contains(appSession.authToken))
        #expect(store.load().state.credentials == OnePasswordConfiguration(item: "Replacement", vault: nil, country: "US").selection)
        #expect(try await cache.load()?.session == appSession)
        await form.signOut()
        #expect(store.load().state.credentials == nil && !cache.configured)
        await monitor.stop()
    }
    @Test func countryPickerDefaultsToUS() throws {
        let rig = try ControllerRig(configured: false)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let form = CredentialSettings(monitor: rig.controller)
        #expect(form.country == "US" && form.item == "Anker" && form.vault.isEmpty)
        #expect(SettingsView.countryOptions.contains("US"))
    }
    @Test func observedSelectionChangesPreserveAnItemNameWhileTypingSpaces() async throws {
        let rig = try ControllerRig(configured: false); await rig.start()
        let form = CredentialSettings(monitor: rig.controller)
        form.edit(item: "Synthetic ", vault: "", country: "US")
        form.sync() // Same callback the maintained view uses for observed state.
        #expect(form.item == "Synthetic ")
        form.edit(item: form.item + "Login", vault: "", country: "US")
        #expect(form.configuration.item == "Synthetic Login")
        rig.controller.setCredentialSelection(OnePasswordConfiguration(item: "Another Login", vault: "Another Vault", country: "CA").selection)
        form.sync()
        #expect(form.item == "Another Login" && form.vault == "Another Vault" && form.country == "CA")
        await rig.finish()
    }
    @Test func chargerPickerListsSupportedOnly() {
        let unsupported = ChargerInfo(serial: "synthetic-other", model: "A0000", alias: "Other", name: "Other")
        #expect(SettingsView.supportedChargers([unsupported, appCharger]) == [appCharger])
    }
    @Test func literalItemNameSurvivesPersistenceSyncAndReappearance() async throws {
        let rig = try ControllerRig(configured: false); await rig.start()
        let form = CredentialSettings(monitor: rig.controller)
        form.edit(item: " Synthetic Login ", vault: "", country: "US")
        form.sync()
        #expect(form.item == " Synthetic Login ")
        #expect(rig.controller.appState.credentials?.settings["item"] == " Synthetic Login ")
        let reappeared = CredentialSettings(monitor: rig.controller)
        #expect(reappeared.item == " Synthetic Login ")
        let saved = StateStore(fileURL: rig.directory.appending(path: "state.json", directoryHint: .notDirectory)).load()
        #expect(saved.state.credentials?.settings["item"] == " Synthetic Login ")
        form.edit(item: "   ", vault: "", country: "US")
        #expect(!form.valid)
        await rig.finish()
    }
    @Test func intervalPickerOffersEveryClosedIntervalDefaultingToDefault() throws {
        let rig = try ControllerRig(configured: false)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        #expect(SettingsView.intervals == ClosedInterval.allCases)
        #expect(rig.controller.appState.closedInterval == .default)
        for interval in SettingsView.intervals { rig.controller.setClosedInterval(interval); #expect(rig.controller.appState.closedInterval == interval) }
    }
    @Test func textSizePickerOffersEverySizeAndPersistsTheChoice() throws {
        let rig = try ControllerRig(configured: false)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        #expect(SettingsView.textSizes == MenuBarTextSize.allCases)
        #expect(SettingsView.textSizes.map(SettingsView.textSizeLabel) == ["10 pt", "11 pt", "12 pt", "13 pt (standard)"])
        #expect(rig.controller.appState.menuBarTextSize == nil)
        let store = StateStore(fileURL: rig.directory.appending(path: "state.json", directoryHint: .notDirectory))
        for size in SettingsView.textSizes {
            rig.controller.setMenuBarTextSize(size)
            #expect(rig.controller.appState.menuBarTextSize == size)
            #expect(store.load().state.menuBarTextSize == size)
        }
    }
    @Test func historyRangePersistsTheChoice() throws {
        let rig = try ControllerRig(configured: false)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let store = StateStore(fileURL: rig.directory.appending(path: "state.json", directoryHint: .notDirectory))
        for preference in HistoryRangePreference.allCases {
            rig.controller.setHistoryRange(preference)
            #expect(rig.controller.appState.historyRange == preference)
            #expect(store.load().state.historyRange == preference)
        }
    }
    @Test func firstLaunchWithoutSecretsOpensSettings() async throws {
        for configured in [false, true] {
            let rig = try ControllerRig(configured: configured)
            let status = SetupStatus()
            let delegate = AppDelegate(controller: rig.controller, acquireLease: { AppInstanceLease {} }, statusFactory: { status })
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            await delegate.startupTask?.value
            #expect(status.settingsOpenings == (configured ? 0 : 1))
            await rig.finish()
        }
    }
}
@MainActor private final class SetupStatus: PopoverPresenting {
    var settingsOpenings = 0
    func showPopover() {}
    func showSettings() { settingsOpenings += 1 }
}
