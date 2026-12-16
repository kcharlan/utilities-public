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
          TextField("Required text", text: $requiredText)
          TextField("Ignore page query names", text: $ignoredNames).onChange(of: ignoredNames) { clear(.queryNames) }
          TextField("Keep image query names", text: $retainedNames).onChange(of: retainedNames) { clear(.queryNames) }
          Text("Separate exact, case-sensitive names with commas. Requests still use the full address.")
          if let destination = page?.observedURL { Text("Last destination: \(destination)") }
        }
      }.formStyle(.grouped)
      if page != nil {
        Text("Changing the address, watch or advanced options resets the baseline and closes any open change.").font(.callout)
      }
      if let error { Text(error).foregroundStyle(Theme.warning) }
      HStack { Spacer(); Button("Cancel") { dismiss() }; Button(page == nil ? "Add page" : "Save changes") { save() }.keyboardShortcut(.defaultAction) }
    }.padding(20).frame(width: 520, height: 510).background(Theme.card).foregroundStyle(Theme.ink)
  }
  func clear(_ field: PageDraftError) { if errorField == field { error = nil; errorField = nil } }
  func clearIrrelevantError() { if let field = errorField, !field.isRelevant(mode: mode, custom: custom) { clear(field) } }
  func save() {
    let draft = PageDraft(name: name, address: address, mode: mode, phrase: phrase, interval: custom ? (parseInterval(count, unit) ?? -1) : nil,
      ignoredNames: ignoredNames, retainedNames: retainedNames, requiredText: requiredText)
    do { _ = try draft.validate() }
    catch let issue as PageDraftError { error = issue.message; errorField = issue; return }
    catch { self.error = error.localizedDescription; return }
    if commit(draft) { dismiss() }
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
