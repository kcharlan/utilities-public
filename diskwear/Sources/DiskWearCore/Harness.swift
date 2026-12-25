#if DEBUG
  import Foundation

  extension Collector {
    // Synthetic executable entry for subprocess tests. No path falls back to live probing.
    public static func harness(_ directory: String) -> Collector {
      let url = URL(fileURLWithPath: directory)
      return Collector(
        access: Access(root: url.appending(path: "state")),
        probe: { settings in
          try Discovery(
            run: { path, arguments in
              if path != "/usr/sbin/diskutil" {
                return Output(status: 0, stdout: try Data(contentsOf: url.appending(path: "synthetic.json")))
              }
              let record: [String: Any]
              switch arguments.last {
              case "/":
                record = ["Internal": true, "APFSPhysicalStores": [["APFSPhysicalStore": "disk999s1"]]]
              case "disk999s1":
                record = ["DeviceIdentifier": "disk999s1", "WholeDisk": false,
                          "Internal": true, "ParentWholeDisk": "disk999"]
              case "disk999":
                record = ["DeviceIdentifier": "disk999", "WholeDisk": true,
                          "Internal": true, "VirtualOrPhysical": "Unknown", "TotalSize": 12345]
              default: throw Fault("Unexpected synthetic disk.")
              }
              return Output(status: 0, stdout: try PropertyListSerialization.data(
                fromPropertyList: record, format: .binary, options: 0))
            }, executable: { _ in true }
          ).probe(settings)
        },
        now: {
          ProcessInfo.processInfo.environment["DISKWEAR_TEST_NOW"].flatMap(Double.init).map(
            Date.init(timeIntervalSince1970:)) ?? Date()
        },
        zone: TimeZone(identifier: ProcessInfo.processInfo.environment["DISKWEAR_TEST_ZONE"] ?? "")
          ?? .current,
        agent: Agent(
          directory: url.appending(path: "LaunchAgents"), domain: "gui/99999",
          identity: {
            var info = stat()
            guard lstat(url.path, &info) == 0,
              !FileManager.default.fileExists(atPath: url.appending(path: "invalid").path)
            else { throw Fault("Invalid synthetic app.") }
            return AppIdentity(
              path: url.appending(path: "Fake Disk Wear.app/Contents/MacOS/DiskWearApp").path,
              signature: FileManager.default.fileExists(
                atPath: url.appending(path: "substitute").path) ? "replaced" : "fictional",
              file: FileID(info))
          },
          run: { args in
            let loaded = url.appending(path: "loaded")
            let service = "gui/99999/" + Agent.label
            if args == ["print", service] {
              if FileManager.default.fileExists(atPath: url.appending(path: "unknown").path) {
                return 77
              }
              return FileManager.default.fileExists(atPath: loaded.path) ? 0 : 113
            }
            if args == ["bootout", service] {
              try FileManager.default.removeItem(at: loaded)
              return 0
            }
            if args == [
              "bootstrap", "gui/99999", url.appending(path: "LaunchAgents/" + Agent.name).path,
            ] {
              let failure = url.appending(path: "failOnce")
              if FileManager.default.fileExists(atPath: failure.path) {
                try FileManager.default.removeItem(at: failure)
                return 5
              }
              try Data().write(to: loaded, options: .withoutOverwriting)
              return 0
            }
            throw Fault("Unexpected synthetic launchctl arguments.")
          },
          denied: { _ in FileManager.default.fileExists(atPath: url.appending(path: "denied").path)
          },
          checkpoint: { point in
            if ProcessInfo.processInfo.environment["DISKWEAR_TEST_JOB_CRASH"] == point { _exit(89) }
          }),
        notify: { notice in
          let file = url.appending(path: "attempt-\(notice.category.rawValue)-\(UUID())")
          try? Data(String(notice.count).utf8).write(to: file)
        })
    }
  }
#endif
