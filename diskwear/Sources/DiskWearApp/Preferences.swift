import DiskWearCore
import SwiftUI

// Core obtains a fresh preview, releases its locks for this callback, then revalidates it.
private func confirmMaintenance(_ text: String) -> Bool {
  DispatchQueue.main.sync {
    let alert = NSAlert()
    alert.messageText = "Confirm changes to Disk Wear"
    alert.informativeText =
      "Review the affected files and history. Cancel leaves everything unchanged."
    alert.alertStyle = .warning
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 230))
    let preview = NSTextView(frame: scroll.bounds)
    preview.isEditable = false
    preview.isVerticallyResizable = true
    preview.string = text
    scroll.hasVerticalScroller = true
    scroll.documentView = preview
    alert.accessoryView = scroll
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Confirm")
    return alert.runModal() == .alertSecondButtonReturn
  }
}

struct Preferences: View {
  @Bindable var model: Workspace
  @State private var daily = true
  @State private var time = "23:55"
  @State private var hours = 4
  @State private var ignored: Decision?
  static let panes = [
    "General", "Collection", "Notifications", "Backups", "Storage", "Diagnostics",
  ]

  var body: some View {
    Picker("Settings", selection: $model.pane) {
      ForEach(Self.panes, id: \.self) { Text($0).tag($0) }
    }.labelsHidden().pickerStyle(.segmented)
    switch model.pane {
    case "Collection": collection
    case "Backups": backups
    case "Storage": storage
    case "Diagnostics": diagnostics
    case "Notifications":
      Text("Changes apply to future events. A denied or failed notification stays in Events.")
    default: Text("Choose how the window opens. Lifetime writes always use TB.")
    }
    ForEach(Collector.maintenanceKeys.filter { pane($0) == model.pane }, id: \.self) { key in
      if let current = model.settings[key] {
        SettingLine(model: model, key: key, current: current).id(key + current)
      }
    }
    Divider()
    HStack {
      Button("Reveal private folder") { reveal(model.collector.stateDirectory) }
      Button("Show exports") { reveal(model.collector.stateDirectory.appending(path: "Exports")) }
      Button("Reveal settings") {
        reveal(model.collector.stateDirectory.appending(path: "Settings.json"))
      }
    }
  }

  func pane(_ key: String) -> String {
    switch key.split(separator: ".").first {
    case "backup": "Backups"
    case "logging": "Diagnostics"
    case "anomaly": "Notifications"
    default: key.split(separator: ".").first?.capitalized ?? ""
    }
  }

  @ViewBuilder var collection: some View {
    if let pending = model.pending, ignored != pending {
      Text("Review \(pending.cause) change").font(.headline)
      Text(
        "Drive fingerprint \(pending.fingerprint)\n\(Date(timeIntervalSince1970:pending.instant).formatted()) · \(pending.written.groupedNumber) write units"
      )
      .textSelection(.enabled)
      if pending.linkableSeries != nil {
        Text(
          "Link only if this is the imported drive. A separate series keeps those intervals independent and browsable."
        )
        Button("Link to imported history and capture") {
          Task { await model.observe(capture: true, decision: pending, link: true) }
        }
      }
      HStack {
        Button(pending.linkableSeries == nil ? "Confirm and capture" : "Start separate series") {
          Task { await model.observe(capture: true, decision: pending) }
        }
        Button("Cancel") { ignored = pending }
      }
    } else if ignored != nil && model.pending != nil {
      Button("Review pending decision") { ignored = nil }
    }
    Text("Automatic collection").font(.headline)
    Text(
      "The schedule indicator shows the saved cadence and last result. Use it to run, enable, disable or repair the job."
    )
    HStack {
      Toggle("Daily", isOn: $daily)
      if daily {
        TextField("HH:mm", text: $time).frame(width: 75)
      } else {
        Picker("Every", selection: $hours) {
          ForEach([1, 2, 3, 4, 6, 8, 12], id: \.self) { Text("\($0) h").tag($0) }
        }.frame(width: 125)
      }
      let cadence = daily ? Cadence.daily(time) : .every(hours)
      Button("Install") { change(.install, cadence) }.disabled(!cadence.valid)
      Button("Update") { change(.update, cadence) }.disabled(!cadence.valid)
      Button("Remove") {
        model.approval = Approval(
          title: "Remove automatic collection?", details: "Saved readings remain available."
        ) {
          try $0.changeSchedule(.remove)
          return "Schedule removed."
        }
      }
    }
    Text(
      "Use auto or a listed root disk identifier. A new identity still requires confirmation when you capture."
    )
  }
  func change(_ action: JobAction, _ cadence: Cadence) {
    model.perform {
      try $0.changeSchedule(action, cadence: cadence)
      return "Schedule saved."
    }
  }

