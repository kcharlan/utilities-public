import DiskWearCore
import Foundation

public enum CLI {
  public static let usage = """
    Usage: diskwear [status [--json]]
           diskwear open
           diskwear capture [--note TEXT]
    \(reportUsage)
           diskwear --version | --help
    Status probes without recording. Capture saves a manual reading.
    \(maintenanceUsage)
    \(jobUsage)
    """
  public static func collector() -> Collector {
    #if DEBUG
      if let root = ProcessInfo.processInfo.environment["DISKWEAR_TEST_ROOT"] {
        return Collector.harness(root)
      }
    #endif
    return Collector()
  }

  public static func run(_ args: [String], quiet: Bool = false, headless: Bool = false) -> Int32 {
    func error(_ message: String, code: Int32) -> Int32 {
      FileHandle.standardError.write(Data((message + "\n").utf8))
      return code
    }
    if [
      ["--help"], ["open", "--help"], ["status", "--help"], ["capture", "--help"],
      ["history", "--help"],
    ].contains(
      args)
    {
      print(usage)
      if args == ["open", "--help"], let path = try? Command.pairedExecutable() {
        print("Signed application executable: \(path)")
      }
      return 0
    }
    if args == ["--version"] {
      print(diskWearVersion)
      return 0
    }
    do {
      if args == ["open"] {
        try Command.openApp()
        return 0
      }
      if args.first == "schedule" {
        let code = try schedule(Array(args.dropFirst()))
        return code == 2 ? error(jobUsage, code: 2) : code
      }
      if let first = args.first, ["history", "events", "wear", "export"].contains(first) {
        let code = try reports(args)
        return code == 2 ? error(reportUsage, code: 2) : code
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
        if !headless && !quiet { return try forward(["--manual"] + args.dropFirst()) }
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
