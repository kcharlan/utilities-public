import SwiftUI
import Observation
import PrimeMonitorCore

/// A native static-text element for the chart's textual equivalent.
private struct HistoryAccessibleSummary: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.staticText)
        view.setAccessibilityLabel(text)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { view.setAccessibilityLabel(text) }
}

/// Lives with the panel, so a canceled view cannot create a second stats worker.
@MainActor @Observable final class PortHistoryModel {
    let recorder: ChargeHistoryRecorder
    let browser: HistoryBrowserModel
    var earlier: [HistoryCapture] = []
    var port: PortID?
    private var source: Source?
    private struct Source: Equatable { let charger: String; let port: PortID; let dataset: Int }
    private var request = UUID()
    init(recorder: ChargeHistoryRecorder) { self.recorder = recorder; browser = HistoryBrowserModel(recorder: recorder) }
    func close() { request = UUID(); source = nil; port = nil; earlier = []; browser.close() }
    func matches(charger: String?, port: PortID) -> Bool {
        guard let charger else { return false }
        return source == Source(charger: charger, port: port, dataset: recorder.datasetGeneration)
    }
    func refresh(charger: String?, port: PortID?) async {
        request = UUID(); let token = request, dataset = recorder.datasetGeneration
        guard let charger, let port else { close(); return }
        let target = Source(charger: charger, port: port, dataset: dataset)
        if source != target { source = nil; browser.close(); earlier = [] }
        self.port = port; browser.charger = charger
        do {
            let result = try await recorder.read { store in
                let active = try store.sessions(charger: charger, port: port, before: nil, limit: 1, open: true).first
                let earlier = try store.sessions(charger: charger, port: port, before: nil, limit: HistoryPolicy.panelEarlierLimit, open: false)
                return (active, try earlier.compactMap { try store.capture(session: $0.id, charger: charger) }, try store.devices())
            }
            guard token == request, dataset == recorder.datasetGeneration else { return }
            earlier = result.1; browser.devices = result.2
            await browser.select(result.0?.id)
            guard token == request, dataset == recorder.datasetGeneration else { return }
            source = target
        } catch { if token == request { close() } }
    }
}

