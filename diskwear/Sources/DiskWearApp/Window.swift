import DiskWearCLI
import DiskWearCore
import SwiftUI

typealias DriveObservation = DiskWearCore.Observation

extension Color {
  static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return NSColor(
          srgbRed: CGFloat(value >> 16) / 255, green: CGFloat(value >> 8 & 255) / 255,
          blue: CGFloat(value & 255) / 255, alpha: 1)
      })
  }
  static let graphite = adaptive(0x202C36, 0xE4EDF5)
  static let ocean = adaptive(0x216D91, 0x79CDEF)
  static let iris = adaptive(0x7956B3, 0xC7A6FA)
  static let copper = adaptive(0xA24406, 0xFFBA68)
}

struct CaptureView: View {
  @State private var model: Workspace
  @Environment(\.scenePhase) private var phase
  @FocusState private var focus: Destination?
  let didRefresh: @MainActor () -> Void
  let inspect: Bool

  init(
    collector: Collector = CLI.collector(), model: Workspace? = nil,
    didRefresh: @escaping @MainActor () -> Void = {}
  ) {
    let workspace = model ?? Workspace(collector)
    if model == nil { workspace.message = DiskWearWindow.startupError ?? "" }
    _model = State(initialValue: workspace)
    self.didRefresh = didRefresh
    inspect = model == nil
  }

  var body: some View {
    @Bindable var model = model
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 7) {
        Label("Disk Wear", systemImage: "internaldrive.fill")
          .font(.title3.weight(.semibold)).padding(.bottom, 16).padding(.leading, 8)
        ForEach(Destination.allCases, id: \.self) { section in
          Button {
            model.navigate(section)
            focus = section
          } label: {
            HStack {
              Image(systemName: section.symbol).frame(width: 20)
              Text(section.rawValue.capitalized)
              Spacer()
            }.padding(8).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .focused($focus, equals: section)
          .overlay {
            if focus == section {
              RoundedRectangle(cornerRadius: 8).stroke(Color.ocean, lineWidth: 2)
            }
          }
          .background(
            model.destination == section ? Color.ocean.opacity(0.16) : .clear,
            in: RoundedRectangle(cornerRadius: 8)
          )
          .accessibilityAddTraits(model.destination == section ? .isSelected : [])
          .keyboardShortcut(section.key)
        }
        Spacer()
        Text("Version \(diskWearVersion)").font(.caption).foregroundStyle(.secondary).padding(8)
      }.padding(.horizontal, 10).padding(.vertical, 20).frame(width: 160)
        .background(.regularMaterial)
      Divider()
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Text(model.destination.rawValue.capitalized).font(.title2.weight(.semibold))
          Spacer()
          if model.busy || model.applying { ProgressView().controlSize(.small) }
          ScheduleIndicator(
            collector: model.collector,
            settings: {
              model.navigate(.settings)
              model.pane = "Collection"
            }, changed: model.scheduleChanged
          ).id(model.statusID)
          Button {
            model.reload()
          } label: {
            Image(systemName: "arrow.clockwise")
          }
          .help("Reload saved data").keyboardShortcut("r").accessibilityLabel("Reload saved data")
        }.padding(.horizontal, 22).padding(.vertical, 14)
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            if !model.problem.isEmpty {
              Label(model.problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(
                .red)
              HStack {
                Button("Retry") { model.reload() }
                Button("Repair settings in Finder") {
                  reveal(model.collector.stateDirectory.appending(path: "Settings.json"))
                }
              }
              Text(
                "Restore valid settings from a trusted backup. Reopen Disk Wear to resume interrupted work."
              )
            }
            if !model.message.isEmpty {
              HStack(alignment: .top) {
                Text(model.message).textSelection(.enabled).fixedSize(
                  horizontal: false, vertical: true)
                Spacer()
                Button("Dismiss") { model.message = "" }
              }
            }
            switch model.destination {
            case .overview: Overview(model: model)
            case .history: Browser(model: model)
            case .events, .wear: Events(model: model)
            case .settings: Preferences(model: model)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading).padding(22)
        }.id(model.destination)
      }.frame(maxWidth: .infinity)
    }
    .disabled(model.busy)
    .frame(minWidth: 780, minHeight: 540)
    .background(Color(nsColor: .windowBackgroundColor))
    .foregroundStyle(Color.graphite)
    .preferredColorScheme(model.appearance)
    .task { if inspect { await model.collector.requestNotifications() } }
    .task(id: phase) {
      if inspect, !model.started || phase == .active, !model.busy, !model.applying {
        await model.refresh()
        didRefresh()
      }
    }
    .alert(
      model.approval?.title ?? "",
      isPresented: Binding(
        get: { model.approval != nil }, set: { if !$0 { model.approval = nil } }),
      presenting: model.approval
    ) { item in
      Button("Cancel", role: .cancel) {}
      Button("Confirm") { model.approve(item) }
    } message: { item in
      Text(item.details)
    }
  }
}

