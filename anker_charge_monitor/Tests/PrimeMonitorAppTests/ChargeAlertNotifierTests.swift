// Port: brew_version/Tests/BrewVersionAppTests/NativeActionsTests.swift, notification service cases, 7fdeef94.
// Adaptation: rolling episode identities, generation fences and charger snapshots replace package alerts.
import AppKit
import Foundation
import Testing
@testable import PrimeMonitor

@Suite @MainActor struct ChargeAlertNotifierTests {
    @Test func deliveryClassification() {
        let a = UUID(), b = UUID(), c = UUID()
        func digest(_ tokens: [UUID], _ title: String = "Synthetic") -> ChargeAlertDigest {
            .init(title: title, body: "Synthetic body", tokens: Set(tokens))
        }
        #expect(ChargeAlertNotifications.classify(digest([a]), after: nil, previousMode: nil) == .sound)
        #expect(ChargeAlertNotifications.classify(digest([a, b]), after: digest([a]), previousMode: .silent) == .silent)
        #expect(ChargeAlertNotifications.classify(digest([a, b]), after: digest([a]), previousMode: .sound) == .sound)
        #expect(ChargeAlertNotifications.classify(digest([b]), after: digest([a]), previousMode: .sound) == .sound)
        #expect(ChargeAlertNotifications.classify(digest([a]), after: digest([a, b]), previousMode: .sound) == .passive)
        #expect(ChargeAlertNotifications.classify(digest([a], "Changed synthetic"), after: digest([a]), previousMode: .sound) == .passive)
        #expect(ChargeAlertNotifications.classify(digest([a, c]), after: digest([a]), previousMode: .passive) == .silent)
        #expect(ChargeAlertNotifications.classify(digest([a]), after: digest([a]), previousMode: .sound) == nil)
    }
}

import PrimeMonitorCore
import UserNotifications

@MainActor final class SyntheticNotificationService: NotificationService {
    var status: UNAuthorizationStatus = .authorized
    var authorizationRequests = 0
    var authorizationReads = 0
    var listingReads = 0
    var deliveredReads = 0
    var listing = true
    var delivered: Set<String> = []
    var posts: [UNNotificationRequest] = []
    var events: [String] = []
    var holdPost = false
    var pendingPost: CheckedContinuation<Void, Never>?
    var failPost = false
    var holdDelivered = false
    var deliveredWait: CheckedContinuation<Void, Never>?
    var holdListing = false
    var listingWait: CheckedContinuation<Void, Never>?
    var holdAuthorization = false
    var authorizationWait: CheckedContinuation<Void, Never>?
    func authorizationStatus() async -> UNAuthorizationStatus {
        authorizationReads += 1
        if holdAuthorization { holdAuthorization = false; await withCheckedContinuation { authorizationWait = $0 } }
        return status
    }
    func requestAuthorization() async throws -> Bool { authorizationRequests += 1; return status == .authorized }
    func post(_ request: UNNotificationRequest) async throws {
        events.append("post-start"); posts.append(request)
        if holdPost { holdPost = false; await withCheckedContinuation { pendingPost = $0 } }
        if failPost { throw CocoaError(.fileWriteUnknown) }
        delivered.insert(request.identifier); events.append("post-end")
    }
    func deliveredIdentifiers() async -> Set<String> {
        deliveredReads += 1
        if holdDelivered { holdDelivered = false; await withCheckedContinuation { deliveredWait = $0 } }
        return delivered
    }
    func listsInNotificationCenter() async -> Bool {
        listingReads += 1
        if holdListing { holdListing = false; await withCheckedContinuation { listingWait = $0 } }
        return listing
    }
    func removeDelivered(_ identifiers: [String]) { events.append("remove"); delivered.subtract(identifiers) }
}

