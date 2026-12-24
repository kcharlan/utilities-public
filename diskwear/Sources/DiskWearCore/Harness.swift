#if DEBUG
  import Foundation

  extension Collector {
    // Synthetic executable entry for subprocess tests. No path falls back to live probing.
    public static func harness(_ directory: String) -> Collector {
      let url = URL(fileURLWithPath: directory)
      return Collector(
        access: Access(root: url.appending(path: "state")),
        probe: { _ in
          let data = try Data(contentsOf: url.appending(path: "synthetic.json"))
          return try Discovery.decode(
            Output(status: 0, stdout: data), id: "disk999", capacity: 12345)
        })
    }
  }
#endif
