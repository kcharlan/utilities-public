import Darwin
import DiskWearCore
import Foundation
import Synchronization

extension CLI {
  static let maintenanceUsage = """
    Backups and storage
      diskwear backup [--output DIRECTORY]
      diskwear backup --list | --verify-all
      diskwear backup --prune [--dry-run]
      diskwear verify [FILE]
      diskwear restore FILE [--dry-run]
      diskwear compact [--dry-run]
      diskwear storage
      diskwear cleanup [--dry-run]

    Restore, compact, prune and cleanup prompt before making changes.
    Use --dry-run to preview changes without applying them.

    Diagnostics
      diskwear doctor [--verbose]
      diskwear diagnostics export [--output DIRECTORY]
      diskwear logs [--last N] [--level LEVEL] [--component NAME]
                    [--from YYYY-MM-DD] [--until YYYY-MM-DD] [--follow]

    Queries and dry runs accept --json.
    """
  static let configUsage = """
    Settings
      diskwear config list [--json]
      diskwear config get KEY [--json]
      diskwear config set KEY VALUE [--duration Nh]

    Use --duration for debug or trace logging (1–168 hours, default 24).

    Keys
    \(Collector.maintenanceKeys.map { "  " + $0 }.joined(separator: "\n"))
    """
  static let maintenanceNames = [
    "backup", "verify", "restore", "compact", "storage", "cleanup", "doctor", "diagnostics", "logs",
    "config",
  ]
  static func confirmation(_ preview: String) -> Bool {
    FileHandle.standardError.write(Data((preview + "\nType yes to continue: ").utf8))
    return isatty(STDIN_FILENO) == 1 && readLine() == "yes"
  }
  static func render<T: Encodable>(_ value: T, json: Bool, text: String) throws {
    if json {
      print(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
    } else {
      print(text)
    }
  }
  static func maintenance(_ args: [String]) throws -> Int32 {
    guard let name = args.first else { return 2 }
    let usage: Int32 = 2
    var rest = Array(args.dropFirst())
    if rest == ["--help"]
      || (name == "config"
        && [["list", "--help"], ["get", "--help"], ["set", "--help"]].contains(rest))
      || (name == "diagnostics" && rest == ["export", "--help"])
    {
      print(name == "config" ? configUsage : maintenanceUsage)
      return 0
    }
    func flag(_ value: String) -> Bool {
      guard let index = rest.firstIndex(of: value) else { return false }
      rest.remove(at: index)
      return true
    }
    let json = flag("--json")
    let dry = flag("--dry-run")
    let worker = collector()
    func path(_ value: String) -> URL? {
      value.isEmpty || value.hasPrefix("--") ? nil : URL(fileURLWithPath: value)
    }
    func dictionary(_ result: [String: String]) throws {
      try render(
        result, json: json,
        text: result.keys.sorted().map { key in
          let value = result[key] ?? ""
          return "\(key) = \(name == "doctor" ? value.groupedNumber : value)"
        }.joined(separator: "\n"))
    }
    switch name {
    case "backup" where rest == ["--list"] || rest == ["--verify-all"]:
      guard !dry else { return usage }
      let report = try worker.inventory()
      try render(report, json: json, text: report.text)
      return report.problems.isEmpty ? 0 : 1
    case "cleanup" where rest.isEmpty, "backup" where rest == ["--prune"]:
      guard !json || dry, name == "backup" || rest.isEmpty else { return usage }
      let result = try worker.clean(general: name == "cleanup", dryRun: dry, confirm: confirmation)
      try render(["preview": result], json: json, text: result)
    case "diagnostics", "backup":
      guard !dry, !json else { return usage }
      if name == "diagnostics" {
        guard rest.first == "export" else { return usage }
        rest.removeFirst()
      }
      var output: URL?
      if !rest.isEmpty {
        guard rest.count == 2, rest[0] == "--output", let directory = path(rest[1]) else {
          return usage
        }
        output = directory
      }
      let result =
        try name == "backup" ? worker.backup(output: output) : worker.diagnostics(output: output)
      print(result.path)
    case "verify":
      guard !dry, rest.isEmpty || (rest.count == 1 && path(rest[0]) != nil) else { return usage }
      let result = try worker.verify(rest.first.flatMap(path))
      try render(["verification": result], json: json, text: result)
    case "restore", "compact":
      guard !json || dry, name == "compact" ? rest.isEmpty : rest.count == 1 && path(rest[0]) != nil
      else { return usage }
      let result = try worker.rebuild(
        restore: rest.first.flatMap(path), dryRun: dry, confirm: confirmation)
      try render(["preview": result], json: json, text: result)
    case "storage":
      guard rest.isEmpty, !dry else { return usage }
      let report = try worker.storage()
      try render(report, json: json, text: report.text)
    case "doctor":
      guard !dry, rest.isEmpty || rest == ["--verbose"] else { return usage }
      try dictionary(worker.doctor(verbose: !rest.isEmpty))
    case "config":
      guard !dry else { return usage }
      if rest == ["list"] {
        try dictionary(worker.configuration())
      } else if rest.count == 2, rest[0] == "get", Collector.maintenanceKeys.contains(rest[1]) {
        let value = try worker.configuration()[rest[1]] ?? ""
        try render([rest[1]: value], json: json, text: value)
      } else {
        guard !json, rest.count == 3 || rest.count == 5, rest[0] == "set" else { return usage }
        var hours: Int?
        if rest.count == 5 {
          guard rest[3] == "--duration", rest[4].hasSuffix("h"), let count = Int(rest[4].dropLast())
          else { return usage }
          hours = count
        }
        guard Collector.validSetting(rest[1], rest[2], hours: hours) else { return usage }
        print(try worker.configure(rest[1], rest[2], hours: hours))
      }
    case "logs":
      guard !dry, let filter = LogFilter(rest) else { return usage }
      try filter.run(worker, json: json)
    default: return usage
    }
    return 0
  }
}

struct LogFilter {
  var level: String?
  var component: String?
  var last: Int?
  var start: Date?
  var end: Date?
  var follow = false

