import SwiftUI

import enum DiskWearCore.CaptureResult
import struct DiskWearCore.Collector
import struct DiskWearCore.Decision
import struct DiskWearCore.FailureSummary
import struct DiskWearCore.Fault
import enum DiskWearCore.HistoryColumn
import struct DiskWearCore.HistoryRow
import struct DiskWearCore.HistorySnapshot
import struct DiskWearCore.Report
import struct DiskWearCore.ReportQuery
import enum DiskWearCore.Resolution

enum Destination: String, CaseIterable {
  case overview, history, events, wear, settings
  var symbol: String {
    switch self {
    case .overview: "internaldrive"
    case .history: "clock.arrow.circlepath"
    case .events: "list.bullet.rectangle"
    case .wear: "gauge.with.dots.needle.50percent"
    case .settings: "gearshape"
    }
  }
  var key: KeyEquivalent {
    KeyEquivalent(Character(String(Self.allCases.firstIndex(of: self)! + 1)))
  }
}

struct Filters: Sendable, Equatable {
  var period = "1y"
  var from = "", until = "", series = ""
  var resolution: Resolution?
  var search = ""
  var sort = HistoryColumn.date
  var descending = true

  mutating func preset(_ name: String, now: Date = Date(), zone: TimeZone = .current) {
    period = name
    resolution = nil
    from = ""
    until = ""
    guard let count = Int(name.dropLast()), count > 0 else { return }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let end = calendar.dateInterval(of: .day, for: now)!.end
    let start = calendar.date(byAdding: name.hasSuffix("y") ? .year : .day, value: -count, to: end)!
    from = HistoryRow.label(start.timeIntervalSince1970, in: zone)
    until = HistoryRow.label(now.timeIntervalSince1970, in: zone)
  }

  func query(_ history: HistorySnapshot, zone: TimeZone = .current) throws -> ReportQuery {
    let requested = series.isEmpty ? nil : series
    let active = requested ?? (history.stamp.last ?? nil) ?? "all"
    let range = history.rows.lazy.filter { active == "all" || $0.series == active }
    func label(_ row: HistoryRow, first: Bool) -> String {
      (first ? row.startLabel : row.endLabel) ?? HistoryRow.label(row.instant ?? 0, in: zone)
    }
    let first = from.isEmpty ? range.map { label($0, first: true) }.min() : from
    let last = until.isEmpty ? range.map { label($0, first: false) }.max() : until
    let days = HistoryRow.days(first ?? "", last ?? "") ?? 1
    let auto: Resolution
    switch days {
    case ...7: auto = .raw
    case ...90: auto = .daily
    default:
      let years = [1, 5].first { count in
        guard let first, let last else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let pieces = first.split(separator: "-").compactMap { Int($0) }
        guard pieces.count == 3,
          let start = calendar.date(
            from: DateComponents(year: pieces[0], month: pieces[1], day: pieces[2])),
          let next = calendar.date(byAdding: .year, value: count, to: start)
        else { return false }
        return last < HistoryRow.label(next.timeIntervalSince1970, in: .gmt)
      }
      auto = years == 1 ? .weekly : years == 5 ? .monthly : .quarterly
    }
    return try ReportQuery(
      mode: resolution ?? auto, from: from.isEmpty ? nil : from,
      until: until.isEmpty ? nil : until, series: requested)
  }
}

struct Approval: Identifiable {
  let id = UUID()
  let title, details: String
  let apply: @Sendable (Collector) throws -> String
}

@MainActor @Observable final class Workspace {
  let collector: Collector
  var destination = Destination.overview
  var pane = "General"
  var settings = [String: String]()
  var filters = Filters()
  var history: HistorySnapshot?
  var report: Report?
  var overviewReport: Report?
  private var eventsFromOverview = false
  var eventReport: Report? { eventsFromOverview ? overviewReport : report }
  var selected: Report?
  var pending: Decision?
  var failure: FailureSummary?
  var live: DriveObservation?
  var checked: Date?
  var message = ""
  var problem = ""
  var approval: Approval?
  var page = 0
  var busy = false
  var statusID = UUID()
  var started = false
  var captureNote = ""
  var refreshID = UUID()
  var canExport: Bool { !busy && selected?.rows.isEmpty == false }
  var unit: String { settings["general.units"] ?? "GB" }
  var appearance: ColorScheme? {
    switch settings["general.appearance"] {
    case "light": .light
    case "dark": .dark
    default: nil
    }
  }

