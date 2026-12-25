import DiskWearCore
import SwiftUI

struct Pager: View {
  @Binding var page: Int
  let count: Int
  var body: some View {
    if count > 50 {
      HStack {
        Button("Previous") { page -= 1 }.disabled(page == 0)
        Text("\((page*50+1).groupedNumber)–\((min(count,page*50+50)).groupedNumber) of \(count.groupedNumber)").monospacedDigit()
        Button("Next") { page += 1 }.disabled((page + 1) * 50 >= count)
      }
    }
  }
}

extension ReportRow {
  var collapsedIdentity: String {
    "Series \(series) · ID \(id)" + (written.map { " · Lifetime \($0.groupedNumber) units" } ?? "")
  }
}

struct Browser: View {
  @Bindable var model: Workspace
  @State private var edit: Edit?
  @State private var draft = Filters()
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Picker(
          "Period",
          selection: Binding(
            get: { draft.period }, set: { draft.preset($0, zone: model.collector.zone) })
        ) {
          ForEach(Collector.options("general.period"), id: \.self) { Text($0.capitalized).tag($0) }
          Text("Custom").tag("custom")
        }
        Picker("Series", selection: $draft.series) {
          Text("Active or all").tag("")
          Text("All").tag("all")
          ForEach((model.history?.devices ?? [:]).keys.sorted(), id: \.self) { id in
            Text("\(model.history?.devices[id] ?? "") · \(id.prefix(8))").tag(id)
          }
        }
        Picker("Group", selection: $draft.resolution) {
          Text("Auto").tag(nil as Resolution?)
          ForEach(Resolution.allCases, id: \.self) {
            Text($0.rawValue.capitalized).tag(Optional($0))
          }
        }
      }
      HStack {
        Text("From")
        TextField("YYYY-MM-DD", text: bound(\.from))
        Text("Through")
        TextField("YYYY-MM-DD", text: bound(\.until))
        Button("Apply range") {
          draft.search = model.filters.search
          draft.sort = model.filters.sort
          draft.descending = model.filters.descending
          model.applyRange(draft)
        }.keyboardShortcut(.return, modifiers: .command).disabled(model.applying)
      }
      HStack {
        TextField("Find in result rows", text: $model.filters.search)
          .onChange(of: model.filters.search) { model.select() }
        Picker("Sort", selection: $model.filters.sort) {
          ForEach(HistoryColumn.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }.frame(width: 155).onChange(of: model.filters.sort) { model.select() }
        Button {
          model.filters.descending.toggle()
          model.select()
        } label: {
          Image(systemName: model.filters.descending ? "arrow.down" : "arrow.up")
        }.accessibilityLabel(model.filters.descending ? "Descending" : "Ascending")
        Menu("Export") {
          ForEach([ReportFormat.html, .csv, .json], id: \.self) { format in
            Button(format.rawValue.uppercased()) {
              if let report = model.selected {
                model.approval = Approval(
                  title: "Export \(format.rawValue.uppercased()) to Exports?",
                  details: report.summary
                ) {
                  try $0.export(report, format: format).path
                }
              }
            }
          }
        }.fixedSize().disabled(!model.canExport)
      }
    }.onAppear { draft = model.filters }
      .onChange(of: model.started) { draft = model.filters }
    if let report = model.selected {
      Text(report.chartSummary).font(.callout).textSelection(.enabled).help(report.summary)
      if report.rows.isEmpty {
        Text("No matching observations. Clear the search or apply a wider period.")
      } else {
        Timeline(report: report, plot: model.historyPlot, unit: model.unit)
        Pager(page: $model.page, count: report.rows.count)
        HStack {
          Text("End or period start")
          Spacer()
          Text("Delta units").frame(width: 130, alignment: .trailing)
          Text("GB/day").frame(width: 125, alignment: .trailing)
        }.font(.headline)
        LazyVStack(alignment: .leading, spacing: 10) {
          ForEach(report.page(model.page, size: 50)) { row in
            DisclosureGroup {
              RowDetails(row: row, report: report) { reading in
                if let state = model.history { edit = Edit(reading: reading, state: state) }
              }
            } label: {
              VStack(alignment: .leading, spacing: 4) {
                HStack {
                  Text(row.label)
                  if row.estimatedDelta || row.estimatedRate {
                    Text("Estimated").font(.callout.weight(.medium)).foregroundStyle(Color.copper)
                  } else if row.legacy != nil {
                    Text("Imported").font(.callout).foregroundStyle(.secondary)
                  }
                  Spacer()
                  Text(row.displayDelta?.groupedNumber ?? "—").frame(width: 130, alignment: .trailing)
                  Text(row.displayRate.map { amount($0) } ?? "—")
                    .frame(width: 125, alignment: .trailing).foregroundStyle(Color.ocean)
                }.monospacedDigit()
                if let linked = row.estimatedBridge {
                  Group {
                    if row.importedTotal != nil || row.measured != nil {
                      Text("Since last import · \(linked.units.groupedNumber) units at \(amount(linked.gbPerDay)) GB/day")
                    } else {
                      Text("From last import to first capture")
                    }
                    if let observed = row.observedGBPerDay {
                      Text("Measured after first capture · \(amount(observed)) GB/day")
                    }
                  }.font(.callout).foregroundStyle(.secondary)
                } else if let total = row.estimatedImport {
                  Text(total.days == 1 ? "Writes spread across 1 covered day" : "Writes spread across \(Int(total.days).groupedNumber) covered days")
                    .font(.callout).foregroundStyle(.secondary)
                }
                if !row.estimatedRate, row.observedGBPerDay != nil, let imported = row.importedTotal {
                  Text("Rate above is measured. Imports account for \(imported.units.groupedNumber) units at \(amount(imported.gbPerDay)) GB/day.")
                    .font(.callout).foregroundStyle(.secondary)
                }
                if !row.estimatedDelta && (!row.coverage.isEmpty || !row.note.isEmpty) {
                  Text(([row.coverage.joined(separator: ", "), row.note]).filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary)
                }
                if model.historyPlot.series.count > 1 || !report.search.isEmpty {
                  Text(row.collapsedIdentity).font(.caption).foregroundStyle(.secondary)
                }
              }
            }
            Divider()
          }
        }
      }
    }
    Color.clear.frame(height: 0).sheet(item: $edit) { item in
      Editor(edit: item, collector: model.collector) { approval in
        edit = nil
        model.approval = approval
      }
    }
  }
  func bound(_ path: WritableKeyPath<Filters, String>) -> Binding<String> {
    Binding(
      get: { draft[keyPath: path] },
      set: {
        draft[keyPath: path] = $0
        draft.period = "custom"
      })
  }
}

