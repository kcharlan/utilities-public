import AppKit
import CoreText
import SwiftUI
import Observation
import ServiceManagement
import Testing
import UserNotifications
@testable import BrewVersionCore
@testable import BrewVersion

@MainActor final class NotificationServiceStub: NotificationService {
    var status: UNAuthorizationStatus = .notDetermined
    var allowed = false
    var fail = false
    var authorizationFailure: String?
    var postingFailure: String?
    var failingTitles: Set<String> = []
    var delivered: [String] = []
    var requests: [UNNotificationRequest] = []
    var successfulRequests: [UNNotificationRequest] = []
    var authorizationRequests = 0
    var postingGate: (@MainActor () async -> Void)?
    var deliveredIDs: Set<String> = []
    var removed: [String] = []
    var listsInCenter = true
    var authorizationGate: (@MainActor () async -> Void)?
    var authorizationStatusCalls = 0
    var authorizationGateCall = 1
    func authorizationStatus() async -> UNAuthorizationStatus {
        authorizationStatusCalls += 1
        if authorizationStatusCalls == authorizationGateCall { await authorizationGate?() }
        return status
    }
    func deliveredIdentifiers() async -> Set<String> { deliveredIDs }
    func listsInNotificationCenter() async -> Bool { listsInCenter }
    func removeDelivered(_ identifiers: [String]) { removed.append(contentsOf: identifiers); deliveredIDs.subtract(identifiers) }
    func requestAuthorization() async throws -> Bool {
        authorizationRequests += 1
        if let authorizationFailure { throw SyntheticAuthorizationFailure(message: authorizationFailure) }
        if fail { throw CocoaError(.fileReadUnknown) }
        status = allowed ? .authorized : .denied
        return allowed
    }
    func post(_ request: UNNotificationRequest) async throws {
        requests.append(request)
        await postingGate?()
        if failingTitles.contains(request.content.title) { throw SyntheticAuthorizationFailure(message: "Synthetic newer package failure") }
        if let postingFailure { throw SyntheticAuthorizationFailure(message: postingFailure) }
        if fail { throw CocoaError(.fileWriteUnknown) }
        delivered.append(request.content.title)
        successfulRequests.append(request)
        deliveredIDs.insert(request.identifier)
    }
}
@MainActor private final class NotificationGate {
    var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async { entered = true; await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}
@MainActor private func waitUntil(_ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !predicate(), ContinuousClock.now < deadline { await Task.yield() }
    try #require(predicate())
}
extension UserNotifier {
    func post(_ notice: Notice) async {
        await syncAlert(AlertDigest(names: [notice.name], title: notice.title, body: notice.body), delivery: .withSound)
    }
}
func digest(_ text: String) -> AlertDigest {
    AlertDigest(names: [PackageName("synthetic-digest")!], title: text, body: text)
}
private struct SyntheticAuthorizationFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
private actor RollingNativeTransport: HTTPTransport {
    private var calls: [URL: Int] = [:]
    func get(_ url: URL, ifNoneMatch: String?) async throws -> HTTPResponse {
        calls[url, default: 0] += 1
        let version = url.lastPathComponent == "synthetic-a.json" || calls[url, default: 0] > 1 ? "2" : "1"
        return HTTPResponse(status: 200, body: Data("{\"versions\":{\"stable\":\"\(version)\"}}".utf8))
    }
}
private struct AllAdvanceTransport: HTTPTransport {
    func get(_ url: URL, ifNoneMatch: String?) async throws -> HTTPResponse {
        HTTPResponse(status: 200, body: Data(#"{"versions":{"stable":"2"}}"#.utf8))
    }
}
@MainActor final class LoginServiceStub: LoginService {
    var status: SMAppService.Status = .notRegistered
    var fail = false
    var settingsOpened = false
    func register() throws { if fail { throw CocoaError(.fileWriteUnknown) }; status = .requiresApproval }
    func unregister() throws { status = .notRegistered }
    func openSettings() { settingsOpened = true }
}
@MainActor private final class PopoverPresenterStub: PopoverPresenting {
    var opens = 0
    func showPopover() { opens += 1 }
}
private struct ReopenCatalogTransport: HTTPTransport {
    func get(_ url: URL, ifNoneMatch: String?) async throws -> HTTPResponse {
        let json = url.path.contains("/cask")
            ? #"[{"token":"synthetic-fallback","version":"2-synthetic","auto_updates":true,"artifacts":[{"app":["Synthetic Missing.app"]}]}]"#
            : #"[{"name":"synthetic-catalog","versions":{"stable":"2-synthetic"}}]"#
        return HTTPResponse(status: 200, body: Data(json.utf8))
    }
}

@MainActor struct NativeActionsTests {
    @Test func upgradeNotificationRetryDoesNotRepeatTestNotification() async {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service)
        service.failingTitles = ["Brew Version upgrade"]
        await notifier.sendTestNotification()
        await notifier.postUpgradeResult("Synthetic result", sound: true)
        service.failingTitles = []
        await notifier.retry()
        #expect(service.requests.filter { $0.content.title == "Brew Version test notification" }.count == 1)
        #expect(service.requests.filter { $0.content.title == "Brew Version upgrade" }.count == 2)
        #expect(service.successfulRequests.last?.content.sound != nil)
    }
    @Test func upgradeNotificationClickHasDistinctOrigin() {
        let notifier = UserNotifier(service: NotificationServiceStub())
        var upgradeOpens = 0, ordinaryOpens = 0, acknowledged = 0
        notifier.showUpgradePopover = { upgradeOpens += 1 }
        notifier.showPopover = { ordinaryOpens += 1 }
        notifier.acknowledgeAlert = { acknowledged += 1 }
        notifier.handleResponse(actionIdentifier: UNNotificationDefaultActionIdentifier, requestIdentifier: UserNotifier.upgradeIdentifier)
        #expect(upgradeOpens == 1 && ordinaryOpens == 0 && acknowledged == 0)
    }
    @Test func invalidatedUpgradePostIsRemovedBeforeNextResult() async throws {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service), gate = NotificationGate()
        service.postingGate = { await gate.wait() }
        let old = Task { await notifier.postUpgradeResult("Synthetic old result", sound: false) }
        try await waitUntil { gate.entered }
        notifier.invalidateUpgradeResult()
        service.postingGate = nil
        let next = Task { await notifier.postUpgradeResult("Synthetic new result", sound: false) }
        gate.release(); await old.value; await next.value
        #expect(service.removed.contains(UserNotifier.upgradeIdentifier))
        #expect(service.successfulRequests.last?.content.body == "Synthetic new result")
        #expect(service.deliveredIDs.contains(UserNotifier.upgradeIdentifier))
    }
    @Test func upgradeNotificationUsesIndependentRequestAndSound() async {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service)
        await notifier.postUpgradeResult("Synthetic upgrade result", sound: true)
        let request = service.requests.last
        #expect(request?.identifier == "brew-version.upgrade")
        #expect(request?.content.title == "Brew Version upgrade")
        #expect(request?.content.body == "Synthetic upgrade result")
        #expect(request?.content.sound != nil)
        #expect(request?.content.categoryIdentifier == "")
    }
    @Test func committedShrinkAndAcknowledgementDuringAuthorization() async throws {
        for acknowledge in [false, true] {
            let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: home) }
            let a = PackageName("synthetic-a")!, b = PackageName("synthetic-b")!
            let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
            var state = AppState.initial
            state.watched = [a, b].map { let listing = Listing(name: $0, kind: .formula, version: "1"); return WatchEntry(name: $0, kind: .formula, lastListing: listing, lastSeenRelease: ReleaseID(listing)) }
            try store.save(state)
            let service = NotificationServiceStub(); service.status = .authorized
            let notifier = UserNotifier(service: service)
            let controller = WatchController(transport: AllAdvanceTransport(), installed: nil, store: store, notifier: notifier)
            await controller.alertQueueDrained()
            // Both updates arrive in this check.
            let gate = NotificationGate()
            service.authorizationGateCall = service.authorizationStatusCalls + 1
            service.authorizationGate = { await gate.wait() }
            let check = Task { await controller.checkNow() }
            try await waitUntil { gate.entered }
            if acknowledge { controller.acknowledgeAlerts() } else { controller.skip(a) }
            gate.release(); await check.value; await controller.alertQueueDrained()
            if acknowledge {
                #expect(service.successfulRequests.isEmpty && service.deliveredIDs.isEmpty)
            } else {
                #expect(service.successfulRequests.last?.content.title == "synthetic-b 2 is on Homebrew")
                #expect(service.successfulRequests.last?.content.sound != nil)
            }
        }
    }
    @Test func retryAndNewCheckSerializeSuccessfulPackagePosts() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let a = PackageName("synthetic-a")!, b = PackageName("synthetic-b")!
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var state = AppState.initial
        state.watched = [a, b].map { let listing = Listing(name: $0, kind: .formula, version: "1"); return WatchEntry(name: $0, kind: .formula, lastListing: listing, lastSeenRelease: ReleaseID(listing)) }
        try store.save(state)
        let service = NotificationServiceStub(); service.status = .authorized; service.postingFailure = "Synthetic failure"
        let notifier = UserNotifier(service: service)
        let controller = WatchController(transport: RollingNativeTransport(), installed: nil, store: store, notifier: notifier)
        await controller.checkNow(); service.postingFailure = nil
        let gate = NotificationGate(); service.postingGate = { service.postingGate = nil; await gate.wait() }
        let retry = Task { await notifier.retry() }
        try await waitUntil { gate.entered }
        let check = Task { await controller.checkNow() }
        try await waitUntil { controller.state.watched.first(where: { $0.name == b })?.alertPendingSince != nil }
        gate.release(); await retry.value; await check.value
        #expect(service.successfulRequests.last?.content.body == "synthetic-b 2, synthetic-a 2")
        #expect(service.successfulRequests.filter { $0.content.sound != nil }.count == 1)
        #expect(notifier.lastError == nil)
    }
    @Test func checkDuringRetryAuthorizationPostsLatestListOnce() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let a = PackageName("synthetic-a")!, b = PackageName("synthetic-b")!
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var state = AppState.initial
        state.watched = [a, b].map { let listing = Listing(name: $0, kind: .formula, version: "1"); return WatchEntry(name: $0, kind: .formula, lastListing: listing, lastSeenRelease: ReleaseID(listing)) }
        try store.save(state)
        let service = NotificationServiceStub(); service.status = .authorized; service.postingFailure = "Synthetic failure"
        let notifier = UserNotifier(service: service)
        let controller = WatchController(transport: RollingNativeTransport(), installed: nil, store: store, notifier: notifier)
        await controller.checkNow(); service.postingFailure = nil
        let gate = NotificationGate()
        service.authorizationGateCall = service.authorizationStatusCalls + 2
        service.authorizationGate = { await gate.wait() }
        let retry = Task { await notifier.retry() }; try await waitUntil { gate.entered }
        let check = Task { await controller.checkNow() }
        try await waitUntil { controller.state.watched.first(where: { $0.name == b })?.alertPendingSince != nil }
        gate.release(); await retry.value; await check.value
        #expect(service.successfulRequests.count == 1)
        #expect(service.successfulRequests.last?.content.body == "synthetic-b 2, synthetic-a 2")
        #expect(service.successfulRequests.last?.content.sound != nil)
        #expect(notifier.lastError == nil)
    }
    @Test func acknowledgementDuringInFlightPostDoesNotResurrectAlert() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let a = PackageName("synthetic-a")!, listing = Listing(name: a, kind: .formula, version: "1")
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var state = AppState.initial; state.watched = [WatchEntry(name: a, kind: .formula, lastListing: listing, lastSeenRelease: ReleaseID(listing))]
        try store.save(state)
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service)
        let controller = WatchController(transport: AllAdvanceTransport(), installed: nil, store: store, notifier: notifier)
        await controller.alertQueueDrained()
        let gate = NotificationGate(); service.postingGate = { service.postingGate = nil; await gate.wait() }
        let check = Task { await controller.checkNow() }; try await waitUntil { gate.entered }
        controller.acknowledgeAlerts(); gate.release(); await check.value; await controller.alertQueueDrained()
        #expect(service.deliveredIDs.isEmpty)
        #expect(controller.state.watched.allSatisfy { $0.alertPendingSince == nil })
    }
    @Test func newEpisodeKeepsSoundAfterEarlierInFlightPost() async throws {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service)
        let gate = NotificationGate(); service.postingGate = { service.postingGate = nil; await gate.wait() }
        let first = Task { await notifier.syncAlert(digest("synthetic-a"), delivery: .withSound) }
        try await waitUntil { gate.entered }
        await notifier.syncAlert(nil, delivery: .keepCurrent)
        let second = Task { await notifier.syncAlert(digest("synthetic-b"), delivery: .withSound) }
        await Task.yield(); gate.release(); await first.value; await second.value
        #expect(service.successfulRequests.map(\.content.body) == ["synthetic-a", "synthetic-b"])
        #expect(service.successfulRequests.filter { $0.content.sound != nil }.count == 2)
        #expect(service.deliveredIDs == [UserNotifier.alertIdentifier])
    }
    @Test func dismissAcknowledgesWithoutOpeningPopover() {
        let notifier = UserNotifier(service: NotificationServiceStub()); var acknowledged = 0, opened = 0
        notifier.acknowledgeAlert = { acknowledged += 1 }; notifier.showPopover = { opened += 1 }
        notifier.handleResponse(actionIdentifier: UNNotificationDismissActionIdentifier, requestIdentifier: UserNotifier.alertIdentifier)
        #expect(acknowledged == 1 && opened == 0)
    }
    @Test func recentPostIsNotTreatedAsCleared() async {
        let service = NotificationServiceStub(); service.status = .authorized
        var time = Date(timeIntervalSince1970: 0); let notifier = UserNotifier(service: service, now: { time })
        await notifier.syncAlert(digest("synthetic-a"), delivery: .withSound); service.deliveredIDs = []
        time.addTimeInterval(UserNotifier.deliveryGrace - 0.1); #expect(!(await notifier.alertWasCleared()))
        time.addTimeInterval(0.2); #expect(await notifier.alertWasCleared())
    }
    @Test func legacyCleanupKeepsTheRollingAlert() async {
        let service = NotificationServiceStub(); service.deliveredIDs = ["synthetic-legacy-id", UserNotifier.alertIdentifier]
        let notifier = UserNotifier(service: service); await notifier.removeLegacyAlerts()
        #expect(service.removed == ["synthetic-legacy-id"])
    }
    @Test func clickAndTestNotificationResponses() {
        let notifier = UserNotifier(service: NotificationServiceStub()); var acknowledged = 0, opened = 0
        notifier.acknowledgeAlert = { acknowledged += 1 }; notifier.showPopover = { opened += 1 }
        notifier.handleResponse(actionIdentifier: UNNotificationDefaultActionIdentifier, requestIdentifier: UserNotifier.alertIdentifier)
        notifier.handleResponse(actionIdentifier: UNNotificationDefaultActionIdentifier, requestIdentifier: UUID().uuidString)
        #expect(acknowledged == 1 && opened == 2)
    }
    @Test func deliveredListAndAuthorizationProtectMembership() async {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service)
        service.deliveredIDs = [UserNotifier.alertIdentifier]; #expect(!(await notifier.alertWasCleared()))
        service.deliveredIDs = []; #expect(await notifier.alertWasCleared())
        service.status = .denied; #expect(!(await notifier.alertWasCleared()))
        service.status = .authorized; service.listsInCenter = false; #expect(!(await notifier.alertWasCleared()))
        service.listsInCenter = true; service.postingFailure = "synthetic failure"
        await notifier.syncAlert(digest("synthetic-a"), delivery: .withSound)
        #expect(!(await notifier.alertWasCleared()))
    }
    @Test func clearDuringRetryDoesNotRepost() async {
        let service = NotificationServiceStub(); service.status = .authorized; service.postingFailure = "synthetic failure"
        let notifier = UserNotifier(service: service); await notifier.syncAlert(digest("synthetic-a"), delivery: .withSound)
        service.postingFailure = nil; service.authorizationGateCall = service.authorizationStatusCalls + 2
        service.authorizationGate = { await notifier.syncAlert(nil, delivery: .keepCurrent) }
        await notifier.retry(); #expect(service.requests.count == 1)
    }
    @Test func retryStartsGracePeriod() async {
        let service = NotificationServiceStub(); service.status = .authorized; service.postingFailure = "synthetic failure"
        var time = Date(timeIntervalSince1970: 0); let notifier = UserNotifier(service: service, now: { time })
        await notifier.syncAlert(digest("synthetic-a"), delivery: .withSound)
        time.addTimeInterval(20); service.postingFailure = nil; await notifier.retry(); service.deliveredIDs = []
        #expect(!(await notifier.alertWasCleared()))
        time.addTimeInterval(6); #expect(await notifier.alertWasCleared())
    }
    @Test func failedPostRetriesCurrentList() async {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service); service.postingFailure = "Synthetic posting failure"
        await notifier.syncAlert(digest("synthetic-a"), delivery: .withSound)
        await notifier.syncAlert(digest("synthetic-a, synthetic-b"), delivery: .keepCurrent)
        #expect(service.requests.count == 1)
        service.postingFailure = nil; await notifier.retry()
        #expect(service.requests.count == 2 && service.requests.last?.content.body == "synthetic-a, synthetic-b")
        #expect(service.requests.last?.content.sound != nil)
    }
    @Test func failedFirstAlertKeepsItsSound() async {
        for failSecond in [false, true] {
            let service = NotificationServiceStub(); service.status = .authorized
            let notifier = UserNotifier(service: service); service.postingFailure = "Synthetic posting failure"
            await notifier.syncAlert(digest("first"), delivery: .withSound)
            if !failSecond { service.postingFailure = nil }
            await notifier.syncAlert(digest("second"), delivery: .silent)
            if failSecond { service.postingFailure = nil; await notifier.retry() }
            #expect(service.requests.last?.content.body == "second")
            #expect(service.requests.last?.content.sound != nil)
            #expect(notifier.lastError == nil)
        }
    }
    @Test func shrinkDuringRetryPostsCurrentList() async throws {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service); service.postingFailure = "Synthetic posting failure"
        await notifier.syncAlert(digest("synthetic-a 2, synthetic-b 2"), delivery: .withSound)
        service.postingFailure = nil
        service.authorizationGateCall = service.authorizationStatusCalls + 2
        service.authorizationGate = { await notifier.syncAlert(digest("synthetic-b 2"), delivery: .keepCurrent) }
        await notifier.retry()
        #expect(service.requests.count == 2)
        let request = try #require(service.requests.last)
        #expect(request.content.body == "synthetic-b 2" && request.content.sound != nil)
    }
    @Test func shrinkDuringInitialAuthorizationKeepsSound() async throws {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service)
        service.authorizationGate = { await notifier.syncAlert(digest("synthetic-b 2"), delivery: .keepCurrent) }
        await notifier.syncAlert(digest("synthetic-a 2, synthetic-b 2"), delivery: .withSound)
        let request = try #require(service.requests.first)
        #expect(request.content.body == "synthetic-b 2")
        #expect(request.content.sound != nil)
    }
    @Test func laterSuccessSupersedesAnEarlierFailure() async {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service); service.postingFailure = "Synthetic posting failure"
        await notifier.syncAlert(digest("first"), delivery: .withSound)
        service.postingFailure = nil; await notifier.syncAlert(digest("second"), delivery: .silent)
        #expect(notifier.lastError == nil)
        await notifier.retry(); #expect(service.requests.count == 2)
    }
    @Test func testNotificationStaysSeparateFromTheRollingAlert() async throws {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service); service.postingFailure = "Synthetic posting failure"
        await notifier.syncAlert(digest("synthetic-package"), delivery: .withSound)
        service.postingFailure = nil; await notifier.sendTestNotification()
        let request = try #require(service.requests.last)
        #expect(request.identifier != UserNotifier.alertIdentifier && UUID(uuidString: request.identifier) != nil)
        #expect(request.content.categoryIdentifier.isEmpty && notifier.lastError != nil)
        await notifier.retry(); #expect(service.requests.last?.content.body == "synthetic-package")
    }
    @Test func failedPostLeavesPackagesListed() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let a = PackageName("synthetic-a")!, b = PackageName("synthetic-b")!
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var state = AppState.initial
        state.watched = [a, b].map { WatchEntry(name: $0, kind: .formula, lastListing: Listing(name: $0, kind: .formula, version: "1"), lastSeenRelease: ReleaseID(Listing(name: $0, kind: .formula, version: "1"))) }
        try store.save(state)
        let service = NotificationServiceStub(); service.status = .authorized; service.postingFailure = "Synthetic posting failure"
        let notifier = UserNotifier(service: service)
        let transport = RollingNativeTransport()
        let controller = WatchController(transport: transport, installed: nil, store: store, notifier: notifier)
        await controller.checkNow(); service.postingFailure = nil; await controller.checkNow()
        #expect(service.requests.count == 2)
        #expect(service.requests.last?.content.body == "synthetic-b 2, synthetic-a 2")
        #expect(service.requests.last?.content.sound != nil)
    }
    @Test func alertsReuseOneIdentifierAndCategory() async {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service)
        await notifier.syncAlert(digest("first"), delivery: .withSound)
        await notifier.syncAlert(digest("second"), delivery: .silent)
        #expect(Set(service.requests.map(\.identifier)) == [UserNotifier.alertIdentifier])
        #expect(Set(service.requests.map(\.content.categoryIdentifier)) == [UserNotifier.alertIdentifier])
        #expect(service.requests[0].content.sound != nil && service.requests[1].content.sound == nil)
    }
    @Test func tapRowTitleAndCommand() {
        let name = PackageName("synthetic-owner/synthetic-tap/synthetic-tool")!
        let row = PackageRow(name: name, kind: .formula)
        #expect(row.title == "synthetic-tool")
        #expect(row.tapLabel == "synthetic-owner/synthetic-tap")
        #expect(row.accessibilityName == name.rawValue)
        for kind in [PackageKind.formula, .cask] {
            let listing = Listing(name: name, kind: kind, version: "4.5.6")
            let flag = kind == .cask ? "--cask " : ""
            #expect(packageCommand(listing, installed: nil) == "brew install " + flag + name.rawValue)
            #expect(packageCommand(listing, installed: .init(version: "1.0", source: .cellar)) == "brew upgrade " + flag + name.rawValue)
        }
        #expect(PackageRow(name: PackageName("synthetic-tool")!, kind: .formula).tapLabel == nil)
    }
    @Test func tapStatusCopy() {
        #expect(tapStatusMessages(failures: 0, uncheckable: 0).isEmpty)
        #expect(tapStatusMessages(failures: 1, uncheckable: 1) == ["Couldn't check 1 tap package.", "1 tap package can't be checked."])
        #expect(tapStatusMessages(failures: 3, uncheckable: 2) == ["Couldn't check 3 tap packages.", "2 tap packages can't be checked."])
    }
    @Test func successfulTestKeepsAuthorizationBlockedPackageRetryVisible() async {
        let service = NotificationServiceStub(); service.status = .denied
        let notifier = UserNotifier(service: service)
        let package = Notice(name: PackageName("synthetic-authorization")!, title: "Synthetic authorization-blocked update", body: "Synthetic authorization retry body.")
        await notifier.post(package)
        service.status = .authorized
        await notifier.sendTestNotification()
        #expect(notifier.lastError != nil)
        await notifier.retry()
        #expect(service.requests.filter { $0.content.title == package.title && $0.content.body == package.body }.count == 1)
        #expect(notifier.lastError == nil)
    }
    @Test func testNotificationPreservesFailedPackageRecoveryForEveryOutcome() async {
        for outcome in ["success", "denied", "posting-failure"] {
            let service = NotificationServiceStub(); service.status = .authorized
            let notifier = UserNotifier(service: service)
            let package = Notice(name: PackageName("synthetic-package")!, title: "Synthetic package update", body: "Synthetic package changed from 1-synthetic to 2-synthetic.")
            service.postingFailure = "Synthetic package posting failed"
            await notifier.post(package)
            service.postingFailure = outcome == "posting-failure" ? "Synthetic test posting failed" : nil
            service.status = outcome == "denied" ? .denied : .authorized
            await notifier.sendTestNotification()
            #expect(notifier.lastError?.contains("Synthetic package posting failed") == true)
            service.postingFailure = nil; service.status = .authorized
            await notifier.retry()
            let packageRequests = service.requests.filter { $0.content.title == package.title }
            #expect(packageRequests.count == 2)
            #expect(packageRequests.last?.content.body == package.body)
            #expect(notifier.lastError == nil)
        }
    }
    @Test func completedTestNotificationCannotEraseOverlappingPackageFailure() async {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service)
        let package = Notice(name: PackageName("synthetic-overlap")!, title: "Synthetic overlapping package update", body: "Synthetic package retry body.")
        service.postingGate = {
            service.postingGate = nil
            service.postingFailure = "Synthetic overlapping package failure"
            await notifier.post(package)
            service.postingFailure = nil
        }
        await notifier.sendTestNotification()
        #expect(notifier.lastError?.contains("Synthetic overlapping package failure") == true)
        await notifier.retry()
        #expect(service.requests.filter { $0.content.title == package.title && $0.content.body == package.body }.count == 2)
        #expect(notifier.lastError == nil)
    }
    @Test func successfulPackageNotificationPreservesFailedTestRecovery() async {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service)
        service.postingFailure = "Synthetic test failure"
        await notifier.sendTestNotification()
        service.postingFailure = nil
        await notifier.post(Notice(name: PackageName("synthetic-other")!, title: "Synthetic other update", body: "Synthetic other body."))
        #expect(notifier.lastError?.contains("Synthetic test failure") == true)
        await notifier.retry()
        #expect(service.requests.filter { $0.content.title == "Brew Version test notification" }.count == 2)
        #expect(notifier.lastError == nil)
    }
    @Test func olderPackageCompletionCannotEraseNewerPackageFailure() async {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service)
        let newer = Notice(name: PackageName("synthetic-newer")!, title: "Synthetic newer update", body: "Synthetic newer retry body.")
        service.failingTitles = [newer.title]
        var newerPost: Task<Void, Never>?
        service.postingGate = {
            service.postingGate = nil
            newerPost = Task { await notifier.post(newer) }
            await Task.yield()
        }
        await notifier.post(Notice(name: PackageName("synthetic-older")!, title: "Synthetic older update", body: "Synthetic older body."))
        await newerPost?.value
        #expect(notifier.lastError?.contains("Synthetic newer package failure") == true)
        service.failingTitles = []
        await notifier.retry()
        #expect(service.requests.filter { $0.content.title == newer.title && $0.content.body == newer.body }.count == 2)
        #expect(notifier.lastError == nil)
    }
    @Test func testNotificationUsesAuthorizationAndKeepsFailedRequestRetryable() async throws {
        let service = NotificationServiceStub()
        let notifier = UserNotifier(service: service)
        await notifier.sendTestNotification()
        #expect(service.authorizationRequests == 1)
        #expect(service.requests.isEmpty)
        #expect(notifier.lastError?.contains("Notifications are off") == true)
        service.status = .authorized
        service.postingFailure = "Synthetic test posting failed"
        await notifier.retry()
        let failed = try #require(service.requests.first)
        #expect(failed.content.title == "Brew Version test notification")
        #expect(failed.content.body == "This is a test notification from Brew Version. Click to open the popover.")
        #expect(failed.trigger == nil)
        #expect(notifier.lastError?.contains("Synthetic test posting failed") == true)
        service.postingFailure = nil
        await notifier.retry()
        #expect(service.requests.count == 2)
        #expect(service.requests.last?.content.title == failed.content.title)
        #expect(service.requests.last?.content.body == failed.content.body)
        #expect(notifier.lastError == nil)
        #expect(!notifier.isSendingTestNotification)
    }
    @Test func testNotificationIgnoresDuplicateSendWhilePosting() async {
        let service = NotificationServiceStub(); service.status = .authorized
        let notifier = UserNotifier(service: service)
        service.postingGate = { await notifier.sendTestNotification() }
        await notifier.sendTestNotification()
        #expect(service.requests.count == 1)
        #expect(!notifier.isSendingTestNotification)
    }
    @Test func retainedStatusContentKeepsBoundedPreferredSizeAcrossAttachment() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-retained-host-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        for count in [0, 3, 12] {
            let fixture = home.appendingPathComponent("case-\(count)")
            let controller = try await makeOtherUpdatesController(fixture: fixture, count: count)
            if count == 3 { #expect(controller.others.count == 1) }
            let notifier = UserNotifier(service: NotificationServiceStub())
            let settings = SettingsWindowController(controller: controller, notifier: notifier, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { _ in })
            let focus = PopoverFocus()
            let host = StatusContent(controller: controller, notifier: notifier, settings: settings, focus: focus, accessory: nil).makeHostingController()
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 340, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.contentViewController = nil }
            for cycle in 0..<4 {
                focus.generation = UUID()
                window.appearance = NSAppearance(named: cycle.isMultiple(of: 2) ? .aqua : .darkAqua)
                host.viewWillAppear()
                window.contentViewController = host
                for _ in 0..<8 {
                    host.view.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(25))
                }
                #expect(host.preferredContentSize.width == 340)
                #expect(host.preferredContentSize.height > 100 && host.preferredContentSize.height <= 560)
                if count == 0 { #expect(host.preferredContentSize.height < 300) }
                if count == 3 { #expect(host.preferredContentSize.height < 500) }
                #expect((nativeScrollViews(host.view).first?.frame.height ?? 0) > 60)
                host.viewDidAppear()
                host.viewWillDisappear()
                window.contentViewController = nil
                host.viewDidDisappear()
                controller.popoverClosed()
                for _ in 0..<8 { try await Task.sleep(for: .milliseconds(25)) }
            }
        }
    }
    @Test func notificationFailuresKeepOneSentenceBoundary() async {
        for (description, sentence) in [("Synthetic failure", "Synthetic failure."), ("Synthetic failure.", "Synthetic failure."), ("Synthetic failure!", "Synthetic failure!"), ("Synthetic failure?", "Synthetic failure?"), ("Synthetic failure.\n", "Synthetic failure.")] {
            let service = NotificationServiceStub()
            service.authorizationFailure = description
            let notifier = UserNotifier(service: service)
            await notifier.requestAuthorization()
            #expect(notifier.lastError == "Notification authorization failed: \(sentence) Retry notifications.")
            service.authorizationFailure = nil; service.status = .authorized
            service.postingFailure = description
            await notifier.post(Notice(name: PackageName("synthetic-punctuation")!, title: "Synthetic notice", body: "Synthetic retry"))
            #expect(notifier.lastError == "Couldn't post notification: \(sentence) Retry notifications.")
        }
    }
    @Test func longNotificationWarningWrapsWithinMaintainedPopover() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-warning-layout-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let service = NotificationServiceStub()
        service.authorizationFailure = "Synthetic authorization was refused. Open System Settings, choose Notifications, select Brew Version, enable notifications, then retry."
        let notifier = UserNotifier(service: service)
        await notifier.requestAuthorization()
        let warning = try #require(notifier.lastError)
        #expect(warning.contains("enable notifications"))
        let notice = NSHostingView(rootView: VStack(alignment: .leading, spacing: 10) { NotificationIssueView(notifier: notifier) }.frame(width: 316))
        notice.frame.size = notice.fittingSize
        notice.layoutSubtreeIfNeeded()
        #expect(notice.fittingSize.height > 70)
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var state = AppState.initial; state.showOtherUpdates = false
        state.watched = (0..<12).map { WatchEntry(name: PackageName("synthetic-warning-\($0)")!, kind: .formula) }
        try store.save(state)
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: store, notifier: QuietNotifier())
        let settings = SettingsWindowController(controller: controller, notifier: notifier, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { _ in })
        let host = StatusContent(controller: controller, notifier: notifier, settings: settings, focus: PopoverFocus(), accessory: nil).makeHostingController()
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 340, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentViewController = host
        defer { window.contentViewController = nil }
        host.view.frame.size = host.view.fittingSize
        host.view.layoutSubtreeIfNeeded()
        #expect(host.view.fittingSize.width == 340)
        #expect(host.view.fittingSize.height <= 560)
        let scroll = try #require(nativeScrollViews(host.view).first)
        #expect(scroll.frame.height > 80)
        let viewport = scroll.convert(scroll.bounds, to: host.view)
        let footerSpace = host.view.isFlipped ? host.view.bounds.maxY - viewport.maxY : viewport.minY - host.view.bounds.minY
        #expect(footerSpace >= 30)
    }
    @Test func sharedWatchSelectionRenewsNativeFocusWithoutStealingSearchEditing() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-accessible-rows-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var state = AppState.initial; state.showOtherUpdates = false
        state.watched = ["synthetic-first", "synthetic-second"].map { name in
            var entry = WatchEntry(name: PackageName(name)!, kind: .formula)
            entry.lastListing = Listing(name: entry.name, kind: .formula, version: "2-synthetic")
            entry.installed = InstalledVersion(version: "1-synthetic", source: .cellar)
            return entry
        }
        try store.save(state)
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: store, notifier: QuietNotifier())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 450, height: 700), styleMask: [.borderless], backing: .buffered, defer: true)
        defer { window.makeFirstResponder(nil) }
        let selection = WatchRowSelection()
        let undo = WatchUndoAction()
        let search = NSTextView(frame: .zero); search.string = "synthetic"
        window.contentView?.addSubview(search)
        for entry in state.watched {
            let row = WatchRowKeyboardView()
            row.remove = { _ = undo.remove(entry.name, controller: controller) }
            window.contentView?.addSubview(row)
            // Mouse and default accessibility actions both call this selection.
            selection.select(entry.name)
            row.updateFocusRequest(selection.focusRequest)
            #expect(selection.name == entry.name)
            #expect(window.firstResponder === row)
            #expect(window.firstResponder?.tryToPerform(#selector(NSResponder.deleteBackward(_:)), with: nil) == true)
            #expect(!store.load().state.watched.contains { $0.name == entry.name })
            undo.restore(controller: controller)
            #expect(store.load().state.watched == state.watched)
            #expect(window.makeFirstResponder(search))
            search.setSelectedRange(NSRange(location: search.string.count, length: 0))
            row.updateFocusRequest(selection.focusRequest)
            #expect(window.firstResponder === search)
            #expect(window.firstResponder?.tryToPerform(#selector(NSResponder.deleteBackward(_:)), with: nil) == true)
            #expect(search.string == (entry.name.rawValue == "synthetic-first" ? "syntheti" : "synthet"))
            #expect(store.load().state.watched == state.watched)
            selection.select(entry.name)
            row.updateFocusRequest(selection.focusRequest)
            #expect(window.firstResponder === row)
            let rebuiltRow = WatchRowKeyboardView()
            rebuiltRow.focusRequest = selection.focusRequest
            window.contentView?.addSubview(rebuiltRow)
            #expect(window.makeFirstResponder(search))
            rebuiltRow.updateFocusRequest(selection.focusRequest)
            #expect(window.firstResponder === search)
            selection.clear()
            #expect(selection.name == nil)
        }
    }
    /// Hosts a popover whose watch list must scroll, in an offscreen window.
    private func scrollingPopover(_ name: String) throws -> (window: NSWindow, host: NSHostingView<PopoverView>, scroll: NSScrollView, cleanup: () -> Void) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-\(name)-" + UUID().uuidString)
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var state = AppState.initial; state.showOtherUpdates = false
        state.watched = (0..<16).map { index in
            let listing = Listing(name: PackageName("synthetic-scroll-\(index)")!, kind: .formula, version: "2.0")
            return WatchEntry(name: listing.name, kind: .formula, lastListing: listing)
        }
        try store.save(state)
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: store, notifier: QuietNotifier())
        let host = NSHostingView(rootView: PopoverView(controller: controller, notifier: UserNotifier(service: NotificationServiceStub()),
                                                       openSettings: {}, focusGeneration: UUID()))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 340, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let scroll = try #require(nativeScrollViews(host).first)
        return (window, host, scroll, { window.contentView = nil; try? FileManager.default.removeItem(at: home) })
    }
    @Test func listScrollBarTravelsInPopoverMargin() throws {
        let popover = try scrollingPopover("scroll-gutter"); defer { popover.cleanup() }
        let frame = popover.scroll.convert(popover.scroll.bounds, to: popover.host)
        // The scroll view starts with the content and reaches the popover's edge,
        // so its scroll bar sits in the side margin rather than over the rows.
        #expect(abs(frame.minX - 12) < 0.5)
        #expect(abs(frame.maxX - 340) < 0.5)
        #expect(ContentSizedScroll<EmptyView>.scrollerGutter == 12)
    }
    @Test func watchingHeaderStaysPinnedWhileRowsScroll() throws {
        let popover = try scrollingPopover("pinned-header"); defer { popover.cleanup() }
        let scroll = popover.scroll
        // The header strip at the top of the list must look the same before and
        // after scrolling: a pinned header stays, unpinned content would move.
        func headerStrip() -> Data? {
            let strip = NSRect(x: 0, y: scroll.contentView.isFlipped ? 0 : scroll.bounds.height - 18, width: scroll.bounds.width - 16, height: 18)
            guard let rep = scroll.bitmapImageRepForCachingDisplay(in: strip) else { return nil }
            scroll.cacheDisplay(in: strip, to: rep)
            return rep.representation(using: .png, properties: [:])
        }
        func rowStrip() -> Data? {
            let strip = NSRect(x: 0, y: scroll.contentView.isFlipped ? 60 : scroll.bounds.height - 78, width: scroll.bounds.width - 16, height: 18)
            guard let rep = scroll.bitmapImageRepForCachingDisplay(in: strip) else { return nil }
            scroll.cacheDisplay(in: strip, to: rep)
            return rep.representation(using: .png, properties: [:])
        }
        let headerBefore = headerStrip(), rowsBefore = rowStrip()
        let documentHeight = scroll.documentView?.frame.height ?? 0
        #expect(documentHeight > scroll.contentView.bounds.height + 100)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.isFlipped ? 100 : max(0, documentHeight - scroll.contentView.bounds.height - 100)))
        scroll.reflectScrolledClipView(scroll.contentView)
        popover.host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        popover.host.layoutSubtreeIfNeeded()
        #expect(headerBefore != nil && headerStrip() == headerBefore)
        // Guard against a vacuous pass: the rows below the header really moved.
        #expect(rowStrip() != rowsBefore)
    }
    @Test func fullPopoverKeepsWatchingViewportAfterFreshHostingWithOtherHidden() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-popover-layout-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var state = AppState.initial
        state.interval = CheckInterval(minutes: 47)!
        state.showOtherUpdates = false
        state.watched = ["synthetic-formula", "synthetic-cask"].map { WatchEntry(name: PackageName($0)!, kind: .formula) }
        try store.save(state)
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: store, notifier: QuietNotifier())
        let notifier = UserNotifier(service: NotificationServiceStub())
        for _ in 0..<2 {
            let view = NSHostingView(rootView: PopoverView(controller: controller, notifier: notifier, openSettings: {}, focusGeneration: UUID()))
            view.frame.size = view.fittingSize
            view.layoutSubtreeIfNeeded()
            let scrolls = nativeScrollViews(view)
            #expect(scrolls.count == 1)
            #expect((scrolls.first?.frame.height ?? 0) > 60)
            #expect((scrolls.first?.frame.height ?? 800) < 390)
            #expect(view.fittingSize.width == 340)
            #expect(view.fittingSize.height < 560)
        }
    }
    @Test func maintainedStatusHostKeepsViewportAcrossAppearanceAndRehosting() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-status-layout-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var state = AppState.initial; state.showOtherUpdates = false
        state.watched = (0..<12).map { index in
            let listing = Listing(name: PackageName("synthetic-host-\(index)")!, kind: .cask, version: "2.0")
            return WatchEntry(name: listing.name, kind: .cask, lastListing: listing,
                              installed: InstalledVersion(version: "1.0", source: .caskroomFallback))
        }
        try store.save(state)
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: store, notifier: QuietNotifier())
        let notifier = UserNotifier(service: NotificationServiceStub())
        for _ in 0..<2 {
            let settings = SettingsWindowController(controller: controller, notifier: notifier, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { _ in })
            let host = StatusContent(controller: controller, notifier: notifier, settings: settings, focus: PopoverFocus(), accessory: nil).makeHostingController()
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 340, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = host
            for appearance in [NSAppearance.Name.darkAqua, .aqua, .darkAqua] {
                // The status panel carries the appearance for its hosted content.
                window.appearance = NSAppearance(named: appearance)
                host.view.frame.size = host.view.fittingSize
                window.setContentSize(host.view.fittingSize)
                host.view.layoutSubtreeIfNeeded()
                #expect(host.view.fittingSize.width == 340)
                #expect(host.view.fittingSize.height <= 560)
                #expect(host.preferredContentSize.width == 340)
                #expect(host.preferredContentSize.height > 100)
                #expect(host.view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == appearance)
                #expect((nativeScrollViews(host.view).first?.frame.height ?? 0) > 100)
            }
            window.contentViewController = nil
        }
    }
    @Test func watchRowNativeDeleteRoutesBothKeysAndPreservesSearchEditing() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-delete-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        let entry = WatchEntry(name: PackageName("synthetic-delete")!, kind: .formula)
        var state = AppState.initial; state.watched = [entry]
        try store.save(state)
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: store, notifier: QuietNotifier())
        let undo = WatchUndoAction()
        let row = WatchRowKeyboardView()
        row.remove = { _ = undo.remove(entry.name, controller: controller) }
        for code: UInt16 in [51, 117] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: code))
            row.keyDown(with: event)
            #expect(controller.state.watched.isEmpty && store.load().state.watched.isEmpty)
            undo.restore(controller: controller)
            #expect(store.load().state.watched == [entry])
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView?.addSubview(row)
        let search = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        search.string = "synthetic"
        window.contentView?.addSubview(search)
        #expect(window.makeFirstResponder(row))
        #expect(window.firstResponder?.tryToPerform(#selector(NSResponder.deleteBackward(_:)), with: nil) == true)
        #expect(controller.state.watched.isEmpty)
        undo.restore(controller: controller)
        #expect(window.makeFirstResponder(search))
        search.setSelectedRange(NSRange(location: 9, length: 0))
        #expect(window.firstResponder?.tryToPerform(#selector(NSResponder.deleteBackward(_:)), with: nil) == true)
        #expect(search.string == "syntheti")
        #expect(store.load().state.watched == [entry])
        window.makeFirstResponder(nil)
    }
    @Test func normalAppReopenShowsPopoverWithOrWithoutSettingsVisible() {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-reopen-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let notifier = UserNotifier(service: NotificationServiceStub())
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: home.appendingPathComponent("state.json")), notifier: notifier)
        let presenter = PopoverPresenterStub()
        let delegate = AppDelegate(controller: controller, notifier: notifier, status: presenter)
        #expect(presenter.opens == 0)
        #expect(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false))
        #expect(delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: true))
        #expect(presenter.opens == 2)
    }
    @Test func appKitLifecycleRetainsStandardQuitAndEditingCommands() {
        let menu = ApplicationMenu.make()
        let commands = menu.items.flatMap { $0.submenu?.items ?? [] }
        #expect(commands.first(where: { $0.keyEquivalent == "q" })?.action == #selector(NSApplication.terminate(_:)))
        #expect(commands.first(where: { $0.keyEquivalent == "v" })?.action == #selector(NSText.paste(_:)))
        #expect(commands.first(where: { $0.keyEquivalent == "a" })?.action == #selector(NSText.selectAll(_:)))
        let close = commands.first { $0.keyEquivalent == "w" }
        #expect(close?.action == #selector(NSWindow.performClose(_:)))
        #expect(close != nil && close?.target == nil)
        let undo = commands.first { $0.keyEquivalent == "z" && $0.keyEquivalentModifierMask == [.command] }
        let redo = commands.first { $0.keyEquivalent == "z" && $0.keyEquivalentModifierMask == [.command, .shift] }
        #expect(undo?.action == Selector(("undo:")))
        #expect(redo?.action == Selector(("redo:")))
        #expect(undo != nil && undo?.target == nil)
        #expect(redo != nil && redo?.target == nil)
    }
    @Test func commandOffersInstallOnlyForAbsentPackages() {
        for kind in [PackageKind.formula, .cask] {
            let listing = Listing(name: PackageName("synthetic-command")!, kind: kind, version: "2.0")
            let flag = kind == .cask ? "--cask " : ""
            #expect(packageCommand(listing, installed: nil) == "brew install \(flag)synthetic-command")
            #expect(packageCommand(listing, installed: InstalledVersion(version: "1.0", source: .caskroomFallback)) == "brew upgrade \(flag)synthetic-command")
        }
    }
    @Test func statusObservationReportsOtherUpdates() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-other-status-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let controller = try await makeOtherUpdatesController(fixture: home)
        #expect(controller.others.count == 1)
        var values: [String] = []
        let observation = StatusObservation(controller: controller) { values.append($0.accessibility) }
        controller.setBadgeOtherUpdates(true)
        try await waitUntil { values.last?.contains("1 other update") == true }
        #expect(values.last == "Brew Version, no watched updates, 1 other update")
        controller.setBadgeOtherUpdates(false)
        try await waitUntil { values.last == "Brew Version, no watched updates" }
        withExtendedLifetime(observation) {}
    }
    @Test func statusObservationPublishesAmberChanges() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-status-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = WatchStore(fileURL: home.appendingPathComponent("state.json"))
        var state = AppState.initial
        let listing = Listing(name: PackageName("synthetic-status")!, kind: .formula, version: "2-synthetic")
        var entry = WatchEntry(name: listing.name, kind: listing.kind)
        entry.lastListing = listing
        entry.installed = InstalledVersion(version: "1-synthetic", source: .cellar)
        state.watched = [entry]
        try store.save(state)
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: store, notifier: QuietNotifier())
        var values: [String] = []
        let observation = StatusObservation(controller: controller) { values.append($0.accessibility) }
        #expect(values == ["Brew Version, 1 watched update available"])
        controller.skip(entry.name)
        for _ in 0..<100 where values.count < 2 { await Task.yield() }
        #expect(values.last == "Brew Version, no watched updates")
        withExtendedLifetime(observation) {}
    }
    @Test func notificationDenialErrorAndPostingRetryAreObservable() async {
        let service = NotificationServiceStub()
        let notifier = UserNotifier(service: service)
        let observed = ChangeFlag()
        withObservationTracking { _ = notifier.lastError } onChange: { Task { @MainActor in observed.changed = true } }
        await notifier.requestAuthorization()
        await Task.yield()
        #expect(notifier.lastError?.contains("System Settings") == true)
        #expect(observed.changed)
        service.status = .authorized
        await notifier.requestAuthorization()
        #expect(notifier.lastError == nil)
        service.fail = true
        await notifier.post(Notice(name: PackageName("synthetic-notice")!, title: "synthetic notice", body: "synthetic body"))
        #expect(notifier.lastError != nil)
        service.fail = false
        await notifier.retry()
        #expect(notifier.lastError == nil)
        #expect(service.delivered == ["synthetic notice"])
        service.status = .notDetermined; service.fail = true
        await notifier.requestAuthorization()
        #expect(notifier.lastError?.contains("authorization") == true)
    }
    @Test func settingsReuseRefreshAndLoginApprovalAction() {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-settings-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: home.appendingPathComponent("state.json")), notifier: QuietNotifier())
        let service = LoginServiceStub()
        let login = LoginItem(service: service)
        var windows: [NSWindow] = []
        var activations = 0
        let settings = SettingsWindowController(controller: controller, notifier: UserNotifier(service: NotificationServiceStub()), login: login,
            activate: { activations += 1 }, present: { windows.append($0) })
        settings.setAppearance(NSAppearance(named: .darkAqua))
        settings.show(); settings.show()
        #expect(windows[0].contentLayoutRect.height >= 400)
        #expect(windows[0].contentLayoutRect.width == 460)
        #expect(windows[0].contentMinSize.height >= 400)
        windows[0].contentView?.layoutSubtreeIfNeeded()
        let formScrolls = windows[0].contentView.map(nativeScrollViews) ?? []
        #expect(!formScrolls.isEmpty)
        #expect((formScrolls.first?.frame.height ?? 0) > 300)
        #expect(windows[0].effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        settings.setAppearance(NSAppearance(named: .aqua))
        #expect(windows[0].effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
        #expect(windows.count == 2)
        #expect(windows[0] === windows[1])
        #expect(!windows[0].isReleasedWhenClosed)
        #expect(activations == 2)
        login.setEnabled(true)
        #expect(login.requiresApproval)
        login.openSettings()
        #expect(service.settingsOpened)
        service.status = .enabled
        settings.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(login.description == "Enabled")
        service.fail = true; login.setEnabled(true)
        #expect(login.error != nil)
        login.setEnabled(false)
        #expect(!login.enabled && login.error == nil)
    }
    @Test func catalogAgeShowsDateOnlyWhenNotToday() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let earlier = now.addingTimeInterval(-3600), yesterday = now.addingTimeInterval(-86400)
        #expect(catalogTimestamp(earlier, now: now, calendar: calendar) == earlier.formatted(date: .omitted, time: .shortened))
        #expect(catalogTimestamp(yesterday, now: now, calendar: calendar) == yesterday.formatted(date: .abbreviated, time: .shortened))
    }
    @Test func settingsWindowOpensOnActiveSpace() {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-settings-space-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: home.appendingPathComponent("state.json")), notifier: QuietNotifier())
        var windows: [NSWindow] = []
        let settings = SettingsWindowController(controller: controller, notifier: UserNotifier(service: NotificationServiceStub()),
            login: LoginItem(service: LoginServiceStub()), activate: {}, present: { windows.append($0) })
        settings.show()
        // The reused window must follow the user's current Space instead of
        // switching the user back to the Space where it was first shown.
        #expect(windows.first?.collectionBehavior.contains(.moveToActiveSpace) == true)
        #expect(windows.first?.collectionBehavior.contains(.canJoinAllSpaces) == false)
        // Every Settings row, including the Other updates interval, fits without scrolling.
        #expect((windows.first?.contentLayoutRect.height ?? 0) >= 581)
    }
    @Test func homepageActionRejectsUnsafeSchemes() {
        var opened: [URL] = []
        let action = HomepageAction(open: { opened.append($0) })
        for value in ["file:///synthetic", "javascript:synthetic", "mailto:synthetic@example.invalid", "ftp://example.invalid", "/synthetic"] {
            #expect(!action.open(URL(string: value)!))
        }
        #expect(action.open(URL(string: "https://example.invalid/synthetic")!))
        #expect(action.open(URL(string: "http://example.invalid/synthetic")!))
        #expect(opened.count == 2)
    }
    @Test func customIntervalRetainsInvalidAndFailedSaveInput() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-interval-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("state.json")
        let live = WatchStore(fileURL: file)
        try live.save(.initial)
        var io = WatchStoreIO.live
        io.replace = { _, _ in throw CocoaError(.fileWriteUnknown) }
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: file, io: io), notifier: QuietNotifier())
        let input = CustomIntervalInput(minutes: "9")
        #expect(!input.save(controller: controller))
        #expect(input.invalid && input.minutes == "9")
        input.minutes = "47"
        #expect(!input.save(controller: controller))
        #expect(input.minutes == "47" && controller.state.interval == .standard)
        #expect(controller.persistenceIssue == .saveFailure)
        let recovered = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: live, notifier: QuietNotifier())
        #expect(input.save(controller: recovered))
        #expect(recovered.state.interval.minutes == 47)
        #expect(live.load().state.interval.minutes == 47)
    }
    @Test func idleStatusIconIsTemplateMug() throws {
        let idle = try #require(StatusIcon.image(for: StatusPresentation(amberCount: 0)))
        #expect(idle.isTemplate)
        #expect(idle.accessibilityDescription == "Brew Version, no watched updates")
    }
    @Test func watchedStatusIconDrawsAmberChipBesideMug() throws {
        let idle = try #require(StatusIcon.image(for: StatusPresentation(amberCount: 0)))
        let presentation = StatusPresentation(amberCount: 2)
        let image = try #require(StatusIcon.image(for: presentation))
        #expect(!image.isTemplate && image.size.height == idle.size.height && image.size.width > idle.size.width)
        #expect(image.accessibilityDescription == presentation.accessibility)
        for (appearance, light) in [(NSAppearance.Name.darkAqua, true), (.aqua, false), (.vibrantDark, true), (.vibrantLight, false)] {
            let pixels = try statusIconPixels(image, appearance: appearance)
            let amber = pixels.filter(\.isAmber)
            let outline = pixels.filter { !$0.isAmber && $0.x < idle.size.width }
            #expect(!amber.isEmpty && amber.allSatisfy { $0.x > idle.size.width })
            #expect(!outline.isEmpty)
            let brightness = outline.map(\.brightness).reduce(0, +) / Double(max(outline.count, 1))
            #expect(light ? brightness > 0.8 : brightness < 0.3)
            #expect(pixels.contains { $0.x > idle.size.width + 5 && $0.x < image.size.width - 2 && $0.y > 3 && $0.y < 13 && !$0.isAmber && $0.brightness < 0.3 })
        }
    }
    @Test func otherStatusIconDrawsGreyCountBesideMug() throws {
        let idle = try #require(StatusIcon.image(for: StatusPresentation(amberCount: 0)))
        let presentation = StatusPresentation(amberCount: 0, otherCount: 2)
        let image = try #require(StatusIcon.image(for: presentation))
        #expect(!image.isTemplate && image.size.height == idle.size.height && image.size.width > idle.size.width)
        #expect(image.accessibilityDescription == presentation.accessibility)
        for (appearance, light) in [(NSAppearance.Name.darkAqua, true), (.aqua, false), (.vibrantDark, true), (.vibrantLight, false)] {
            let pixels = try statusIconPixels(image, appearance: appearance, minimumAlpha: 0.3)
            #expect(pixels.filter(\.isAmber).isEmpty)
            let count = pixels.filter { $0.x > idle.size.width }
            #expect(!count.isEmpty)
            let brightness = count.map(\.brightness).reduce(0, +) / Double(max(count.count, 1))
            #expect(light ? brightness > 0.5 : brightness < 0.5)
        }
    }
    @Test func watchedChipAndOtherCountShowTogether() throws {
        let idle = try #require(StatusIcon.image(for: StatusPresentation(amberCount: 0)))
        let presentation = StatusPresentation(amberCount: 1, otherCount: 5)
        let image = try #require(StatusIcon.image(for: presentation))
        let watched = try #require(StatusIcon.image(for: StatusPresentation(amberCount: 1)))
        let other = try #require(StatusIcon.image(for: StatusPresentation(amberCount: 0, otherCount: 5)))
        #expect(!image.isTemplate && image.size.height == idle.size.height)
        #expect(image.accessibilityDescription == presentation.accessibility)
        #expect(image.size.width > watched.size.width && image.size.width > other.size.width)
        for appearance in [NSAppearance.Name.darkAqua, .aqua, .vibrantDark, .vibrantLight] {
            let pixels = try statusIconPixels(image, appearance: appearance, minimumAlpha: 0.3)
            let amber = pixels.filter(\.isAmber)
            let right = try #require(amber.map(\.x).max())
            #expect(pixels.contains { !$0.isAmber && $0.x > right && $0.x > watched.size.width })
        }
    }
    @Test func statusCountLabelFollowsCap() {
        for (count, expected) in statusCountCases { #expect(StatusPresentation.countLabel(count) == expected) }
    }
    @Test func statusIconPaintsExpectedCountLabels() throws {
        let idle = try #require(StatusIcon.image(for: StatusPresentation(amberCount: 0)))
        for (count, expected) in statusCountCases where count > 0 {
            for watched in [false, true] {
                let presentation = StatusPresentation(amberCount: watched ? count : 0, otherCount: watched ? 0 : count)
                let image = try #require(StatusIcon.image(for: presentation))
                #expect(!image.isTemplate && image.size.height == idle.size.height)
                #expect(image.accessibilityDescription == presentation.accessibility)
                let reference = referenceCountImage(expected, watched: watched, mugWidth: idle.size.width, height: image.size.height)
                let actualPixels = try statusIconPixels(image, appearance: .aqua, minimumAlpha: watched ? 0.6 : 0.3)
                let expectedPixels = try statusIconPixels(reference, appearance: .aqua, minimumAlpha: watched ? 0.6 : 0.3)
                let select: (IconPixel) -> Bool = { pixel in
                    pixel.x > idle.size.width + 3 && (watched ? !pixel.isAmber && pixel.brightness < 0.3 : true)
                }
                let actual = normalizedMask(actualPixels.filter(select))
                let expectedMask = normalizedMask(expectedPixels.filter(select))
                #expect(!actual.isEmpty && !expectedMask.isEmpty)
                #expect(actual == expectedMask, "wrong glyph for \(count), watched=\(watched)")
            }
        }
    }
    @Test func statusIconWidthFollowsDigitsAndCap() throws {
        let idle = try #require(StatusIcon.image(for: StatusPresentation(amberCount: 0)))
        for watched in [false, true] {
            let widths = try [1, 10, 99, 100, 999].map { count in
                let p = StatusPresentation(amberCount: watched ? count : 0, otherCount: watched ? 0 : count)
                let image = try #require(StatusIcon.image(for: p))
                #expect(!image.isTemplate && image.size.height == idle.size.height && image.accessibilityDescription == p.accessibility)
                #expect(image.size.width == ceil(image.size.width))
                return image.size.width
            }
            #expect(widths[1] > widths[0] && widths[3] > widths[2] && widths[3] == widths[4])
        }
    }
    @Test func statusObservationKeepsOtherCountAfterSkip() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-synthetic-skip-status-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let listing = Listing(name: PackageName("synthetic-status")!, kind: .formula, version: "2-synthetic")
        var entry = WatchEntry(name: listing.name, kind: listing.kind)
        entry.lastListing = listing
        entry.installed = InstalledVersion(version: "1-synthetic", source: .cellar)
        let controller = try await makeOtherUpdatesController(fixture: home, watched: entry)
        controller.setBadgeOtherUpdates(true)
        var values: [StatusPresentation] = []
        let observation = StatusObservation(controller: controller) { values.append($0) }
        let initial = try #require(values.last)
        #expect(initial.amberCount > 0 && initial.otherCount > 0)
        controller.skip(entry.name)
        try await waitUntil { values.last?.amberCount == 0 }
        #expect(values.last?.otherCount == initial.otherCount)
        withExtendedLifetime(observation) {}
    }
    @Test func nativeActionPolicies() {
        #expect(StatusPresentation(amberCount: 0).accessibility == "Brew Version, no watched updates")
        #expect(StatusPresentation(amberCount: 1).accessibility == "Brew Version, 1 watched update available")
        #expect(StatusPresentation(amberCount: 3).accessibility == "Brew Version, 3 watched updates available")
        #expect(StatusPresentation(amberCount: 0, otherCount: 1).accessibility == "Brew Version, no watched updates, 1 other update")
        #expect(StatusPresentation(amberCount: 0, otherCount: 3).accessibility == "Brew Version, no watched updates, 3 other updates")
        #expect(StatusPresentation(amberCount: 1, otherCount: 2).accessibility == "Brew Version, 1 watched update available, 2 other updates")
        // StatusPanelTests exercises session ownership; the former transient
        // popover close veto consumed clicks before a button action arrived.
        #expect(installedSourceNote(InstalledVersion(version: "1-synthetic", source: .caskroomFallback)) != nil)
        #expect(installedSourceNote(InstalledVersion(version: "1-synthetic", source: .appBundle)) == nil)
        #expect(PersistencePresentation(issue: .recoveryWarning).saveHint == nil)
        #expect(PersistencePresentation(issue: .saveFailure).saveHint != nil)
        #expect(IntervalSelection(current: CheckInterval(minutes: 47)!).options.contains(CheckInterval(minutes: 47)!))
        let custom = CustomIntervalInput(minutes: "9")
        #expect(custom.validInterval == nil)
        #expect(custom.minutes == "9")
        custom.minutes = "47"
        #expect(custom.validInterval?.minutes == 47)
    }
}
private let statusCountCases: [(Int, String)] = [(0, "0"), (1, "1"), (2, "2"), (10, "10"), (99, "99"), (100, "99+"), (999, "99+")]
/// Independently paints the expected literal into the same 2x capture grid.
@MainActor private func referenceCountImage(_ text: String, watched: Bool, mugWidth: CGFloat, height: CGFloat) -> NSImage {
    let base = NSFont.systemFont(ofSize: 11, weight: .bold)
    let font = watched ? (base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 11) } ?? base) : NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    let measure = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
    let measuredWidth = CGFloat(CTLineGetTypographicBounds(measure, nil, nil, nil))
    let elementWidth = watched ? max(15, measuredWidth + 8) : measuredWidth
    let size = NSSize(width: ceil(mugWidth + 3 + elementWidth) + 4, height: height)
    return NSImage(size: size, flipped: false) { _ in
        let color = watched ? NSColor(white: 0, alpha: 0.88) : NSColor.textColor.withAlphaComponent(0.62)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let x = mugWidth + 3
        let middle: CGFloat
        if watched {
            let rect = NSRect(x: x, y: 1, width: max(15, width + 8), height: 14)
            NSColor.systemOrange.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
            middle = rect.midX
        } else { middle = x + width / 2 }
        guard let context = NSGraphicsContext.current?.cgContext else { return false }
        context.textPosition = CGPoint(x: middle - width / 2, y: (watched ? 8 : 7.5) - font.capHeight / 2)
        CTLineDraw(line, context)
        return true
    }
}
private func normalizedMask(_ pixels: [IconPixel]) -> Set<String> {
    guard let x = pixels.map(\.x).min(), let y = pixels.map(\.y).min() else { return [] }
    return Set(pixels.map { "\(Int((($0.x - x) * 2).rounded())),\(Int((($0.y - y) * 2).rounded()))" })
}
private struct IconPixel {
    let x: CGFloat, y: CGFloat, red: Double, green: Double, blue: Double
    var brightness: Double { (red + green + blue) / 3 }
    var isAmber: Bool { red > 0.8 && (0.35...0.8).contains(green) && blue < 0.35 }
}
/// Draws `image` into a 2x bitmap the way the menu bar does, with `appearance`
/// current, and returns pixels above minimumAlpha in image points (y up).
@MainActor private func statusIconPixels(_ image: NSImage, appearance: NSAppearance.Name, minimumAlpha: Double = 0.6) throws -> [IconPixel] {
    let scale = 2.0, size = image.size
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    try #require(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
    }
    var pixels: [IconPixel] = []
    for row in 0..<rep.pixelsHigh {
        for column in 0..<rep.pixelsWide {
            guard let color = rep.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB), color.alphaComponent > minimumAlpha else { continue }
            // Bitmap rows run top-down.
            pixels.append(IconPixel(x: (Double(column) + 0.5) / scale, y: size.height - (Double(row) + 0.5) / scale,
                                    red: color.redComponent, green: color.greenComponent, blue: color.blueComponent))
        }
    }
    return pixels
}
@MainActor private func nativeScrollViews(_ view: NSView) -> [NSScrollView] {
    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(nativeScrollViews)
}
@MainActor private func makeOtherUpdatesController(fixture: URL, count: Int = 3, watched: WatchEntry? = nil) async throws -> WatchController {
    let store = WatchStore(fileURL: fixture.appendingPathComponent("state.json"))
    var state = AppState.initial; state.showOtherUpdates = count == 3; state.otherUpdatesCollapsed = false
    // The fixture's one other update is a self-updating cask with no readable app.
    state.includeSelfUpdating = true
    state.watched = (0..<count).map {
        let listing = Listing(name: PackageName("synthetic-reopen-\($0)")!, kind: .formula, version: "2-synthetic")
        return WatchEntry(name: listing.name, kind: .formula, lastListing: listing)
    }
    if let watched { state.watched.append(watched) }
    try store.save(state)
    let prefix = fixture.appendingPathComponent("synthetic-prefix")
    try FileManager.default.createDirectory(at: prefix.appendingPathComponent("Cellar"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: prefix.appendingPathComponent("Caskroom/synthetic-fallback/1-synthetic"), withIntermediateDirectories: true)
    let controller = WatchController(transport: ReopenCatalogTransport(), installed: InstalledReader(prefixes: HomebrewPrefix.detectAll(candidates: [prefix]), applicationDirectories: []), store: store, notifier: QuietNotifier(), catalogClient: CatalogClient(transport: ReopenCatalogTransport(), cacheDirectory: fixture.appendingPathComponent("catalog")))
    if count == 3 { await controller.refreshCatalogIfDue() }
    return controller
}
@MainActor private final class ChangeFlag { var changed = false }
struct QuietNotifier: Notifier {}

@MainActor extension NativeActionsTests {
    @Test func revealLogSelectsFileOrDirectory() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-reveal-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("events.jsonl")
        var selected: [URL] = []
        let action = LogRevealAction(fileURL: file, reveal: { selected.append($0) })
        action.reveal()
        try Data().write(to: file)
        action.reveal()
        #expect(selected.map(\.path) == [dir.path, file.path])
    }
}

