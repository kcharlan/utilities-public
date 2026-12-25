import Charts
import DiskWearCore
import SwiftUI

extension ReportEvent {
  var dateText: String {
    if let dateLabel { return dateLabel }
    let reportingZone = zone.flatMap(TimeZone.init(identifier:)) ?? .current
    return position?.formatted(Date.FormatStyle(timeZone: reportingZone)) ?? "Unknown date"
  }
}

struct MarkerSelection {
  var page = 0
  var selected: ReportEvent?
  func visible(_ events: [ReportEvent]) -> [ReportEvent] {
    Array(events.reversed().dropFirst(page * 12).prefix(12))
  }
  mutating func select(_ event: ReportEvent) { selected = event }
}

// A native control keeps chart selection gestures out of marker clicks.
struct MarkerButton: NSViewRepresentable {
  let event: ReportEvent
  let select: () -> Void

  final class Coordinator: NSObject {
    var select: () -> Void
    init(_ select: @escaping () -> Void) { self.select = select }
    @objc func press() { select() }
  }
  func makeCoordinator() -> Coordinator { Coordinator(select) }
  func makeNSView(context: Context) -> NSButton {
    let button = NSButton(
      title: "", target: context.coordinator, action: #selector(Coordinator.press))
    button.isBordered = false
    button.imagePosition = .imageOnly
    button.contentTintColor = NSColor(Color.iris)
    return button
  }
  func updateNSView(_ button: NSButton, context: Context) {
    context.coordinator.select = select
    button.identifier = NSUserInterfaceItemIdentifier(event.id)
    button.image = NSImage(
      systemSymbolName: event.category == .wear ? "diamond.fill" : "circle.fill",
      accessibilityDescription: nil)
    button.setAccessibilityLabel(event.dateText + " " + event.category.rawValue)
  }
}

struct Timeline: View {
  let report: Report
  let unit: String
  @State private var series = ""
  @State private var selection = MarkerSelection()
  @State private var cursor: Date?

  var body: some View {
    let ids = Set(report.rows.map(\.series)).sorted()
    let id = ids.contains(series) ? series : ids.first ?? ""
    let activity = report.activity(series: id, limit: 260)
    let events = report.events.filter { $0.series == nil || $0.series == id }
    let markers = selection.visible(events)
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Write activity").font(.title3.weight(.semibold))
        Spacer()
        if ids.count > 1 {
          Picker("Series", selection: Binding(get: { id }, set: { series = $0 })) {
            ForEach(ids, id: \.self) { Text($0.prefix(8)).tag($0) }
          }.frame(width: 190).onChange(of: series) {
            selection = MarkerSelection()
            cursor = nil
          }
        }
        Text(report.query.mode.rawValue.capitalized + " · " + unit + "/day").foregroundStyle(
          .secondary)
      }
      if activity.isEmpty {
        Text("No timed spans. Include two readings or an imported interval in History.")
          .foregroundStyle(.secondary)
      } else {
        HStack(alignment: .center, spacing: 16) {
          chart(activity, markers).frame(height: 175).padding(.top, 14)
          VStack(alignment: .trailing, spacing: 8) {
            let point =
              cursor.flatMap { date in
                activity.min {
                  abs($0.end - date.timeIntervalSince1970)
                    < abs($1.end - date.timeIntervalSince1970)
                }
              } ?? activity.last!
            Text(point.legacy ? "Imported span" : cursor == nil ? "Latest rate" : "Selected rate")
            Text(rate(point)).font(.title2.weight(.medium)).foregroundStyle(Color.ocean)
            Text(point.label).font(.callout).textSelection(.enabled)
            if point.gap { Text("Gap in coverage").foregroundStyle(.orange) }
            if let index = activity.firstIndex(where: {
              $0.start == point.start && $0.end == point.end
            }),
              index > 0
            {
              Text("Previous  " + rate(activity[index - 1])).font(.callout)
            }
          }.frame(width: 155, alignment: .trailing).monospacedDigit().multilineTextAlignment(
            .trailing)
        }
        Text(
          "Observed rates exclude unknown duration. Dashed spans are imports. Rates do not add to calendar totals."
        )
        .foregroundStyle(.secondary).font(.caption)
      }
      if !markers.isEmpty {
        HStack {
          Menu("Event markers") {
            ForEach(markers) { event in
              Button("\(event.dateText) · \(event.category.rawValue)") { selection.select(event) }
            }
          }.fixedSize()
          if events.count > 12 {
            Button("Newer") { selection.page -= 1 }.disabled(selection.page == 0)
            Button("Older") { selection.page += 1 }.disabled(
              (selection.page + 1) * 12 >= events.count)
          }
          if let selected = selection.selected, events.contains(selected) {
            Text(selected.dateText + " · " + selected.explanation).textSelection(.enabled)
          } else {
            Text("Select a marker for evidence.").foregroundStyle(.secondary)
          }
        }
      }
    }.onChange(of: report.summary) {
      selection = MarkerSelection()
      cursor = nil
    }
  }

  func rate(_ point: ActivityPoint) -> String { amount(point.rate / (unit == "TB" ? 1000 : 1)) }

  func chart(_ points: [ActivityPoint], _ events: [ReportEvent]) -> some View {
    Chart {
      ForEach(Array(points.enumerated()), id: \.offset) { _, point in
        RuleMark(
          xStart: .value("Start", Date(timeIntervalSince1970: point.start)),
          xEnd: .value("End", Date(timeIntervalSince1970: point.end)),
          y: .value("Rate", point.rate / (unit == "TB" ? 1000 : 1))
        )
        .foregroundStyle(point.gap ? Color.orange : Color.ocean)
        .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round, dash: point.legacy ? [5, 3] : []))
        .accessibilityLabel((point.legacy ? "Imported " : "Measured ") + point.label)
        .accessibilityValue(rate(point) + " " + unit + " per day")
      }
      ForEach(events) { event in
        if let date = event.position {
          RuleMark(x: .value("Event", date)).foregroundStyle(Color.iris.opacity(0.3))
        }
      }
    }
    .chartXSelection(value: $cursor)
    .chartYScale(range: .plotDimension(startPadding: 0, endPadding: 22))
    .chartOverlay { proxy in
      GeometryReader { geometry in
        if let frame = proxy.plotFrame {
          let plot = geometry[frame]
          ForEach(events) { event in
            if let date = event.position, let x = proxy.position(forX: date) {
              MarkerButton(event: event) { selection.select(event) }
                .frame(width: 18, height: 18)
                .position(x: plot.minX + x, y: plot.minY + 9)
            }
          }
        }
      }
    }
    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
    .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
    .chartXScale(range: .plotDimension(padding: 10))
    .environment(\.timeZone, TimeZone(identifier: report.zone) ?? .current)
  }
}