struct RowDetails: View {
  let row: ReportRow
  let report: Report
  let edit: (HistoryRow) -> Void
  @State private var page = 0
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(row.collapsedIdentity).font(.caption).textSelection(.enabled)
      if let live = row.estimatedLive {
        Text("Writes are split by elapsed time across period boundaries.")
        Text("Share of crossing intervals · \(live.units.groupedNumber) units · \(amount(live.gbPerDay)) GB/day")
        if row.estimatedBridge == nil && row.estimatedImport == nil {
          Text(row.coverage.joined(separator: ", ")).foregroundStyle(.secondary)
        }
      }
      if let linked = row.estimatedBridge {
        Text("Estimated from the end of the final imported day to the first live reading.")
        Text("This period’s share · \(linked.units.groupedNumber) units · \(amount(linked.gbPerDay)) GB/day")
        if row.estimatedImport == nil { Text(row.coverage.joined(separator: ", ")).foregroundStyle(.secondary) }
      }
      if let estimate = row.estimatedImport {
        Text("Estimated import · \(estimate.units.groupedNumber) units · \(amount(estimate.gbPerDay)) GB/day")
        Text("Includes whole imports plus the share of each crossing interval. Exact coverage follows.")
        Text(row.coverage.joined(separator: ", ")).foregroundStyle(.secondary)
      }
      if let reading = row.reading {
        Text("Lifetime \(reading.written.groupedNumber) units · \(amount(row.lifetimeTB)) TB")
        Button("Correct observation") { edit(reading) }
      }
      if let total = row.measured {
        Text("Measured \(amount(total.gb)) GB · \(amount(total.gbPerDay)) GB/day")
      }
      if let total = row.legacy {
        Text("Imported \(amount(total.gb)) GB · \(amount(total.gbPerDay)) GB/day")
      }
      Pager(page: $page, count: row.spans.count)
      ForEach(row.spans.dropFirst(page * 50).prefix(50), id: \.reading.id) { span in
        Text(span.detail(report.formatter)).textSelection(.enabled)
        if row.reading == nil {
          if let note = span.reading.note { Text(note) }
          Button("Correct closing observation") { edit(span.reading) }
        }
      }
    }.padding(.vertical, 8)
  }
}