extension ChargeAlertNotifierTests {
    private func snapshot(_ rig: ControllerRig, low: Set<PortID>) async {
        let readings = PortID.allCases.map { port in
            PortReading(port: port, active: port == .c1 || port == .c2, voltageMilli: 0, currentMilli: 0,
                        powerCenti: low.contains(port) ? 10 : (port == .c1 || port == .c2 ? 100 : 0))
        }
        rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings)); await settle()
    }
    @Test func invalidatedPostClearsBeforeNewGenerationPosts() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30
        rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); service.holdPost = true
        await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        #expect(service.posts.count == 1 && service.pendingPost != nil)
        settings.notify = false; rig.controller.setChargeAlertSettings(settings)
        settings.notify = true; rig.controller.setChargeAlertSettings(settings)
        service.pendingPost?.resume(); service.pendingPost = nil; await settle()
        #expect(service.posts.count == 2)
        #expect(Array(service.events.suffix(6)) == ["post-start", "remove", "post-end", "remove", "post-start", "post-end"])
        #expect(service.posts.last?.content.sound == nil)
        coordinator.stop(); await rig.finish()
    }
    @Test func diagnosticRetryWorksWhenAutomaticNotificationsAreOff() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.notify = false; rig.controller.setChargeAlertSettings(settings)
        service.failPost = true; await notifier.sendTestNotification()
        #expect(!rig.controller.chargeAlertSettings.notify && notifier.lastError != nil && service.posts.count == 1)
        service.failPost = false; await notifier.retryDiagnostic()
        #expect(notifier.lastError == nil && service.posts.count == 2)
        #expect(service.posts.last?.content.title == "Anker Charge Monitor test notification")
        coordinator.stop(); await rig.finish()
    }
}

extension ChargeAlertNotifierTests {
    @Test func clearCheckReconcilesNewCompletionAgainstSurvivingEpisodes() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier, now: { rig.clock.date })
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        #expect(service.posts.count == 1)
        service.delivered.removeAll(); service.holdListing = true
        await rig.clock.advance(6); await snapshot(rig, low: [.c1, .c2])
        #expect(service.listingWait != nil)
        await rig.clock.advance(30); await snapshot(rig, low: [.c1, .c2])
        service.listingWait?.resume(); service.listingWait = nil; await settle()
        #expect(service.posts.count == 2)
        #expect(service.posts.last?.content.title == "C2 device is done charging")
        #expect(service.posts.last?.content.sound != nil)
        #expect(rig.controller.chargeAlertTracker.eligibleEpisodes.map(\.port) == [.c2])
        coordinator.stop(); await rig.finish()
    }
    @Test func lateAuthorizationFailureCannotRestoreErrorAfterOff() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); service.holdAuthorization = true
        await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        #expect(service.authorizationWait != nil)
        settings.notify = false; rig.controller.setChargeAlertSettings(settings)
        service.status = .denied; service.authorizationWait?.resume(); service.authorizationWait = nil; await settle()
        #expect(notifier.lastError == nil && service.posts.isEmpty)
        coordinator.stop(); await rig.finish()
    }
    @Test func dismissAcknowledgesOnlyRepresentedEpisode() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        let request = try #require(service.posts.first)
        let info = request.content.userInfo
        let generation = try #require((info["generation"] as? String).flatMap(UUID.init(uuidString:)))
        let publication = try #require((info["publication"] as? String).flatMap(UUID.init(uuidString:)))
        let tokens = Set((info["episodes"] as? [String] ?? []).compactMap(UUID.init(uuidString:)))
        await snapshot(rig, low: [.c1, .c2]); await rig.clock.advance(30); await snapshot(rig, low: [.c1, .c2])
        notifier.response?(.dismiss(rolling: true, generation: generation, publication: publication, episodes: tokens)); await settle()
        #expect(rig.controller.chargeAlertTracker.eligibleEpisodes.map(\.port) == [.c2])
        #expect(service.posts.last?.content.title == "C2 device is done charging")
        coordinator.stop(); await rig.finish()
    }
}

