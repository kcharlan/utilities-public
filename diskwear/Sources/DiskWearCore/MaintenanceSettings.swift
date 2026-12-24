import Foundation

enum SettingRule: Sendable {
  case boolean, positive, retention, frequency, location, warning, level, high, low, minimum
  func accepts(_ value: String) -> Bool {
    switch self {
    case .high, .low, .minimum:
      guard let n = Double(value), n.isFinite else { return false }
      return self == .high ? n > 1 : self == .low ? n > 0 && n < 1 : n >= 0
    case .boolean: return ["true", "false"].contains(value)
    case .positive:
      return Int(value).map { $0 > 0 && $0 <= Int.max / 1_048_576 && String($0) == value } ?? false
    case .retention: return Self.positive.accepts(value) && (Int(value) ?? 0) <= 365
    case .frequency: return ["daily", "weekly"].contains(value)
    case .location: return value == "Backups" || (value.hasPrefix("/") && !value.utf8.contains(0))
    case .warning: return value == "off" || Self.positive.accepts(value)
    case .level: return MaintenanceSettings.levels.contains(value)
    }
  }
}

struct MaintenanceSettings: Codable, Equatable, Sendable {
  static let levels = ["error", "warning", "info", "debug", "trace"]
  static let registry: [String: (SettingRule, String)] = [
    "collection.catchUp": (.boolean, "true"),
    "notifications.wear": (.boolean, "true"), "notifications.warning": (.boolean, "true"),
    "notifications.media": (.boolean, "true"), "notifications.failure": (.boolean, "true"),
    "notifications.gap": (.boolean, "false"), "notifications.note": (.boolean, "false"),
    "notifications.device": (.boolean, "false"), "notifications.counter": (.boolean, "false"),
    "notifications.spare": (.boolean, "false"), "notifications.anomaly": (.boolean, "false"),
    "anomaly.high": (.high, "2"), "anomaly.low": (.low, "0.5"),
    "anomaly.minimumGB": (.minimum, "20"),
    "anomaly.windowDays": (.retention, "30"), "anomaly.minimumDays": (.retention, "14"),
    "backup.enabled": (.boolean, "true"), "backup.changedOnly": (.boolean, "true"),
    "backup.verify": (.boolean, "true"), "backup.frequency": (.frequency, "daily"),
    "backup.location": (.location, "Backups"), "backup.retention.daily": (.retention, "7"),
    "backup.retention.weekly": (.retention, "4"), "backup.retention.monthly": (.retention, "12"),
    "backup.retention.restore": (.retention, "3"),
    "backup.retention.maintenance": (.retention, "2"),
    "storage.warningMiB": (.warning, "250"), "storage.temporaryHours": (.positive, "24"),
    "logging.level": (.level, "info"), "logging.days": (.positive, "30"),
    "logging.fileMiB": (.positive, "2"), "logging.totalMiB": (.positive, "20"),
  ]
  var values: [String: String] = [:]
  var verboseUntil: Date?
  var previous = "info"
  var external: Folder?
  var rootToken: UUID?
  var priorRoot: String?
  subscript(_ key: String) -> String { values[key] ?? Self.registry[key]?.1 ?? "" }
  func number(_ key: String) -> Int { Int(self[key]) ?? 0 }
  func effective(_ now: Date) -> [String: String] {
    var result = Self.registry.mapValues { $0.1 }.merging(values) { _, v in v }
    if let verboseUntil, now >= verboseUntil { result["logging.level"] = previous }
    return result
  }
  func validate() throws {
    guard values.allSatisfy({ Self.registry[$0.key]?.0.accepts($0.value) == true }),
      number("anomaly.windowDays") >= number("anomaly.minimumDays"),
      number("logging.totalMiB") >= number("logging.fileMiB") * 2,
      ["error", "warning", "info"].contains(previous),
      (verboseUntil != nil) == ["debug", "trace"].contains(self["logging.level"]),
      (external == nil) == (self["backup.location"] == "Backups")
    else { throw Fault("Invalid maintenance settings. Check log sizes and backup location.") }
  }
}

extension Collector {
  public static var maintenanceKeys: [String] { MaintenanceSettings.registry.keys.sorted() }
  public static func validSetting(_ key: String, _ value: String, hours: Int?) -> Bool {
    guard MaintenanceSettings.registry[key]?.0.accepts(value) == true else { return false }
    if let hours {
      return key == "logging.level" && ["debug", "trace"].contains(value)
        && (1...168).contains(hours)
    }
    return true
  }
  public func configuration() throws -> [String: String] {
    try access.state(write: false) {
      let settings = try access.settings()
      var values = settings.policy.effective(now())
      values["collection.catchUp"] = String(settings.catchUp)
      return values
    }
  }
  public func configure(_ key: String, _ value: String, hours: Int? = nil) throws -> String {
    guard Self.validSetting(key, value, hours: hours) else { throw Fault("Invalid setting.") }
    if key == "logging.totalMiB" || key == "logging.fileMiB" || key.hasPrefix("anomaly.") {
      try access.state(write: false) {
        var policy = try access.settings().policy
        policy.values[key] = value
        try policy.validate()
      }
    }
    return try access.capture {
      try access.state(write: true) {
        let service = recovery
        try service.resume()
        var settings = try access.settings()
        var policy = settings.policy
        var result = "\(key) = \(value)"
        if key == "logging.level" {
          if ["trace", "debug"].contains(value) {
            let old = policy.effective(now())[key] ?? "info"
            if !["trace", "debug"].contains(old) { policy.previous = old }
            policy.verboseUntil = now().addingTimeInterval(Double(hours ?? 24) * 3600)
          } else {
            policy.verboseUntil = nil
          }
        }
        if key == "backup.location", policy[key] != value {
          let manifest = try service.manifest()
          guard manifest.automatic == nil else {
            throw Fault("Resolve pending automatic backup before changing location.")
          }
          let old = policy.external?.url ?? access.file("Backups")
          if value != "Backups" {
            let selected = try Folder(URL(fileURLWithPath: value), privateRoot: false)
            let folder = selected.item("DiskWear")
            try Access.ensureDirectory(folder)
            let external = try Folder(folder)
            let test = ".access-\(UUID())"
            let id = try external.reserve(test)
            try external.remove(test, id)
            policy.external = external
          } else {
            policy.external = nil
          }
          policy.priorRoot = old.path
          result += "\nPrevious root is unmanaged: \(old.path)"
          policy.rootToken = UUID()
        }
        if key == "collection.catchUp" {
          settings.catchUp = value == "true"
        } else {
          policy.values[key] = value
        }
        try policy.validate()
        settings.policy = policy
        try access.write(settings, "Settings.json")
        if key == "backup.location" { try service.save(service.manifest()) }
        Evidence(access: access).record(.settings, result: "success", key: key)
        return result
      }
    }
  }
}