struct PortHistoryView: View {
    @Bindable var model: PortHistoryModel
    let monitor: MonitorController
    let catalog: DeviceCatalogStore
    let port: PortID
    let openHistory: (HistorySelection?) -> Void
    var isActive: () -> Bool = { true }
    var routeCharger: String? = nil
    var browser: HistoryBrowserModel { model.browser }
    var authorized: Bool { isActive() && model.matches(charger: monitor.appState.charger?.serial, port: port) }
    var portRouteAuthorized: Bool {
        guard let charger = routeCharger ?? browser.charger else { return false }
        return isActive() && charger == monitor.appState.charger?.serial
    }
    func accessibilitySummary(_ capture: HistoryCapture, stats: HistoryStats?, preview: HistoryCurvePreview?) -> String {
        var parts = ["Started \(capture.started.formatted(date: .abbreviated, time: .shortened))",
                     "Estimated energy \(DisplayFormatter.energy(centiwattSeconds: capture.energyCentiwattSeconds))",
                     "Elapsed time \(DisplayFormatter.shortDuration(seconds: capture.lastSample.timeIntervalSince(capture.started)))"]
        var coverage: [String] = []
        if capture.leadingBreak { coverage.append("uncovered beginning") }
        if capture.trailingBreak { coverage.append("uncovered end") }
        if capture.intervalGap { coverage.append("interrupted intervals") }
        parts.append(coverage.isEmpty ? "Coverage continuous" : "Coverage: " + coverage.joined(separator: ", "))
        if preview?.omittedPrefix == true { parts.append("Recent curve preview") }
        if let stats {
            parts.append("Observed time \(DisplayFormatter.shortDuration(seconds: stats.observedSeconds))")
            if stats.meetsMinimums {
                if let peak = stats.peakCentiwatts { parts.append("Highest reading \(DisplayFormatter.watts(centi: peak))") }
                if let median = stats.p50 { parts.append("Median \(DisplayFormatter.watts(centi: median))") }
                parts.append("Holding full \(DisplayFormatter.shortDuration(seconds: stats.holdingSeconds)), Full speed \(DisplayFormatter.shortDuration(seconds: stats.fullSpeedSeconds)), Tapering \(DisplayFormatter.shortDuration(seconds: stats.taperingSeconds))")
            }
        }
        return parts.joined(separator: ". ")
    }
    func name(_ capture: HistoryCapture) -> String {
        let id: UUID?
        switch capture.assignment { case .manual(let value, _), .automatic(let value), .guessed(let value): id = value; case .untouched, .unassigned: id = nil }
        let fallback = capture.key.map { catalog.catalog.label(for: .identified(vendorID: $0.vendorID, productID: $0.productID, brandClass: nil, modelCode: nil)) ?? $0.catalogKey } ?? "Unidentified device"
        let label = id.flatMap { id in browser.devices.first(where: { $0.id == id })?.name } ?? fallback
        if case .guessed = capture.assignment { return label + " (guessed)" }
        return label
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if authorized, let capture = browser.capture, capture.ended == nil, capture.port == port {
                VStack(alignment: .leading, spacing: 5) {
                    if let preview = browser.preview {
                        if preview.omittedPrefix { Text("Recent curve preview").foregroundStyle(.secondary) }
                        HistoryCurveView(preview: preview, capture: capture, height: 70, showPreviewLabel: false).accessibilityHidden(true)
                    }
                    if let stats = browser.stats { HistoryBandsView(stats: stats) }
                    Text("\(DisplayFormatter.energy(centiwattSeconds: capture.energyCentiwattSeconds)) · \(DisplayFormatter.shortDuration(seconds: capture.lastSample.timeIntervalSince(capture.started))) · \(capture.leadingBreak || capture.trailingBreak || capture.intervalGap ? "Readings interrupted" : "Coverage: continuous")")
                    if let stats = browser.stats {
                        Text("Observed time: \(DisplayFormatter.shortDuration(seconds: stats.observedSeconds))")
                        if stats.meetsMinimums, let peak = stats.peakCentiwatts, let median = stats.p50 {
                            Text("Highest reading: \(DisplayFormatter.watts(centi: peak)) · Median: \(DisplayFormatter.watts(centi: median))")
                        }
                    }
                }.accessibilityHidden(true)
                    .background(HistoryAccessibleSummary(text: accessibilitySummary(capture, stats: browser.stats, preview: browser.preview)).allowsHitTesting(false))
                Menu("Which device? \(name(capture))") {
                    Button("None") { assign(nil, capture: capture) }
                    ForEach(browser.devices, id: \.id) { device in Button(device.name) { assign(device.id, capture: capture) } }
                    Button("New device…") { openSession(capture, focus: true) }
                }.disabled(browser.mutationPending)
                if let error = browser.mutationError { Text(error).foregroundStyle(.red) }
            }
            if authorized && !model.earlier.isEmpty {
                Text("Earlier on \(port.label)").foregroundStyle(.secondary)
                ForEach(model.earlier, id: \.id) { capture in
                    Button { openSession(capture, focus: false) } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(name(capture)) · \(capture.started.formatted(.relative(presentation: .named))) \(capture.started.formatted(date: .omitted, time: .shortened)) · \(DisplayFormatter.shortDuration(seconds: capture.lastSample.timeIntervalSince(capture.started))) · \(DisplayFormatter.energy(centiwattSeconds: capture.energyCentiwattSeconds))")
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.borderless)
                }
            }
            Button("Show history", action: openPort).disabled(!portRouteAuthorized)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
    }
    func openSession(_ capture: HistoryCapture, focus: Bool) {
        guard authorized, browser.capture?.id == capture.id || model.earlier.contains(where: { $0.id == capture.id }) else { return }
        openHistory(.session(id: capture.id, fallbackPort: port, focusNewDevice: focus))
    }
    func openPort() { guard portRouteAuthorized else { return }; openHistory(.port(port)) }
    private func assign(_ device: UUID?, capture: HistoryCapture) {
        guard authorized, let charger = browser.charger, charger == monitor.appState.charger?.serial else { return }
        Task {
            guard authorized, charger == monitor.appState.charger?.serial, browser.capture?.id == capture.id else { return }
            _ = await browser.assign(device)
        }
    }
}
