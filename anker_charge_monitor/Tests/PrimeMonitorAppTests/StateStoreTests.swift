import Foundation
import Testing
import PrimeMonitorCore
@testable import PrimeMonitor
@Suite struct StateStoreTests {
    @Test func historyRangeDecodesLeniently() throws {
        let old = #"{"charger":{"serial":"synthetic-charger","model":"A2345","alias":"Desk","name":"Prime"},"closedInterval":300,"recordHistory":false}"#
        let decoder = JSONDecoder()
        let original = try decoder.decode(AppState.self, from: Data(old.utf8))
        #expect(original.historyRange == nil)
        for preference in HistoryRangePreference.allCases {
            var state = original; state.historyRange = preference
            #expect(try decoder.decode(AppState.self, from: JSONEncoder().encode(state)) == state)
        }
        let unknown = old.dropLast() + #", "historyRange":"future"}"#
        let decoded = try decoder.decode(AppState.self, from: Data(unknown.utf8))
        #expect(decoded == original)
    }
    @Test func recordingPreferenceRoundTripsAndMalformedValuePreservesSelection() throws {
        let value = AppState(charger: appCharger, closedInterval: .m5, recordHistory: false)
        #expect(try JSONDecoder().decode(AppState.self, from: JSONEncoder().encode(value)) == value)
        let bad = #"{"charger":{"serial":"synthetic-charger","model":"A2345","alias":"Desk","name":"Prime"},"closedInterval":300,"recordHistory":[]}"#
        let decoded = try JSONDecoder().decode(AppState.self, from: Data(bad.utf8))
        #expect(decoded.charger == appCharger)
        #expect(decoded.recordHistory == nil)
    }
    @Test func legacyAlertPortsAreDroppedOnNextSave() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = StateStore(fileURL: directory.appending(path: "state.json"))
        let json = #"{"charger":{"serial":"synthetic-charger","model":"A2345","alias":"Desk","name":"Prime"},"closedInterval":300,"credentials":{"provider":"onePassword","settings":{"item":"Synthetic Item","country":"ZZ"}},"chargeAlerts":{"notify":false,"thresholdCentiwatts":35,"holdSeconds":60,"ports":{"c1":{"rule":"off"}}}}"#
        try Data(json.utf8).write(to: store.fileURL)
        let loaded = store.load().state
        #expect(loaded.charger == appCharger && loaded.credentials != nil)
        #expect(loaded.chargeAlerts?.devices.isEmpty == true && loaded.chargeAlerts?.thresholdCentiwatts == 35)
        #expect(loaded.chargeAlerts?.notify == false && loaded.chargeAlerts?.holdSeconds == 60)
        try store.save(loaded)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        let alerts = try #require(object["chargeAlerts"] as? [String: Any])
        #expect(alerts["ports"] == nil)
    }
    @Test func chargeAlertsRoundTripAndInvalidTopLevelPreservesSelection() throws {
        var state = AppState(charger: appCharger, closedInterval: .m5)
        state.chargeAlerts = ChargeAlertSettings(notify: false, thresholdCentiwatts: 42, holdSeconds: 30)
        let bytes = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(AppState.self, from: bytes) == state)
        let bad = #"{"charger":{"serial":"synthetic-charger","model":"A2345","alias":"Desk","name":"Prime"},"closedInterval":300,"credentials":{"provider":"onePassword","settings":{"item":"Synthetic Item","country":"ZZ"}},"chargeAlerts":[]}"#
        let decoded = try JSONDecoder().decode(AppState.self, from: Data(bad.utf8))
        #expect(decoded.charger == appCharger)
        #expect(decoded.credentials != nil)
        #expect(decoded.chargeAlerts == nil)
    }
    @Test func readFailurePreservesStatePathAndBlocksSaving() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "state.json", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let load = StateStore(fileURL: path).load()
        #expect(!load.canSave && load.problem != nil)
        #expect(FileManager.default.fileExists(atPath: path.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: path.appendingPathExtension("bad").path(percentEncoded: false)))
    }
    @Test func decodedPathsPreserveAtomicReplacementAndQuarantine() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "spaces % café/%2F", directoryHint: .isDirectory)
        let store = StateStore(fileURL: directory.appending(path: "state.json", directoryHint: .notDirectory))
        let first = AppState(charger: appCharger, closedInterval: .m5)
        try store.save(first)
        let reader = try FileHandle(forReadingFrom: store.fileURL)
        defer { try? reader.close() }
        try store.save(.initial)
        #expect(store.load().state == .initial)
        let heldBytes = try #require(try reader.readToEnd())
        #expect(try JSONDecoder().decode(AppState.self, from: heldBytes) == first)
        try Data("first corrupt state".utf8).write(to: store.fileURL)
        #expect(store.load().canSave)
        try Data("second corrupt state".utf8).write(to: store.fileURL)
        #expect(store.load().canSave)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        #expect(files.contains("state.json.bad"))
        #expect(files.filter { $0.hasPrefix("state.json.bad-") }.count == 1)
        #expect(!files.contains { $0.hasPrefix(".state-") })
        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: true)))
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path(percentEncoded: false)))
        try store.save(first)
        #expect(store.load().state == first)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)) == ["spaces % café"])
    }
    @Test func roundTripAndDefaults() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(fileURL: directory.appending(path: "state.json", directoryHint: .notDirectory))
        #expect(store.load().state == AppState(charger: nil, closedInterval: .m1))
        let value = AppState(charger: appCharger, closedInterval: .m5)
        try store.save(value); #expect(store.load().state == value)
        var sized = value; sized.menuBarTextSize = .pt11
        try store.save(sized); #expect(store.load().state == sized)
        #expect(try FileManager.default.attributesOfItem(atPath: directory.path(percentEncoded: false))[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: store.fileURL.path(percentEncoded: false))[.posixPermissions] as? Int == 0o600)
        try Data("invalid".utf8).write(to: store.fileURL)
        let bad = store.load(); #expect(bad.problem != nil); #expect(bad.canSave); #expect(bad.state.charger == nil)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.appendingPathExtension("bad").path(percentEncoded: false)))
        try store.save(value); #expect(store.load().state == value)
    }
    @Test(arguments: [
        (#"{"charger":{"serial":"synthetic-charger","model":"A2345","alias":"Desk","name":"Prime"},"closedInterval":300,"credentials":{"provider":"onePassword","settings":{"item":"Synthetic Item","country":"ZZ"}}}"#, nil as MenuBarTextSize?),
        (#"{"charger":{"serial":"synthetic-charger","model":"A2345","alias":"Desk","name":"Prime"},"closedInterval":300,"credentials":{"provider":"onePassword","settings":{"item":"Synthetic Item","country":"ZZ"}},"menuBarTextSize":11}"#, .pt11)
    ]) func pinnedStateShapesLoadWithoutQuarantine(json: String, size: MenuBarTextSize?) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = StateStore(fileURL: directory.appending(path: "state.json", directoryHint: .notDirectory))
        try Data(json.utf8).write(to: store.fileURL)
        let loaded = store.load()
        #expect(loaded.problem == nil && loaded.canSave)
        #expect(loaded.state.charger == ChargerInfo(serial: "synthetic-charger", model: "A2345", alias: "Desk", name: "Prime"))
        #expect(loaded.state.credentials == CredentialSelection(provider: "onePassword", settings: ["item": "Synthetic Item", "country": "ZZ"]))
        #expect(loaded.state.closedInterval == .m5 && loaded.state.menuBarTextSize == size)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.appendingPathExtension("bad").path(percentEncoded: false)))
    }
    @Test func unknownEnumValuesFallBackWithoutLosingSelection() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = StateStore(fileURL: directory.appending(path: "state.json", directoryHint: .notDirectory))
        let json = #"{"charger":{"serial":"synthetic-charger","model":"A2345","alias":"Desk","name":"Prime"},"closedInterval":45,"credentials":{"provider":"onePassword","settings":{"item":"Synthetic Item","country":"ZZ"}},"menuBarTextSize":99}"#
        try Data(json.utf8).write(to: store.fileURL)
        let loaded = store.load()
        #expect(loaded.problem == nil && loaded.canSave)
        #expect(loaded.state.charger == ChargerInfo(serial: "synthetic-charger", model: "A2345", alias: "Desk", name: "Prime"))
        #expect(loaded.state.credentials == CredentialSelection(provider: "onePassword", settings: ["item": "Synthetic Item", "country": "ZZ"]))
        #expect(loaded.state.closedInterval == .default && loaded.state.menuBarTextSize == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.appendingPathExtension("bad").path(percentEncoded: false)))
    }
    @Test(arguments: [#"{"charger":{"serial":123},"closedInterval":60}"#, #"{"charger":null}"#])
    func invalidChargerOrMissingIntervalStillQuarantines(json: String) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = StateStore(fileURL: directory.appending(path: "state.json", directoryHint: .notDirectory))
        try Data(json.utf8).write(to: store.fileURL)
        let loaded = store.load()
        #expect(loaded.problem != nil && loaded.canSave)
        #expect(FileManager.default.fileExists(atPath: store.fileURL.appendingPathExtension("bad").path(percentEncoded: false)))
    }
}

