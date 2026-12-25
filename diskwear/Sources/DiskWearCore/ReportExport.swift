import Foundation

public enum ReportFormat: String, Sendable { case json, html, csv }

private func escaped(_ text: String) -> String {
  text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    .replacingOccurrences(of: "'", with: "&#39;")
}

private func csvCell(_ text: String) -> String {
  let visible = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
  let risky = visible.first.map { "=+-@＝＋－＠".contains($0) } ?? false
  let prefix =
    risky || text.hasPrefix("\t") || text.hasPrefix("\r") || text.hasPrefix("\n") ? "'" : ""
  return "\"" + prefix + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
}

private func rawRate(_ n: Double?) -> String { n.map { String(format: "%.3f", $0) } ?? "unknown" }
private func rate(_ n: Double?) -> String { rawRate(n).groupedNumber }

extension Span {
  func endpoints(_ format: ISO8601DateFormatter) -> String {
    let a = (kind == .bridge ? nil : startLabel) ?? format.string(from: Date(timeIntervalSince1970: start))
    let b = endLabel ?? format.string(from: Date(timeIntervalSince1970: end))
    return a + " → " + b
  }
  package func detail(_ format: ISO8601DateFormatter) -> String {
    if let estimatedGBPerDay {
      return "Estimated bridge \(endpoints(format)) · \(deltaUnits.groupedNumber) units · \(rate(gb)) GB · \(rate(estimatedGBPerDay)) GB/day"
        + (gap ? " · gap" : "")
    }
    let saved = reading.original.map { " · saved \($0.results)" } ?? ""
    return
      "\(kind.rawValue) \(endpoints(format)) · \(deltaUnits.groupedNumber) units · \(rate(gb)) GB · \(rate(gbPerDay)) GB/day"
      + (allocated ? "" : " · unallocated") + (gap ? " · gap" : "") + saved
  }
}

extension ReportRow {
  public var description: String {
    let dates = ISO8601DateFormatter()
    dates.timeZone = TimeZone(identifier: zone)
    var values = display
    values[3] = values[3].groupedNumber
    values[4] = (estimatedDelta ? "Estimated " : "") + (displayDelta?.groupedNumber ?? "unknown")
    values[5] = (estimatedRate ? "Estimated " : "") + rate(displayRate)
    var parts = [values.joined(separator: " · ")]
    if let live = estimatedLive {
      parts.append("Estimated share of crossing intervals \(live.units.groupedNumber) units · \(rate(live.gbPerDay)) GB/day")
    }
    if let bridge = estimatedBridge, reading == nil {
      parts.append("Estimated bridge share \(bridge.units.groupedNumber) units · \(rate(bridge.gbPerDay)) GB/day")
    }
    if let estimatedImport {
      parts.append(
        "Estimated import \(estimatedImport.units.groupedNumber) units · \(rate(estimatedImport.gbPerDay)) GB/day over \(Int(estimatedImport.days).groupedNumber) days")
    }
    if let measured {
      parts.append(
        "Measured \(measured.units.groupedNumber) units · \(rate(measured.gb)) GB · \(rate(measured.gbPerDay)) GB/day"
      )
    }
    if let legacy {
      parts.append(
        "Legacy \(legacy.units.groupedNumber) units · \(rate(legacy.gb)) GB · \(rate(legacy.gbPerDay)) GB/day")
    }
    for span in spans where reading != nil || !span.allocated { parts.append(span.detail(dates)) }
    return parts.joined(separator: "\n  ")
  }
}

extension Report {
  package var formatter: ISO8601DateFormatter {
    let formatter = ISO8601DateFormatter()
    formatter.timeZone = TimeZone(identifier: zone)
    return formatter
  }

