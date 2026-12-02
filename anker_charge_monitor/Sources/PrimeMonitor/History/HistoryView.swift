import Charts
import SwiftUI
import PrimeMonitorCore

struct HistoryView: View {
    @MainActor static func consumeConfirmation(_ request: HistoryConfirmationRequest, monitor: MonitorController, model: HistoryBrowserModel) -> (@MainActor () async -> Bool)? {
        guard let charger = model.charger, charger == monitor.appState.charger?.serial else { model.cancelConfirmation(request); return nil }
        guard let action = model.consumeConfirmation(request) else { return nil }
        return {
            guard charger == model.charger, charger == monitor.appState.charger?.serial else { return false }
            return await action()
        }
    }
    let monitor: MonitorController
    let recorder: ChargeHistoryRecorder
    @Bindable var model: HistoryBrowserModel
    @State private var draft = ""
    @State private var editing: Editor?
    @State private var editContext: UUID?
    @State private var editCharger: String?
    @FocusState private var nameFocused: Bool
    enum Editor: Equatable { case create, rename(UUID) }
    private var interval: DateInterval { model.range.interval(ending: model.now) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let warning = recorder.warning { InlineWarning(message: warning) }
            HStack {
                Picker("Browse", selection: Binding(get: { model.mode }, set: { mode in Task { await model.changeFilters(mode: mode, now: model.now) } })) {
                    ForEach(HistoryMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(width: 220)
                Spacer()
                Picker("Range", selection: Binding(get: { model.range }, set: { range in Task { await model.changeFilters(port: model.port, range: range, now: model.now) } })) {
                    Text("24 hours").tag(HistoryRange.day); Text("7 days").tag(HistoryRange.week)
                    Text("30 days").tag(HistoryRange.curves); Text("90 days").tag(HistoryRange.summaries)
                }.frame(width: 180)
            }
            if model.charger == nil { ContentUnavailableView("No charger selected.", systemImage: "powerplug") }
            else if !recorder.available { ContentUnavailableView("Charging history is unavailable.", systemImage: "externaldrive.badge.exclamationmark") }
            else {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        if model.mode == .ports { portPicker; timeline }
                        else { deviceDigest }
                        if model.sessions.isEmpty { Text("No sessions in this range.").foregroundStyle(.secondary) }
                        else { sessionList }
                        HStack {
                            Button("Newer sessions") { Task { await model.newer() } }.disabled(!model.canGoNewer)
                            Button("Earlier sessions") { Task { await model.older() } }.disabled(model.sessions.count < HistoryPolicy.windowPageSize)
                        }.controlSize(.small)
                    }.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    Divider()
                    detail.frame(minWidth: 290, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            if editing != nil { nameEditor }
            if let error = model.mutationError { Text(error).foregroundStyle(.red) }
        }.padding(20)
            .onChange(of: model.selectedSession) { _, _ in editing = nil; draft = ""; nameFocused = false }
            .onChange(of: model.closeRevision) { _, _ in editing = nil; draft = ""; nameFocused = false }
            .onChange(of: model.contextRevision) { _, _ in editing = nil; draft = ""; nameFocused = false }
            .onAppear { if model.consumeFocusRequest() { beginCreate() } }
            .onChange(of: model.focusRequest) { _, _ in if model.consumeFocusRequest() { beginCreate() } }
            .onChange(of: model.renameRequest) { _, device in if let device { editing = .rename(device.id); editContext = model.contextRevision; editCharger = model.charger; draft = device.name; nameFocused = true; model.renameRequest = nil } }
            .onChange(of: monitor.appState.charger?.serial) { _, serial in Task { await model.open(nil, charger: serial, now: model.now) } }
            .onChange(of: recorder.revision) { _, _ in Task { await model.refresh(); if let id = model.selectedSession { await model.select(id) } } }
            .alert(item: $model.confirmation) { item in
                switch item.action {
                case .delete: Alert(title: Text(item.title), primaryButton: .destructive(Text("Delete")) { if let action = Self.consumeConfirmation(item, monitor: monitor, model: model) { Task { _ = await action() } } }, secondaryButton: .cancel { model.cancelConfirmation(item) })
                case .merge: Alert(title: Text(item.title), primaryButton: .destructive(Text("Merge")) { if let action = Self.consumeConfirmation(item, monitor: monitor, model: model) { Task { _ = await action() } } }, secondaryButton: .cancel { model.cancelConfirmation(item) })
                }
            }
    }
    private var portPicker: some View {
        Picker("Port", selection: Binding(get: { model.port?.rawValue ?? "all" }, set: { value in Task { await model.changeFilters(port: PortID(rawValue: value), now: model.now) } })) {
            Text("All ports").tag("all")
            ForEach(PortID.allCases, id: \.rawValue) { Text($0.label).tag($0.rawValue) }
        }.frame(maxWidth: 180)
    }
    private var timeline: some View {
        VStack(alignment: .leading, spacing: 3) {
        Chart {
            ForEach(model.sessions, id: \.id) { session in
                if let clipped = HistoryTimeline.clip(start: session.started, end: session.lastSample, to: interval) {
                    if clipped.duration == 0 {
                        PointMark(x: .value("Time", clipped.start), y: .value("Port", HistoryTimeline.lane(for: session.port))).foregroundStyle(color(session.device?.id))
                    } else {
                        RectangleMark(xStart: .value("Started", clipped.start), xEnd: .value("Ended", clipped.end), y: .value("Port", HistoryTimeline.lane(for: session.port)), height: 16)
                            .foregroundStyle(color(session.device?.id).opacity(session.curveRetained ? 0.8 : 0.15))
                            .lineStyle(StrokeStyle(lineWidth: session.curveRetained ? 0 : 1))
                    }
                    if let marker = HistoryTimeline.gapMarker(session, in: interval) {
                        PointMark(x: .value("Coverage indicator", marker), y: .value("Port", HistoryTimeline.lane(for: session.port)))
                            .symbol(.triangle).symbolSize(40).foregroundStyle(.primary)
                            .accessibilityLabel("Readings interrupted; location does not indicate gap timing")
                    }
                }
            }
            RuleMark(x: .value("Now", interval.end)).foregroundStyle(.secondary)
        }.chartXScale(domain: interval.start...interval.end)
            .chartYScale(domain: -0.5...5.5)
            .chartYAxis { AxisMarks(position: .leading, values: Array(0...5)) { value in
                AxisGridLine(); AxisValueLabel { if let lane = value.as(Int.self), let port = HistoryTimeline.port(at: Double(lane)) { Text(port.label) } }
            } }.frame(height: 155)
            .accessibilityLabel("Sessions by port")
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let anchor = proxy.plotFrame {
                        let frame = geometry[anchor]
                        Canvas { context, _ in
                            for session in model.sessions where !session.curveRetained {
                                guard let span = HistoryTimeline.clip(start: session.started, end: session.lastSample, to: interval),
                                      let x1 = proxy.position(forX: span.start), let x2 = proxy.position(forX: span.end),
                                      let y = proxy.position(forY: HistoryTimeline.lane(for: session.port)) else { continue }
                                let rect = CGRect(x: frame.minX + x1, y: frame.minY + y - 8, width: max(2, x2 - x1), height: 16)
                                context.stroke(Path(rect), with: .color(color(session.device?.id)), lineWidth: 1.5)
                            }
                            guard let capture = model.capture, let preview = model.preview,
                                  let lane = proxy.position(forY: HistoryTimeline.lane(for: capture.port)) else { return }
                            let segments = preview.segments
                            for (earlier, later) in zip(segments, segments.dropFirst()) {
                                guard let start = earlier.last?.at, let end = later.first?.at,
                                      let clipped = HistoryTimeline.clip(start: start, end: end, to: interval),
                                      let x1 = proxy.position(forX: clipped.start), let x2 = proxy.position(forX: clipped.end) else { continue }
                                let rect = CGRect(x: frame.minX + x1, y: frame.minY + lane - 8, width: max(1, x2 - x1), height: 16)
                                var gapContext = context
                                gapContext.clip(to: Path(rect))
                                var hatch = Path()
                                for x in stride(from: rect.minX - 16, through: rect.maxX + 16, by: 5) {
                                    hatch.move(to: CGPoint(x: x, y: rect.maxY)); hatch.addLine(to: CGPoint(x: x + 16, y: rect.minY))
                                }
                                gapContext.stroke(hatch, with: .color(.primary), lineWidth: 0.8)
                            }
                            for (enabled, date) in [(capture.leadingBreak, capture.started), (capture.trailingBreak, capture.lastSample)] where enabled && date >= interval.start && date <= interval.end {
                                guard let x = proxy.position(forX: date) else { continue }
                                var edge = Path(); edge.move(to: CGPoint(x: frame.minX + x, y: frame.minY + lane - 11)); edge.addLine(to: CGPoint(x: frame.minX + x, y: frame.minY + lane + 11))
                                context.stroke(edge, with: .color(.primary), style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
                            }
                        }.allowsHitTesting(false)
                        Color.clear.contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                                let x = value.location.x - frame.minX, y = value.location.y - frame.minY
                                guard let lane: Double = proxy.value(atY: y), let port = HistoryTimeline.port(at: lane) else { return }
                                if let hit = model.sessions.first(where: { session in
                                    guard session.port == port, let span = HistoryTimeline.clip(start: session.started, end: session.lastSample, to: interval),
                                          let first = proxy.position(forX: span.start), let last = proxy.position(forX: span.end) else { return false }
                                    return x >= first - 5 && x <= last + 5
                                }) {
                                    model.selectManually(hit.id)
                                }
                            })
                    }
                }
            }
        if model.capture?.leadingBreak == true || model.capture?.trailingBreak == true { Text("Uncovered edge").font(.caption).foregroundStyle(.secondary) }
        if model.sessions.contains(where: \.hasGaps) { Text("▲ Interrupted readings; marker does not show gap timing").font(.caption).foregroundStyle(.secondary) }
        if let preview = model.preview, preview.segments.count > 1 { Text("Hatching: readings interrupted").font(.caption).foregroundStyle(.secondary) }
        if model.preview?.omittedPrefix == true { Text("Earlier span omitted from preview").font(.caption).foregroundStyle(.secondary) }
        }
    }
    private var deviceDigest: some View {
        VStack(alignment: .leading) {
            Text("Devices").font(.headline)
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow { Text("Name"); Text("Sessions"); Text("Estimated energy"); Text("Last seen"); Text("") }.font(.caption).foregroundStyle(.secondary)
                    ForEach(model.digest, id: \.device?.id) { group in
                        GridRow {
                            Button(group.device?.name ?? "Unassigned") {
                                let filter = group.device.map { HistoryDeviceFilter.device($0.id) } ?? .unassigned
                                Task { await model.changeFilters(mode: .devices, device: filter, now: model.now) }
                            }.buttonStyle(.link)
                            Text("\(group.aggregate.sessionCount)").monospacedDigit()
                            Text(DisplayFormatter.energy(centiwattSeconds: group.aggregate.energyCentiwattSeconds)).monospacedDigit()
                            if let date = group.aggregate.lastSeen { Text(date.formatted(date: .abbreviated, time: .omitted)) } else { Text("—") }
                            if let device = group.device {
                                Menu {
                                    Button("Rename…") { model.requestRename(device) }
                                    Menu("Merge into…") { ForEach(model.devices.filter { $0.id != device.id }, id: \.id) { target in Button(target.name) { model.requestConfirmation(.merge(device, target)) } } }
                                    Button("Delete device…") { model.requestConfirmation(.delete(device)) }
                                } label: { Image(systemName: "ellipsis.circle") }
                                    .menuStyle(.borderlessButton).help("Actions for \(device.name)").accessibilityLabel("Actions for \(device.name)").disabled(model.mutationPending)
                            } else { Text("") }
                        }
                    }
                }.font(.caption)
            }.frame(maxHeight: 180)
            Button("All devices") { Task { await model.changeFilters(mode: .devices, device: .all, now: model.now) } }
        }
    }
    private var sessionList: some View {
        List(selection: Binding(get: { model.selectedSession }, set: { value in model.selectManually(value) })) {
            ForEach(model.sessions, id: \.id) { session in
                HStack {
                    Text(session.port.label); Text(session.device?.name ?? "Unassigned")
                    if session.hasGaps { Image(systemName: "exclamationmark.circle").help("Readings interrupted").accessibilityLabel("Readings interrupted") }
                    if !session.curveRetained { Image(systemName: "chart.xyaxis.line").help("Power curve no longer kept.").accessibilityLabel("Power curve no longer kept.") }
                    Spacer(); Text(session.started, style: .date); Text(session.started, style: .time)
                }.tag(session.id)
            }
        }.frame(minHeight: 130)
    }
    @ViewBuilder private var detail: some View {
        if let capture = model.capture {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(capture.port.label) · \(capture.started.formatted())").font(.headline)
                    Text(capture.ended.map { "Ended \($0.formatted())" } ?? "In progress")
                    if let reason = capture.reason { Text(reasonText(reason)).foregroundStyle(.secondary) }
                    if let key = capture.key { LabeledContent("USB ID", value: key.catalogKey) }
                    LabeledContent("Name", value: assignedName(capture.assignment))
                    LabeledContent("Estimated energy", value: DisplayFormatter.energy(centiwattSeconds: capture.energyCentiwattSeconds))
                    LabeledContent("Elapsed time", value: DisplayFormatter.shortDuration(seconds: capture.lastSample.timeIntervalSince(capture.started)))
                    Text(capture.leadingBreak || capture.trailingBreak || capture.intervalGap ? "Readings interrupted" : "Coverage: continuous").foregroundStyle(.secondary)
                    if !capture.curveRetained { Text("Power curve no longer kept.") }
                    else if let preview = model.preview { curve(preview) }
                    if let stats = model.stats {
                        LabeledContent("Observed time", value: DisplayFormatter.shortDuration(seconds: stats.observedSeconds))
                        if stats.meetsMinimums {
                            if let peak = stats.peakCentiwatts { LabeledContent("Highest reading", value: DisplayFormatter.watts(centi: peak)) }
                            if let median = stats.p50 { LabeledContent("Median", value: DisplayFormatter.watts(centi: median)) }
                            if let p25 = stats.p25 { LabeledContent("P25", value: DisplayFormatter.watts(centi: p25)) }
                            if let p75 = stats.p75 { LabeledContent("P75", value: DisplayFormatter.watts(centi: p75)) }
                            if stats.observedSeconds > 0 {
                                GeometryReader { geometry in
                                    HStack(spacing: 0) {
                                        Color.green.frame(width: geometry.size.width * stats.holdingSeconds / stats.observedSeconds)
                                        Color.accentColor.frame(width: geometry.size.width * stats.fullSpeedSeconds / stats.observedSeconds)
                                        Color.accentColor.opacity(0.4).frame(width: geometry.size.width * stats.taperingSeconds / stats.observedSeconds)
                                    }
                                }.frame(height: 7).accessibilityLabel("Time in charging bands")
                            }
                            Text("Holding full: \(DisplayFormatter.shortDuration(seconds: stats.holdingSeconds)) · Full speed: \(DisplayFormatter.shortDuration(seconds: stats.fullSpeedSeconds)) · Tapering: \(DisplayFormatter.shortDuration(seconds: stats.taperingSeconds))")
                        }
                    }
                    deviceMenu
                    if case .guessed = capture.assignment { Text("(guessed)").foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        } else { Text("Select a session.").foregroundStyle(.secondary) }
    }
    private func curve(_ preview: HistoryCurvePreview) -> some View {
        VStack(alignment: .leading) {
            if preview.omittedPrefix { Text("Recent curve preview").font(.caption).foregroundStyle(.secondary) }
            Chart {
                ForEach(Array(preview.segments.enumerated()), id: \.offset) { index, segment in
                    ForEach(segment, id: \.at) { point in
                        if segment.count == 1 { PointMark(x: .value("Time", point.at), y: .value("Power", Double(point.powerCenti) / 100)) }
                        else { LineMark(x: .value("Time", point.at), y: .value("Power", Double(point.powerCenti) / 100), series: .value("Segment", index)) }
                    }
                }
            }.chartYAxisLabel("W").foregroundStyle(Color.accentColor).frame(height: 120)
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        if let anchor = proxy.plotFrame {
                            let frame = geometry[anchor]
                            Canvas { context, _ in
                                for (earlier, later) in zip(preview.segments, preview.segments.dropFirst()) {
                                    guard let start = earlier.last?.at, let end = later.first?.at,
                                          let x1 = proxy.position(forX: start), let x2 = proxy.position(forX: end) else { continue }
                                    let rect = CGRect(x: frame.minX + x1, y: frame.minY, width: max(1, x2 - x1), height: frame.height)
                                    var gapContext = context; gapContext.clip(to: Path(rect))
                                    var hatch = Path()
                                    for x in stride(from: rect.minX - frame.height, through: rect.maxX, by: 8) {
                                        hatch.move(to: CGPoint(x: x, y: rect.maxY)); hatch.addLine(to: CGPoint(x: x + frame.height, y: rect.minY))
                                    }
                                    gapContext.stroke(hatch, with: .color(.secondary.opacity(0.45)), lineWidth: 0.7)
                                }
                                if let capture = model.capture {
                                    for (enabled, date) in [(capture.leadingBreak, capture.started), (capture.trailingBreak, capture.lastSample)] where enabled {
                                        guard let x = proxy.position(forX: date) else { continue }
                                        let point = CGPoint(x: frame.minX + x, y: frame.minY + frame.height / 2)
                                        context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)), with: .color(.primary))
                                    }
                                }
                            }.allowsHitTesting(false)
                        }
                    }
                }
            if preview.segments.count > 1 { Text("Hatching: readings interrupted").font(.caption).foregroundStyle(.secondary) }
            if model.capture?.leadingBreak == true || model.capture?.trailingBreak == true { Text("Dot: uncovered edge").font(.caption).foregroundStyle(.secondary) }
        }
    }
    private var deviceMenu: some View {
        Menu("Which device?") {
            Button("None") { Task { _ = await model.assign(nil) } }
            ForEach(model.devices, id: \.id) { device in Button(device.name) { Task { _ = await model.assign(device.id) } } }
            Button("New device…") { beginCreate() }
        }.disabled(model.mutationPending)
    }
    private var nameEditor: some View {
        VStack(alignment: .leading) {
            TextField("Name", text: $draft).focused($nameFocused).onSubmit { submitName() }
                .onExitCommand { editing = nil; draft = ""; nameFocused = false }
            Text("Press Return to save, or Escape to cancel.").font(.caption).foregroundStyle(.secondary)
        }.disabled(model.mutationPending)
    }
    private func beginCreate() { editing = .create; editContext = model.contextRevision; editCharger = model.charger; draft = ""; nameFocused = true }
    private func assignedName(_ assignment: HistoryAssignment) -> String {
        let id: UUID?
        switch assignment { case .manual(let value, _), .automatic(let value), .guessed(let value): id = value; case .untouched, .unassigned: id = nil }
        return id.flatMap { id in model.devices.first(where: { $0.id == id })?.name } ?? "Unassigned"
    }
    private func reasonText(_ reason: HistoryCloseReason) -> String {
        switch reason { case .unplugged: "Unplugged"; case .gap: "Readings interrupted"; case .monitoringReset: "Monitoring stopped"; case .recordingOff: "Recording turned off"; case .readingLimit: "Session length limit reached" }
    }
    private func submitName() {
        guard let editing, let context = editContext, let charger = editCharger,
              context == model.contextRevision, charger == model.charger, charger == monitor.appState.charger?.serial else { return }
        Task {
            guard context == model.contextRevision, charger == model.charger, charger == monitor.appState.charger?.serial else { return }
            let saved: Bool
            switch editing { case .create: saved = await model.createDevice(name: draft); case .rename(let id): saved = await model.rename(id, name: draft) }
            if saved { self.editing = nil; draft = ""; nameFocused = false }
            else { nameFocused = false; await Task.yield(); if self.editing == editing { nameFocused = true } }
        }
    }
    private func color(_ id: UUID?) -> Color {
        guard let id else { return .gray }
        let colors: [Color] = [.blue, .orange, .purple, .teal, .pink, .indigo, .brown, .mint]
        return colors[id.uuidString.utf8.reduce(0) { ($0 + Int($1)) % colors.count }]
    }
}