extension StateStoreTests {
    @Test func replacementRejectsLinkedDirectoryWithoutTouchingTarget() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appending(path: "target", directoryHint: .isDirectory)
        let link = root.appending(path: "linked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let before = try FileManager.default.attributesOfItem(atPath: target.path(percentEncoded: false))[.posixPermissions] as? Int
        #expect(throws: (any Error).self) { try PrivateFile.replace(link.appending(path: "state.json"), with: Data("synthetic".utf8), temporaryPrefix: ".state-") }
        #expect(try FileManager.default.attributesOfItem(atPath: target.path(percentEncoded: false))[.posixPermissions] as? Int == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path(percentEncoded: false)).isEmpty)
    }
}

extension StateStoreTests {
    @Test func durableReplacementReportsSynchronizationOrderAndFailureBoundaries() throws {
        enum Injected: Error { case failure }
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "history.sqlite")
        var phases: [PrivateFile.DurablePhase] = []
        #expect(throws: Injected.failure) {
            try PrivateFile.replace(url, with: Data("synthetic".utf8), temporaryPrefix: ".history-init-", exclusive: true, durable: true) { phase in
                phases.append(phase)
                if phase == .fileSynced { throw Injected.failure }
            }
        }
        #expect(phases == [.fileSynced])
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        phases.removeAll()
        #expect(throws: Injected.failure) {
            try PrivateFile.replace(url, with: Data("synthetic".utf8), temporaryPrefix: ".history-init-", exclusive: true, durable: true) { phase in
                phases.append(phase)
                if phase == .renamed { throw Injected.failure }
            }
        }
        #expect(phases == [.fileSynced, .renamed])
        #expect(try Data(contentsOf: url) == Data("synthetic".utf8))
    }
}

extension StateStoreTests {
    @Test func durableReplacementFinishesAllSyncStepsInOrder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "prime-synthetic-" + UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        var phases: [PrivateFile.DurablePhase] = []
        try PrivateFile.replace(root.appending(path: "history.sqlite"), with: Data("synthetic".utf8), temporaryPrefix: ".history-init-", exclusive: true, durable: true) { phases.append($0) }
        #expect(phases == [.fileSynced, .renamed, .directorySynced, .parentSynced, .finalFileSynced])
    }
}