extension ChargeAlertNotifierTests {
    @Test func clearCheckRequiresGraceAuthorizationAndListing() async {
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let start = Date(timeIntervalSince1970: 100)
        #expect(!(await notifier.wasCleared(since: start, now: start.addingTimeInterval(5))))
        service.status = .denied
        #expect(!(await notifier.wasCleared(since: start, now: start.addingTimeInterval(6))))
        service.status = .authorized; service.listing = false
        #expect(!(await notifier.wasCleared(since: start, now: start.addingTimeInterval(6))))
        service.listing = true
        #expect(await notifier.wasCleared(since: start, now: start.addingTimeInterval(6)))
    }
    @Test func failedSoundRemovalBecomesPassiveAndRetryStaysPassive() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1, .c2]); service.failPost = true
        await rig.clock.advance(30); await snapshot(rig, low: [.c1, .c2])
        #expect(service.posts.count == 1 && service.posts.last?.content.sound != nil)
        settings.ports[.c1] = .off; rig.controller.setChargeAlertSettings(settings); await settle()
        #expect(service.posts.count == 2 && service.posts.last?.content.interruptionLevel == .passive)
        service.failPost = false; await coordinator.retry(); await settle()
        #expect(service.posts.count == 3 && service.posts.last?.content.interruptionLevel == .passive && service.posts.last?.content.sound == nil)
        coordinator.stop(); await rig.finish()
    }
}

extension ChargeAlertNotifierTests {
    @Test func invalidatedAuthorizationDoesNotPrompt() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); service.holdAuthorization = true
        await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        #expect(service.authorizationWait != nil)
        settings.notify = false; rig.controller.setChargeAlertSettings(settings)
        service.status = .notDetermined; service.authorizationWait?.resume(); service.authorizationWait = nil; await settle()
        #expect(service.authorizationRequests == 0 && notifier.lastError == nil)
        coordinator.stop(); await rig.finish()
    }
}

extension ChargeAlertNotifierTests {
    @Test func newerDiagnosticResultWinsOverSuspendedRetry() async {
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        service.failPost = true; await notifier.sendTestNotification()
        #expect(notifier.lastError != nil)
        service.failPost = false; service.holdPost = true
        let retry = Task { await notifier.retryDiagnostic() }; await settle()
        #expect(service.pendingPost != nil)
        await notifier.sendTestNotification()
        service.failPost = true; service.pendingPost?.resume(); service.pendingPost = nil; await retry.value
        #expect(notifier.lastError == nil)
    }
    @Test func changedBrandRewritesSameEpisodePassively() async throws {
        let rig = try ControllerRig(); await rig.start()
        let file = rig.directory.appending(path: "synthetic-catalog.json")
        try Data(#"{"schema":1,"brands":{"1":"Synthetic Alpha","2":"Synthetic Beta"},"vendors":{},"devices":{}}"#.utf8).write(to: file)
        let catalog = DeviceCatalogStore(fileURL: file, seedURL: nil, scheduler: rig.clock); catalog.load()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: catalog, notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        func send(_ low: Bool, brand: UInt16) async {
            let readings = PortID.allCases.map { port in PortReading(port: port, active: port == .c1, voltageMilli: 0, currentMilli: 0, powerCenti: port == .c1 ? (low ? 10 : 100) : 0) }
            let identity = PortIdentity.identified(vendorID: 0xfeed, productID: 0x0001, brandClass: brand, modelCode: nil)
            let details = ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: identity], rawFields: [:])
            rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details)); await settle()
        }
        await send(false, brand: 1); await send(true, brand: 1); await rig.clock.advance(30); await send(true, brand: 1)
        let token = rig.controller.chargeAlertTracker.eligibleEpisodes.first?.token
        #expect(service.posts.last?.content.title == "Synthetic Alpha is done charging")
        await send(true, brand: 2)
        #expect(rig.controller.chargeAlertTracker.eligibleEpisodes.first?.token == token)
        #expect(service.posts.last?.content.title == "Synthetic Beta is done charging")
        #expect(service.posts.last?.content.interruptionLevel == .passive && service.posts.last?.content.sound == nil)
        coordinator.stop(); await rig.finish()
    }
}

