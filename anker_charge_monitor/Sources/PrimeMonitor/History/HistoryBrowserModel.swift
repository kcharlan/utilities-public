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
@MainActor @Observable final class HistoryBrowserModel {
    fileprivate let recorder: ChargeHistoryRecorder
    private let calendar: Calendar
    private let beforeDeepLinkSelection: @MainActor () async -> Void
    private let beforeDeepLinkValidation: @MainActor () async -> Void
    private let makeCurveReader: @MainActor (ChargeHistoryRecorder) -> HistoryCurveReader
    var range: HistoryRange = .day
    var earliest: Date?
    var window: HistoryWindow { range.window(now: now, earliest: earliest, calendar: calendar) }
    var menuMonths: [HistoryMonth] { HistoryRange.menuMonths(now: now, earliest: earliest, selected: range, calendar: calendar) }
    func label(for range: HistoryRange) -> String { range.label(now: now, earliest: earliest, calendar: calendar, locale: .autoupdatingCurrent) }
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
    private(set) var splitEditor: HistorySplitEditor?
    private(set) var splitExclusion: SplitProblem?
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
    private var pendingRoute: (token: UUID, selection: HistorySelection, charger: String, dataset: Int)?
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
        pendingRoute = nil
        if case .session = selection, let selection, let charger { pendingRoute = (token, selection, charger, dataset) }
        defer { if pendingRoute?.token == token { pendingRoute = nil } }
        self.charger = charger; self.now = now; port = nil; mode = .ports; deviceFilter = .all; pageAnchors = [nil]; clearSelection(); cancelConfirmation(); sessions = []; digest = []; devices = []; earliest = nil
        guard let charger else { return }
        switch selection {
        case .port(let requested): port = requested
        case .session(let id, let fallback, let focus):
            do {
                if let capture = try await recorder.read({ try $0.capture(session: id, charger: charger) }) {
                    guard token == request else { return }
                    let resolutionTime = self.now
                    if capture.started > resolutionTime { port = fallback; await refresh(); return }
                    if !overlaps(capture, range: range, now: resolutionTime) {
                        guard let found = HistoryRange.deepLinkOrder(started: capture.started, now: resolutionTime, calendar: calendar).first(where: { overlaps(capture, range: $0, now: resolutionTime) }) else {
                            port = fallback; await refresh(); return
                        }
                        range = found
                    }
                    var cursor: HistoryCursor?
                    repeat {
                        let bound = cursor, interval = window
                        let page = try await recorder.read { try $0.sessions(charger: charger, window: interval, before: bound) }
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
            let time = now, interval = range.window(now: time, earliest: earliest, calendar: calendar), anchor = pageAnchors.last ?? nil
            let result = try await recorder.read { store in
                (try store.sessions(charger: charger, window: interval, before: anchor), try store.capture(session: id, charger: charger))
            }
            await beforeDeepLinkValidation()
            guard token == request, self.charger == charger, dataset == recorder.datasetGeneration else { return false }
            if now != time { continue }
            guard selectedSession == id, let resolved = result.1, resolved.started <= time, result.0.contains(where: { $0.id == id }),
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
        let token = request, interval = window, port = mode == .ports ? port : nil
        let filter = mode == .devices ? deviceFilter : .all
        let device: UUID? = { if case .device(let id) = filter { return id }; return nil }()
        do {
            let result = try await recorder.read { try $0.sessions(charger: charger, port: port, device: device, unassigned: filter == .unassigned, window: interval, before: before) }
            guard token == request, !result.isEmpty else { return false }
            request = UUID(); sessions = result; clearSelection()
            return true
        } catch { return false }
    }
    func refresh() async {
        guard let charger else { sessions = []; return }
        refreshSerial &+= 1
        let serial = refreshSerial, inspected = capture?.ended == nil ? nil : capture
        let token = request, currentRange = range, time = now, calendar = calendar, port = mode == .ports ? port : nil
        let includeDigest = mode == .devices
        let filter = mode == .devices ? deviceFilter : .all
        let anchor = pageAnchors.last ?? nil
        let device: UUID? = { if case .device(let id) = filter { return id }; return nil }()
        do {
            let result = try await recorder.read { store in
                let first = try store.earliestSessionStart(charger: charger)
                let interval = currentRange.window(now: time, earliest: first, calendar: calendar)
                let page = try store.sessions(charger: charger, port: port, device: device, unassigned: filter == .unassigned, window: interval, before: anchor)
                let groups = includeDigest ? try store.deviceDigest(charger: charger, window: interval) : []
                let names = try store.devices()
                let changed = try inspected.map { try store.capture(session: $0.id, charger: charger) != $0 } ?? false
                return (first, page, groups, names, changed)
            }
            guard token == request, serial == refreshSerial else { return }
            let (first, page, groups, names, changed) = result
            if changed, capture == inspected { invalidateClosedDetail() }
            sessions = page; digest = groups; devices = names; earliest = first
            if let selectedSession, !page.contains(where: { $0.id == selectedSession }) { clearSelection() }
            else if changed, capture == nil, let selectedSession { await select(selectedSession) }
        } catch { if token == request, serial == refreshSerial { sessions = [] } }
    }
    func changeFilters(mode: HistoryMode? = nil, port: PortID? = nil, device: HistoryDeviceFilter? = nil, range: HistoryRange? = nil, now: Date) async {
        request = UUID(); self.now = now; pageAnchors = [nil]
        if let range, range != self.range { sessions = []; digest = [] }
        if let mode { self.mode = mode }; self.port = port
        if let device { deviceFilter = device }; if let range { self.range = range }
        clearSelection(); await refresh()
    }
    func clearSelection() {
        splitEditor = nil; splitExclusion = nil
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
        if range == .thisMonth && HistoryMonth(containing: self.now, calendar: calendar) != HistoryMonth(containing: now, calendar: calendar) {
            let retry = pendingRoute.flatMap { $0.token == request ? $0 : nil }
            request = UUID(); let token = request
            pageAnchors = [nil]; sessions = []; digest = []; clearSelection()
            if let retry {
                pendingRoute = (token, retry.selection, retry.charger, retry.dataset)
                Task { [weak self] in
                    guard let self, self.request == token, self.charger == retry.charger,
                          self.recorder.datasetGeneration == retry.dataset else { return }
                    await self.open(retry.selection, charger: retry.charger, now: self.now)
                }
            }
        }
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
            let time = now
            let (current, problem) = try await recorder.read { store in
                let value = try store.capture(session: id, charger: charger)
                return (value, try value.flatMap { try store.splitEligibility(charger: charger, expected: $0, now: time) })
            }
            guard token == detailRequest, capturedRequest == captureRequest, selectedSession == id else { return }
            guard let current else { clearSelection(); return }
            switch range {
            case .thisMonth, .month:
                guard overlaps(current, range: range, now: now) else { clearSelection(); return }
            default: break
            }
            if capture?.ended != nil && capture != current { invalidateClosedDetail() }
            splitExclusion = problem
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
    private func invalidateClosedDetail() {
        captureRequest = UUID(); previewTask?.cancel()
        splitEditor = nil; capture = nil; stats = nil; preview = nil
    }

    func beginSplit(_ expected: HistoryCapture, authority: HistoryView.SessionAuthority,
                    monitor: MonitorController) {
        guard splitEditor == nil, !mutationPending, confirmationAuthority == nil, renameRequest == nil,
              capture == expected, splitExclusion == nil, expected.splitProblem(now: now) == nil,
              authority.valid(monitor: monitor, model: self, recorder: recorder) else { return }
        let editor = HistorySplitEditor(expected: expected, authority: authority, monitor: monitor, model: self)
        mutationError = nil
        splitEditor = editor
        editor.load(.older(nil))
    }

    func dismissSplit(_ editor: HistorySplitEditor) {
        if splitEditor === editor { splitEditor = nil }
    }

    @discardableResult
    func confirmSplit(_ editor: HistorySplitEditor, boundary: Date?, placement: SplitSide?) -> Task<Void, Never>? {
        guard editor.canSubmit, let boundary, editor.pair?.later.at == boundary, editor.placement == placement else { return nil }
        mutationPending = true
        return Task {
            defer { mutationPending = false }
            guard editor.valid, editor.problem == nil, editor.pair?.later.at == boundary,
                  editor.placement == placement else { dismissSplit(editor); return }
            await commitSplit(editor, boundary: boundary, placement: placement)
        }
    }

    private func commitSplit(_ editor: HistorySplitEditor, boundary: Date, placement: SplitSide?) async {
        let expected = editor.expected, charger = editor.authority.charger
        do {
            _ = try await recorder.mutate {
                try $0.split(charger: charger, expected: expected, boundary: boundary, placement: placement)
            }
        } catch {
            guard editor.valid else { dismissSplit(editor); return }
            editor.failed(error, writing: true)
            return
        }
        guard editor.valid else { dismissSplit(editor); return }
        invalidateClosedDetail()
        await refresh()
        if selectedSession == expected.id, self.charger == charger, contextRevision == editor.authority.context,
           recorder.datasetGeneration == editor.authority.dataset { await select(expected.id) }
    }

    private func overlaps(_ capture: HistoryCapture, range: HistoryRange, now: Date) -> Bool {
        return range.window(now: now, earliest: earliest, calendar: calendar).contains(started: capture.started, lastSample: capture.lastSample)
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

enum SplitCursor: Sendable { case older(Date?), newer(Date) }

struct SplitPage: Sendable {
    let points: [HistoryReading] // Index zero supplies context for the first selectable reading.
    let older: SplitCursor?
    let newer: SplitCursor?
    let preview: HistoryCurvePreview

    init(points: [HistoryReading], capture: HistoryCapture) {
        precondition(points.count >= 2)
        self.points = points
        older = points[0].at == capture.started ? nil : .older(points[1].at)
        newer = points.last!.at == capture.lastSample ? nil : .newer(points.last!.at)
        preview = HistoryCurvePreview.reduce(points, omittedPrefix: older != nil, pointLimit: points.count)
    }

    func nearest(_ date: Date) -> Int? {
        guard date > points[0].at else { return nil }
        return points.indices.dropFirst().reversed().min {
            abs(points[$0].at.timeIntervalSince(date)) < abs(points[$1].at.timeIntervalSince(date))
        }
    }
}

@MainActor @Observable final class HistorySplitEditor: Identifiable {
    let id = UUID()
    let expected: HistoryCapture
    let authority: HistoryView.SessionAuthority
    private weak var monitor: MonitorController?
    private weak var model: HistoryBrowserModel?
    private(set) var page: SplitPage?
    private(set) var index: Int?
    private(set) var request: UUID?
    private(set) var error: String?
    var placement: SplitSide?

    init(expected: HistoryCapture, authority: HistoryView.SessionAuthority, monitor: MonitorController, model: HistoryBrowserModel) {
        self.expected = expected; self.authority = authority; self.monitor = monitor; self.model = model
    }
    var valid: Bool {
        guard let model, let monitor, model.splitEditor === self, model.capture == expected else { return false }
        return authority.valid(monitor: monitor, model: model, recorder: model.recorder)
    }
    var busy: Bool { request != nil || model?.mutationPending == true }
    var pair: (earlier: HistoryReading, later: HistoryReading)? {
        guard let page, let index else { return nil }
        return (page.points[index - 1], page.points[index])
    }
    var problem: SplitProblem? {
        guard let model else { return .changed }
        return expected.splitProblem(now: model.now, earlierEnd: pair?.earlier.at)
    }
    var canSubmit: Bool {
        valid && !busy && error == nil && problem == nil && pair != nil && (expected.key == nil) == (placement == nil)
    }
    func load(_ cursor: SplitCursor, stepping: Bool = false) {
        guard valid, model?.mutationPending == false, let recorder = model?.recorder else { return }
        let token = UUID(), charger = authority.charger, expected = expected
        request = token; index = nil; page = nil; error = nil
        Task { [weak self] in
            do {
                let result = try await recorder.read { try $0.splitPage(charger: charger, expected: expected, cursor: cursor) }
                guard let self, self.request == token else { return }
                guard self.valid else { self.model?.dismissSplit(self); return }
                self.request = nil; self.page = result
                if stepping {
                    switch cursor {
                    case .older: self.index = result.points.count - 1
                    case .newer: self.index = 1
                    }
                }
            } catch {
                guard let self, self.request == token else { return }
                guard self.valid else { self.model?.dismissSplit(self); return }
                self.failed(error, writing: false)
            }
        }
    }
    func failed(_ failure: Error, writing: Bool) {
        request = nil; index = nil; page = nil; placement = nil
        if let problem = failure as? SplitProblem {
            model?.dismissSplit(self)
            model?.mutationError = problem.rawValue
            Task { [weak model, authority] in
                guard let model, model.contextRevision == authority.context else { return }
                await model.refresh()
            }
        } else {
            error = writing ? "Couldn’t split the session. Reload and choose the cut again." : "Couldn’t read this curve. Try again."
        }
    }
    func choose(_ date: Date) {
        guard valid, !busy, let selected = page?.nearest(date) else { return }
        index = selected
    }
    func canStep(_ forward: Bool) -> Bool { valid && !busy && hasStep(forward) }
    func hasStep(_ forward: Bool) -> Bool {
        guard let page else { return false }
        guard let index else { return true }
        return forward ? index < page.points.count - 1 || page.newer != nil : index > 1 || page.older != nil
    }
    func step(_ forward: Bool) {
        guard canStep(forward), let page else { return }
        let next = index.map { $0 + (forward ? 1 : -1) } ?? (forward ? 1 : page.points.count - 1)
        if next > 0 && next < page.points.count { index = next }
        else if let cursor = forward ? page.newer : page.older { load(cursor, stepping: true) }
    }
}
