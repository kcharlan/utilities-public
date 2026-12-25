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
    var event: ReportEvent?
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
    guard context.coordinator.event != event else { return }
    context.coordinator.event = event
    button.identifier = NSUserInterfaceItemIdentifier(event.id)
    button.image = NSImage(
      systemSymbolName: event.category == .wear ? "diamond.fill" : "circle.fill",
      accessibilityDescription: nil)
    button.setAccessibilityLabel(event.dateText + " " + event.category.rawValue)
  }
}

// Track the plot, leaving the marker buttons above it free to receive clicks.
struct Scrubber: NSViewRepresentable {
  var move: (CGFloat) -> Void

  final class Surface: NSView {
    var move: ((CGFloat) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero,
        options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
      tracking = area
      addTrackingArea(area)
    }

    override func mouseMoved(with event: NSEvent) {
      move?(min(bounds.width, max(0, convert(event.locationInWindow, from: nil).x)))
    }
    override func mouseDown(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
  }

  func makeNSView(context: Context) -> Surface { Surface() }
  func updateNSView(_ view: Surface, context: Context) { view.move = move }
}

struct PlotData: Sendable {
  let id = UUID()
  var series = [String]()
  var points = [String: [ActivityPoint]]()
  var events = [String: [ReportEvent]]()

  init() {}
  init(_ report: Report) {
    series = Set(report.rows.map(\.series)).sorted()
    for id in series {
      points[id] = report.activity(series: id, limit: 260)
      events[id] = report.events.filter { $0.series == nil || $0.series == id }
    }
  }

  // Endpoints alone select the preceding span for much of a long interval.
  static func index(at time: Double, in points: [ActivityPoint]) -> Int? {
    if let index = points.lastIndex(where: { $0.start <= time && time < $0.end }) {
      return index
    }
    return points.indices.min {
      min(abs(points[$0].start - time), abs(points[$0].end - time))
        < min(abs(points[$1].start - time), abs(points[$1].end - time))
    }
  }
}

private func clockStyle(in calendar: Calendar) -> Date.VerbatimFormatStyle {
  Date.VerbatimFormatStyle(
    format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
    timeZone: calendar.timeZone, calendar: calendar)
}

extension ActivityPoint {
  func readout(in zone: TimeZone, locale: Locale = .current) -> [String] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let date = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale,
      calendar: calendar, timeZone: zone)
    let first = Date(timeIntervalSince1970: start)
    // The chart extends an imported span through the end of its final calendar day.
    let last = Date(timeIntervalSince1970: legacy ? end - 1 : end)
    let sameDay = calendar.isDate(first, inSameDayAs: last)
    let a = first.formatted(date)
    let b = last.formatted(date)
    if legacy { return sameDay ? [a] : [a, "→ " + b] }

    let clock = clockStyle(in: calendar)
    let from = first.formatted(clock)
    let to = last.formatted(clock)
    if sameDay {
      if zone.secondsFromGMT(for: first) != zone.secondsFromGMT(for: last) {
        let offset = Date.VerbatimFormatStyle(
          format: "\(timeZone: .iso8601(.long))", timeZone: zone, calendar: calendar)
        return [a, from + " " + first.formatted(offset), "→ " + to + " " + last.formatted(offset)]
      }
      return [a, from + " – " + to]
    }
    return [a + "  " + from, "→ " + b + "  " + to]
  }
}

struct Timeline: View {
  let report: Report
  let plot: PlotData
  let unit: String
  @State private var series = ""
  @State private var selection = MarkerSelection()
  @State private var cursor: Int?

