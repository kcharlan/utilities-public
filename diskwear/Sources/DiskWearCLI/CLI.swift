import DiskWearCore
import Foundation

public enum CLI {
  public static let usage = """
    Usage: diskwear [status [--json]]
           diskwear capture [--note TEXT]
           diskwear history [--raw] [--last N] [--series ID|all] [--json]
           diskwear --version | --help
    Status probes without recording. Capture saves a manual reading.
    \(maintenanceUsage)
    """
  public static func collector() -> Collector {
    #if DEBUG
      if let root = ProcessInfo.processInfo.environment["DISKWEAR_TEST_ROOT"] {
        return Collector.harness(root)
      }
    #endif
    return Collector()
  }

  public static func run(_ args: [String], quiet: Bool = false) -> Int32 {
    func error(_ message: String, code: Int32) -> Int32 {
      FileHandle.standardError.write(Data((message + "\n").utf8))
      return code
    }
    if [["--help"], ["status", "--help"], ["capture", "--help"], ["history", "--help"]].contains(
      args)
    {
      print(usage)
      return 0
    }
    if args == ["--version"] {
      print(diskWearVersion)
      return 0
    }
    do {
      if args.first == "history" {
        var options = args.dropFirst()
        var seen = Set<String>()
        var last: Int?
        var series: String?
        while let key = options.popFirst() {
          guard seen.insert(key).inserted else { return error(usage, code: 2) }
          switch key {
          case "--raw", "--json": break
          case "--series":
            guard let value = options.popFirst(), value == "all" || UUID(uuidString: value) != nil
            else { return error(usage, code: 2) }
            series = value
          case "--last":
            guard let raw = options.popFirst(), let n = Int(raw), n > 0 else {
              return error(usage, code: 2)
            }
            last = n
          default: return error(usage, code: 2)
          }
        }
        let snapshot: HistorySnapshot
        do { snapshot = try collector().history(series: series) } catch let fault as Fault
          where fault.message == "Unknown series."
        { return error(fault.message, code: 2) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd"
        let dated = snapshot.rows.map { row in
          (row.instant ?? format.date(from: row.endLabel ?? "")?.timeIntervalSince1970 ?? 0, row)
        }
        let rows = dated.sorted { a, b in
          if a.0 != b.0 { return a.0 < b.0 }
          if a.1.series != b.1.series { return a.1.series < b.1.series }
          if let x = Int(a.1.id), let y = Int(b.1.id) { return x < y }
          return a.1.id < b.1.id
        }.suffix(last ?? dated.count).map(\.1)
        if seen.contains("--json") {
          print(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self))
        } else {
          for row in rows {
            let label = row.endLabel ?? String(row.instant ?? 0)
            print("\(label) \(row.series) \(row.id) \(row.written) write units \(row.note ?? "")")
          }
        }
        return 0
      }
      if let first = args.first, maintenanceNames.contains(first) {
        let code = try maintenance(args)
        return code == 2 ? error(maintenanceUsage, code: 2) : code
      }
      let value: Observation
      if [[], ["status"], ["--json"], ["status", "--json"]].contains(args) {
        value = try collector().status()
      } else if args == ["capture"]
        || (args.count == 3 && args.prefix(2) == ["capture", "--note"] && !args[2].hasPrefix("--"))
      {
        switch try collector().capture(note: args.count == 3 ? args[2] : nil) {
        case .recorded(let observation): value = observation
        case .pending(let decision):
          return error(
            "Pending \(decision.cause) decision at \(decision.instant), \(decision.written) units. Open Disk Wear to confirm.",
            code: 1)
        }
      } else {
        return error(usage, code: 2)
      }
      if !quiet {
        if args.contains("--json") {
          print(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
        } else {
          print(
            "\(value.disk) \(value.model), \(value.capacity) bytes, \(value.written) write units, \(value.percentageUsed)% used"
          )
          print(
            "SMART \(value.passed ? "passed":"failed"), warning \(value.warning), media errors \(value.mediaErrors), alerts \(value.alerts)"
          )
        }
      }
      return 0
    } catch let fault as Fault { return error(fault.message, code: 1) } catch _ {
      return error(
        "Disk Wear operation failed. Check private state and tool availability.", code: 1)
    }
  }
}