@MainActor private final class SyntheticPopover: PopoverPresenting {
    var openings = 0
    var onOpen: () -> Void = {}
    func showPopover() { openings += 1; onOpen() }
}
extension ChargeAlertNotifierTests {
    @Test func quitDuringStartupCleanupSkipsCoordinatorAndControllerStart() async throws {
        let rig = try ControllerRig(), service = SyntheticNotificationService()
        service.holdDelivered = true
        let notifier = ChargeAlertNotifier(service: service)
        var shown = false, replies = 0
        let delegate = AppDelegate(controller: rig.controller, notifier: notifier, acquireLease: { AppInstanceLease {} },
                                   statusFactory: { SyntheticPopover() }, show: { shown = true }, reply: { _ in replies += 1 })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)); await settle()
        #expect(service.deliveredWait != nil && rig.controller.chargeAlertsChanged == nil)
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        service.deliveredWait?.resume(); service.deliveredWait = nil
        await delegate.terminationTask?.value
        #expect(!shown && replies == 1 && rig.controller.chargeAlertsChanged == nil)
        let backendLog = await rig.backend.log
        #expect(!backendLog.contains("restore") && !backendLog.contains("connect"))
        await rig.finish()
    }
    @Test func launchCleansDeliveredBeforeStartingAndClickOpensPanel() async throws {
        let rig = try ControllerRig(), service = SyntheticNotificationService(), status = SyntheticPopover()
        service.delivered = ["synthetic-old"]
        let notifier = ChargeAlertNotifier(service: service)
        let delegate = AppDelegate(controller: rig.controller, notifier: notifier, acquireLease: { AppInstanceLease {} }, statusFactory: { status })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)); await delegate.startupTask?.value
        #expect(service.delivered.isEmpty && service.events.first == "remove")
        #expect(rig.controller.chargeAlertsChanged != nil)
        notifier.response?(.open); #expect(status.openings == 1)
        await rig.finish()
    }
}

extension ChargeAlertNotifierTests {
    @Test func failedAuthorizationSuppressesClearUntilRetry() async {
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        service.status = .denied
        #expect(!(await notifier.authorize()))
        service.status = .authorized
        let start = Date(timeIntervalSince1970: 100)
        #expect(!(await notifier.wasCleared(since: start, now: start.addingTimeInterval(10))))
        #expect(await notifier.authorize())
        #expect(await notifier.wasCleared(since: start, now: start.addingTimeInterval(10)))
    }
    @Test func diagnosticResponsesOpenOnlyOnClick() async {
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        var responses: [String] = []
        notifier.response = { response in
            switch response { case .open: responses.append("open"); case .dismiss(let rolling, _, _, _): responses.append(rolling ? "rolling" : "diagnostic") }
        }
        notifier.handleResponse(action: UNNotificationDismissActionIdentifier, identifier: "synthetic-diagnostic", generation: nil, publication: nil, episodes: [])
        notifier.handleResponse(action: UNNotificationDefaultActionIdentifier, identifier: "synthetic-diagnostic", generation: nil, publication: nil, episodes: [])
        #expect(responses == ["diagnostic", "open"])
    }
    @Test func additionsDuringAuthorizationUseLatestDigestAndPreserveSound() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); service.holdAuthorization = true
        await rig.clock.advance(30); await snapshot(rig, low: [.c1]); #expect(service.authorizationWait != nil)
        await snapshot(rig, low: [.c1, .c2]); await rig.clock.advance(30); await snapshot(rig, low: [.c1, .c2])
        service.authorizationWait?.resume(); service.authorizationWait = nil; await settle()
        #expect(service.posts.count == 1 && service.posts.last?.content.title == "2 devices done charging")
        #expect(service.posts.last?.content.body == "C2 device, C1 device" && service.posts.last?.content.sound != nil)
        coordinator.stop(); await rig.finish()
    }
}

extension ChargeAlertNotifierTests {
    @Test func enablingEmptyListDoesNotSilenceFutureCompletion() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; settings.notify = false; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); settings.notify = true; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        #expect(service.posts.count == 1 && service.posts.last?.content.sound != nil)
        coordinator.stop(); await rig.finish()
    }
    @Test func openingPanelDuringPostRemovesLateDelivery() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); service.holdPost = true
        await rig.clock.advance(30); await snapshot(rig, low: [.c1]); #expect(service.pendingPost != nil)
        rig.controller.panelOpened(); service.pendingPost?.resume(); service.pendingPost = nil; await settle()
        #expect(service.delivered.isEmpty && service.events.suffix(2) == ["post-end", "remove"])
        #expect(rig.controller.chargeAlertTracker.eligibleEpisodes.isEmpty)
        coordinator.stop(); await rig.finish()
    }
    @Test func staleDismissCannotAcknowledgeLaterEpisodeOnSamePort() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        let old = try #require(service.posts.first), info = old.content.userInfo
        let generation = try #require((info["generation"] as? String).flatMap(UUID.init(uuidString:)))
        let publication = try #require((info["publication"] as? String).flatMap(UUID.init(uuidString:)))
        let tokens = Set((info["episodes"] as? [String] ?? []).compactMap(UUID.init(uuidString:)))
        settings.ports[.c1] = .off; rig.controller.setChargeAlertSettings(settings)
        settings.ports[.c1] = nil; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        let newToken = try #require(rig.controller.chargeAlertTracker.eligibleEpisodes.first?.token)
        #expect(!tokens.contains(newToken) && service.posts.last?.content.sound != nil)
        notifier.response?(.dismiss(rolling: true, generation: generation, publication: publication, episodes: tokens)); await settle()
        #expect(rig.controller.chargeAlertTracker.eligibleEpisodes.first?.token == newToken)
        coordinator.stop(); await rig.finish()
    }
}