  private var reportingCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: report.zone) ?? .current
    return calendar
  }

  func axisText(_ date: Date, duration: TimeInterval) -> String {
    let calendar = reportingCalendar
    if duration < 86400 { return date.formatted(clockStyle(in: calendar)) }
    let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
    if duration < 4 * 86400 {
      return date.formatted(style.month().day().hour().minute())
    }
    if duration < 120 * 86400 { return date.formatted(style.month().day()) }
    return date.formatted(style.year().month())
  }

  var body: some View {
    let ids = plot.series
    let id = ids.contains(series) ? series : ids.first ?? ""
    let activity = plot.points[id] ?? []
    let events = plot.events[id] ?? []
    let selected = cursor.flatMap { activity.indices.contains($0) ? $0 : nil }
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
          chart(activity, markers, selected).frame(height: 175).padding(.top, 14)
          VStack(alignment: .trailing, spacing: 8) {
            let index = selected ?? (activity.count - 1)
            let point = activity[index]
            if point.estimated {
              Text("Estimated rate")
            } else {
              Text(point.legacy ? "Imported span" : selected == nil ? "Latest rate" : "Selected rate")
            }
            Text(rate(point)).font(.title2.weight(.semibold))
              .foregroundStyle(selected == nil ? Color.ocean : Color.copper)
            let lines = point.readout(in: reportingCalendar.timeZone)
            VStack(alignment: .trailing, spacing: 3) {
              ForEach(lines.indices, id: \.self) { line in
                Text(lines[line]).lineLimit(1).minimumScaleFactor(0.8)
              }
            }
            .font(.callout).textSelection(.enabled).help(point.label)
            if point.gap && !point.estimated { Text("Gap in coverage").foregroundStyle(.orange) }
            if index > 0 {
              Text("Previous  " + rate(activity[index - 1])).font(.callout).foregroundStyle(.secondary)
            }
          }.frame(width: 155, alignment: .trailing).monospacedDigit().multilineTextAlignment(
            .trailing)
        }
        Text(
          "Dashed lines show imports and estimates. Move over a line to inspect its date range."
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
    }.onChange(of: plot.id) {
      selection = MarkerSelection()
      cursor = nil
    }
  }

  func rate(_ point: ActivityPoint) -> String { amount(point.rate / (unit == "TB" ? 1000 : 1)) }

  func chart(_ points: [ActivityPoint], _ events: [ReportEvent], _ selected: Int?) -> some View {
    let point = selected.map { points[$0] }
    let duration = (points.map(\.end).max() ?? 0) - (points.first?.start ?? 0)
    return chartMarks(points, events)
      .focusable()
      .onKeyPress(.leftArrow) {
        cursor = max(0, (selected ?? points.count - 1) - 1)
        return .handled
      }
      .onKeyPress(.rightArrow) {
        cursor = min(points.count - 1, (selected ?? -1) + 1)
        return .handled
      }
      .chartYScale(range: .plotDimension(startPadding: 0, endPadding: 22))
      .chartOverlay { proxy in
        GeometryReader { geometry in
          if let frame = proxy.plotFrame {
            let plot = geometry[frame]
            Scrubber { x in
              if let date: Date = proxy.value(atX: x) { scrub(date, points) }
            }.frame(width: plot.width, height: plot.height)
              .position(x: plot.midX, y: plot.midY)
            if let point {
              highlight(point, proxy, plot).allowsHitTesting(false).accessibilityHidden(true)
            }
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
      .chartXAxis {
        AxisMarks(values: .automatic(desiredCount: 4)) { tick in
          AxisGridLine()
          AxisTick()
          if let date = tick.as(Date.self) {
            AxisValueLabel { Text(axisText(date, duration: duration)) }
          }
        }
      }
      .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) }
      .chartXScale(range: .plotDimension(padding: 10))
      .environment(\.calendar, reportingCalendar)
      .environment(\.timeZone, reportingCalendar.timeZone)
  }

  private func scrub(_ date: Date, _ points: [ActivityPoint]) {
    let index = PlotData.index(at: date.timeIntervalSince1970, in: points)
    if index != cursor { cursor = index }
  }

  @ViewBuilder
  private func highlight(_ point: ActivityPoint, _ proxy: ChartProxy, _ plot: CGRect) -> some View {
    if let a = proxy.position(forX: Date(timeIntervalSince1970: point.start)),
      let b = proxy.position(forX: Date(timeIntervalSince1970: point.end)),
      let y = proxy.position(forY: point.rate / (unit == "TB" ? 1000 : 1))
    {
      let width = max(3, b - a)
      let center = plot.minX + (a + b) / 2
      Rectangle().fill(Color.copper.opacity(0.16))
        .frame(width: max(6, width), height: plot.height)
        .position(x: center, y: plot.midY)
      Capsule().fill(Color.copper).frame(width: width, height: 6)
        .position(x: center, y: plot.minY + y)
      ForEach(0..<2) { index in
        Circle().fill(Color.copper).stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2)
          .frame(width: 11, height: 11)
          .position(x: plot.minX + (index == 0 ? a : b), y: plot.minY + y)
      }
    }
  }

  private func chartMarks(_ points: [ActivityPoint], _ events: [ReportEvent]) -> some View {
    Chart {
      ForEach(Array(points.enumerated()), id: \.offset) { _, point in
        RuleMark(
          xStart: .value("Start", Date(timeIntervalSince1970: point.start)),
          xEnd: .value("End", Date(timeIntervalSince1970: point.end)),
          y: .value("Rate", point.rate / (unit == "TB" ? 1000 : 1))
        )
        .foregroundStyle(point.gap ? Color.orange : Color.ocean)
        .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round,
          dash: point.legacy || point.estimated ? [5, 3] : []))
        .accessibilityLabel((point.estimated ? "Estimated " : point.legacy ? "Imported " : "Measured ") + point.label)
        .accessibilityValue(rate(point) + " " + unit + " per day")
      }
      ForEach(events) { event in
        if let date = event.position {
          RuleMark(x: .value("Event", date)).foregroundStyle(Color.iris.opacity(0.3))
        }
      }
    }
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
    let source = model.eventReport?.events ?? []
    let matches = filter == nil && search.isEmpty ? source : source.filter {
      (filter == nil || $0.category == filter)
        && (search.isEmpty
          || ($0.evidence + " " + $0.explanation + " " + $0.dateText + " " + ($0.series ?? ""))
            .localizedCaseInsensitiveContains(search))
    }
    let events = matches.reversed()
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
      .onChange(of: events.count) { page = 0 }
    if wear {
      Text(
        "Each rise compares cumulative writes with the previous rise or the baseline in its series."
      )
    }
    if let report = model.eventReport {
      Text(
        "\(report.query.from ?? "Beginning") through \(report.query.until ?? "latest") · \(report.zone) · \(events.count.groupedNumber) events"
      )
    }
    if events.isEmpty { Text("No matching events. Widen the range or clear the filter.") }
    Pager(page: $page, count: events.count)
    LazyVStack(alignment: .leading, spacing: 16) {
      ForEach(events.dropFirst(page * 50).prefix(50)) { event in
        VStack(alignment: .leading, spacing: 4) {
          EventLine(event: event)
          Text(event.series ?? "Host").font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }
}