struct Edit: Identifiable {
  let id = UUID()
  let reading: HistoryRow
  let state: HistorySnapshot
  var fields: [EditableField] {
    reading.instant == nil
      ? [.note, .written, .startLabel, .endLabel] : [.note, .written, .instant]
  }
  func original(_ field: EditableField, start: Bool) -> String {
    switch field {
    case .note: reading.note ?? ""
    case .instant: reading.instant.map { String($0) } ?? ""
    case .startLabel: reading.startLabel ?? ""
    case .endLabel: reading.endLabel ?? ""
    case .written: start ? reading.low ?? "" : reading.written
    }
  }
  func target(_ field: EditableField, start: Bool) -> String {
    guard field == .written else { return reading.id }
    return (start ? reading.startBoundary : reading.endBoundary) ?? reading.id
  }
}

struct Editor: View {
  let edit: Edit
  let collector: Collector
  let confirm: (Approval) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var field = EditableField.note
  @State private var start = false
  @State private var value = ""
  @State private var reason = ""
  @State private var problem = ""
  @State private var revision: Int64?
  @State private var busy = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Correct observation").font(.title2)
      Picker("Field", selection: $field) {
        ForEach(edit.fields, id: \.self) { Text($0.rawValue).tag($0) }
      }.onChange(of: field) { reset() }
      if field == .written && edit.reading.startBoundary != nil {
        Toggle("Opening boundary", isOn: $start).onChange(of: start) { reset() }
      }
      let revisions = edit.state.revisions.filter {
        $0.target == edit.target(field, start: start) && $0.field == field
      }
      if !revisions.isEmpty {
        Picker("Action", selection: $revision) {
          Text("Edit").tag(nil as Int64?)
          ForEach(revisions, id: \.id) { r in
            let before = field == .written ? r.before?.groupedNumber : r.before
            Text("Revert #\(r.id) to \(before ?? "empty") · \(r.reason)").tag(Optional(r.id))
          }
        }
      }
      if revision == nil {
        Text(
          field == .instant
            ? "Unix seconds (UTC)"
            : field == .written ? "Cumulative write units" : field.rawValue.capitalized)
        TextField("Value", text: $value)
      }
      TextField("Reason required", text: $reason)
      if !problem.isEmpty { Text(problem).foregroundStyle(.red) }
      HStack {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        Button("Preview changes") { preview() }.disabled(
          reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.disabled(busy).padding(24).frame(width: 500).onAppear { reset() }
  }

  func reset() {
    value = edit.original(field, start: start)
    revision = nil
  }

  func preview() {
    busy = true
    let target = edit.target(field, start: start)
    Task {
      defer { busy = false }
      do {
        let correction = try await Task.detached {
          [collector, edit, reason, value, revision, field] in
          if let revision {
            return try collector.revert(edit.state, revision: revision, reason: reason)
          }
          return try collector.preview(
            edit.state, target: target, field: field, value: value, reason: reason)
        }.value
        let details = zip(correction.before, correction.after).map { a, b in
          func describe(_ row: HistoryRow) -> String {
            let date =
              row.instant.map { String($0) } ?? "\(row.startLabel ?? "") to \(row.endLabel ?? "")"
            return "\(date) · \(row.written.groupedNumber) units · Δ \(row.delta.groupedNumber) · \(row.note ?? "")"
          }
          return a == b ? describe(a) : "\(describe(a))\n→ \(describe(b))"
        }.joined(separator: "\n\n")
        confirm(
          Approval(title: "Apply correction?", details: reason + "\n\n" + details) {
            try $0.apply(correction)
            return "Correction saved."
          })
      } catch { problem = error.localizedDescription }
    }
  }
}
