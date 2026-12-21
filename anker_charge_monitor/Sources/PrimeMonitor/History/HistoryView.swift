import Charts
import SwiftUI
import PrimeMonitorCore

struct HistoryView: View {
    static let digestRowFont: Font = .body
    static let digestHeaderFont: Font = .subheadline
    struct SessionAuthority {
        let session: UUID, charger: String, context: UUID, dataset: Int
        @MainActor func valid(monitor: MonitorController, model: HistoryBrowserModel, recorder: ChargeHistoryRecorder) -> Bool {
            model.selectedSession == session && model.capture?.id == session && model.charger == charger && monitor.appState.charger?.serial == charger && model.contextRevision == context && recorder.datasetGeneration == dataset && !recorder.clearing
        }
    }
    @MainActor static func assignmentAction(_ device: UUID?, authority: SessionAuthority, monitor: MonitorController, model: HistoryBrowserModel, recorder: ChargeHistoryRecorder) -> (@MainActor () async -> Bool)? {
        guard authority.valid(monitor: monitor, model: model, recorder: recorder) else { return nil }
        return {
            guard authority.valid(monitor: monitor, model: model, recorder: recorder) else { return false }
            return await model.assign(device, session: authority.session, charger: authority.charger, resultAuthority: { authority.valid(monitor: monitor, model: model, recorder: recorder) })
        }
    }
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
    @State private var editDataset: Int?
    @State private var editSession: UUID?
    @State private var editorID = UUID()
    @FocusState private var nameFocused: Bool
    enum Editor: Equatable { case create, rename(UUID) }
    private var interval: DateInterval { model.window.span }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let warning = recorder.warning { InlineWarning(message: warning) }
            if let problem = monitor.historyRangeProblem { InlineWarning(message: problem) }
            HStack {
                Picker("Browse", selection: Binding(get: { model.mode }, set: { mode in Task { await model.changeFilters(mode: mode, now: model.now) } })) {
                    ForEach(HistoryMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(width: 220)
                Spacer()
                Picker("Range", selection: Binding(get: { model.range }, set: { range in Self.rememberRange(range, monitor: monitor); Task { await model.changeFilters(port: model.port, range: range, now: model.now) } })) {
                    Text(model.label(for: .day)).tag(HistoryRange.day); Text(model.label(for: .week)).tag(HistoryRange.week)
                    Divider()
                    Text(model.label(for: .thisMonth)).tag(HistoryRange.thisMonth)
                    ForEach(model.menuMonths, id: \.self) { month in Text(model.label(for: .month(month))).tag(HistoryRange.month(month)) }
                    Divider()
                    Text(model.label(for: .all)).tag(HistoryRange.all)
                }.fixedSize()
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
            .onChange(of: model.renameRequest) { _, device in if let device { editorID = UUID(); editing = .rename(device.id); editContext = model.contextRevision; editCharger = model.charger; editDataset = recorder.datasetGeneration; editSession = nil; draft = device.name; nameFocused = true; model.renameRequest = nil } }
            .onChange(of: monitor.appState.charger?.serial) { _, serial in Task { await model.open(nil, charger: serial, now: model.now) } }
            .onChange(of: recorder.revision) { _, _ in Task { await model.refresh(); if let id = model.selectedSession { await model.select(id) } } }
            .sheet(item: Binding(get: { model.splitEditor }, set: { _ in })) { editor in
                HistorySplitSheet(model: model, editor: editor)
            }
            .onChange(of: recorder.clearing) { _, clearing in
                if clearing, let editor = model.splitEditor { model.dismissSplit(editor) }
            }
            .alert(item: $model.confirmation) { item in
                switch item.action {
                case .delete: Alert(title: Text(item.title), primaryButton: .destructive(Text("Delete")) { if let action = Self.consumeConfirmation(item, monitor: monitor, model: model) { Task { _ = await action() } } }, secondaryButton: .cancel { model.cancelConfirmation(item) })
                case .merge: Alert(title: Text(item.title), primaryButton: .destructive(Text("Merge")) { if let action = Self.consumeConfirmation(item, monitor: monitor, model: model) { Task { _ = await action() } } }, secondaryButton: .cancel { model.cancelConfirmation(item) })
                }
            }
    }
    @MainActor static func rememberRange(_ range: HistoryRange, monitor: MonitorController) {
        if let preference = range.preference { monitor.setHistoryRange(preference) }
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
            if model.window.endsNow { RuleMark(x: .value("Now", interval.end)).foregroundStyle(.secondary) }
        }.chartXScale(domain: interval.start...max(interval.end, interval.start.addingTimeInterval(1)))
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
        if model.sessions.contains(where: \.hasGaps) { Text("▲ Interrupted readings (timing not shown)").font(.caption).foregroundStyle(.secondary) }
        if let preview = model.preview, preview.segments.count > 1 { Text("Hatching: readings interrupted").font(.caption).foregroundStyle(.secondary) }
        if model.preview?.omittedPrefix == true { Text("Earlier span omitted from preview").font(.caption).foregroundStyle(.secondary) }
        }
    }
    private var deviceDigest: some View {
        VStack(alignment: .leading) {
            Text("Devices").font(.headline)
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    GridRow {
                        Text("Name").lineLimit(1).fixedSize()
                        Text("Sessions").lineLimit(1).fixedSize().gridColumnAlignment(.trailing)
                        Text("Energy").lineLimit(1).fixedSize().gridColumnAlignment(.trailing)
                        Text("Last seen").lineLimit(1).fixedSize()
                        Text("").lineLimit(1).fixedSize()
                    }.font(Self.digestHeaderFont).foregroundStyle(.secondary)
                    ForEach(model.digest, id: \.device?.id) { group in
                        GridRow {
                            Button {
                                let filter = group.device.map { HistoryDeviceFilter.device($0.id) } ?? .unassigned
                                Task { await model.changeFilters(mode: .devices, device: filter, now: model.now) }
                            } label: {
                                Text(group.device?.name ?? "Unassigned").lineLimit(1).truncationMode(.tail)
                            }.buttonStyle(.link).help(group.device?.name ?? "Unassigned")
                            Text("\(group.aggregate.sessionCount)").monospacedDigit().lineLimit(1).fixedSize().gridColumnAlignment(.trailing)
                            Text(DisplayFormatter.energy(centiwattSeconds: group.aggregate.energyCentiwattSeconds)).monospacedDigit().lineLimit(1).fixedSize().gridColumnAlignment(.trailing)
                            Text(group.aggregate.lastSeen.map(model.lastSeenLabel) ?? "—").lineLimit(1).fixedSize()
                            if let device = group.device {
                                Menu {
                                    Button("Rename…") { model.requestRename(device) }
                                    Menu("Merge into…") { ForEach(model.devices.filter { $0.id != device.id }, id: \.id) { target in Button(target.name) { model.requestConfirmation(.merge(device, target)) } } }
                                    Button("Delete device…") { model.requestConfirmation(.delete(device)) }
                                } label: { Image(systemName: "ellipsis.circle") }
                                    .menuStyle(.borderlessButton).help("Actions for \(device.name)").accessibilityLabel("Actions for \(device.name)").disabled(model.mutationPending).lineLimit(1).fixedSize()
                            } else { Text("").lineLimit(1).fixedSize() }
                        }.font(Self.digestRowFont)
                    }
                }
            }.frame(maxHeight: 220)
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
                    LabeledContent("Name", value: Self.assignedName(capture.assignment, devices: model.devices))
                    LabeledContent("Estimated energy", value: DisplayFormatter.energy(centiwattSeconds: capture.energyCentiwattSeconds))
                    LabeledContent("Elapsed time", value: DisplayFormatter.shortDuration(seconds: capture.lastSample.timeIntervalSince(capture.started)))
                    Text(capture.leadingBreak || capture.trailingBreak || capture.intervalGap ? "Readings interrupted" : "Coverage: continuous").foregroundStyle(.secondary)
                    if !capture.curveRetained { Text("Power curve no longer kept.") }
                    else if let preview = model.preview { HistoryCurveView(preview: preview, capture: capture) }
                    if let stats = model.stats {
                        LabeledContent("Observed time", value: DisplayFormatter.shortDuration(seconds: stats.observedSeconds))
                        if stats.meetsMinimums {
                            if let peak = stats.peakCentiwatts { LabeledContent("Highest reading", value: DisplayFormatter.watts(centi: peak)) }
                            if let median = stats.p50 { LabeledContent("Median", value: DisplayFormatter.watts(centi: median)) }
                            if let p25 = stats.p25 { LabeledContent("P25", value: DisplayFormatter.watts(centi: p25)) }
                            if let p75 = stats.p75 { LabeledContent("P75", value: DisplayFormatter.watts(centi: p75)) }
                            HistoryBandsView(stats: stats)
                        }
                    }
                    deviceMenu(capture: capture)
                    splitControl(capture)
                    if case .guessed = capture.assignment { Text("(guessed)").foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        } else { Text("Select a session.").foregroundStyle(.secondary) }
    }
    @ViewBuilder private func splitControl(_ capture: HistoryCapture) -> some View {
        let authority = SessionAuthority(session: capture.id, charger: model.charger ?? "", context: model.contextRevision, dataset: recorder.datasetGeneration)
        let problem = model.splitExclusion ?? capture.splitProblem(now: model.now)
        let busy = editing != nil || model.mutationPending || model.confirmation != nil || model.focusRequest != nil
        Button("Split Session…") {
            guard editing == nil else { return }
            model.beginSplit(capture, authority: authority, monitor: monitor)
        }.disabled(problem != nil || busy || !authority.valid(monitor: monitor, model: model, recorder: recorder))
        if let problem { Text(problem.rawValue).font(.caption).foregroundStyle(.secondary) }
        else if busy { Text("Finish the current edit first.").font(.caption).foregroundStyle(.secondary) }
    }
    private func deviceMenu(capture: HistoryCapture) -> some View {
        let authority = SessionAuthority(session: capture.id, charger: model.charger ?? "", context: model.contextRevision, dataset: recorder.datasetGeneration)
        return Menu("Which device?") {
            Button("None") { if let action = Self.assignmentAction(nil, authority: authority, monitor: monitor, model: model, recorder: recorder) { Task { _ = await action() } } }
            ForEach(model.devices, id: \.id) { device in Button(device.name) { if let action = Self.assignmentAction(device.id, authority: authority, monitor: monitor, model: model, recorder: recorder) { Task { _ = await action() } } } }
            Button("New device…") { if authority.valid(monitor: monitor, model: model, recorder: recorder) { beginCreate(authority) } }
        }.disabled(model.mutationPending)
    }
    private var nameEditor: some View {
        VStack(alignment: .leading) {
            TextField("Name", text: $draft).focused($nameFocused).onSubmit { submitName() }
                .onExitCommand { editing = nil; draft = ""; nameFocused = false }
            Text("Press Return to save, or Escape to cancel.").font(.caption).foregroundStyle(.secondary)
        }.disabled(model.mutationPending)
    }
    private func beginCreate(_ authority: SessionAuthority? = nil) {
        guard let session = authority?.session ?? model.capture?.id, let charger = authority?.charger ?? model.charger else { return }
        let scope = authority ?? SessionAuthority(session: session, charger: charger, context: model.contextRevision, dataset: recorder.datasetGeneration)
        guard scope.valid(monitor: monitor, model: model, recorder: recorder) else { return }
        editorID = UUID(); editing = .create; editContext = scope.context; editCharger = scope.charger; editDataset = scope.dataset; editSession = scope.session; draft = ""; nameFocused = true
    }
    static func assignedName(_ assignment: HistoryAssignment, devices: [HistoryDevice]) -> String {
        let id: UUID?
        switch assignment { case .manual(let value, _), .automatic(let value), .guessed(let value): id = value; case .untouched, .unassigned: id = nil }
        return id.flatMap { id in devices.first(where: { $0.id == id })?.name } ?? "Unassigned"
    }
    private func reasonText(_ reason: HistoryCloseReason) -> String {
        switch reason { case .unplugged: "Unplugged"; case .gap: "Readings interrupted"; case .monitoringReset: "Monitoring stopped"; case .recordingOff: "Recording turned off"; case .readingLimit: "Session length limit reached"; case .manualSplit: "Split manually"; case .suspectedSwap: "Possible device change" }
    }
    private func submitName() {
        guard let editing, let context = editContext, let charger = editCharger, let dataset = editDataset,
              context == model.contextRevision, charger == model.charger, charger == monitor.appState.charger?.serial, dataset == recorder.datasetGeneration, !recorder.clearing else { return }
        let submitted = draft, identity = editorID, session = editSession
        Task {
            guard context == model.contextRevision, charger == model.charger, charger == monitor.appState.charger?.serial, dataset == recorder.datasetGeneration, !recorder.clearing, identity == editorID, self.editing == editing, draft == submitted else { return }
            let saved: Bool
            switch editing { case .create:
                guard let session, model.selectedSession == session, model.capture?.id == session else { return }
                saved = await model.createDevice(name: submitted, session: session, charger: charger, resultAuthority: { identity == editorID && self.editing == editing && draft == submitted && charger == monitor.appState.charger?.serial })
            case .rename(let id): saved = await model.rename(id, name: submitted, resultAuthority: { identity == editorID && self.editing == editing && draft == submitted && charger == monitor.appState.charger?.serial }) }
            guard identity == editorID, self.editing == editing, draft == submitted, context == model.contextRevision, charger == model.charger, charger == monitor.appState.charger?.serial, dataset == recorder.datasetGeneration, !recorder.clearing else { return }
            if saved { self.editing = nil; draft = ""; nameFocused = false }
            else { nameFocused = false; await Task.yield(); if self.editing == editing && editorID == identity && draft == submitted && context == model.contextRevision && charger == model.charger && charger == monitor.appState.charger?.serial && dataset == recorder.datasetGeneration && !recorder.clearing { nameFocused = true } }
        }
    }
    private func color(_ id: UUID?) -> Color {
        guard let id else { return .gray }
        let colors: [Color] = [.blue, .orange, .purple, .teal, .pink, .indigo, .brown, .mint]
        return colors[id.uuidString.utf8.reduce(0) { ($0 + Int($1)) % colors.count }]
    }
}