struct EventLine: View {
  let event: ReportEvent
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(event.dateText).monospacedDigit().font(.callout).frame(width: 158, alignment: .trailing)
      Text(event.category.rawValue.capitalized).fontWeight(.medium).foregroundStyle(Color.iris)
        .frame(width: 70, alignment: .leading)
      Text(event.explanation).textSelection(.enabled)
      Spacer(minLength: 0)
      if event.category == .wear, let units = event.deltaUnits.flatMap(UInt128.init) {
        Text("+\(amount(units.gb/1000)) TB").monospacedDigit().foregroundStyle(Color.ocean)
      }
    }.accessibilityElement(children: .combine)
  }
}

struct Events: View {
  let model: Workspace
  @State private var category: EventType?
  @State private var search = ""
  @State private var page = 0
  var body: some View {
    let wear = model.destination == .wear
    let filter: EventType? = wear ? .wear : category
    let events = (model.eventReport?.events ?? []).reversed().filter {
      (filter == nil || $0.category == filter)
        && (search.isEmpty
          || ($0.evidence + " " + $0.dateText + " " + ($0.series ?? ""))
            .localizedCaseInsensitiveContains(search))
    }
    HStack {
      if !wear {
        Picker("Type", selection: $category) {
          Text("All").tag(nil as EventType?)
          ForEach(EventType.allCases, id: \.self) {
            Text($0.rawValue.capitalized).tag(Optional($0))
          }
        }.frame(width: 170)
      }
      TextField("Filter evidence", text: $search)
      Button("Change range") { model.navigate(.history) }
    }.onChange(of: search) { page = 0 }.onChange(of: category) { page = 0 }
    if wear {
      Text(
        "Each rise compares cumulative writes with the previous rise or the baseline in its series."
      )
    }
    if let report = model.eventReport {
      Text(
        "\(report.query.from ?? "Beginning") through \(report.query.until ?? "latest") · \(report.zone) · \(events.count) events"
      )
    }
    if events.isEmpty { Text("No matching events. Widen the range or clear the filter.") }
    Pager(page: $page, count: events.count)
    ForEach(events.dropFirst(page * 50).prefix(50)) { event in
      VStack(alignment: .leading, spacing: 4) {
        EventLine(event: event)
        Text(event.series ?? "Host").font(.caption).foregroundStyle(.secondary)
      }
    }
  }
}