extension ChargeAlertNotifierTests {
    @Test func quitInvalidatesNotificationsBeforeHeldPortShutdown() async throws {
        let rig = try ControllerRig(), service = SyntheticNotificationService(), status = SyntheticPopover()
        let notifier = ChargeAlertNotifier(service: service)
        let delegate = AppDelegate(controller: rig.controller, notifier: notifier, acquireLease: { AppInstanceLease {} }, statusFactory: { status }, reply: { _ in })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)); await delegate.startupTask?.value
        await rig.events.send(.network(true)); await settle()
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        #expect(service.delivered.contains(ChargeAlertNotifier.identifier))
        await rig.backend.blockSwitches(); #expect(rig.controller.restartPort(.c2)); await settle()
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        #expect(!service.delivered.contains(ChargeAlertNotifier.identifier) && rig.controller.chargeAlertsChanged == nil)
        await settle(); #expect(!rig.events.stopped)
        await rig.clock.advance(MonitorController.portEndingWriteBudget)
        await delegate.terminationTask?.value; #expect(rig.events.stopped)
        await rig.finish()
    }
}

extension ChargeAlertNotifierTests {
    @Test func enableCoalescesExistingAndNewEpisodesSilently() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; settings.notify = false; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        service.holdAuthorization = true; settings.notify = true; rig.controller.setChargeAlertSettings(settings); await settle()
        #expect(service.authorizationWait != nil)
        await snapshot(rig, low: [.c1, .c2]); await rig.clock.advance(30); await snapshot(rig, low: [.c1, .c2])
        service.authorizationWait?.resume(); service.authorizationWait = nil; await settle()
        #expect(service.posts.count == 1 && service.posts.last?.content.title == "2 devices done charging")
        #expect(service.posts.last?.content.sound == nil && service.posts.last?.content.interruptionLevel != .passive)
        coordinator.stop(); await rig.finish()
    }
    @Test func additionDuringSuccessfulPostReconcilesSilently() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); service.holdPost = true
        await rig.clock.advance(30); await snapshot(rig, low: [.c1]); #expect(service.pendingPost != nil)
        await snapshot(rig, low: [.c1, .c2]); await rig.clock.advance(30); await snapshot(rig, low: [.c1, .c2])
        service.pendingPost?.resume(); service.pendingPost = nil; await settle()
        #expect(service.posts.count == 2 && service.posts.first?.content.sound != nil)
        #expect(service.posts.last?.content.title == "2 devices done charging" && service.posts.last?.content.sound == nil)
        coordinator.stop(); await rig.finish()
    }
}

extension ChargeAlertNotifierTests {
    @Test func stableSnapshotDuringAuthorizationDoesNotReauthorize() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); service.holdAuthorization = true
        await rig.clock.advance(30); await snapshot(rig, low: [.c1]); #expect(service.authorizationWait != nil)
        await snapshot(rig, low: [.c1]); service.authorizationWait?.resume(); service.authorizationWait = nil; await settle()
        #expect(service.posts.count == 1 && service.authorizationReads == 1)
        coordinator.stop(); await rig.finish()
    }
    @Test func invalidatedClearStopsBeforeNextNativeRead() async {
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        service.holdAuthorization = true
        let task = Task { await notifier.wasCleared(since: Date(timeIntervalSince1970: 1), now: Date(timeIntervalSince1970: 20)) }
        await settle(); #expect(service.authorizationWait != nil)
        notifier.clearRolling(); service.authorizationWait?.resume(); service.authorizationWait = nil
        #expect(!(await task.value)); #expect(service.listingReads == 0 && service.deliveredReads == 0)
    }
}

