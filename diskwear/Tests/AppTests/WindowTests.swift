import AppKit
import SwiftUI
import Testing

@testable import DiskWearApp
@testable import DiskWearCore

private final class WindowFixture {
  let root = FileManager.default.temporaryDirectory.appending(path: "diskwear-window-\(UUID())")
  var access: Access { Access(root: root.appending(path: "state")) }
  init() throws { try Access.ensureDirectory(root) }
  deinit { try? FileManager.default.removeItem(at: root) }

  func collector(_ day: Int = 0, failed: Bool = false, alerts: Int32 = 0, device: String = "a",
    seconds: Int = 0)
    -> Collector
  {
    let base = Date(timeIntervalSince1970: 946_684_800 + Double(day) * 86400 + 86100 + Double(seconds))
    return Collector(
      access: access,
      probe: { _ in
        if failed { throw Fault("Synthetic disk unavailable. Check the configured device.") }
        let daily = 100_000_000 + day * 60000 + (day % 3) * 10000 + (day % 5) * 2000
        let units = daily + 3 * seconds
        let value = Observation(
          disk: "disk999", model: "Synthetic NVMe", capacity: 1_000_000_000_000,
          written: String(units), read: nil, percentageUsed: UInt8(2 + day / 6), spare: 99,
          temperature: 32, powerOnHours: nil, mediaErrors: "0", warning: 0, passed: true,
          alerts: alerts)
        return Drive(fingerprint: String(repeating: device, count: 64), observation: value)
      }, now: { base }, zone: .gmt, agent: Collector.harness(root.path).agent)
  }

  func populate() throws {
    let c = collector()
    _ = try c.configure("general.period", "all")
    try c.changeSchedule(.install)
    let generation = try #require(try access.schedule()?.generation)
    for day in 1...16 { try collector(day).wake(generation) }
  }
}

@MainActor @Suite(.serialized) struct WindowTests {
  @Test func liveAndSavedSmartAlerts() async throws {
    let f = try WindowFixture()
    let model = Workspace(f.collector(alerts: 64))
    await model.refresh()
    await model.observe(capture: true)
    let live = try #require(Overview(model: model).health)
    #expect(!live.ok && live.text.contains("64"))
    model.live = nil
    let saved = try #require(Overview(model: model).health)
    #expect(!saved.ok && saved.text == live.text)
  }

  @Test func searchMatchesCollapsedFieldsAndExport() async throws {
    let f = try WindowFixture()
    let c = f.collector()
    _ = try c.configure("general.period", "all")
    _ = try c.capture(note: "Synthetic note")
    let model = Workspace(c)
    await model.refresh()
    let row = try #require(model.report?.rows.first)
    let written = try #require(row.written)
    // The visible counter is grouped, while CSV and raw search keep the original digits.
    for value in [row.series, row.id, written, "100,000,000"] {
      model.filters.search = value
      await model.select().value
      let selected = try #require(model.selected)
      #expect(selected.rows.count == 1)
      let match = try #require(selected.rows.first)
      #expect(match.collapsedIdentity.contains(value == written ? "100,000,000" : value))
      let output = try c.export(selected, format: .csv)
      #expect(try String(contentsOf: output, encoding: .utf8).contains(value == "100,000,000" ? written : value))
    }
  }

  @Test func operatorAttemptsRefreshWorkspace() async throws {
    let f = try WindowFixture()
    let c = f.collector()
    _ = try c.configure("general.period", "all")
    try c.changeSchedule(.install)
    _ = try c.capture()
    let model = Workspace(f.collector(1, device: "b"))
    await model.refresh()
    #expect(model.pending == nil)
    let pending = ScheduleIndicator(collector: model.collector, changed: model.scheduleChanged)
    let pendingError = await pending.attempt(nil)
    #expect(model.pending?.cause == "device")
    #expect(pendingError != nil && pendingError == model.message)
    let failure = Workspace(f.collector(2, failed: true))
    await failure.refresh()
    let indicator = ScheduleIndicator(
      collector: failure.collector, changed: failure.scheduleChanged)
    let failureError = await indicator.attempt(nil)
    #expect(failureError != nil && failureError == failure.message)
    #expect(failure.report?.events.contains { $0.category == .failure } == true)
  }