struct HistorySplitSheet: View {
    let model: HistoryBrowserModel
    let editor: HistorySplitEditor
    var announce: @MainActor (String) -> Void = PanelView.postAnnouncement
    private var capture: HistoryCapture { editor.expected }

    static func timestamp(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day().hour().minute().second().secondFraction(.fractional(3)).timeZone(.iso8601(.long)))
    }
    private func reading(_ point: HistoryReading) -> String {
        "\(Self.timestamp(point.at)) · \(DisplayFormatter.watts(centi: point.powerCenti))"
    }
    var selectionText: String {
        guard let pair = editor.pair else { return "Choose the first reading of the later session." }
        return "Earlier ends  \(reading(pair.earlier))\nLater starts  \(reading(pair.later))"
    }
    var limits: String {
        guard let page = editor.page else { return "" }
        var labels = [String]()
        if page.older == nil { labels.append("Oldest page") }
        if page.newer == nil { labels.append("Newest page") }
        if !editor.hasStep(false) { labels.append("First possible cut") }
        if !editor.hasStep(true) { labels.append("Last possible cut") }
        return labels.joined(separator: ". ")
    }
    private func attribution(_ side: SplitSide) -> String {
        let assignment = capture.splitAssignment(for: side, placement: editor.placement)
        let name = HistoryView.assignedName(assignment, devices: model.devices)
        let usb = editor.placement == side ? capture.key?.catalogKey : nil
        let trains: Bool
        if case .manual = assignment { trains = usb != nil } else { trains = false }
        return "\(name) · \(usb ?? "No USB ID") · \(trains ? "Can train future names" : "Won’t train future names")"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Split Session · \(capture.port.label)").font(.title2.bold())
            if let page = editor.page {
                HStack {
                    Button("Older") { if let cursor = page.older { editor.load(cursor) } }.disabled(page.older == nil)
                    Text("\(Self.timestamp(page.points[0].at)) – \(Self.timestamp(page.points.last!.at))")
                        .font(.caption).frame(maxWidth: .infinity)
                    Button("Newer") { if let cursor = page.newer { editor.load(cursor) } }.disabled(page.newer == nil)
                }.disabled(editor.busy)
                HistoryCurveView(preview: page.preview, capture: capture, height: 170, showPreviewLabel: false,
                                 cut: editor.pair?.later.at, choose: editor.choose)
                HStack {
                    Button("Previous reading") { editor.step(false) }.keyboardShortcut(.leftArrow, modifiers: []).disabled(!editor.canStep(false))
                    Button("Next reading") { editor.step(true) }.keyboardShortcut(.rightArrow, modifiers: []).disabled(!editor.canStep(true))
                    Text("Click the curve or use ← and →. The first point is for context.").font(.caption).foregroundStyle(.secondary)
                }
                Text(selectionText).monospacedDigit().lineLimit(2, reservesSpace: true)
                    .accessibilityHint(limits)
                if let problem = editor.problem { Text(problem.rawValue).foregroundStyle(.red) }
                Divider()
                if let key = capture.key {
                    HStack {
                        Text("Which session keeps USB ID \(key.catalogKey)?")
                        ForEach(SplitSide.allCases, id: \.self) { side in
                            Button {
                                editor.placement = side
                            } label: {
                                Label(side.rawValue, systemImage: editor.placement == side ? "checkmark.circle.fill" : "circle")
                            }.accessibilityAddTraits(editor.placement == side ? .isSelected : [])
                        }
                    }.disabled(editor.busy)
                }
                if capture.key == nil || editor.placement != nil {
                    ForEach(SplitSide.allCases, id: \.self) { side in
                        LabeledContent(side.rawValue, value: attribution(side))
                    }
                }
            } else if let error = editor.error {
                Text(error).foregroundStyle(.red)
                Button("Reload curve") { editor.load(.older(nil)) }
            } else { ProgressView("Loading readings…") }
            Divider()
            Text("No energy is counted between the two readings. You can’t undo this split or merge sessions.").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { model.dismissSplit(editor) }.keyboardShortcut(.cancelAction).disabled(model.mutationPending)
                let boundary = editor.pair?.later.at, placement = editor.placement
                Button("Confirm Split") {
                    model.confirmSplit(editor, boundary: boundary, placement: placement)
                }.disabled(!editor.canSubmit)
            }
        }.padding(20).frame(width: 680, alignment: .leading).interactiveDismissDisabled()
            .onChange(of: selectionText + limits) { _, _ in
                if editor.valid, !editor.busy, editor.page != nil { announce(selectionText + ". " + limits) }
            }
    }
}