extension ChargeAlertNotifierTests {
    @Test func clickDuringStartupCleanupOpensAfterPresenterIsReady() async throws {
        let rig = try ControllerRig(), service = SyntheticNotificationService(), status = SyntheticPopover()
        service.holdDelivered = true
        let notifier = ChargeAlertNotifier(service: service)
        let delegate = AppDelegate(controller: rig.controller, notifier: notifier, acquireLease: { AppInstanceLease {} }, statusFactory: { status })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)); await settle()
        #expect(service.deliveredWait != nil)
        notifier.handleResponse(action: UNNotificationDefaultActionIdentifier, identifier: "synthetic-diagnostic", generation: nil, publication: nil, episodes: [])
        service.deliveredWait?.resume(); service.deliveredWait = nil; await delegate.startupTask?.value
        #expect(status.openings == 1)
        await rig.finish()
    }
}

extension ChargeAlertNotifierTests {
    @Test func resetWhilePostIsHeldRemovesLateDelivery() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); service.holdPost = true
        await rig.clock.advance(30); await snapshot(rig, low: [.c1]); #expect(service.pendingPost != nil)
        await rig.controller.stop(); service.pendingPost?.resume(); service.pendingPost = nil; await settle()
        #expect(service.delivered.isEmpty && service.events.suffix(2) == ["post-end", "remove"])
        coordinator.stop(); await rig.finish()
    }
    @Test func resetDuringClearPreventsDownstreamListing() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier, now: { rig.clock.date })
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        service.holdListing = true; service.delivered.removeAll(); await rig.clock.advance(6); await snapshot(rig, low: [.c1])
        #expect(service.listingWait != nil); let reads = service.deliveredReads
        await rig.controller.stop(); service.listingWait?.resume(); service.listingWait = nil; await settle()
        #expect(service.deliveredReads == reads && service.posts.count == 1)
        coordinator.stop(); await rig.finish()
    }
    @Test func oldDismissAfterOffOnCannotAcknowledgeSameEpisode() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        let info = try #require(service.posts.first?.content.userInfo)
        let generation = try #require((info["generation"] as? String).flatMap(UUID.init(uuidString:)))
        let publication = try #require((info["publication"] as? String).flatMap(UUID.init(uuidString:)))
        let tokens = Set((info["episodes"] as? [String] ?? []).compactMap(UUID.init(uuidString:)))
        settings.notify = false; rig.controller.setChargeAlertSettings(settings); settings.notify = true; rig.controller.setChargeAlertSettings(settings); await settle()
        notifier.response?(.dismiss(rolling: true, generation: generation, publication: publication, episodes: tokens)); await settle()
        #expect(Set(rig.controller.chargeAlertTracker.eligibleEpisodes.map(\.token)) == tokens)
        coordinator.stop(); await rig.finish()
    }
    @Test func failedReplacementDoesNotClearOldDeliveryAndDismissScopesTokens() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier, now: { rig.clock.date })
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        let info = try #require(service.posts.first?.content.userInfo)
        let generation = try #require((info["generation"] as? String).flatMap(UUID.init(uuidString:)))
        let publication = try #require((info["publication"] as? String).flatMap(UUID.init(uuidString:)))
        let tokens = Set((info["episodes"] as? [String] ?? []).compactMap(UUID.init(uuidString:)))
        service.failPost = true; await snapshot(rig, low: [.c1, .c2]); await rig.clock.advance(30); await snapshot(rig, low: [.c1, .c2])
        #expect(notifier.hasRollingFailure); service.delivered.removeAll(); await rig.clock.advance(6); await snapshot(rig, low: [.c1, .c2])
        #expect(rig.controller.chargeAlertTracker.eligibleEpisodes.count == 2)
        notifier.response?(.dismiss(rolling: true, generation: generation, publication: publication, episodes: tokens)); await settle()
        #expect(rig.controller.chargeAlertTracker.eligibleEpisodes.map(\.port) == [.c2])
        service.failPost = false; await coordinator.retry(); await settle()
        #expect(service.posts.last?.content.title == "C2 device is done charging")
        coordinator.stop(); await rig.finish()
    }
    @Test func rollingAndDiagnosticFailuresRecoverIndependently() async throws {
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); service.failPost = true
        await rig.clock.advance(30); await snapshot(rig, low: [.c1]); await notifier.sendTestNotification()
        #expect(notifier.hasRollingFailure && notifier.lastError != nil)
        service.failPost = false; await coordinator.retry(); await settle()
        #expect(!notifier.hasRollingFailure && notifier.lastError == nil && service.posts.count == 4)
        coordinator.stop(); await rig.finish()
    }
}