  func csv() -> String {
    let dates = formatter
    var lines = [
      [
        "End or period start", "Series", "ID", "Lifetime units", "Delta units", "Observed GB/day",
        "Coverage", "Note",
        "Reporting zone", "Measured GB", "Measured GB/day", "Legacy GB", "Legacy GB/day",
        "Spans and saved results", "Estimated import units", "Estimated import GB/day",
        "Estimated import days", "Estimated bridge units", "Estimated bridge GB/day",
        "Estimated bridge days", "Estimated live units", "Estimated live GB/day",
        "Estimated live days", "Calendar units", "Calendar GB/day",
      ]
    ]
    for row in rows {
      let details = row.spans.map { $0.detail(dates) + " " + ($0.reading.note ?? "") }.joined(
        separator: "\r\n")
      let span = row.spans.first
      let measured =
        row.reading == nil ? row.measured?.gb : span?.kind == .measured ? span?.gb : nil
      let legacy = row.reading == nil ? row.legacy?.gb : span?.kind == .legacy ? span?.gb : nil
      lines.append(
        row.display + [
          zone, rawRate(measured),
          rawRate(
            row.reading == nil
              ? row.measured?.gbPerDay : span?.kind == .measured ? span?.gbPerDay : nil),
          rawRate(legacy),
          rawRate(
            row.reading == nil ? row.legacy?.gbPerDay : span?.kind == .legacy ? span?.gbPerDay : nil
          ), details, row.estimatedImport?.units ?? "", rawRate(row.estimatedImport?.gbPerDay),
          row.estimatedImport.map { String(Int($0.days)) } ?? "",
          row.estimatedBridge?.units ?? "", rawRate(row.estimatedBridge?.gbPerDay),
          row.estimatedBridge.map { String($0.days) } ?? "",
          row.estimatedLive?.units ?? "", rawRate(row.estimatedLive?.gbPerDay),
          row.estimatedLive.map { String($0.days) } ?? "",
          row.reading == nil ? row.displayDelta ?? "unknown" : "",
          row.reading == nil ? rawRate(row.displayRate) : "",
        ])
    }
    return lines.map { $0.map(csvCell).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
  }

  private func chart(_ series: String, _ rows: [ReportRow], _ dates: ISO8601DateFormatter) -> String
  {
    let points = activity(series: series)
    let breaks = rows.reduce(0) {
      $0 + $1.spans.filter { ($0.gbPerDay == nil && $0.estimatedGBPerDay == nil) || $0.gap }.count
    }
    var html = "<h3>Series \(escaped(series))</h3>"
    guard let first = points.map(\.start).min(), let last = points.map(\.end).max() else {
      return html + "<p>Unknown activity. No measured duration.</p>"
    }
    let top = max(points.map(\.rate).max() ?? 0, 0.000001)
    func x(_ t: Double) -> Double { 12 + 776 * (t - first) / max(last - first, 0.000001) }
    html += """
      <p>Peak \(rate(top)) GB/day · \(breaks.groupedNumber) breaks. Blue shows measurements. Purple shows imports. Orange shows estimated spans.</p>
      <svg role="img" aria-label="Observed activity in GB per day for \(escaped(series)). Values follow in the table." viewBox="0 0 800 180">
      <path d="M12 164H788" stroke="#788895"/>
      """
    for (index, p) in points.enumerated() {
      let y = 160 - p.rate / top * 146
      let separated =
        index > 0 && !p.legacy && !points[index - 1].legacy && !p.estimated
        && !points[index - 1].estimated && !p.continues(points[index - 1])
      let inset = separated ? min(6, (x(p.end) - x(p.start)) / 2) : 0
      let kind = p.estimated ? "estimated" : p.legacy ? "legacy" : "measured"
      let color = p.estimated ? "#a34b00" : p.legacy ? "#7956B3" : "#216D91"
      html += """
        <rect class="\(kind)" x="\(x(p.start)+inset)" width="\(max(2,x(p.end)-x(p.start)-inset))" y="\(y-2.5)" height="5" fill="\(color)"><title>\(kind.capitalized) \(escaped(p.label)) · \(rate(p.rate)) GB/day</title></rect>
        """
    }
    if let reportingZone = TimeZone(identifier: zone) {
      let w = Window(query, reportingZone)
      for (index, event) in events.enumerated() where event.series == series || event.series == nil
      {
        let t = event.date(w).timeIntervalSince1970
        guard t >= first && t <= last else { continue }
        html += """
          <a href="#event-\(index)"><circle cx="\(x(t))" cy="171" r="5" fill="#a34b00"><title>\(index+1). \(event.category.rawValue) · \(escaped(event.explanation))</title></circle></a>
          """
      }
    }
    return html
      + "</svg><p>\(escaped(dates.string(from:Date(timeIntervalSince1970:first)))) to \(escaped(dates.string(from:Date(timeIntervalSince1970:last))))</p>"
  }

  func html() -> String {
    let dates = formatter
    var output = """
      <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
      <title>Disk Wear history</title><style>
      body{margin:auto;max-width:78rem;padding:clamp(1rem,4vw,3rem);color:#202c36;font:1rem/1.55 system-ui;overflow-wrap:anywhere}
      h1,h2,h3{line-height:1.2} h2{margin-top:2rem;border-top:1px solid #bfccd6;padding-top:1rem}
      svg{display:block;width:100%;background:#f2f7fa}table{border-collapse:collapse;width:100%;table-layout:fixed}
      th,td{padding:.65rem;text-align:left;vertical-align:top;border-bottom:1px solid #bfccd6;font-variant-numeric:tabular-nums}
      th{background:#e5f0f5}td:last-child{white-space:pre-wrap}caption{text-align:left;padding-bottom:1rem}
      @media(max-width:760px){thead{position:absolute;clip-path:inset(100%)}tr,td,tbody,table,caption{display:block}td{border:0;padding:.25rem 0}
      td:before{content:attr(data-label) " ";font-weight:bold}tr{padding:1rem 0;border-bottom:1px solid #bfccd6}}
      </style></head><body><main><h1>Disk Wear history</h1><p>\(escaped(summary))</p><p>Generated \(escaped(generated))</p>
      <h2>Write activity</h2><p>Measured GB/day uses elapsed time. Calendar estimates split timed writes by elapsed time and imported writes by calendar day. Unknown means insufficient coverage.</p>
      """
    let groups = Dictionary(grouping: rows, by: \.series)
    for id in groups.keys.sorted() { output += chart(id, groups[id] ?? [], dates) }
    let headers = [
      "Period and series", "Write units", "GB/day", "Coverage and rates",
      "Spans and notes",
    ]
    output +=
      "<h2>History</h2><table><caption>All matched rows in selection order. One unit is 512,000 bytes.</caption><thead><tr>"
    output += headers.map { "<th scope=\"col\">\($0)</th>" }.joined() + "</tr></thead><tbody>"
    for row in rows {
      let values = [
        row.label + " " + row.series,
        (row.written.map { "Lifetime \($0.groupedNumber) · " } ?? "")
          + (row.estimatedDelta ? "Estimated delta " : "Delta ") + (row.displayDelta?.groupedNumber ?? "unknown"),
        (row.estimatedRate ? "Estimated " : row.observedGBPerDay != nil ? "Observed " : "")
          + rate(row.displayRate),
        row.coverage.joined(separator: ", ")
          + (row.measured.map { " Measured \(rate($0.gb)) GB, \(rate($0.gbPerDay)) GB/day. Delta \($0.units.groupedNumber) units." } ?? "")
          + (row.estimatedLive.map {
            " Estimated share of crossing intervals \($0.units.groupedNumber) units, \(rate($0.gbPerDay)) GB/day."
          } ?? "")
          + (row.legacy.map { " Legacy \(rate($0.gb)) GB, \(rate($0.gbPerDay)) GB/day." } ?? "")
          + (row.estimatedBridge.map {
            " Estimated bridge share \($0.units.groupedNumber) units, \(rate($0.gbPerDay)) GB/day."
          } ?? "")
          + (row.estimatedImport.map {
            " Estimated import \($0.units.groupedNumber) units, \(rate($0.gbPerDay)) GB/day over \(Int($0.days).groupedNumber) days, including whole imports."
          } ?? ""),
        ([row.note]
          + row.spans.map {
            $0.detail(dates) + (row.reading == nil ? " " + ($0.reading.note ?? "") : "")
          }).joined(separator: "\n"),
      ]
      output +=
        "<tr>"
        + zip(headers, values).map { "<td data-label=\"\($0)\">\(escaped($1))</td>" }.joined()
        + "</tr>"
    }
    output += "</tbody></table><h2>Event key and evidence</h2><ol>"
    for (index, e) in events.enumerated() {
      let date = e.dateLabel ?? dates.string(from: Date(timeIntervalSince1970: e.instant ?? 0))
      output +=
        "<li id=\"event-\(index)\"><b>\(e.category.rawValue)</b> \(escaped(date)) · \(escaped(e.series ?? "host")) · \(escaped(e.explanation))</li>"
    }
    return output + "</ol></main></body></html>"
  }
}

extension Collector {
  public func export(_ report: Report, format: ReportFormat, output: URL? = nil) throws -> URL {
    let data: Data
    switch format {
    case .json:
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.sortedKeys]
      data = try encoder.encode(report)
    case .csv: data = Data(report.csv().utf8)
    case .html: data = Data(report.html().utf8)
    }
    return try access.capture {
      try access.state(write: true) {
        let service = recovery
        try service.checkInspection()
        var stamp = [String?]()
        if try Access.validate(access.database) {
          try Store.standalone(access.database)
          stamp = try Store(access.database, write: false, allowPrevious: true).stamp()
        }
        guard stamp == report.stamp, try access.settings().policy == report.policy,
          try service.evidence.failures().map(\.id).joined(separator: ",") == report.failureID
        else { throw changed }
        return try service.evidence.measured(.export) {
          let folder = try Folder(output ?? access.file("Exports"), privateRoot: output == nil)
          return try service.output(
            folder: folder, stem: "History", ext: format.rawValue, bytes: Int64(data.count)
          ) { url, id in
            try folder.write(data, url.lastPathComponent, id)
          } validate: { url in
            guard try Data(contentsOf: url) == data else {
              throw Fault("Report verification failed.")
            }
          }
        }
      }
    }
  }
}
