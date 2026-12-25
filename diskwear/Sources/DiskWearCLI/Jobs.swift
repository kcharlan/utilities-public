import DiskWearCore
import Foundation

extension CLI {
  static let jobUsage = """
    diskwear schedule install [--daily --at HH:mm | --every Nh]
    diskwear schedule update (--daily --at HH:mm | --every Nh | --at HH:mm)
    diskwear schedule status [--json] | enable | disable | remove | run | repair
    Daily defaults to 23:55. Hour intervals are 1, 2, 3, 4, 6, 8 or 12.
    """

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
        print("\(health.color.rawValue) · \(health.message)")
        if let cadence = health.cadence { print("\(cadence.description) \(health.zone ?? "")") }
        print(
          "Last attempt \(health.lastAttempt?.ISO8601Format() ?? "none"), last success \(health.lastSuccess?.ISO8601Format() ?? "none")"
        )
        print(
          "Result \(health.result ?? "none"), next due \(health.nextDue?.ISO8601Format() ?? "none")"
        )
        print("Operator \(health.operatorResult ?? "none")")
        for key in health.failures.keys.sorted() {
          if let failure = health.failures[key] {
            print("\(key) failure \(failure.cause), count \(failure.count)")
          }
        }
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