  @ViewBuilder var backups: some View {
    Text(
      "Manual copies stay outside automatic pruning. Restore saves a safety copy of existing history."
    )
    HStack {
      Button("Back up now") { model.perform { try $0.backup().path } }
      Button("Verify inventory") { model.perform { try $0.inventory().text } }
      Button("Verify file…") { choose(restore: false) }
      Button("Restore…") { choose(restore: true) }
      Button("Prune…") {
        model.perform { try $0.clean(general: false, dryRun: false, confirm: confirmMaintenance) }
      }
    }
  }

  func choose(restore: Bool) {
    let panel = NSOpenPanel()
    guard panel.runModal() == .OK, let url = panel.url else { return }
    model.perform {
      try restore
        ? $0.rebuild(restore: url, dryRun: false, confirm: confirmMaintenance) : $0.verify(url)
    }
  }

  @ViewBuilder var storage: some View {
    Text(
      "Cleanup includes eligible backups, expired logs and abandoned temporary files. Keep recovery files in place after an interruption."
    )
    HStack {
      Button("Show disk usage") { model.perform { try $0.storage().text } }
      Button("Verify history") { model.perform { try $0.verify() } }
      Button("Compact…") {
        model.perform { try $0.rebuild(dryRun: false, confirm: confirmMaintenance) }
      }
      Button("Clean up…") {
        model.perform { try $0.clean(general: true, dryRun: false, confirm: confirmMaintenance) }
      }
    }
  }
  @ViewBuilder var diagnostics: some View {
    Text(
      "Doctor checks the live drive. Diagnostic archives contain sanitized logs and health checks.")
    HStack {
      Button("Run doctor") {
        model.perform {
          $0.doctor(verbose: true).sorted { $0.key < $1.key }.map { $0.key + " · " + $0.value.groupedNumber }
            .joined(separator: "\n")
        }
      }
      Button("Export diagnostics") { model.perform { try $0.diagnostics().path } }
      Button("Show logs") { reveal(model.collector.stateDirectory.appending(path: "Logs")) }
    }
  }
}

struct SettingLine: View {
  let model: Workspace
  let key, current: String
  @State private var input: String
  @State private var hours = 24
  init(model: Workspace, key: String, current: String) {
    self.model = model
    self.key = key
    self.current = current
    _input = State(initialValue: current)
  }
  var body: some View {
    let values = Collector.options(key)
    let duration = key == "logging.level" && ["trace", "debug"].contains(input) ? hours : nil
    HStack {
      Text(key).frame(width: 195, alignment: .leading)
      if values.isEmpty {
        TextField(key, text: $input).labelsHidden()
      } else {
        Picker(key, selection: $input) {
          ForEach(values, id: \.self) { Text($0).tag($0) }
        }.labelsHidden()
      }
      if duration != nil {
        Stepper("\(hours) h", value: $hours, in: 1...168).fixedSize()
      }
      Button("Save") {
        let value = input
        model.perform { try $0.configure(key, value, hours: duration) }
      }.accessibilityLabel("Save " + key)
        .disabled(
          (current == input && duration == nil)
            || !Collector.validSetting(key, input, hours: duration))
    }
  }
}