@MainActor func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

func amount(_ n: Double?) -> String {
  n?.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(0...3))) ?? "Unknown"
}

struct Overview: View {
  @Bindable var model: Workspace

  var activeRow: HistoryRow? {
    let active = model.history?.stamp.last ?? nil
    return model.history?.rows.last { $0.series == active }
  }

  var health: (ok: Bool, text: String)? {
    let saved = activeRow?.telemetry
    guard let passed = model.live?.passed ?? saved?.passed else { return nil }
    let mask = model.live.map { Int($0.warning) } ?? saved?.warning ?? 0
    let alerts = model.live.map { Int($0.alerts) } ?? saved?.alerts ?? 0
    var warnings: [String] = []
    if !passed { warnings.append("SMART failed") }
    if mask != 0 { warnings.append("NVMe warning \(mask)") }
    if alerts != 0 { warnings.append("smartctl alerts \(alerts)") }
    return (warnings.isEmpty, warnings.isEmpty ? "SMART passed" : warnings.joined(separator: " · "))
  }

  var body: some View {
    let active = model.history?.stamp.last ?? nil
    let row = activeRow
    let value = model.live
    let age = value == nil ? row?.instant.map(Date.init(timeIntervalSince1970:)) : model.checked
    let wear = value?.percentageUsed ?? row?.wear?.percent
    let spare = value == nil ? row?.telemetry?.spare : value?.spare.map(Int.init)
    let written = value?.written ?? row?.written
    VStack(alignment: .leading, spacing: 10) {
      Text(
        value.map { "\($0.model) · \(amount(Double($0.capacity)/1e9)) GB" }
          ?? active.flatMap { model.history?.devices[$0] } ?? "Startup disk"
      ).font(.title.weight(.medium))
      if let age, let health {
        HStack {
          Image(systemName: health.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(health.ok ? Color.green : .red).accessibilityHidden(true)
          Text(health.text)
          TimelineView(.periodic(from: .now, by: 60)) { context in
            HStack(spacing: 5) {
              if context.date.timeIntervalSince(age) > 86400 {
                Image(systemName: "clock.badge.exclamationmark.fill").foregroundStyle(.orange)
                  .accessibilityLabel("Stale")
              }
              Text(
                "\(value == nil ? "Recorded" : "Checked") \(age.formatted(.relative(presentation:.named)))"
              )
            }
          }
        }
      } else {
        Text(
          model.history?.rows.isEmpty == false
            ? "Imported history is available. Capture to review whether this drive belongs to it."
            : "Refresh to inspect the drive. Capture saves the first reading.")
      }
      HStack {
        TextField("Optional capture note", text: $model.captureNote)
        Button("Refresh drive") { Task { await model.observe(capture: false) } }
        Button("Capture") { Task { await model.observe(capture: true) } }.buttonStyle(
          .borderedProminent)
      }
      if let failure = model.failure {
        Text(
          "Manual capture failed \(Date(timeIntervalSince1970:failure.instant).formatted()) · \(failure.explanation) · Attempts \(failure.count.groupedNumber)"
        )
      }
      if model.pending != nil {
        Button("Review pending drive change") {
          model.navigate(.settings)
          model.pane = "Collection"
        }
      }
      Divider().padding(.vertical, 4)
      HStack {
        Metric(
          label: "Lifetime writes",
          value: written.flatMap(UInt128.init).map { amount($0.gb / 1000) + " TB" } ?? "Unknown")
        Divider()
        Metric(label: "Endurance used", value: wear.map { "\($0)%" } ?? "Unknown", color: .iris)
        Divider()
        Metric(
          label: "Available spare", value: spare.map { "\($0)%" } ?? "Unknown", color: .graphite)
      }
    }
    if let report = model.overviewReport {
      if value != nil || !model.filters.series.isEmpty {
        Text(
          "Saved activity and events · \(active.flatMap { model.history?.devices[$0] } ?? "All series") · \(report.scope)"
        )
        .font(.callout).textSelection(.enabled)
      }
      Timeline(report: report, plot: model.overviewPlot, unit: model.unit)
      Divider()
      HStack {
        Text("Recent events").font(.headline)
        Spacer()
        Button("Show events") { model.navigate(.events, fromOverview: true) }
      }
      if report.events.isEmpty {
        Text("No events in this period. Change the range in History.").foregroundStyle(.secondary)
      }
      ForEach(report.events.suffix(3).reversed()) { EventLine(event: $0) }
    }
  }
}

struct Metric: View {
  let label, value: String
  var color: Color = .ocean
  var body: some View {
    VStack(alignment: .trailing, spacing: 5) {
      Text(label).foregroundStyle(.secondary)
      Text(value).foregroundStyle(color).font(.title2.weight(.medium)).monospacedDigit()
    }.frame(maxWidth: .infinity, alignment: .trailing).padding(.horizontal, 8)
      .accessibilityElement(children: .combine)
  }
}
