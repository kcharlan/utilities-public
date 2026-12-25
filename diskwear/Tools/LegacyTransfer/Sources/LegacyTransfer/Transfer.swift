import CryptoKit
import DiskWearCore
import Foundation

struct AlfredSource: Equatable {
  let file: URL
  let bindings: [String]
  let home: URL

  static func resolve(home: URL = .homeDirectory) throws -> Self {
    let failed = Fault("Expected one readable workbook in the enabled Disk Wear workflow.")
    let pointer = home.appending(path: "Library/Application Support/Alfred/prefs.json")
    guard
      let prefs = try JSONSerialization.jsonObject(with: Data(contentsOf: pointer))
        as? [String: Any],
      let current = prefs["current"] as? String, current.hasPrefix("/"),
      current.hasSuffix(".alfredpreferences")
    else { throw failed }
    let workflows = URL(fileURLWithPath: current).appending(path: "workflows")
    var matches = [Self]()
    for folder in try FileManager.default.contentsOfDirectory(
      at: workflows, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    {
      let plist = folder.appending(path: "info.plist")
      guard FileManager.default.fileExists(atPath: plist.path) else { continue }
      guard
        let info = try PropertyListSerialization.propertyList(
          from: Data(contentsOf: plist), format: nil) as? [String: Any],
        info["name"] as? String == "Disk Wear", info["disabled"] as? Bool == false
      else { continue }
      guard let objects = info["objects"] as? [[String: Any]] else { throw failed }
      var bindings = [String]()
      var targets = [URL]()
      for object in objects {
        guard let config = object["config"] as? [String: Any] else { continue }
        switch object["type"] as? String {
        case "alfred.workflow.input.keyword":
          if let keyword = config["keyword"] as? String { bindings.append(keyword) }
        case "alfred.workflow.trigger.hotkey":
          if let key = config["hotkey"] as? Int, let mods = config["hotmod"] as? Int {
            bindings.append("\(mods):\(key):\(config["hotstring"] as? String ?? "")")
          }
        case "alfred.workflow.action.openfile":
          guard let path = config["sourcefile"] as? String, path.hasPrefix("~/"),
            !path.split(separator: "/").contains("..")
          else { throw failed }
          let file = home.appending(path: String(path.dropFirst(2)))
          guard file.pathExtension.lowercased() == "xlsx",
            try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
            FileManager.default.isReadableFile(atPath: file.path)
          else { throw failed }
          targets.append(file)
        default: break
        }
      }
      guard targets.count == 1 else { throw failed }
      matches.append(Self(file: targets[0], bindings: bindings, home: home))
    }
    guard matches.count == 1 else { throw failed }
    return matches[0]
  }

  func digest() throws -> String {
    let input = try FileHandle(forReadingFrom: file)
    defer { try? input.close() }
    var hash = SHA256()
    while let bytes = try input.read(upToCount: 1 << 20), !bytes.isEmpty {
      hash.update(data: bytes)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }

  func check(_ expected: String) throws {
    guard try Self.resolve(home: home) == self, try digest() == expected
    else { throw Fault("Source changed. Preview again.") }
  }
}

@main enum Transfer {
  static func main() {
    do {
      let args = Array(CommandLine.arguments.dropFirst())
      guard args == ["preview"] || args == ["transfer"] else { exit(2) }
      let source = try AlfredSource.resolve()
      let hash = try source.digest()
      if args == ["transfer"], ProcessInfo.processInfo.environment["EXPECTED_DIGEST"] != hash {
        throw Fault("Missing or mismatched preview digest.")
      }
      let records = try Workbook.read(source.file)
      try source.check(hash)
      print("SHA-256 \(hash)")
      print("Bindings \(source.bindings)")
      for record in records {
        print(String(decoding: try JSONEncoder().encode(record), as: UTF8.self))
      }
      if args == ["transfer"] {
        print(
          try Collector().preserve(records, source: source.file.path, hash: hash) {
            try source.check(hash)
          })
      }
    } catch {
      let message = (error as? Fault)?.message ?? "Cannot resolve or read transfer inputs."
      FileHandle.standardError.write(Data((message + "\n").utf8))
      exit(1)
    }
  }
}
