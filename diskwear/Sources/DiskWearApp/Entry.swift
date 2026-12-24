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
    if let status = headless(Array(CommandLine.arguments.dropFirst())) { exit(status) }
    let collector = CLI.collector()
    do { try collector.startup() } catch {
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
  var body: some Scene {
    Window("Disk Wear", id: "main") { CaptureView() }
  }
}

struct CaptureView: View {
  @State private var message = "Use Capture to record a reading."
  @State private var pending: Decision?
  @State private var busy = false
  @Environment(\.scenePhase) private var scenePhase
  @State private var failure: FailureSummary?
  @State private var refreshID = UUID()
  let collector: Collector
  let didRefresh: @MainActor () -> Void

  init(collector: Collector = CLI.collector(), didRefresh: @escaping @MainActor () -> Void = {}) {
    self.collector = collector
    self.didRefresh = didRefresh
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Disk Wear").font(.title)
        Spacer()
        ScheduleIndicator(collector: collector)
      }
      Text(message)
      if let failure {
        Text(
          "Last manual failure at \(Date(timeIntervalSince1970:failure.instant).formatted()) · \(failure.cause) · \(failure.count) attempts"
        )
      }
      if let decision = pending {
        Text("Drive fingerprint \(decision.fingerprint)").font(
          .system(.caption, design: .monospaced)
        ).textSelection(.enabled)
        Text(
          "Pending \(decision.cause) change at \(Date(timeIntervalSince1970:decision.instant).formatted()), \(decision.written) write units."
        )
        if decision.linkableSeries != nil {
          Button("Link to imported history and capture") { capture(decision, link: true) }
        }
        Button(decision.linkableSeries == nil ? "Confirm and capture" : "Start separate series") {
          capture(decision)
        }
        Button("Cancel") {
          pending = nil
          message = "Decision remains pending."
        }
      }
      Button("Capture") { capture(nil) }
    }
    .padding(24).frame(minWidth: 400, minHeight: 210).disabled(busy)
    .task { await collector.requestNotifications() }
    .task(id: scenePhase) { await refresh() }
  }

  private func refresh() async {
    let id = UUID()
    refreshID = id
    let (last, decision) = await Task.detached { [collector] in
      (Result { try collector.latestFailure() }, Result { try collector.pending() })
    }.value
    guard !Task.isCancelled, refreshID == id else { return }
    failure = try? last.get()
    pending = try? decision.get()
    if case .failure(let error) = last { message = error.localizedDescription }
    if case .failure(let error) = decision { message = error.localizedDescription }
    didRefresh()
  }

  private func capture(_ decision: Decision?, link: Bool = false) {
    busy = true
    Task {
      defer { busy = false }
      do {
        let result = try await Task.detached { [collector] in
          try collector.capture(confirming: decision, linkImport: link)
        }.value
        switch result {
        case .pending(let change):
          pending = change
          message = "No reading recorded."
        case .recorded(let observation):
          pending = nil
          message = "Recorded \(observation.written) write units."
        }
      } catch { message = error.localizedDescription }
      await refresh()
    }
  }
}
