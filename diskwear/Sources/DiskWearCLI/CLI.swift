import DiskWearCore
import Foundation

public enum CLI {
  public static let usage = """
    Disk Wear  •  SSD health and write history

    Usage: diskwear [command] [options]

    Drive
      status [--json]           Check health without recording (default)
      open                      Open or focus the app
      capture [--note TEXT]     Record a reading
      capture --link-import ID  Confirm a pending import with a fresh reading
      schedule ACTION           Manage automatic collection

    History and reports
      history [--last N]        Browse readings or grouped intervals
      events [--type TYPE]      Show changes, warnings and missed runs
      wear                      Show wear milestones
      export csv|html|json      Save a report

    Backups and storage
      backup                    Create, list, verify or prune backups
      verify [FILE]             Check the live database or a backup
      restore FILE              Restore a verified backup
      compact                   Reclaim unused database space
      storage                   Show disk usage
      cleanup                   Review and remove expired files

    Settings and diagnostics
      config list|get|set       View or change settings
      doctor [--verbose]        Check device access, backups and scheduling
      logs [--follow]           Read or follow the log
      diagnostics export        Save a diagnostic archive

    Examples
      diskwear open
      diskwear history --last 7
      diskwear schedule install --daily --at 23:55

    Use diskwear COMMAND --help for options or diskwear --version for the version.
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
        return code == 2 ? error(first == "config" ? configUsage : maintenanceUsage, code: 2) : code
      }
      let value: Observation
      if [[], ["status"], ["--json"], ["status", "--json"]].contains(args) {
        value = try collector().status()
      } else if args == ["capture"]
        || (args.count == 3 && args[0] == "capture" && ["--note", "--link-import"].contains(args[1])
          && !args[2].hasPrefix("--") && (args[1] == "--note" || !args[2].isEmpty))
      {
        if !headless && !quiet { return try forward(["--manual"] + args.dropFirst()) }
        let device = collector()
        let result: CaptureResult
        if args.count == 3 && args[1] == "--link-import" {
          guard let pending = try device.pending(), pending.linkableSeries != nil else {
            return error("No compatible import is pending. Review Collection in Disk Wear.", code: 1)
          }
          guard pending.linkToken == args[2] else {
            return error("Pending decision changed. Run diskwear capture and review again.", code: 1)
          }
          result = try device.capture(confirming: pending, linkImport: true)
        } else {
          result = try device.capture(note: args.count == 3 ? args[2] : nil)
        }
        switch result {
        case .recorded(let observation): value = observation
        case .pending(let decision):
          let tip = decision.linkableSeries == nil
            ? "Open Disk Wear to confirm."
            : "Open Disk Wear to review. To link, run\ndiskwear capture --link-import \(decision.linkToken)"
          return error(
            "Pending \(decision.cause) decision at \(decision.instant), \(decision.written.groupedNumber) units. \(tip)",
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
            "\(value.disk) \(value.model), \(value.capacity.groupedNumber) bytes, \(value.written.groupedNumber) write units, \(value.percentageUsed)% used"
          )
          print(
            "SMART \(value.passed ? "passed":"failed"), warning \(value.warning), media errors \(value.mediaErrors.groupedNumber), alerts \(value.alerts)"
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
