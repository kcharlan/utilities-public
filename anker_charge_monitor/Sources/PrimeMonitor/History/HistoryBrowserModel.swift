import Foundation
import Observation
import PrimeMonitorCore

enum HistorySelection { case port(PortID), session(id: UUID, fallbackPort: PortID?, focusNewDevice: Bool) }
enum HistoryMode: String, CaseIterable { case ports = "Ports", devices = "Devices" }
enum HistoryDeviceFilter: Hashable { case all, unassigned, device(UUID) }
enum HistoryDeviceConfirmation: Identifiable {
    case delete(HistoryDevice), merge(HistoryDevice, HistoryDevice)
    var id: String { switch self { case .delete(let d): "delete-\(d.id)"; case .merge(let a, let b): "merge-\(a.id)-\(b.id)" } }
    var title: String { switch self { case .delete(let d): "Delete \(d.name) on all chargers? Its sessions become unassigned."; case .merge(let a, let b): "Merge \(a.name) into \(b.name) on all chargers?" } }
}
struct HistoryConfirmationRequest: Identifiable {
    let id = UUID()
    let action: HistoryDeviceConfirmation
    var title: String { action.title }
}
enum HistoryRange: CaseIterable {
    case day, week, curves, summaries
    var seconds: TimeInterval {
        switch self { case .day: 86_400; case .week: 7 * 86_400; case .curves: HistoryPolicy.readingRetention; case .summaries: HistoryPolicy.sessionRetention }
    }
    func interval(ending now: Date) -> DateInterval { DateInterval(start: now.addingTimeInterval(-seconds), end: now) }
}
@MainActor @Observable final class HistoryBrowserModel {
    private let recorder: ChargeHistoryRecorder
    private let calendar: Calendar
    private let beforeDeepLinkSelection: @MainActor () async -> Void
    private let beforeDeepLinkValidation: @MainActor () async -> Void
    private let makeCurveReader: @MainActor (ChargeHistoryRecorder) -> HistoryCurveReader
    var range: HistoryRange = .day
    var selectedSession: UUID?
    var port: PortID?
    var focusNewDevice = false
    var focusRequest: UUID?
    private(set) var closeRevision = 0
    private(set) var contextRevision = UUID()
    var sessions: [HistorySummary] = []
    var mode: HistoryMode = .ports
    var deviceFilter: HistoryDeviceFilter = .all
    var digest: [HistoryDeviceDigest] = []
    var devices: [HistoryDevice] = []
    var capture: HistoryCapture?
    var preview: HistoryCurvePreview?
    var stats: HistoryStats?
    var mutationPending = false
    var mutationError: String?
    var confirmation: HistoryConfirmationRequest?
    var renameRequest: HistoryDevice?
    private var confirmationAuthority: UUID?
    var charger: String?
    var now = Date()
    private var request = UUID()
    private var refreshSerial = 0
    private var tickTask: Task<Void, Never>?
    private var tickPending = false
    private var tickGeneration = UUID()
    private var pageAnchors: [HistoryCursor?] = [nil]
    var canGoNewer: Bool { pageAnchors.count > 1 }
    private var detailRequest = UUID()
    private var captureRequest = UUID()
    private var statsTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var pendingStats: (capture: HistoryCapture, charger: String, token: UUID, dataset: Int)?
    init(recorder: ChargeHistoryRecorder, calendar: Calendar = .autoupdatingCurrent, beforeDeepLinkSelection: @escaping @MainActor () async -> Void = {}, beforeDeepLinkValidation: @escaping @MainActor () async -> Void = {}, makeCurveReader: @escaping @MainActor (ChargeHistoryRecorder) -> HistoryCurveReader = { HistoryCurveReader(recorder: $0) }) { self.recorder = recorder; self.calendar = calendar; self.beforeDeepLinkSelection = beforeDeepLinkSelection; self.beforeDeepLinkValidation = beforeDeepLinkValidation; self.makeCurveReader = makeCurveReader }
    func lastSeenLabel(_ date: Date) -> String {
        DisplayFormatter.dayLabel(date, showYear: !calendar.isDate(date, equalTo: now, toGranularity: .year), calendar: calendar, locale: .autoupdatingCurrent)
    }
    func open(_ selection: HistorySelection?, charger: String?, now: Date) async {
        request = UUID(); let token = request, dataset = recorder.datasetGeneration
        self.charger = charger; self.now = now; port = nil; mode = .ports; deviceFilter = .all; pageAnchors = [nil]; clearSelection(); cancelConfirmation(); sessions = []; digest = []; devices = []
        guard let charger else { return }
        switch selection {
        case .port(let requested): port = requested
        case .session(let id, let fallback, let focus):
            do {
                if let capture = try await recorder.read({ try $0.capture(session: id, charger: charger) }) {
                    guard token == request else { return }
                    if !overlaps(capture, range: range, now: now) {
                        guard let found = HistoryRange.allCases.first(where: { overlaps(capture, range: $0, now: now) }) else {
                            port = fallback; await refresh(); return
                        }
                        range = found
                    }
                    var cursor: HistoryCursor?
                    repeat {
                        let bound = cursor, interval = range.interval(ending: now)
                        let page = try await recorder.read { try $0.sessions(charger: charger, range: interval, before: bound) }
                        guard token == request else { return }
                        if page.contains(where: { $0.id == id }) {
                            sessions = page; await refresh(); await beforeDeepLinkSelection()
                            guard token == request else { return }
                            if dataset == recorder.datasetGeneration, sessions.contains(where: { $0.id == id }) {
                                await select(id)
                                await refresh()
                                guard token == request else { return }
                                if try await validateDeepLink(id: id, charger: charger, token: token, dataset: dataset) {
                                    if focus { focusNewDevice = true; focusRequest = UUID() }
                                    return
                                }
                            }
                            guard token == request, self.charger == charger else { return }
                            clearSelection(); port = fallback; pageAnchors = [nil]; await refresh(); return
                        }
                        guard page.count == HistoryPolicy.windowPageSize, let last = page.last else { break }
                        cursor = HistoryCursor(started: last.started, id: last.id)
                        pageAnchors.append(cursor)
                    } while true
                }
            } catch { }
            guard token == request else { return }
            port = fallback; pageAnchors = [nil]
        case nil: break
        }
        await refresh()
    }
    private func validateDeepLink(id: UUID, charger: String, token: UUID, dataset: Int) async throws -> Bool {
        while token == request, self.charger == charger, dataset == recorder.datasetGeneration {
            let time = now, interval = range.interval(ending: time), anchor = pageAnchors.last ?? nil
            let result = try await recorder.read { store in
                (try store.sessions(charger: charger, range: interval, before: anchor), try store.capture(session: id, charger: charger))
            }
            await beforeDeepLinkValidation()
            guard token == request, self.charger == charger, dataset == recorder.datasetGeneration else { return false }
            if now != time { continue }
            guard selectedSession == id, let resolved = result.1, result.0.contains(where: { $0.id == id }),
                  overlaps(resolved, range: range, now: time) else { return false }
            sessions = result.0
            return true
        }
        return false
    }
    func older() async {
        guard let last = sessions.last, sessions.count == HistoryPolicy.windowPageSize else { return }
        let anchor = HistoryCursor(started: last.started, id: last.id)
        if await page(before: anchor) { pageAnchors.append(anchor) }
    }
    func newer() async {
        guard pageAnchors.count > 1 else { return }
        let anchor = pageAnchors[pageAnchors.count - 2]
        if await page(before: anchor) { pageAnchors.removeLast() }
    }
    private func page(before: HistoryCursor?) async -> Bool {
        guard let charger else { return false }
        request = UUID()
        let token = request, interval = range.interval(ending: now), port = mode == .ports ? port : nil
        let filter = mode == .devices ? deviceFilter : .all
        let device: UUID? = { if case .device(let id) = filter { return id }; return nil }()
        do {
            let result = try await recorder.read { try $0.sessions(charger: charger, port: port, device: device, unassigned: filter == .unassigned, range: interval, before: before) }
            guard token == request, !result.isEmpty else { return false }
            request = UUID(); sessions = result; clearSelection()
            return true
        } catch { return false }
    }
    func refresh() async {
        guard let charger else { sessions = []; return }
        refreshSerial &+= 1
        let serial = refreshSerial
        let token = request, interval = range.interval(ending: now), port = mode == .ports ? port : nil
        let includeDigest = mode == .devices
        let filter = mode == .devices ? deviceFilter : .all
        let anchor = pageAnchors.last ?? nil
        let device: UUID? = { if case .device(let id) = filter { return id }; return nil }()
        do {
            let page = try await recorder.read { try $0.sessions(charger: charger, port: port, device: device, unassigned: filter == .unassigned, range: interval, before: anchor) }
            let groups = includeDigest ? try await recorder.read { try $0.deviceDigest(charger: charger, range: interval) } : []
            let names = try await recorder.read { try $0.devices() }
            guard token == request, serial == refreshSerial else { return }
            sessions = page; digest = groups; devices = names
            if let selectedSession, !page.contains(where: { $0.id == selectedSession }) { clearSelection() }
        } catch { if token == request, serial == refreshSerial { sessions = [] } }
    }
    func changeFilters(mode: HistoryMode? = nil, port: PortID? = nil, device: HistoryDeviceFilter? = nil, range: HistoryRange? = nil, now: Date) async {
        request = UUID(); self.now = now; pageAnchors = [nil]
        if let mode { self.mode = mode }; self.port = port
        if let device { deviceFilter = device }; if let range { self.range = range }
        clearSelection(); await refresh()
    }
    func clearSelection() {
        contextRevision = UUID(); renameRequest = nil
        detailRequest = UUID(); captureRequest = UUID(); selectedSession = nil; focusNewDevice = false; focusRequest = nil
        capture = nil; preview = nil; stats = nil; mutationError = nil
        pendingStats = nil; previewTask?.cancel(); previewTask = nil
    }
    func close() { request = UUID(); tickGeneration = UUID(); tickTask?.cancel(); tickTask = nil; tickPending = false; clearSelection(); cancelConfirmation(); closeRevision &+= 1 }
    func consumeFocusRequest() -> Bool {
        guard focusRequest != nil else { return false }
        focusRequest = nil; focusNewDevice = false; return true
    }
    func tick(_ now: Date) {
        self.now = now
        if let capture, !overlaps(capture, range: range, now: now) { clearSelection() }
        tickPending = true
        guard tickTask == nil else { return }
        let generation = tickGeneration
        tickTask = Task { [weak self] in
            guard let self else { return }
            while tickPending && tickGeneration == generation { tickPending = false; await refresh() }
            if tickGeneration == generation { tickTask = nil }
        }
    }
    func createDevice(name: String, session: UUID? = nil, charger expected: String? = nil, resultAuthority: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        guard let id = session ?? selectedSession, let charger = expected ?? charger else { return false }
        return await write(charger: charger, resultAuthority: resultAuthority) { store in
            guard try store.capture(session: id, charger: charger) != nil else { throw HistoryStoreError.invalidDatabase }
            _ = try store.createAndAssign(name: name, session: id, at: Date())
        }
    }
    func assign(_ device: UUID?, session: UUID? = nil, charger expected: String? = nil, resultAuthority: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        guard let id = session ?? selectedSession, let charger = expected ?? charger else { return false }
        return await write(charger: charger, resultAuthority: resultAuthority) { store in
            guard try store.capture(session: id, charger: charger) != nil else { throw HistoryStoreError.invalidDatabase }
            if let device { try store.assign(session: id, device: device, at: Date()) }
            else { try store.clearAssignment(session: id) }
        }
    }
    func rename(_ device: UUID, name: String, resultAuthority: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        await write(resultAuthority: resultAuthority) { try $0.renameDevice(device, name: name) }
    }
    func requestRename(_ device: HistoryDevice) { renameRequest = device }
    func merge(_ source: UUID, into destination: UUID) async -> Bool {
        await write { try $0.mergeDevice(source: source, into: destination) }
    }
    func delete(_ device: UUID) async -> Bool { await write { try $0.deleteDevice(device) } }
    func requestConfirmation(_ action: HistoryDeviceConfirmation) {
        let request = HistoryConfirmationRequest(action: action)
        confirmationAuthority = request.id; confirmation = request
    }
    func cancelConfirmation(_ request: HistoryConfirmationRequest? = nil) {
        if let request, confirmationAuthority != request.id { return }
        confirmationAuthority = nil; confirmation = nil
    }
    func consumeConfirmation(_ request: HistoryConfirmationRequest) -> (@MainActor () async -> Bool)? {
        guard confirmationAuthority == request.id else { return nil }
        cancelConfirmation()
        return { [weak self] in
            guard let self else { return false }
            switch request.action {
            case .delete(let device): return await self.delete(device.id)
            case .merge(let source, let target): return await self.merge(source.id, into: target.id)
            }
        }
    }
    private func write(charger expectedCharger: String? = nil, resultAuthority: @escaping @MainActor () -> Bool = { true }, _ operation: @escaping @Sendable (HistoryStore) throws -> Void) async -> Bool {
        guard !mutationPending else { return false }
        let origin = detailRequest, dataset = recorder.datasetGeneration
        mutationPending = true; defer { mutationPending = false }
        do {
            try await recorder.mutate(operation)
        } catch {
            if origin == detailRequest, dataset == recorder.datasetGeneration, expectedCharger == nil || expectedCharger == charger, resultAuthority() { mutationError = "Couldn't save device. Check the name and try again." }
            return false
        }
        guard origin == detailRequest, dataset == recorder.datasetGeneration, expectedCharger == nil || expectedCharger == charger, resultAuthority() else { return true }
        mutationError = nil
        let names = try? await recorder.read({ try $0.devices() })
        guard origin == detailRequest, dataset == recorder.datasetGeneration, expectedCharger == nil || expectedCharger == charger, resultAuthority() else { return true }
        if let names { devices = names }
        if let selectedSession { await select(selectedSession) }
        return true
    }
    func selectManually(_ id: UUID?) {
        request = UUID(); let token = request
        Task { guard token == request else { return }; await select(id) }
    }
    func select(_ id: UUID?, focus: Bool = false) async {
        if id != selectedSession { clearSelection(); selectedSession = id }
        guard let id, let charger else { return }
        captureRequest = UUID()
        let token = detailRequest, capturedRequest = captureRequest
        do {
            let current = try await recorder.read { try $0.capture(session: id, charger: charger) }
            guard token == detailRequest, capturedRequest == captureRequest, selectedSession == id else { return }
            guard let current else { clearSelection(); return }
            capture = current; focusNewDevice = focus; if focus { focusRequest = UUID() }; stats = current.closedStats ?? stats
            if current.ended != nil { pendingStats = nil }
            guard current.curveRetained else { preview = nil; return }
            previewTask?.cancel()
            previewTask = Task { [weak self] in
                guard let self else { return }
                let result = try? await makeCurveReader(recorder).preview(current, charger: charger)
                guard !Task.isCancelled, token == detailRequest, selectedSession == id else { return }
                preview = result
            }
            if current.ended == nil {
                pendingStats = (current, charger, token, recorder.datasetGeneration)
                if statsTask == nil {
                    statsTask = Task { [weak self] in
                        guard let self else { return }
                        while let next = pendingStats {
                            pendingStats = nil
                            let result = try? await makeCurveReader(recorder).liveStats(next.capture, charger: next.charger)
                            if next.token == detailRequest, selectedSession == next.capture.id,
                               self.charger == next.charger, recorder.datasetGeneration == next.dataset,
                               capture?.ended == nil, capture?.id == next.capture.id, let result { stats = result }
                        }
                        statsTask = nil
                    }
                }
            }
        } catch { if token == detailRequest, capturedRequest == captureRequest { clearSelection() } }
    }
    private func overlaps(_ capture: HistoryCapture, range: HistoryRange, now: Date) -> Bool {
        let interval = range.interval(ending: now)
        return capture.started <= interval.end && capture.lastSample >= interval.start
    }
}

enum HistoryTimeline {
    static func gapMarker(_ session: HistorySummary, in range: DateInterval) -> Date? {
        guard session.hasGaps, let span = clip(start: session.started, end: session.lastSample, to: range) else { return nil }
        return span.start.addingTimeInterval(span.duration / 2)
    }
    static func lane(for port: PortID) -> Int { PortID.allCases.count - 1 - (PortID.allCases.firstIndex(of: port) ?? 0) }
    static func port(at lane: Double) -> PortID? {
        let index = PortID.allCases.count - 1 - Int(lane.rounded())
        return PortID.allCases.indices.contains(index) ? PortID.allCases[index] : nil
    }
    static func clip(start: Date, end: Date, to range: DateInterval) -> DateInterval? {
        let first = max(start, range.start), last = min(end, range.end)
        guard first <= last else { return nil }
        return DateInterval(start: first, end: last)
    }
}