extension ChargeAlertNotifierTests {
    @Test func nativeRequestContentCoversNamedFallbackAndTiedOrder() async throws {
        for mixed in [false, true] {
            let rig = try ControllerRig(); await rig.start()
            let file = rig.directory.appending(path: "synthetic-labels.json")
            try Data(#"{"schema":1,"brands":{"1":"Synthetic Alpha"},"vendors":{},"devices":{}}"#.utf8).write(to: file)
            let catalog = DeviceCatalogStore(fileURL: file, seedURL: nil, scheduler: rig.clock); catalog.load()
            let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
            let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: catalog, notifier: notifier)
            var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
            func send(low: Bool) async {
                let readings = PortID.allCases.map { port in PortReading(port: port, active: port == .c1 || (mixed && port == .c2), voltageMilli: 0, currentMilli: 0, powerCenti: port == .c1 || (mixed && port == .c2) ? (low ? 10 : 100) : 0) }
                let identity = PortIdentity.identified(vendorID: 0xfeed, productID: 0x0001, brandClass: 1, modelCode: nil)
                let details = ChargerDetails(faultBits: nil, identitySupport: nil, identities: [.c1: identity], rawFields: [:])
                rig.backend.output.snapshot(.init(receivedAt: rig.clock.date, readings: readings, details: details)); await settle()
            }
            await send(low: false); await send(low: true); await rig.clock.advance(30); await send(low: true)
            let content = try #require(service.posts.last?.content)
            #expect(content.title == (mixed ? "2 devices done charging" : "Synthetic Alpha is done charging"))
            #expect(content.body == (mixed ? "Synthetic Alpha (C1), C2 device" : "On C1"))
            coordinator.stop(); await rig.finish()
        }
        let rig = try ControllerRig(); await rig.start()
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let coordinator = ChargeAlertNotifications(controller: rig.controller, catalog: DeviceCatalogStore(), notifier: notifier)
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        #expect(service.posts.last?.content.title == "C1 device is done charging" && service.posts.last?.content.body == "")
        coordinator.stop(); await rig.finish()
    }
    @Test func adapterClickThroughDelegateAcknowledgesPanelAndDiagnosticDismissDoesNot() async throws {
        let rig = try ControllerRig(), service = SyntheticNotificationService(), status = SyntheticPopover()
        status.onOpen = { rig.controller.panelOpened() }
        let notifier = ChargeAlertNotifier(service: service)
        let delegate = AppDelegate(controller: rig.controller, notifier: notifier, acquireLease: { AppInstanceLease {} }, statusFactory: { status })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)); await delegate.startupTask?.value
        await rig.events.send(.network(true)); await settle()
        var settings = rig.controller.chargeAlertSettings; settings.holdSeconds = 30; rig.controller.setChargeAlertSettings(settings)
        await snapshot(rig, low: []); await snapshot(rig, low: [.c1]); await rig.clock.advance(30); await snapshot(rig, low: [.c1])
        #expect(rig.controller.chargeAlertTracker.eligibleEpisodes.count == 1)
        notifier.handleResponse(action: UNNotificationDismissActionIdentifier, identifier: "synthetic-diagnostic", generation: nil, publication: nil, episodes: [])
        #expect(rig.controller.chargeAlertTracker.eligibleEpisodes.count == 1 && status.openings == 0)
        notifier.handleResponse(action: UNNotificationDefaultActionIdentifier, identifier: "synthetic-diagnostic", generation: nil, publication: nil, episodes: [])
        #expect(rig.controller.chargeAlertTracker.eligibleEpisodes.isEmpty && status.openings == 1)
        await rig.finish()
    }
}
