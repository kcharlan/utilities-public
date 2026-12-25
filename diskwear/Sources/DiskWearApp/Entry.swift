import DiskWearCLI
import DiskWearCore
import SwiftUI

// As in telltale/Sources/Telltale/TelltaleMain.swift, dispatch before creating the app.
@main struct Entry {
  static func headless(_ arguments: [String]) -> Int32? {
    if arguments.isEmpty { return nil }
    if arguments == ["--capture"] { return CLI.run(["capture"], quiet: true) }
    if arguments.first == "--manual" {
      return CLI.run(["capture"] + arguments.dropFirst(), headless: true)
    }
    do {
      if arguments == ["--operator"] {
        if case .pending = try CLI.collector().runNow() {
          throw Fault("Continuity decision pending.")
        }
        print("Operator reading recorded.")
        return 0
      }
      guard arguments.count == 2, arguments.first == "--scheduled",
        let generation = UUID(uuidString: arguments[1])
      else { return 2 }
      try CLI.collector().wake(generation)
      return 0
    } catch {
      FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8.prefix(4096)))
      return 1
    }
  }

  @MainActor static func main() {
    #if DEBUG
      if CommandLine.arguments.dropFirst() == ["--inspect-window"],
        ProcessInfo.processInfo.environment["DISKWEAR_TEST_ROOT"] != nil
      {
        do {
          let collector = CLI.collector()
          _ = try collector.report(ReportQuery())
          _ = NSApplication.shared
          let host = NSHostingView(rootView: CaptureView(collector: collector))
          host.frame.size = NSSize(width: 960, height: 680)
          host.layoutSubtreeIfNeeded()
          exit(0)
        } catch { exit(1) }
      }
    #endif
    if let status = headless(Array(CommandLine.arguments.dropFirst())) { exit(status) }
    let collector = CLI.collector()
    do { try collector.startup() } catch {
      DiskWearWindow.startupError = error.localizedDescription
      FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    }
    let observer = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { _ in collector.shutdown() }
    defer { NotificationCenter.default.removeObserver(observer) }
    DiskWearWindow.main()
  }
}

struct DiskWearWindow: App {
  static var startupError: String?
  var body: some Scene {
    Window("Disk Wear", id: "main") { CaptureView() }
      .defaultSize(width: 1080, height: 760)
  }
}
