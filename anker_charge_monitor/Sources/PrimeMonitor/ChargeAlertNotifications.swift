import Foundation
import PrimeMonitorCore

enum ChargeNotificationResponse {
    case open
    case dismiss(rolling: Bool, generation: UUID?, publication: UUID?, episodes: Set<UUID>)
}
@MainActor protocol ChargeAlertNotifying: AnyObject {
    var response: ((ChargeNotificationResponse) -> Void)? { get set }
    var hasRollingFailure: Bool { get }
    func authorize() async -> Bool
    func post(_ digest: ChargeAlertDigest, mode: ChargeAlertDelivery, generation: UUID, publication: UUID) async -> Bool
    func clearRolling()
    func wasCleared(since: Date, now: Date) async -> Bool
    func retryDiagnostic() async
}
@MainActor final class ChargeAlertNotifications {
    private let controller: MonitorController
    private let catalog: DeviceCatalogStore
    private let notifier: any ChargeAlertNotifying
    private let now: () -> Date
    private var generation = UUID()
    private var desired: ChargeAlertDigest?
    private var classified: ChargeAlertDigest?
    private var mode: ChargeAlertDelivery?
    private var delivered: (digest: ChargeAlertDigest, publication: UUID, time: Date)?
    private var worker: Task<Void, Never>?
    private var dirty = false
    private var retryNeeded = false
    private var needsClearCheck = false
    private var stopped = false
    var showPopover: (() -> Void)?
    init(controller: MonitorController, catalog: DeviceCatalogStore, notifier: any ChargeAlertNotifying, now: @escaping () -> Date = Date.init) {
        self.controller = controller; self.catalog = catalog; self.notifier = notifier; self.now = now
        controller.chargeAlertsChanged = { [weak self] change in self?.changed(change) }
        notifier.response = { [weak self] response in
            guard let self else { return }
            switch response {
            case .open: self.showPopover?()
            case .dismiss(let rolling, let generation, _, let episodes):
                if rolling, generation == self.generation { self.controller.acknowledgeChargeAlerts(tokens: episodes) }
            }
        }
    }
    static func classify(_ next: ChargeAlertDigest, after previous: ChargeAlertDigest?, previousMode: ChargeAlertDelivery?) -> ChargeAlertDelivery? {
        guard let previous else { return .sound }
        if next == previous { return nil }
        let additions = next.tokens.subtracting(previous.tokens)
        if !additions.isEmpty {
            if next.tokens.isDisjoint(with: previous.tokens) { return .sound }
            return previousMode == .sound ? .sound : .silent
        }
        return .passive
    }
    private func digest() -> ChargeAlertDigest? {
        let episodes = controller.chargeAlertTracker.eligibleEpisodes
        guard !episodes.isEmpty else { return nil }
        let entries: [(String, String, Bool)] = episodes.map { episode in
            let port = episode.port
            if port.isUSBC, let identity = controller.snapshot?.details?.identities[port], case .identified = identity,
               let label = catalog.catalog.label(for: identity) { return (label, port.label, true) }
            return ("\(port.label) device", port.label, false)
        }
        let title: String, body: String
        if entries.count == 1 {
            let entry = entries[0]; title = "\(entry.0) is done charging"; body = entry.2 ? "On \(entry.1)" : ""
        } else {
            title = "\(entries.count) devices done charging"
            body = entries.map { $0.2 ? "\($0.0) (\($0.1))" : $0.0 }.joined(separator: ", ")
        }
        return .init(title: title, body: body, tokens: Set(episodes.map(\.token)))
    }
    func changed(_ change: ChargeAlertChange) {
        guard !stopped else { return }
        if change == .reset || !controller.chargeAlertSettings.notify { invalidate(); return }
        desired = digest()
        guard let desired else { invalidate(); return }
        if change == .notifyChanged { classified = desired; mode = .silent; retryNeeded = true }
        dirty = true
        if change == .snapshot { needsClearCheck = true }
        startWorker()
    }
    private func invalidate() {
        generation = UUID(); desired = nil; classified = nil; mode = nil; delivered = nil
        dirty = false; retryNeeded = false; needsClearCheck = false
        notifier.clearRolling()
    }
    func stop() { stopped = true; controller.chargeAlertsChanged = nil; notifier.response = nil; invalidate() }
    func retry() async {
        if desired != nil && notifier.hasRollingFailure { retryNeeded = true; dirty = true; startWorker() }
        await notifier.retryDiagnostic()
    }
    private func startWorker() {
        guard worker == nil else { return }
        worker = Task { await self.run() }
    }
    private func checkClear(generation currentGeneration: UUID) async {
        guard needsClearCheck else { return }
        needsClearCheck = false
        if let previous = delivered, await notifier.wasCleared(since: previous.time, now: now()),
           currentGeneration == generation, delivered?.publication == previous.publication {
            delivered = nil
            if let old = classified {
                classified = .init(title: old.title, body: old.body, tokens: old.tokens.subtracting(previous.digest.tokens))
            }
            controller.acknowledgeChargeAlerts(tokens: previous.digest.tokens)
        }
    }
    private func classifyDesired() {
        guard let current = desired else { return }
        if let selected = Self.classify(current, after: classified, previousMode: mode) {
            classified = current; mode = selected; retryNeeded = true
        }
    }
    private func run() async {
        while !stopped && (dirty || needsClearCheck) {
            let currentGeneration = generation
            await checkClear(generation: currentGeneration)
            guard currentGeneration == generation, desired != nil else { continue }
            dirty = false
            classifyDesired()
            guard retryNeeded else { continue }
            retryNeeded = false
            let authorized = await notifier.authorize()
            guard currentGeneration == generation, !stopped else { continue }
            guard authorized else { continue }
            // Reconcile once after authorization, including the latest staged snapshot.
            // Further snapshots remain queued for the next worker iteration.
            await checkClear(generation: currentGeneration)
            guard currentGeneration == generation, !stopped else { continue }
            classifyDesired(); dirty = false; retryNeeded = false
            guard let selected = mode, let current = desired else { continue }
            let publication = UUID()
            let success = await notifier.post(current, mode: selected, generation: currentGeneration, publication: publication)
            guard currentGeneration == generation, !stopped else { notifier.clearRolling(); continue }
            if success {
                delivered = (current, publication, now()); mode = nil
            }
        }
        worker = nil
    }
}