  @Test func overviewUsesActiveSeriesAcrossHistoryChanges() async throws {
    let f = try WindowFixture()
    let c = f.collector()
    _ = try c.configure("general.period", "all")
    _ = try c.capture(note: "Synthetic first")
    let first = try #require(try c.history().rows.first?.series)
    let other = f.collector(1, device: "b")
    _ = try other.capture()
    _ = try other.capture(note: "Synthetic second", confirming: other.pending())
    let second = try #require(try other.history().rows.first?.series)
    #expect(first != second)
    let model = Workspace(other)
    for selection in [first, "all"] {
      model.filters.series = selection
      await model.refresh()
      #expect(model.report?.scope == selection)
      let overview = try #require(model.overviewReport)
      #expect(overview.scope == second)
      #expect(overview.rows.map(\.series) == [second])
      #expect(overview.events.contains { $0.evidence == "Synthetic second" })
      #expect(!overview.events.contains { $0.evidence == "Synthetic first" })
      model.navigate(.events, fromOverview: true)
      #expect(model.eventReport?.scope == second)
      #expect(model.eventReport?.events == overview.events)
      model.navigate(.history)
      model.navigate(.events)
      #expect(model.eventReport?.scope == selection)
      model.navigate(.overview)
    }
  }

  @Test func controlsAndDismissal() async throws {
    let f = try WindowFixture()
    let c = f.collector()
    let model = Workspace(c)
    await model.refresh()
    #expect(!model.canExport && !model.busy)
    #expect(c.scheduleStatus().color == .red)
    #expect(!FileManager.default.fileExists(atPath: f.access.root.path))
    model.busy = true
    model.navigate(.settings)
    #expect(model.destination == .overview)
    #expect(model.perform { _ in "Unexpected" } == nil)
    model.busy = false
    for (index, section) in Destination.allCases.enumerated() {
      #expect(section.key.character == Character(String(index + 1)))
      model.navigate(section)
      #expect(model.destination == section)
    }
    try c.changeSchedule(.install)
    #expect(c.scheduleStatus().color == .yellow)
    _ = try c.configure("general.period", "all")
    await model.observe(capture: true)
    #expect(model.canExport)
    let state = try #require(model.history)
    let row = try #require(state.rows.first)
    let correction = try c.preview(
      state, target: row.id, field: .note, value: "Synthetic correction", reason: "Fixture")
    model.approval = Approval(title: "Save?", details: "Synthetic") {
      try $0.apply(correction)
      return "Saved"
    }
    let action = try #require(model.approval)
    model.approval = nil
    model.approve(action)
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.history?.rows.first?.note == "Synthetic correction")
    #expect(model.message == "Saved")
    let task = model.perform {
      try $0.apply(correction)
      return "Unexpected"
    }
    await task?.value
    #expect(model.message != "Unexpected" && !model.message.isEmpty)
    #expect(!model.busy)
    try c.changeSchedule(.disable)
    #expect(c.scheduleStatus().message == "Disabled")
    let failed = Workspace(f.collector(failed: true))
    await failed.observe(capture: true)
    #expect(failed.failure != nil && failed.live == nil && !failed.busy)
  }

  @Test func presetsAndSettings() async throws {
    let f = try WindowFixture()
    let c = f.collector()
    let empty = try c.history()
    var filters = Filters()
    for (period, mode) in [
      ("7d", Resolution.raw), ("30d", .daily), ("90d", .daily), ("1y", .weekly), ("5y", .monthly),
    ] {
      filters.preset(period, now: Date(timeIntervalSince1970: 978_307_199), zone: .gmt)
      #expect(try filters.query(empty).mode == mode)
    }
    filters.from = "1900-01-01"
    #expect(try filters.query(empty).mode == .quarterly)
    filters.until = ""
    filters.resolution = .yearly
    #expect(try filters.query(empty).until == nil)
    #expect(try filters.query(empty).mode == .yearly)
    #expect(throws: Fault.self) { try c.configure("general.units", "PB") }
    #expect(throws: Fault.self) { try c.configure("collection.device", "disk998") }
    _ = try c.configure("collection.device", "disk999")
    _ = try c.configure("general.appearance", "dark")
    _ = try c.configure("general.start", "history")
    _ = try c.configure("general.units", "TB")
    let model = Workspace(c)
    await model.refresh()
    #expect(model.destination == .history && model.appearance == .dark && model.unit == "TB")
    #expect(model.settings["collection.device"] == "disk999")
    #expect(Set(model.settings.keys) == Set(Collector.maintenanceKeys))
  }

  @Test func readoutRangeUsesReportZoneAndInclusiveDates() throws {
    let locale = Locale(identifier: "en_US")
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    func range(_ a: String, _ b: String, legacy: Bool = false) throws -> [String] {
      let start = try Date(a, strategy: .iso8601).timeIntervalSince1970
      let end = try Date(b, strategy: .iso8601).timeIntervalSince1970
      return ActivityPoint(start: start, end: end, rate: 1, legacy: legacy, gap: false,
        label: "FAKE", seconds: end - start, baselineID: nil, closingID: nil)
        .readout(in: zone, locale: locale)
    }
    #expect(try range("2000-01-01T04:58:00Z", "2000-01-01T05:02:00Z")
      == ["Dec 31, 1999  23:58:00", "→ Jan 1, 2000  00:02:00"])
    #expect(try range("2000-01-01T05:00:00Z", "2000-01-02T05:00:00Z", legacy: true)
      == ["Jan 1, 2000"])
    #expect(try range("2000-01-01T05:00:00Z", "2000-02-01T05:00:00Z", legacy: true)
      == ["Jan 1, 2000", "→ Jan 31, 2000"])
    #expect(try range("2024-11-03T05:50:00Z", "2024-11-03T06:10:00Z")
      == ["Nov 3, 2024", "01:50:00 -04:00", "→ 01:10:00 -05:00"])
  }

  @Test func renderWindowsLinkedEstimate() async throws {
    let f = try WindowFixture()
    let c = f.collector()
    _ = try c.configure("general.period", "all")
    let row = ImportedInterval(order: 1, start: "1999-12-01", end: "1999-12-05",
      low: "96000000", high: "97000000", cells: "FAKE", results: "FAKE",
      provenance: "FAKE", note: nil, wear: nil)
    _ = try c.preserve([row], source: "FAKE", hash: String(repeating: "b", count: 64)) {}
    _ = try c.capture()
    _ = try c.capture(confirming: c.pending(), linkImport: true)
    _ = try f.collector(seconds: 120).capture()
    let model = Workspace(c)
    await model.refresh()
    model.navigate(.history)
    model.filters.resolution = .weekly
    await model.refresh()
    let report = try #require(model.selected)
    let points = try #require(model.historyPlot.points[report.scope])
    try #require(points.count == 3)
    let estimate = points[1]
    #expect(estimate.estimated)
    #expect(points[0].end == estimate.start && estimate.end == points[2].start)
    #expect(PlotData.index(at: (estimate.start + estimate.end) / 2, in: points) == 1)
    #expect(report.rows.filter { $0.estimatedBridge != nil }.count == 4)
    #expect(report.rows.allSatisfy { $0.displayDelta != nil && $0.displayRate != nil })
    try await render(model, "linked", width: 780, dark: true)
  }

  @Test func renderWindowsGroupedReadout() async throws {
    let f = try WindowFixture()
    let c = f.collector()
    _ = try c.configure("general.period", "all")
    for seconds in [0, 17, 93] { _ = try f.collector(seconds: seconds).capture() }
    let model = Workspace(c)
    await model.refresh()
    model.navigate(.history)
    for mode in [Resolution.weekly, .monthly] {
      model.filters.resolution = mode
      await model.refresh()
      let report = try #require(model.selected)
      let id = try #require(report.rows.first?.series)
      let points = try #require(model.historyPlot.points[id])
      #expect(points.count == 1)
      #expect(report.summary.hasPrefix(id + " · "))
      #expect(report.summary.contains(" · 1 row · "))
      #expect(report.chartSummary.hasPrefix("Series \(id.prefix(8)) · "))
      #expect(!report.chartSummary.contains(id))
      let point = try #require(points.first)
      #expect(point.label == "2000-01-01T23:55:00Z → 2000-01-01T23:56:33Z")
      let locale = Locale(identifier: "en_US")
      let timeline = Timeline(report: report, plot: model.historyPlot, unit: "GB")
      #expect(timeline.axisText(Date(timeIntervalSince1970: point.start), duration: 93) == "23:55:00")
      #expect(point.readout(in: .gmt, locale: locale) == ["Jan 1, 2000", "23:55:00 – 23:56:33"])
      try await render(model, mode.rawValue, width: 780, dark: mode == .weekly)
    }
  }

  @Test func renderWindowsAfterChangingPeriodAndOpeningEvents() async throws {
    let fixture = try WindowFixture()
    let c = fixture.collector()
    let intervals = (1...24).map { index in
      func counter(_ n: Int) -> String { String(n * 100000 + n * n * 4000) }
      return ImportedInterval(
        order: index, start: HistoryRow.label(Double((index - 1) * 32 * 86400), in: .gmt),
        end: HistoryRow.label(Double((index * 32 - 1) * 86400), in: .gmt),
        low: counter(index - 1), high: counter(index),
        cells: "FAKE", results: "FAKE", provenance: "FAKE",
        note: "Synthetic interval \(index)", wear: nil)
    }
    _ = try c.preserve(intervals, source: "FAKE", hash: String(repeating: "f", count: 64)) {}
    let model = Workspace(c)
    await model.refresh()
    model.navigate(.history)
    let host = NSHostingView(rootView: CaptureView(collector: c, model: model))
    host.frame.size = NSSize(width: 1024, height: 740)
    host.layoutSubtreeIfNeeded()
    let clock = ContinuousClock()
    let start = clock.now
    var filters = model.filters
    filters.preset("all")
    model.applyRange(filters)
    #expect(!model.busy && !model.canExport)
    model.navigate(.events)
    #expect(model.destination == .events)
    model.navigate(.history)
    while model.applying { try await Task.sleep(for: .milliseconds(5)) }
    host.layoutSubtreeIfNeeded()
    let applied = clock.now
    #expect(model.selected?.query.mode == .monthly)
    let report = try #require(model.selected)
    let id = try #require(report.rows.first?.series)
    let points = try #require(model.historyPlot.points[id])
    #expect(points.count == intervals.count)
    #expect(report.rows.allSatisfy { $0.displayDelta != nil && $0.displayRate != nil })
    #expect(PlotData.index(at: points[1].start + 1, in: points) == 1)
    #expect(PlotData.index(at: points[1].end, in: points) == 2)
    #expect(PlotData.index(at: points[0].start - 1, in: points) == 0)
    #expect(PlotData.index(at: points.last!.end, in: points) == points.count - 1)
    model.navigate(.events)
    host.layoutSubtreeIfNeeded()
    #expect(model.eventReport?.events.count == intervals.count)
    print("Synthetic History apply", start.duration(to: applied), "Events layout", applied.duration(to: clock.now))
    model.navigate(.history)
    try await render(model, "estimates", dark: true)
    model.filters.search = "missing value"
    let older = model.select()
    model.filters.search = ""
    await model.select().value
    await older.value
    #expect(model.canExport && model.selected?.rows.count == report.rows.count)
    #expect(model.historyPlot.points[id]?.count == intervals.count)
  }

  @Test func renderWindows() async throws {
    let f = try WindowFixture()
    let model = Workspace(f.collector(16))
    await model.refresh()
    try await render(model, "empty")
    try f.populate()
    await model.refresh()
    let report = try #require(model.report)
    let series = try #require(report.rows.first?.series)
    #expect(report.activity(series: series).count == 15)
    #expect(report.events.filter { $0.category == .wear && $0.position != nil }.count == 3)
    var selection = MarkerSelection()
    let marker = try #require(selection.visible(report.events).first)
    let instant = try #require(marker.position)
    for offset in [0, 9 * 3600] {
      var travel = marker
      let zone = try #require(TimeZone(secondsFromGMT: offset))
      travel.zone = zone.identifier
      #expect(travel.dateText == instant.formatted(Date.FormatStyle(timeZone: zone)))
    }
    selection.select(marker)
    #expect(selection.selected?.evidence.contains("4% rise") == true)
    #expect(model.collector.scheduleStatus().color == .green)
    try await render(model, "populated")
    try await render(model, "dark", dark: true)
    model.navigate(.history)
    try await render(model, "narrow", width: 780)
    model.navigate(.events)
    try await render(model, "events", dark: true)
    model.navigate(.wear)
    try await render(model, "wear")
    model.navigate(.settings)
    model.pane = "Collection"
    try await render(model, "settings", width: 780)
    model.pane = "Storage"
    model.message = try model.collector.storage().text
    #expect(model.message.contains(/Total [0-9]{1,3}(,[0-9]{3})+ bytes/))
    try await render(model, "storage", width: 780, dark: true)
    let failure = Workspace(f.collector(17, failed: true))
    await failure.observe(capture: true)
    try await render(failure, "failed", width: 780, dark: true)
    let other = try WindowFixture()
    let c = other.collector()
    _ = try c.configure("general.period", "all")
    let interval = ImportedInterval(
      order: 1, start: "1980-01-01", end: "1999-12-30", low: "0", high: "50000000",
      cells: "FAKE", results: "Synthetic result", provenance: "Synthetic",
      note: "Synthetic interval", wear: nil)
    _ = try c.preserve([interval], source: "FAKE", hash: String(repeating: "b", count: 64)) {}
    let imported = Workspace(c)
    await imported.refresh()
    let legacy = try #require(imported.report)
    let legacyID = try #require(legacy.rows.first?.series)
    #expect(legacy.activity(series: legacyID).first?.legacy == true)
    try await render(imported, "imported", width: 780)
  }

  func render(_ model: Workspace, _ name: String, width: CGFloat = 1024, dark: Bool = false)
    async throws
  {
    let size = NSSize(width: width, height: 720)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable, .closable],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(
      rootView: CaptureView(collector: model.collector, model: model)
        .environment(\.colorScheme, dark ? .dark : .light))
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    window.setContentSize(size)
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(160))
    host.layoutSubtreeIfNeeded()
    #expect(host.bounds.size == size)
    if name == "narrow" {
      let shortcut = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 1,
          windowNumber: window.windowNumber, context: nil, characters: "2",
          charactersIgnoringModifiers: "2", isARepeat: false, keyCode: 19))
      model.navigate(.overview)
      #expect(window.performKeyEquivalent(with: shortcut))
      #expect(model.destination == .history)
      host.layoutSubtreeIfNeeded()
    }
    var inspectedX: CGFloat?
    if ["estimates", "weekly", "monthly", "linked"].contains(name) {
      func findSurface(_ view: NSView) -> Scrubber.Surface? {
        if let surface = view as? Scrubber.Surface { return surface }
        for child in view.subviews {
          if let surface = findSurface(child) { return surface }
        }
        return nil
      }
      let surface = try #require(findSurface(host))
      let position = surface.convert(
        NSPoint(x: surface.bounds.width * 0.42, y: surface.bounds.midY), to: nil)
      inspectedX = position.x
      let move = try #require(NSEvent.mouseEvent(
        with: .mouseMoved, location: position, modifierFlags: [], timestamp: 1,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
      surface.mouseMoved(with: move)
      try await Task.sleep(for: .milliseconds(100))
      host.layoutSubtreeIfNeeded()
    }
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    #expect(png.count > 12000)
    if let inspectedX {
      let scale = CGFloat(bitmap.pixelsWide) / width
      var orange = IndexSet()
      let center = Int(inspectedX * scale)
      for x in center - Int(40 * scale)...center + Int(40 * scale) {
        for y in Int(245 * scale)..<Int(445 * scale) {
          guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
          // The light appearance uses a deeper copper stroke for contrast.
          let minimumRed = dark ? 0.88 : 0.56
          if pixel.redComponent > minimumRed && pixel.redComponent - pixel.blueComponent > 0.4 {
            orange.insert(x)
          }
        }
      }
      #expect(orange.contains(center) && orange.count > Int(20 * scale),
        "Pointer must highlight the full span under the cursor")
    }
    if ["populated", "dark", "narrow", "imported"].contains(name) {
      var blue = IndexSet()
      var iris = IndexSet()
      let scale = CGFloat(bitmap.pixelsWide) / width
      // The synthetic Overview and History layouts put the chart at slightly
      // different heights. Exclude metrics, adjacent values and recent events.
      let top: CGFloat = name == "narrow" ? 252 : 270
      for y in Int(top * scale)..<Int((top + 182) * scale) {
        for x in stride(from: Int(182 * scale), to: bitmap.pixelsWide - Int(177 * scale), by: 2) {
          guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
          if color.blueComponent - color.redComponent > 0.20
            && color.greenComponent > color.redComponent + 0.1
          {
            blue.insert(x)
          }
          if color.blueComponent - color.greenComponent > 0.18
            && color.redComponent > color.greenComponent + 0.06
          {
            iris.insert(x)
          }
        }
      }
      #expect(blue.count > Int(80 * scale), "Missing timeline spans in \(name)")
      #expect(!iris.isEmpty, "Missing event markers in \(name)")
      if name == "populated" {
        let marker = try #require(model.overviewReport?.events.last)
        func findButton(_ view: NSView) -> NSButton? {
          if let button = view as? NSButton, button.identifier?.rawValue == marker.id {
            return button
          }
          for child in view.subviews {
            if let button = findButton(child) { return button }
          }
          return nil
        }
        let button = try #require(findButton(host))
        let center = NSPoint(x: button.bounds.midX, y: button.bounds.midY)
        let hitButton = host.hitTest(button.convert(center, to: host.superview)) === button
        #expect(hitButton)
        button.performClick(nil)
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        let after = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: after)
        // The selected evidence extends past the short placeholder, below the plot.
        var changed = 0
        for y in Int(498 * scale)..<Int(525 * scale) {
          for x in Int(510 * scale)..<Int(850 * scale) {
            if bitmap.colorAt(x: x, y: y) != after.colorAt(x: x, y: y) { changed += 1 }
          }
        }
        #expect(changed > 100, "Pressing the wear marker must reveal evidence")
      }
    }
    if let folder = ProcessInfo.processInfo.environment["DISKWEAR_PREVIEWS"] {
      try png.write(
        to: URL(fileURLWithPath: folder).appending(path: name + ".png"),
        options: .withoutOverwriting)
    }
  }
}
