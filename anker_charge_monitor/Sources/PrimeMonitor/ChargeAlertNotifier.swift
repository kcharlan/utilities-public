// Port: brew_version/Sources/BrewVersion/UserNotifier.swift, NotificationService and UserNotifier, 640dab8d.
// Adaptation: charge-alert publications carry generation and episode identity; rolling
// reconciliation belongs to ChargeAlertNotifications and diagnostics recover separately.
import Foundation
import Observation
import UserNotifications

@MainActor protocol NotificationService {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    func post(_ request: UNNotificationRequest) async throws
    func deliveredIdentifiers() async -> Set<String>
    func listsInNotificationCenter() async -> Bool
    func removeDelivered(_ identifiers: [String])
}
@MainActor final class NativeNotificationService: NotificationService {
    let center = UNUserNotificationCenter.current()
    init() {
        center.setNotificationCategories([UNNotificationCategory(identifier: ChargeAlertNotifier.identifier, actions: [], intentIdentifiers: [], options: [.customDismissAction])])
    }
    func authorizationStatus() async -> UNAuthorizationStatus { await center.notificationSettings().authorizationStatus }
    func requestAuthorization() async throws -> Bool { try await center.requestAuthorization(options: [.alert, .sound]) }
    func post(_ request: UNNotificationRequest) async throws { try await center.add(request) }
    func deliveredIdentifiers() async -> Set<String> { Set(await center.deliveredNotifications().map { $0.request.identifier }) }
    func listsInNotificationCenter() async -> Bool { await center.notificationSettings().notificationCenterSetting == .enabled }
    func removeDelivered(_ identifiers: [String]) { center.removeDeliveredNotifications(withIdentifiers: identifiers) }
}
struct ChargeAlertDigest: Equatable {
    let title: String
    let body: String
    let tokens: Set<UUID>
}
enum ChargeAlertDelivery: Equatable { case sound, silent, passive }
@MainActor @Observable final class ChargeAlertNotifier: NSObject, ChargeAlertNotifying, UNUserNotificationCenterDelegate {
    nonisolated static let identifier = "anker-charge-monitor.charging"
    static let deliveryGrace: TimeInterval = 5
    private let service: any NotificationService
    private var rollingAuthorizationError: String?
    private var diagnosticAuthorizationError: String?
    private var rollingEpoch = UUID()
    private var rollingError: String?
    private var diagnosticError: String?
    private var failedDiagnostic: UNNotificationRequest?
    private var diagnosticToken = UUID()
    var response: ((ChargeNotificationResponse) -> Void)?
    private(set) var isSendingTestNotification = false
    var lastError: String? {
        let errors = [rollingAuthorizationError, rollingError, diagnosticAuthorizationError, diagnosticError].compactMap { $0 }
        return errors.isEmpty ? nil : errors.joined(separator: " ")
    }
    init(service: any NotificationService) { self.service = service; super.init() }
    override convenience init() {
        let service = NativeNotificationService(); self.init(service: service); service.center.delegate = self
    }
    var hasRollingFailure: Bool { rollingAuthorizationError != nil || rollingError != nil }
    private func authorizationResult(isCurrent: () -> Bool) async -> (valid: Bool, error: String?) {
        do {
            var status = await service.authorizationStatus()
            guard isCurrent() else { return (false, nil) }
            if status == .notDetermined { status = try await service.requestAuthorization() ? .authorized : .denied }
            guard isCurrent() else { return (false, nil) }
            return (true, status == .denied ? "Notifications are off. Allow Anker Charge Monitor in System Settings, then retry notifications." : nil)
        } catch { return (isCurrent(), message("Notification authorization failed", error)) }
    }
    func authorize() async -> Bool {
        let epoch = rollingEpoch
        let result = await authorizationResult { epoch == rollingEpoch }
        guard result.valid, epoch == rollingEpoch else { return false }
        rollingAuthorizationError = result.error
        return result.error == nil
    }
    func post(_ digest: ChargeAlertDigest, mode: ChargeAlertDelivery, generation: UUID, publication: UUID) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = digest.title; content.body = digest.body; content.categoryIdentifier = Self.identifier
        content.userInfo = ["generation": generation.uuidString, "publication": publication.uuidString, "episodes": digest.tokens.map(\.uuidString)]
        if mode == .sound { content.sound = .default }
        if mode == .passive { content.interruptionLevel = .passive }
        let epoch = rollingEpoch
        do {
            try await service.post(UNNotificationRequest(identifier: Self.identifier, content: content, trigger: nil))
            if epoch == rollingEpoch { rollingError = nil }
            return true
        } catch {
            if epoch == rollingEpoch { rollingError = message("Couldn't post notification", error) }
            return false
        }
    }
    func clearRolling() { rollingEpoch = UUID(); rollingAuthorizationError = nil; rollingError = nil; service.removeDelivered([Self.identifier]) }
    func clearAllDelivered() async { service.removeDelivered(Array(await service.deliveredIdentifiers())) }
    func wasCleared(since: Date, now: Date) async -> Bool {
        let epoch = rollingEpoch
        let status = await service.authorizationStatus()
        guard epoch == rollingEpoch, status == .authorized else { return false }
        let listing = await service.listsInNotificationCenter()
        guard epoch == rollingEpoch, listing, !hasRollingFailure,
              now.timeIntervalSince(since) > Self.deliveryGrace else { return false }
        let identifiers = await service.deliveredIdentifiers()
        guard epoch == rollingEpoch, !hasRollingFailure else { return false }
        return !identifiers.contains(Self.identifier)
    }
    func sendTestNotification() async {
        guard !isSendingTestNotification else { return }
        isSendingTestNotification = true; defer { isSendingTestNotification = false }
        let content = UNMutableNotificationContent(); content.title = "Anker Charge Monitor test notification"
        content.body = "This is a test notification. Click to open the panel."; content.sound = .default
        await postDiagnostic(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
    private func postDiagnostic(_ request: UNNotificationRequest) async {
        let token = UUID(); diagnosticToken = token
        let result = await authorizationResult { token == diagnosticToken }
        guard result.valid, token == diagnosticToken else { return }
        diagnosticAuthorizationError = result.error
        guard result.error == nil else { failedDiagnostic = request; return }
        do {
            try await service.post(request)
            if token == diagnosticToken { diagnosticError = nil; failedDiagnostic = nil }
        } catch {
            if token == diagnosticToken { failedDiagnostic = request; diagnosticError = message("Couldn't post notification", error) }
        }
    }
    func retryDiagnostic() async { if let failedDiagnostic { await postDiagnostic(failedDiagnostic) } }
    private func message(_ context: String, _ error: any Error) -> String {
        let detail = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let separator = detail.last.map { ".!?…。！？".contains($0) } == true ? " " : ". "
        return "\(context): \(detail)\(separator)Retry notifications."
    }
    func handleResponse(action: String, identifier: String, generation: UUID?, publication: UUID?, episodes: Set<UUID>) {
        let event: ChargeNotificationResponse = action == UNNotificationDismissActionIdentifier
            ? .dismiss(rolling: identifier == Self.identifier, generation: generation, publication: publication, episodes: episodes)
            : .open
        response?(event)
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let request = response.notification.request, info = request.content.userInfo
        let generation = (info["generation"] as? String).flatMap(UUID.init(uuidString:))
        let publication = (info["publication"] as? String).flatMap(UUID.init(uuidString:))
        let episodes = Set((info["episodes"] as? [String] ?? []).compactMap(UUID.init(uuidString:)))
        let action = response.actionIdentifier, identifier = request.identifier
        await MainActor.run { self.handleResponse(action: action, identifier: identifier, generation: generation, publication: publication, episodes: episodes) }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        notification.request.content.interruptionLevel == .passive ? [.list] : [.banner, .sound, .list]
    }
}
