import SwiftUI
import TripwireCore

struct SettingsView: View {
  let model: PagesModel
  @Environment(\.dismiss) private var dismiss
  @State private var count: String
  @State private var unit: IntervalUnit
  @State private var threshold: String
  @State private var appearance: Appearance
  @State private var error: String?
  @State private var confirmClear = false
  init(model: PagesModel) {
    self.model = model
    let parts = Interval(seconds: model.defaultInterval)?.parts
    _count = State(initialValue: String(parts?.count ?? 1)); _unit = State(initialValue: parts?.unit ?? .hours)
    _threshold = State(initialValue: String(model.failureThreshold)); _appearance = State(initialValue: model.appearance)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Settings").font(.title2.weight(.semibold))
      Form {
        IntervalFields(count: $count, unit: $unit).onChange(of: count) { error = nil }.onChange(of: unit) { error = nil }
        TextField("Failures before alert", text: $threshold).onChange(of: threshold) { error = nil }
        Picker("Appearance", selection: $appearance) { Text("Match system").tag(Appearance.system); Text("Light").tag(Appearance.light); Text("Dark").tag(Appearance.dark) }
        if let login = model.login {
          Toggle("Open at login", isOn: Binding(get: { login.enabled }, set: { setLoginEnabled($0) }))
          Text(login.description)
          if login.requiresApproval { Button("Open Login Items Settings") { openLoginSettings() } }
          if let error = login.error { Text(error).foregroundStyle(Theme.warning) }
        }
        if let notifier = model.notifier {
          Button("Send a test notification") { sendTestNotification() }
          if let error = notifier.lastError {
            HStack { Text(error).foregroundStyle(Theme.warning); Button("Retry") { Task { await retryNotifications() } } }
          }
        }
        Button("Clear sign-in data") { confirmClear = true }.disabled(!model.hasSnapshot || model.clearing)
      }.formStyle(.grouped)
      if let error { Text(error).foregroundStyle(Theme.warning) }
      HStack { Text(AppVersion.text()).font(.caption).foregroundStyle(Theme.dim); Spacer(); Button("Cancel") { dismiss() }; Button("Save") { save() }.disabled(!model.hasSnapshot).keyboardShortcut(.defaultAction) }
    }.padding(20).frame(width: 500, height: 500).background(Theme.card).foregroundStyle(Theme.ink)
      .confirmationDialog("Clear sign-in data?", isPresented: $confirmClear) {
        Button("Clear sign-in data", role: .destructive) {
          Task { await model.clearSignInData() }
        }
      }
  }
  func save() {
    guard let seconds = parseInterval(count, unit) else { error = intervalError; return }
    guard let failures = Int(threshold), failures > 0 else { error = "Enter a whole number of 1 or more."; return }
    if commit(interval: seconds, threshold: failures, appearance: appearance) { dismiss() }
  }
  func setLoginEnabled(_ enabled: Bool) { model.login?.setEnabled(enabled) }
  func openLoginSettings() { model.login?.openSettings() }
  func sendTestNotification() { model.notifier?.sendTestNotification() }
  func retryNotifications() async { await model.notifier?.retry() }
  func commit(interval: Int, threshold: Int, appearance: Appearance) -> Bool {
    model.saveSettings(interval: interval, threshold: threshold, appearance: appearance)
  }
}