@MainActor extension NativeActionsTests {
    @Test func terminationFlushesQueuedLog() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-termination-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = EventLog(directory: dir)
        let notifier = UserNotifier(service: NotificationServiceStub())
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: dir.appendingPathComponent("state.json")), notifier: notifier)
        let delegate = AppDelegate(controller: controller, notifier: notifier, log: log)
        log.record("synthetic.termination", [:])
        await delegate.flushLog()
        let contents = try String(contentsOf: log.fileURL, encoding: .utf8)
        #expect(contents.contains("synthetic.termination"))
    }
}

private final class AppEventRecorder: EventLogging, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(String, [String: LogValue])] = []
    func record(_ event: String, _ fields: [String: LogValue]) { lock.withLock { values.append((event, fields)) } }
    var events: [(String, [String: LogValue])] { lock.withLock { values } }
}
@MainActor extension NativeActionsTests {
    @Test func notificationResponseLogsTitleAndAction() {
        let log = AppEventRecorder(), notifier = UserNotifier(service: NotificationServiceStub())
        notifier.log = log
        notifier.handleResponse(actionIdentifier: UNNotificationDismissActionIdentifier, requestIdentifier: "synthetic", title: "synthetic title")
        #expect(log.events.first?.0 == "notify.response")
        #expect(log.events.first?.1["title"] == .string("synthetic title"))
        #expect(log.events.first?.1["action"] == .string("dismiss"))
    }
}