  init?(_ args: [String], zone: TimeZone = .current) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    func date(_ value: String) -> Date? {
      guard value.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else { return nil }
      let parts = value.split(separator: "-").compactMap { Int($0) }
      let c = DateComponents(year: parts[0], month: parts[1], day: parts[2])
      guard parts[0] > 0, c.isValidDate(in: calendar) else { return nil }
      return calendar.date(from: c)
    }
    var seen = Set<String>()
    var it = args.makeIterator()
    while let key = it.next() {
      guard seen.insert(key).inserted else { return nil }
      if key == "--follow" {
        follow = true
        continue
      }
      guard let value = it.next(), !value.hasPrefix("--"), !value.isEmpty else { return nil }
      switch key {
      case "--level":
        guard ["error", "warning", "info", "debug", "trace"].contains(value) else { return nil }
        level = value
      case "--component": component = value
      case "--last":
        guard let n = Int(value), n > 0 else { return nil }
        last = n
      case "--from":
        guard let d = date(value) else { return nil }
        start = d
      case "--until":
        guard let d = date(value) else { return nil }
        end = calendar.dateInterval(of: .day, for: d)?.end
      default: return nil
      }
    }
    if let start, let end, start >= end { return nil }
  }

  func run(_ worker: Collector, json: Bool) throws {
    let stopped = Mutex<Bool>(false)
    let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    if follow { signal(SIGINT, SIG_IGN) }
    source.setEventHandler { stopped.withLock { $0 = true } }
    source.resume()
    defer {
      source.cancel()
      if follow { signal(SIGINT, SIG_DFL) }
    }
    var seen = Set<String>()
    var first = true
    repeat {
      let rows = try worker.logs().filter { row in
        guard let raw = row["timestamp"], let time = try? Date(raw, strategy: .iso8601) else {
          return false
        }
        return (level == nil || row["level"] == level)
          && (component == nil || row["component"] == component)
          && time >= (start ?? .distantPast) && time < (end ?? .distantFuture)
      }
      let fresh = rows.filter { !seen.contains($0["entry"] ?? "") }
      let output = Array(fresh.suffix(first ? last ?? fresh.count : fresh.count))
      if json && !follow {
        try CLI.render(output, json: true, text: "")
      } else {
        for row in output {
          var line = try JSONEncoder().encode(row)
          line.append(10)
          FileHandle.standardOutput.write(line)
        }
      }
      if !follow { return }
      seen = Set(rows.map { $0["entry"] ?? "" })
      first = false
      usleep(250000)
    } while !stopped.withLock({ $0 })
  }
}
