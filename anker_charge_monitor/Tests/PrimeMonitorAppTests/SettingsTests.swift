import AppKit
import ServiceManagement
import Testing
import PrimeMonitorCore
@testable import PrimeMonitor

private struct SettingsProvider: CredentialProvider {
    func retrieve() async throws -> AnkerCredentials { appCredentials }
}
@MainActor private struct SnapshotLoginForSettingsTests: LoginService {
    var status: SMAppService.Status { .notRegistered }
    func register() throws {}
    func unregister() throws {}
    func openSettings() {}
}
@Suite @MainActor struct SettingsTests {
    @Test func customRuleStartsAtDefaultAndReentryResetsDraft() throws {
        let rig = try ControllerRig(configured: false)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        view.setRuleMode("custom", port: .c1)
        #expect(rig.controller.chargeAlertSettings.ports[.c1] == .custom(20))
        var settings = rig.controller.chargeAlertSettings; settings.ports[.c1] = .custom(50)
        rig.controller.setChargeAlertSettings(settings)
        view.setRuleMode("off", port: .c1)
        #expect(rig.controller.chargeAlertSettings.ports[.c1] == .off)
        view.setRuleMode("custom", port: .c1)
        #expect(rig.controller.chargeAlertSettings.ports[.c1] == .custom(20))
        view.setRuleMode("default", port: .c1)
        #expect(rig.controller.chargeAlertSettings.ports[.c1] == nil)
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
    @Test func selectingCurrentCustomPreservesThreshold() throws {
        let rig = try ControllerRig(configured: false)
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()))
        var settings = rig.controller.chargeAlertSettings; settings.ports[.c1] = .custom(50)
        rig.controller.setChargeAlertSettings(settings)
        view.setRuleMode("custom", port: .c1)
        #expect(rig.controller.chargeAlertSettings.ports[.c1] == .custom(50))
    }
    @Test func lateCustomFocusLossCannotRestoreOrOverwriteRule() throws {
        let rig = try ControllerRig(configured: false)
        let fields = ChargeRuleEditors()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: SnapshotLoginForSettingsTests()), ruleEditors: fields)
        var settings = rig.controller.chargeAlertSettings; settings.ports[.c1] = .custom(40)
        rig.controller.setChargeAlertSettings(settings)
        let initialID = fields.identity(.c1)
        let old = ChargeThresholdEditor(value: 40, save: fields.save(.c1, monitor: rig.controller))
        old.draft = "0.75"
        view.setRuleMode("off", port: .c1)
        #expect(fields.identity(.c1) != initialID)
        old.focusLost()
        #expect(rig.controller.chargeAlertSettings.ports[.c1] == .off)
        view.setRuleMode("default", port: .c1)
        old.focusLost()
        #expect(rig.controller.chargeAlertSettings.ports[.c1] == nil)
        let defaultID = fields.identity(.c1)
        view.setRuleMode("custom", port: .c1)
        #expect(fields.identity(.c1) != defaultID)
        let current = ChargeThresholdEditor(value: 20, save: fields.save(.c1, monitor: rig.controller))
        old.focusLost()
        #expect(rig.controller.chargeAlertSettings.ports[.c1] == .custom(20))
        current.draft = "0.60"; current.focusLost()
        #expect(rig.controller.chargeAlertSettings.ports[.c1] == .custom(60))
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