@MainActor extension NativeActionsTests {
    @Test func authorizationFailuresLogPendingTitleForPackageAndTestNotifications() async {
        for thrown in [false, true] {
            let service = NotificationServiceStub()
            service.status = thrown ? .notDetermined : .denied
            if thrown { service.authorizationFailure = "Synthetic authorization failure" }
            let log = AppEventRecorder(), notifier = UserNotifier(service: service)
            notifier.log = log
            await notifier.post(Notice(name: PackageName("synthetic-log-auth")!, title: "Synthetic package title", body: "Synthetic body"))
            await notifier.sendTestNotification()
            let failures = log.events.filter { $0.0 == "notify.failed" }
            #expect(failures.count == 2)
            if failures.count == 2 {
                #expect(failures[0].1["title"] == .string("Synthetic package title"))
                #expect(failures[1].1["title"] == .string("Brew Version test notification"))
                for failure in failures {
                    guard case .string(let message) = failure.1["error"] else { Issue.record("Missing authorization error"); continue }
                    #expect(message.contains(thrown ? "Synthetic authorization failure" : "Notifications are off"))
                }
            }
            #expect(service.requests.isEmpty)
        }
    }
}

@MainActor extension NativeActionsTests {
    @Test func quitTriggerClassifiesAppleEventsAndInputEvents() {
        let quitClass = AEEventClass(kCoreEventClass), quitID = AEEventID(kAEQuitApplication)
        #expect(QuitTrigger.classify(appleEventClass: quitClass, appleEventID: quitID, eventType: nil) == .system)
        #expect(QuitTrigger.classify(appleEventClass: quitClass, appleEventID: quitID, eventType: .keyDown) == .system)
        #expect(QuitTrigger.classify(appleEventClass: quitClass, appleEventID: AEEventID(kAEOpenApplication), eventType: .keyDown) == .keyboard)
        #expect(QuitTrigger.classify(appleEventClass: nil, appleEventID: nil, eventType: .keyDown) == .keyboard)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp] {
            #expect(QuitTrigger.classify(appleEventClass: nil, appleEventID: nil, eventType: type) == .click)
        }
        #expect(QuitTrigger.classify(appleEventClass: nil, appleEventID: nil, eventType: .flagsChanged) == .other)
        #expect(QuitTrigger.classify(appleEventClass: nil, appleEventID: nil, eventType: nil) == .other)
        #expect(QuitTrigger.allCases.map(\.rawValue) == ["system", "keyboard", "click", "other"])
    }
    @Test func shouldTerminateRecordsOneQuitEvent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brew-version-quit-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let notifier = UserNotifier(service: NotificationServiceStub())
        let controller = WatchController(transport: URLSessionTransport.standard(), installed: nil, store: WatchStore(fileURL: dir.appendingPathComponent("state.json")), notifier: notifier)
        let log = AppEventRecorder()
        let delegate = AppDelegate(controller: controller, notifier: notifier, log: log, uptime: { 165.9 })
        delegate.launchUptime = 100
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow)
        let quits = log.events.filter { $0.0 == "app.quit" }
        #expect(quits.count == 1)
        let fields = try #require(quits.first?.1)
        #expect(fields == ["trigger": .string("other"), "upgradeWaiting": .bool(false), "uptimeSeconds": .int(65)])

        let unlaunchedLog = AppEventRecorder()
        _ = AppDelegate(controller: controller, notifier: notifier, log: unlaunchedLog, uptime: { 165.9 }).applicationShouldTerminate(NSApplication.shared)
        #expect(unlaunchedLog.events.map(\.0) == ["app.quit"])
        #expect(unlaunchedLog.events.first?.1["uptimeSeconds"] == .int(0))
    }
}
