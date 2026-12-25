import DiskWearCore
import Foundation

extension CLI {
  static let jobUsage = """
    Usage: diskwear schedule ACTION [options]

    Actions
      status [--json]    Show the schedule, last result and next run
      install            Set up automatic collection (daily at 23:55 by default)
      update             Change the time or interval
      run                Capture now without moving the next run
      enable             Resume automatic collection
      disable            Pause collection and keep the schedule
      repair             Reapply the saved schedule
      remove             Unregister the job and clear the schedule

    Timing for install and update
      --daily --at HH:mm    Run daily at a 24-hour clock time
      --every Nh            Run every 1, 2, 3, 4, 6, 8 or 12 hours
      --at HH:mm            Change just the time of a daily schedule (update only)

    Examples
      diskwear schedule install --daily --at 23:55
      diskwear schedule update --every 4h
    """

  static func scheduleSummary(_ health: ScheduleStatus) -> String {
    let clock = DateFormatter()
    clock.locale = Locale(identifier: "en_US_POSIX")
    clock.timeZone = health.zone.flatMap(TimeZone.init(identifier:)) ?? .current
    clock.dateFormat = "yyyy-MM-dd HH:mm:ss z"
    var lines = ["Automatic collection"]
    func row(_ label: String, _ value: String?) {
      if let value { lines.append("  " + label.padding(toLength: 16, withPad: " ", startingAt: 0) + value) }
    }
    row("Status", health.message)
    row("Schedule", health.cadence?.description)
    row("Time zone", health.zone)
    row("Next due", health.nextDue.map(clock.string(from:)))
    row("Last attempt", health.lastAttempt.map(clock.string(from:)))
    row("Last success", health.lastSuccess.map(clock.string(from:)))
    row("Last result", health.result)
    row("Operator run", health.operatorResult)
    for key in health.failures.keys.sorted() {
      if let failure = health.failures[key] {
        row(key.capitalized + " error", "\(failure.cause) (count: \(failure.count))")
      }
    }
    if health.message == "Not installed" {
      lines += ["", "Set up daily collection with diskwear schedule install."]
    }
    return lines.joined(separator: "\n")
  }

  static func forward(_ args: [String]) throws -> Int32 {
    let output = try Command.captureApp(args)
    FileHandle.standardOutput.write(output.stdout)
    FileHandle.standardError.write(output.stderr)
    return output.status
  }

  static func schedule(_ args: [String]) throws -> Int32 {
    guard let name = args.first else { return 2 }
    let options = Array(args.dropFirst())
    if args == ["--help"]
      || (options == ["--help"]
        && (JobAction(rawValue: name) != nil || ["status", "run"].contains(name)))
    {
      print(jobUsage)
      return 0
    }
    if args == ["run"] { return try forward(["--operator"]) }
    if args == ["status"] || args == ["status", "--json"] {
      let health = collector().scheduleStatus()
      if options.isEmpty {
        print(scheduleSummary(health))
      } else {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        print(String(decoding: try encoder.encode(health), as: UTF8.self))
      }
      return 0
    }
    guard let action = JobAction(rawValue: name) else { return 2 }
    var cadence: Cadence?
    var timeOnly = false
    if !options.isEmpty {
      guard [.install, .update].contains(action), let value = options.last else { return 2 }
      if options == ["--every", value], value.last == "h", let hours = Int(value.dropLast()),
        value == "\(hours)h"
      {
        cadence = .every(hours)
      } else if options == ["--daily", "--at", value] {
        cadence = .daily(value)
      } else if action == .update && options == ["--at", value] {
        cadence = .daily(value)
        timeOnly = true
      } else {
        return 2
      }
      guard cadence?.valid == true else { return 2 }
    } else if action == .update {
      return 2
    }
    try collector().changeSchedule(action, cadence: cadence, timeOnly: timeOnly)
    print("Schedule \(name) complete.")
    return 0
  }
}
