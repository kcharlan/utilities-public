import DiskWearCore
import Foundation

extension CLI {
  static let reportUsage = """
    diskwear history [--last N] [--json] [MODE]
    diskwear events [--type TYPE] [--json]
    diskwear wear [--json]
    diskwear export csv|html|json [--output DIRECTORY] [MODE]
    Filters: --from YYYY-MM-DD --until YYYY-MM-DD --series ID|all
    MODE: --raw --intervals --daily --weekly --monthly --quarterly --yearly
    TYPE: \(EventType.allCases.map(\.rawValue).joined(separator:", "))
    History and JSON default to raw. JSON export defaults to all series.
    CSV and HTML default to intervals. Dates include both local calendar boundaries.
    """
  static func reports(_ args: [String]) throws -> Int32 {
    guard let name = args.first else { return 2 }
    var rest = args.dropFirst()
    var format: ReportFormat?
    if rest.elementsEqual(["--help"]) {
      print(reportUsage)
      return 0
    }
    if name == "export" {
      guard let raw = rest.popFirst(), let kind = ReportFormat(rawValue: raw) else { return 2 }
      format = kind
      if rest.elementsEqual(["--help"]) {
        print(reportUsage)
        return 0
      }
    }
    var output: URL?
    var mode: Resolution?
    var series: String?
    var from: String?
    var until: String?
    var last: Int?
    var type: EventType? = name == "wear" ? .wear : nil
    var seen = Set<String>()
    while let key = rest.popFirst() {
      guard key.hasPrefix("--"), seen.insert(key).inserted else { return 2 }
      if key == "--json", format == nil { continue }
      if let resolution = Resolution(rawValue: String(key.dropFirst(2))) {
        guard mode == nil, name == "history" || format != nil else { return 2 }
        mode = resolution
        continue
      }
      guard let value = rest.popFirst(), !value.isEmpty, !value.hasPrefix("--") else { return 2 }
      switch key {
      case "--output" where format != nil: output = URL(fileURLWithPath: value)
      case "--type" where name == "events":
        guard let key = EventType(rawValue: value) else { return 2 }
        type = key
      case "--last" where name == "history":
        guard let n = Int(value), n > 0 else { return 2 }
        last = n
      case "--from": from = value
      case "--until": until = value
      case "--series": series = value
      default: return 2
      }
    }
    if format == .json && series == nil { series = "all" }
    guard
      let query = try? ReportQuery(
        mode: mode ?? (format == .csv || format == .html ? .intervals : .raw),
        from: from, until: until, series: series, last: last)
    else { return 2 }
    let worker = collector()
    let report: Report
    do { report = try worker.report(query) } catch let error as Fault
      where error.message == "Unknown series."
    { return 2 }
    if let format {
      print(try worker.export(report, format: format, output: output).path)
      return 0
    }
    if name == "events" || name == "wear" {
      let events = report.events.filter { type == nil || $0.category == type }
      try render(
        events, json: seen.contains("--json"),
        text: ([report.zone]
          + events.map {
            let date = $0.dateLabel ?? Date(timeIntervalSince1970: $0.instant ?? 0).ISO8601Format()
            return "\(date) \($0.series ?? "host") \($0.category.rawValue) \($0.evidence)"
          }).joined(separator: "\n"))
    } else {
      try render(
        report.rows, json: seen.contains("--json"),
        text: ([report.summary] + report.rows.map(\.description)).joined(separator: "\n"))
    }
    return 0
  }
}
