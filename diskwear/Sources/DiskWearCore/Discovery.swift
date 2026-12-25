import CryptoKit
import Foundation

public struct Settings: Codable, Equatable, Sendable {
  public var version = 1
  public var device = "auto"
  public var smartctl = "auto"
  public var catchUp = true
  var maintenance: MaintenanceSettings?
  var policy: MaintenanceSettings {
    get { maintenance ?? MaintenanceSettings() }
    set { maintenance = newValue }
  }
  public init() {}

  func validate() throws {
    try policy.validate()
    guard version == 1, SettingRule.device.accepts(device), SettingRule.executable.accepts(smartctl)
    else { throw Fault("Unsupported or invalid Settings.json. Repair settings before retrying.") }
  }
}

public struct Observation: Codable, Equatable, Sendable {
  public let disk: String
  public let model: String
  public let capacity: UInt64
  public let written: String
  public let read: String?
  public let percentageUsed: UInt8
  public let spare: UInt8?
  public let temperature: Int?
  public let powerOnHours: String?
  public let mediaErrors: String
  public let warning: UInt8
  public let passed: Bool
  public let alerts: Int32
}

struct Drive: Sendable {
  let fingerprint: String
  let observation: Observation
}

struct Discovery {
  var run: (String, [String]) throws -> Output = Command().run
  var executable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)

  static func whole(_ id: String) -> Bool { id.wholeMatch(of: /disk[0-9]+/) != nil }

  private struct Info: Decodable {
    var Internal: Bool?
    var APFSPhysicalStores: [PhysicalStore]?
    struct PhysicalStore: Decodable {
      let identifier: String
      private enum Key: CodingKey { case DeviceIdentifier, APFSPhysicalStore, DeviceNode }
      init(from decoder: any Decoder) throws {
        if let value = try? decoder.singleValueContainer().decode(String.self) {
          identifier = value
          return
        }
        let record = try decoder.container(keyedBy: Key.self)
        let names = try [Key.DeviceIdentifier, .APFSPhysicalStore].compactMap {
          try record.decodeIfPresent(String.self, forKey: $0)
        }
        let node = try record.decodeIfPresent(String.self, forKey: .DeviceNode)
        guard let name = names.first, names.allSatisfy({ $0 == name }),
          node == nil || node == "/dev/" + name
        else { throw Fault("Conflicting store reference.") }
        identifier = name
      }
    }
    var DeviceIdentifier: String?
    var DeviceNode: String?
    var ParentWholeDisk: String?
    var WholeDisk: Bool?
    var Whole: Bool?
    var isWhole: Bool? { WholeDisk ?? Whole }
    var VirtualOrPhysical: String?
    var Virtual: Bool?
    var TotalSize: UInt64?
    var Size: UInt64?
    var WholeDiskSize: UInt64?
  }

  private func info(_ id: String) throws -> Info {
    let output = try run("/usr/sbin/diskutil", ["info", "-plist", id])
    guard output.status == 0, output.stderr.isEmpty,
      let record = try? PropertyListDecoder().decode(Info.self, from: output.stdout),
      record.WholeDisk == nil || record.Whole == nil || record.WholeDisk == record.Whole,
      id == "/"
        || (record.DeviceIdentifier == id && (record.DeviceNode ?? "/dev/" + id) == "/dev/" + id)
    else { throw Fault("Invalid diskutil evidence.", tool: .diskutil, status: output.status) }
    return record
  }

  func candidates() throws -> [String: UInt64] {
    let root = try info("/")
    guard root.Internal == true, let stores = root.APFSPhysicalStores, !stores.isEmpty else {
      throw Fault("Cannot identify an internal APFS root.", tool: .diskutil, status: nil)
    }
    var result = [String: UInt64]()
    for reference in stores {
      let id = reference.identifier
      guard id.wholeMatch(of: /disk[0-9]+s[0-9]+/) != nil else {
        throw Fault("Invalid store identifier.", tool: .diskutil, status: nil)
      }
      let store = try info(id)
      guard store.Internal != false, store.isWhole != true,
        let parent = store.ParentWholeDisk, Self.whole(parent), id.hasPrefix(parent + "s")
      else { throw Fault("Conflicting APFS store.", tool: .diskutil, status: nil) }
      let disk = try info(parent)
      guard disk.Internal == true, disk.isWhole == true, disk.Virtual != true,
        ["physical", "unknown", "indeterminate", nil].contains(
          disk.VirtualOrPhysical?.lowercased()),
        let capacity = disk.TotalSize ?? disk.Size ?? disk.WholeDiskSize, capacity > 0,
        disk.WholeDiskSize == nil || disk.WholeDiskSize == capacity,
        disk.Size == nil || disk.Size == capacity,
        result[parent] == nil || result[parent] == capacity
      else { throw Fault("Invalid physical parent disk.", tool: .diskutil, status: nil) }
      result[parent] = capacity
    }
    return result
  }

  func probe(_ settings: Settings) throws -> Drive {
    try settings.validate()
    let choices = try candidates()
    let id = settings.device == "auto" && choices.count == 1 ? choices.keys.first! : settings.device
    guard let capacity = choices[id] else {
      throw Fault("Select a root disk from \(choices.keys.sorted().joined(separator: ", ")).")
    }
    let paths =
      settings.smartctl == "auto"
      ? ["/opt/homebrew/bin/smartctl", "/usr/local/bin/smartctl"] : [settings.smartctl]
    guard let tool = paths.first(where: executable) else {
      throw Fault("Install smartctl or check its configured path.")
    }
    let output = try run(tool, ["-j", "-i", "-H", "-A", "/dev/" + id])
    return try Self.decode(output, id: id, capacity: capacity)
  }

  private struct Response: Decodable {
    struct Device: Decodable {
      let name: String
      let info_name: String?
      let `protocol`: String
    }
    struct Tool: Decodable {
      let exit_status: Int32
      struct Message: Decodable { let severity: String }
      let messages: [Message]?
    }
    struct Status: Decodable { let passed: Bool }
    struct Health: Decodable {
      let data_units_written: UInt128
      let data_units_read: UInt128?
      let percentage_used: UInt8
      let available_spare: UInt8?
      let temperature: Int?
      let power_on_hours: UInt128?
      let media_errors: UInt128
      let critical_warning: UInt8
    }
    let device: Device
    struct Capacity: Decodable { let bytes: UInt64 }
    let user_capacity: Capacity?
    let smartctl: Tool
    let smart_status: Status
    let model_name: String
    let serial_number: String
    let nvme_smart_health_information_log: Health
  }

  static func decode(_ output: Output, id: String, capacity: UInt64) throws -> Drive {
    let path = "/dev/" + id
    guard output.stdout.count <= Command.limit, output.stderr.isEmpty,
      (0...255).contains(output.status), output.status & 7 == 0,
      let r = try? JSONDecoder().decode(Response.self, from: output.stdout),
      r.smartctl.exit_status == output.status,
      r.smartctl.messages?.allSatisfy({ ["info", "warning"].contains($0.severity) }) != false,
      r.device.name == path, (r.device.info_name ?? path) == path, r.device.protocol == "NVMe",
      r.user_capacity == nil || r.user_capacity?.bytes == capacity,
      !r.model_name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !r.serial_number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw Fault(
        "Invalid or incomplete NVMe response (exit \(output.status)).", tool: .smartctl,
        status: output.status)
    }
    var hash = SHA256()
    for value in [r.model_name, r.serial_number] {
      withUnsafeBytes(of: UInt64(value.utf8.count).bigEndian) { hash.update(bufferPointer: $0) }
      hash.update(data: Data(value.utf8))
    }
    let h = r.nvme_smart_health_information_log
    let observation = Observation(
      disk: id, model: r.model_name, capacity: capacity, written: String(h.data_units_written),
      read: h.data_units_read.map(String.init), percentageUsed: h.percentage_used,
      spare: h.available_spare,
      temperature: h.temperature, powerOnHours: h.power_on_hours.map(String.init),
      mediaErrors: String(h.media_errors),
      warning: h.critical_warning, passed: r.smart_status.passed, alerts: output.status)
    return Drive(
      fingerprint: hash.finalize().map { String(format: "%02x", $0) }.joined(),
      observation: observation)
  }
}
