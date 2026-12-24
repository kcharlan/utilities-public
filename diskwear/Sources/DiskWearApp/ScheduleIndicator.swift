import DiskWearCore
import SwiftUI

struct ScheduleIndicator: View {
  let collector: Collector
  @State private var status = ScheduleStatus()
  @State private var shown = false
  @State private var busy = false
  @State private var error: String?
  @Environment(\.scenePhase) private var phase
  var settings: (() -> Void)?
  var body: some View {
    Button {
      shown.toggle()
    } label: {
      Label(status.message, systemImage: status.symbol)
        .foregroundStyle(
          status.color == .green ? Color.green : status.color == .yellow ? .yellow : .red)
    }
    .accessibilityLabel("Automatic collection, \(status.message)")
    .task(id: phase) {
      repeat {
        await refresh()
        try? await Task.sleep(for: .seconds(60))
      } while !Task.isCancelled && phase == .active
    }
    .popover(isPresented: $shown) {
      VStack(alignment: .leading, spacing: 10) {
        Label(status.message, systemImage: status.symbol).font(.headline)
        if let cadence = status.cadence { Text("\(cadence.description) · \(status.zone ?? "")") }
        Text("Last attempt · \(status.lastAttempt?.formatted() ?? "None")")
        Text("Last success · \(status.lastSuccess?.formatted() ?? "None")")
        Text("Result · \(status.result ?? "None")")
        Text("Next due · \(status.nextDue?.formatted() ?? "None")")
        Text("Operator · \(status.operatorResult ?? "None")")
        if let error { Text(error).foregroundStyle(.red) }
        HStack {
          if let enabled = status.enabled {
            Button("Run now") { act(nil) }
            Button(enabled ? "Disable" : "Enable") { act(enabled ? .disable : .enable) }
            Button("Repair") { act(.repair) }
          } else {
            Button("Install daily at 23:55") { act(.install) }
          }
          if let settings {
            Button("Settings") {
              shown = false
              settings()
            }
          }
        }.disabled(busy)
      }.padding().task { await refresh() }
    }
  }
  func refresh() async {
    let value = await Task.detached { [collector] in collector.scheduleStatus() }.value
    if !Task.isCancelled { status = value }
  }
  func act(_ action: JobAction?) {
    busy = true
    error = nil
    Task {
      defer { busy = false }
      do {
        try await Task.detached { [collector] in
          if let action {
            try collector.changeSchedule(action)
          } else if case .pending = try collector.runNow() {
            throw Fault("Continuity decision pending.")
          }
        }.value
      } catch { self.error = error.localizedDescription }
      await refresh()
    }
  }
}
