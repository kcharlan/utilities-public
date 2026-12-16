import SwiftUI
import TripwireCore

struct PageEditorView: View {
  let model: PagesModel
  let page: PageRecord?
  @Environment(\.dismiss) private var dismiss
  @State private var name: String
  @State private var address: String
  @State private var mode: WatchMode
  @State private var phrase: String
  @State private var ignoredNames: String
  @State private var retainedNames: String
  @State private var requiredText: String
  @State private var watch: String
  @State private var frames: String
  @State private var exclusions: String
  @State private var validating = false
  @State private var custom: Bool
  @State private var count: String
  @State private var unit: IntervalUnit
  @State private var error: String?
  @State private var errorField: PageDraftError?
  init(model: PagesModel, page: PageRecord?, initialError: String? = nil) {
    self.model = model; self.page = page
    _name = State(initialValue: page?.name ?? ""); _address = State(initialValue: page?.url.absoluteString ?? "")
    _mode = State(initialValue: page?.mode ?? .any); _phrase = State(initialValue: page?.phrase ?? "")
    _ignoredNames = State(initialValue: page?.options.ignoredPageQueryNames.sorted().joined(separator: ", ") ?? "")
    _retainedNames = State(initialValue: page?.options.retainedImageQueryNames.sorted().joined(separator: ", ") ?? "")
    _requiredText = State(initialValue: page?.options.requiredText ?? "")
    _watch = State(initialValue: page?.options.regions.watch ?? "")
    _frames = State(initialValue: page?.options.regions.frames.joined(separator: "\n") ?? "")
    _exclusions = State(initialValue: page?.options.regions.exclude.joined(separator: "\n") ?? "")
    _custom = State(initialValue: page?.intervalSeconds != nil)
    let parts = Interval(seconds: page?.intervalSeconds ?? model.defaultInterval)?.parts
    _count = State(initialValue: parts.map { String($0.count) } ?? "1"); _unit = State(initialValue: parts?.unit ?? .hours)
    _error = State(initialValue: initialError)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(page == nil ? "Add page" : "Edit page").font(.title2.weight(.semibold))
      Form {
        TextField("Name", text: $name).onChange(of: name) { clear(.name) }
        TextField("Page address", text: $address).onChange(of: address) { clear(.address) }
        Picker("Alert me when", selection: $mode) { Text("Anything changes").tag(WatchMode.any); Text("Text appears").tag(WatchMode.textAppears); Text("Text disappears").tag(WatchMode.textDisappears) }.onChange(of: mode) { clearIrrelevantError() }
        if mode != .any { TextField("Text to look for", text: $phrase).onChange(of: phrase) { clear(.phrase) } }
        Picker("Check", selection: $custom) { Text("Default (\(Interval(seconds: model.defaultInterval)?.phrase ?? ""))").tag(false); Text("Custom").tag(true) }.onChange(of: custom) { clearIrrelevantError() }
        if custom { IntervalFields(count: $count, unit: $unit).onChange(of: count) { clear(.interval) }.onChange(of: unit) { clear(.interval) } }
        DisclosureGroup("Advanced") {
          TextField("Watch CSS selector", text: $watch)
          LabeledContent("Iframe path") { TextEditor(text: $frames).frame(height: 46) }
          LabeledContent("Exclude") { TextEditor(text: $exclusions).frame(height: 56) }
          Text("Enter one CSS selector per line for frames (outermost first) and exclusions. Preview pauses all checks and clears pending evidence and automatic ignores.")
          TextField("Required text", text: $requiredText)
          TextField("Ignore page query names", text: $ignoredNames).onChange(of: ignoredNames) { clear(.queryNames) }
          TextField("Keep image query names", text: $retainedNames).onChange(of: retainedNames) { clear(.queryNames) }
          Text("Separate exact, case-sensitive names with commas. Requests still use the full address.")
          if let destination = page?.observedURL { Text("Last destination: \(destination)") }
        }
      }.formStyle(.grouped)
      if page != nil {
        Text("Changing the address, watch or advanced options resets the baseline, closes any open change, removes similar-line rules and restarts automatic learning.").font(.callout)
      }
      if let error { Text(error).foregroundStyle(Theme.warning) }
      HStack {
        Button("Preview…") { submit(preview: true) }.disabled(model.sessionBusy || model.clearing)
        Spacer()
        Button("Cancel") { dismiss() }
        Button(page == nil ? "Add page" : "Save changes") { submit(preview: false) }.keyboardShortcut(.defaultAction)
      }
    }.disabled(validating).padding(20).frame(width: 520, height: 510).background(Theme.card).foregroundStyle(Theme.ink)
  }
  func clear(_ field: PageDraftError) { if errorField == field { error = nil; errorField = nil } }
  func clearIrrelevantError() { if let field = errorField, !field.isRelevant(mode: mode, custom: custom) { clear(field) } }
  func submit(preview: Bool) {
    let draft = PageDraft(name: name, address: address, mode: mode, phrase: phrase, interval: custom ? (parseInterval(count, unit) ?? -1) : nil,
      ignoredNames: ignoredNames, retainedNames: retainedNames, requiredText: requiredText,
      watch: watch, frames: frames, exclusions: exclusions)
    do { _ = try draft.validate() }
    catch let issue as PageDraftError { error = issue.message; errorField = issue; return }
    catch { self.error = error.localizedDescription; return }
    validating = true
    Task {
      defer { validating = false }
      do {
        if let message = try await draft.selectorError() { error = message; return }
        error = nil
        if preview { await model.openBrowser?(try draft.preview(at: Date())) }
        else if commit(draft) { dismiss() }
      } catch { self.error = error.localizedDescription }
    }
  }
  func commit(_ draft: PageDraft) -> Bool {
    model.perform(pageIDs: page.map { [$0.id] } ?? []) {
      let id = try draft.save(store: model.store, pageID: page?.id, at: Date())
      if page == nil { model.selection = id }
    }
  }
}
let intervalError = "Enter an interval between \(Interval.range.lowerBound / 60) minute and \(Interval.range.upperBound / 86400) days."
func parseInterval(_ count: String, _ unit: IntervalUnit) -> Int? { Int(count).flatMap { Interval(count: $0, unit: unit)?.seconds } }
struct IntervalFields: View {
  @Binding var count: String
  @Binding var unit: IntervalUnit
  var body: some View {
    HStack { TextField("Every", text: $count).frame(width: 80); Picker("Unit", selection: $unit) { ForEach(IntervalUnit.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) } }.labelsHidden() }
  }
}