  init(_ collector: Collector) { self.collector = collector }

  func navigate(_ target: Destination, fromOverview: Bool = false) {
    guard !busy else { return }
    eventsFromOverview = target == .events && fromOverview
    destination = target
    page = 0
  }

  func refresh() async {
    let id = UUID()
    refreshID = id
    let (config, last, decision, state) = await Task.detached { [collector] in
      (
        Result { try collector.configuration() }, Result { try collector.latestFailure() },
        Result { try collector.pending() }, Result { try collector.history(series: "all") }
      )
    }.value
    guard id == refreshID else { return }
    statusID = id
    failure = try? last.get()
    pending = try? decision.get()
    let incoming = try? state.get()
    if history?.stamp != incoming?.stamp {
      // Invalidate both sides together. Never edit a visible row with a newer revision token.
      report = nil
      overviewReport = nil
      selected = nil
      if !busy { live = nil }
    }
    history = incoming
    problem = ""
    do {
      let fresh = try config.get()
      let zone = collector.zone
      if !started || settings["general.period"] != fresh["general.period"] {
        filters.preset(fresh["general.period"] ?? "1y", zone: zone)
      } else if filters.period != "custom" {
        let override = filters.resolution
        filters.preset(filters.period, zone: zone)
        filters.resolution = override
      }
      if !started {
        destination = Destination(rawValue: fresh["general.start"] ?? "") ?? .overview
        started = true
      }
      if settings["collection.device"] != fresh["collection.device"]
        || settings["collection.smartctl"] != fresh["collection.smartctl"]
      {
        live = nil
      }
      settings = fresh
      let history = try state.get()
      if !filters.series.isEmpty && filters.series != "all"
        && history.devices[filters.series] == nil
      {
        filters.series = ""
        message = "Series changed. Showing the current selection."
      }
      let (data, overview) = try await Task.detached { [collector, filters] in
        let data = try collector.report(filters.query(history, zone: zone), in: zone)
        guard !filters.series.isEmpty else { return (data, data) }
        var active = filters
        active.series = ""
        return (data, try collector.report(active.query(history, zone: zone), in: zone))
      }.value
      guard id == refreshID else { return }
      guard data.stamp == history.stamp, overview.stamp == history.stamp else {
        throw Fault("History changed. Reload before continuing.")
      }
      report = data
      overviewReport = overview
      select()
      _ = try last.get()
      _ = try decision.get()
    } catch {
      guard id == refreshID else { return }
      report = nil
      overviewReport = nil
      selected = nil
      problem = error.localizedDescription
    }
  }

  func select() {
    page = 0
    selected = report?.selected(
      search: filters.search, sort: filters.sort, descending: filters.descending)
  }

  func scheduleChanged(_ error: String?) async {
    live = nil
    await refresh()
    message = error ?? ""
  }

  func reload() {
    guard !busy else { return }
    busy = true
    Task {
      defer { busy = false }
      await refresh()
    }
  }

  @discardableResult
  func perform(_ work: @escaping @Sendable (Collector) throws -> String) -> Task<Void, Never>? {
    guard !busy else { return nil }
    busy = true
    message = ""
    live = nil
    return Task {
      defer { busy = false }
      do { message = try await Task.detached { [collector] in try work(collector) }.value } catch {
        message = error.localizedDescription
      }
      await refresh()
    }
  }

  func approve(_ item: Approval) {
    approval = nil
    perform(item.apply)
  }

  func observe(capture: Bool, decision: Decision? = nil, link: Bool = false) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    let note = captureNote.isEmpty ? nil : captureNote
    do {
      let result = try await Task.detached { [collector] in
        if capture {
          return try collector.capture(note: note, confirming: decision, linkImport: link)
        }
        return CaptureResult.recorded(try collector.status())
      }.value
      switch result {
      case .pending:
        live = nil
        message = "No reading recorded. Review the change in Collection settings."
        destination = .settings
        pane = "Collection"
      case .recorded(let value):
        live = value
        checked = Date()
        if capture { captureNote = "" }
        message = capture ? "Reading recorded." : "Live status refreshed. History is unchanged."
      }
    } catch {
      live = nil
      message = error.localizedDescription
    }
    await refresh()
  }
}
