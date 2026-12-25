import Foundation
import Testing

@testable import DiskWearCore

func smart(_ serial: String = "FAKE-A", written: String = "123", status: Int32 = 0) -> Output {
  let json = """
    {"smartctl":{"exit_status":\(status)},"device":{"name":"/dev/disk999","protocol":"NVMe"},
    "model_name":"Fictional SSD","serial_number":"\(serial)","smart_status":{"passed":true},
    "nvme_smart_health_information_log":{"data_units_written":\(written),"percentage_used":11,
    "critical_warning":0,"media_errors":0}}
    """
  return Output(status: status, stdout: Data(json.utf8))
}

func decode(_ output: Output) throws -> Drive {
  try Discovery.decode(output, id: "disk999", capacity: 12345)
}

struct DiscoveryTests {
  func fixture(
    _ stores: [String] = ["disk999s1"],
    modify: @escaping (String, inout [String: Any]) -> Void = { _, _ in }
  ) -> Discovery {
    Discovery(
      run: { path, args in
        if path == "/usr/local/bin/smartctl" || path == "/synthetic path/$(false)" {
          #expect(args == ["-j", "-i", "-H", "-A", "/dev/disk999"])
          return smart()
        }
        #expect(path == "/usr/sbin/diskutil")
        #expect(args.prefix(2) == ["info", "-plist"])
        let id = args[2]
        var info: [String: Any] = ["Internal": true, "DeviceIdentifier": id]
        if id == "/" {
          info["APFSPhysicalStores"] = stores.map { ["DeviceIdentifier": $0] }
        } else if id.hasSuffix("s1") {
          info["ParentWholeDisk"] = String(id.dropLast(2))
        } else {
          info["Whole"] = true
          info["TotalSize"] = 12345
        }
        modify(id, &info)
        return Output(
          status: 0,
          stdout: try PropertyListSerialization.data(
            fromPropertyList: info, format: .binary, options: 0))
      }, executable: { $0 != "/opt/homebrew/bin/smartctl" })
  }

  @Test func chain() throws {
    #expect(try fixture().probe(Settings()).observation.capacity == 12345)
    let multiple = fixture(["disk998s1", "disk999s1"])
    #expect(throws: Fault.self) { try multiple.probe(Settings()) }
    var settings = Settings()
    settings.device = "disk999"
    settings.smartctl = "/synthetic path/$(false)"
    #expect(try multiple.probe(settings).observation.disk == "disk999")
    var missing = fixture()
    missing.executable = { _ in false }
    #expect(throws: Fault.self) { try missing.probe(Settings()) }
  }

  @Test func startupStoreAndWholeDiskMetadata() throws {
    let startup = fixture { id, info in
      if id == "/" {
        info["APFSPhysicalStores"] = [["APFSPhysicalStore": "disk999s1"]]
      } else {
        info["Whole"] = nil
        info["WholeDisk"] = id == "disk999"
        info["VirtualOrPhysical"] = "Unknown"
      }
    }
    #expect(try startup.probe(Settings()).observation.disk == "disk999")
    for (id, flag) in [("disk999", false), ("disk999s1", true), ("disk999", nil)] {
      let invalid = fixture { name, info in
        guard name == id else { return }
        info["WholeDisk"] = flag
        if flag == nil { info["Whole"] = nil }
      }
      do {
        _ = try invalid.probe(Settings())
        Issue.record("Accepted invalid whole disk metadata")
      } catch {
        #expect(Evidence.Cause(.probe, error) == .invalidDiskMetadata)
      }
    }
  }

  @Test func conflicts() {
    let inconsistent = fixture { id, info in
      if id == "/" {
        info["APFSPhysicalStores"] = [
          ["DeviceIdentifier": "disk999s1", "DeviceNode": "/dev/disk998s1"]
        ]
      }
    }
    #expect(throws: Fault.self) { try inconsistent.probe(Settings()) }
    for (id, key, value) in [
      ("/", "Internal", false as Any), ("disk999", "Whole", false),
      ("disk999", "DeviceNode", "/dev/disk998"), ("disk999s1", "ParentWholeDisk", "disk998"),
      ("disk999s1", "DeviceIdentifier", "disk998s1"), ("disk999", "TotalSize", 0),
      ("disk999", "VirtualOrPhysical", "Virtual"), ("disk999", "Internal", false),
    ] {
      let discovery = fixture { name, info in if name == id { info[key] = value } }
      #expect(throws: Fault.self) { try discovery.probe(Settings()) }
    }
  }

  @Test func masksAndPrecision() throws {
    let units = String(UInt128.max)
    let result = try decode(smart(written: units)).observation
    #expect(result.written == units)
    #expect(result.read == nil && result.temperature == nil)
    #expect(
      try JSONDecoder().decode(Observation.self, from: JSONEncoder().encode(result)) == result)
    for code: Int32 in [1, 2, 4, 7, 9, 255] {
      #expect(throws: Fault.self) { try decode(smart(status: code)) }
    }
    for code: Int32 in [8, 16, 32, 64, 128, 248] {
      #expect(try decode(smart(status: code)).observation.alerts == code)
    }
    var errors = smart()
    errors.stderr = Data("unexpected".utf8)
    #expect(throws: Fault.self) { try decode(errors) }
    var truncated = smart()
    truncated.stdout.removeLast()
    #expect(throws: Fault.self) { try decode(truncated) }
    var bad = smart()
    bad.status = 8
    #expect(throws: Fault.self) { try decode(bad) }
    for value in ["-1", "1.1", "null", units + "0", "oops"] {
      #expect(throws: Fault.self) { try decode(smart(written: value)) }
    }
    for token in [
      "disk999", "NVMe", "model_name", "serial_number", "passed", "media_errors",
      "critical_warning", "percentage_used",
    ] {
      var wrong = smart()
      wrong.stdout = Data(
        String(decoding: wrong.stdout, as: UTF8.self).replacingOccurrences(of: token, with: "wrong")
          .utf8)
      #expect(throws: Fault.self) { try decode(wrong) }
    }
  }

  @Test func boundedProcesses() throws {
    let literal = "$(false); *"
    let output = try Command().run("/usr/bin/printf", ["%s", literal])
    #expect(output.stdout == Data(literal.utf8))
    #expect(throws: Fault("Probe timed out.")) {
      try Command(timeout: .seconds(1)).run("/bin/sleep", ["45"])
    }
    #expect(throws: Fault("Probe output exceeds 1 MiB.")) { try Command().run("/usr/bin/yes", []) }
    #expect(throws: Fault("Probe output exceeds 1 MiB.")) {
      try Command().run("/bin/sh", ["-c", "exec /usr/bin/yes >&2"])
    }
  }
}
