import SwiftUI
import TripwireCore

struct RegionDrafts {
  private var saved: [URL: RegionRules]
  init(_ page: PageRecord?) { saved = page.map { [$0.url: $0.options.regions] } ?? [:] }
  subscript(address: String) -> RegionRules {
    get { PageAddress.validate(address).flatMap { saved[$0] } ?? .init() }
    set { if let url = PageAddress.validate(address) { saved[url] = newValue } }
  }
}

extension Scrolling {
  var label: String {
    switch self {
    case .fullPage: "Full page"
    case .stayAtTop: "Stay at top"
    case .selectedRegion: "Scroll to selected region"
    }
  }

  // The temporary row retains the intent's tag so choosing Full page is an edit.
  func choices(for rules: RegionRules) -> [Self] {
    Self.allCases.filter { $0 == self || $0.effective(for: rules) == $0 }
  }

  func pickerLabel(for rules: RegionRules) -> String {
    let mode = effective(for: rules)
    return mode == self ? label : mode.label + " (temporary)"
  }

  var explanation: String {
    switch self {
    case .fullPage: "Checks sweep from top to bottom to load more content."
    case .stayAtTop: "Checks leave the initial position alone. The site may still scroll."
    case .selectedRegion: "Checks scroll once to the first watched region and compare all regions."
    }
  }
}

struct PageEditorView: View {
  struct Presentation {
    var scrolling: Scrolling?
    var advanced = false
    var name: String?
    var address: String?
    var mode: WatchMode?
    var retainedNames: String?
    var regions: RegionRules?
    var repairLinks = false
  }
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
  @State private var drafts: RegionDrafts
  @State private var scrolling: Scrolling
  @State private var linkScrolling: Scrolling
  @State private var advanced: Bool
  @State private var owner = UUID()
  @State private var request: RegionRequest?
  @State private var proof: RegionProof?
  @State private var linkRule: LinkRule?
  @State private var repair = false
  @State private var active = true
  @State private var repairingLinks: Bool
  @State private var validating = false
  @State private var resetting: PageDraft?
  @State private var custom: Bool
  @State private var count: String
  @State private var unit: IntervalUnit
  @State private var error: String?
  @State private var errorField: PageDraftError?
  init(model: PagesModel, page: PageRecord?, initialError: String? = nil, presentation: Presentation = .init()) {
    self.model = model; self.page = page
    _repairingLinks = State(initialValue: presentation.repairLinks)
    _name = State(initialValue: presentation.name ?? page?.name ?? "")
    _address = State(initialValue: presentation.address ?? page?.url.absoluteString ?? "")
    _mode = State(initialValue: presentation.mode ?? page?.mode ?? .any); _phrase = State(initialValue: page?.phrase ?? "")
    _ignoredNames = State(initialValue: page?.options.ignoredPageQueryNames.sorted().joined(separator: ", ") ?? "")
    _retainedNames = State(initialValue: presentation.retainedNames ?? page?.options.retainedImageQueryNames.sorted().joined(separator: ", ") ?? "")
    _requiredText = State(initialValue: page?.options.requiredText ?? "")
    var initialDrafts = RegionDrafts(page)
    if let regions = presentation.regions { initialDrafts[presentation.address ?? page?.url.absoluteString ?? ""] = regions }
    _drafts = State(initialValue: initialDrafts)
    _linkRule = State(initialValue: page?.options.linkRule)
    _scrolling = State(initialValue: presentation.scrolling ?? page?.options.scrolling ?? .fullPage)
    _linkScrolling = State(initialValue: presentation.scrolling ?? page?.options.scrolling ?? .stayAtTop)
    _advanced = State(initialValue: presentation.advanced)
    _custom = State(initialValue: page?.intervalSeconds != nil)
    let parts = Interval(seconds: page?.intervalSeconds ?? model.defaultInterval)?.parts
    _count = State(initialValue: parts.map { String($0.count) } ?? "1"); _unit = State(initialValue: parts?.unit ?? .hours)
    _error = State(initialValue: initialError)
  }
  private var rules: RegionRules {
    get { drafts[address] }
    nonmutating set {
      drafts[address] = newValue
      repair = false
    }
  }
  private var effectiveScrolling: Scrolling { scrolling.effective(for: rules) }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(page == nil ? "Add page" : "Edit page").font(.title2.weight(.semibold))
      Form {
        TextField("Name", text: $name).onChange(of: name) { clear(.name) }
        TextField("Page address", text: $address).onChange(of: address) { clear(.address) }
        Picker("Alert me when", selection: $mode) {
          Text("Anything changes").tag(WatchMode.any)
          Text("Text appears").tag(WatchMode.textAppears)
          Text("Text disappears").tag(WatchMode.textDisappears)
          Text("New links appear").tag(WatchMode.newLinks)
        }.onChange(of: mode) { clearIrrelevantError() }
        if mode == .newLinks {
          Button("Choose links") { submit(edit: true) }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(model.sessionBusy || model.clearing)
          if let linkRule { Text(verbatim: linkRule.summary).textSelection(.enabled) }
          Text("Only links in the chosen list count. Regions, exclusions and image settings stay inactive. Required text must appear in the list.")
            .font(.callout)
          Picker("Scrolling", selection: $linkScrolling) {
            if linkScrolling == .selectedRegion { Text("Choose scrolling…").tag(Scrolling.selectedRegion) }
            Text("Stay at top").tag(Scrolling.stayAtTop)
            Text("Full page").tag(Scrolling.fullPage)
          }
        } else {
          Picker("Monitor", selection: Binding(get: { rules.scope }, set: { rules.scope = $0 })) {
            Text("Entire page").tag(RegionRules.Scope.entirePage)
            Text("Selected regions").tag(RegionRules.Scope.selectedRegions)
          }.disabled(PageAddress.validate(address) == nil)
          if rules.scope == .selectedRegions {
            HStack {
              Button("Edit regions…") { submit(edit: true) }
              Text(rules.summary)
            }
          } else if repair {
            Button("Repair saved selectors…") { rules.scope = .selectedRegions }
          }
        }
        if mode.isPhrase { TextField("Text to look for", text: $phrase).onChange(of: phrase) { clear(.phrase) } }
        Picker("Check", selection: $custom) { Text("Default (\(Interval(seconds: model.defaultInterval)?.phrase ?? ""))").tag(false); Text("Custom").tag(true) }.onChange(of: custom) { clearIrrelevantError() }
        if custom { IntervalFields(count: $count, unit: $unit).onChange(of: count) { clear(.interval) }.onChange(of: unit) { clear(.interval) } }
        DisclosureGroup("Advanced", isExpanded: $advanced) {
          if mode != .newLinks {
            Picker("Scrolling", selection: $scrolling) {
              ForEach(scrolling.choices(for: rules), id: \.self) {
                Text($0.pickerLabel(for: rules)).tag($0)
              }
            }
            Text(effectiveScrolling.explanation + " Fresh verification uses this setting. Preview stays where you scroll. Without a sweep, lazy content may be missed.")
              .font(.callout)
            Text("Even without a sweep, transparent or zero-size images get one stability window after the third sample or their first appearance, whichever comes later.")
              .font(.callout)
            if rules.scope == .selectedRegions {
              AdvancedRegions(rules: Binding(get: { rules }, set: { rules = $0 })) {
                error = RegionRules.deletion
              }
            }
          }
          TextField("Required text", text: $requiredText)
          TextField("Ignore page query names", text: $ignoredNames).onChange(of: ignoredNames) { clear(.queryNames) }
          if mode != .newLinks {
            TextField("Keep image query names", text: $retainedNames).onChange(of: retainedNames) { clear(.queryNames) }
          }
          Text("Separate exact, case-sensitive names with commas. Requests still use the full address.")
          if let destination = page?.observedURL { Text("Last destination: \(destination)") }
        }
      }.formStyle(.grouped)
      if mode != .newLinks && scrolling != effectiveScrolling {
        Text("There’s no watched region to scroll to. Saving now uses Full page. Restore a watched region to scroll to it.")
          .font(.callout).foregroundStyle(Theme.warning)
      }
      Text(Copy.browserEffects).font(.callout)
      if mode == .newLinks {
        Text("The first successful check accepts visible links silently. An older link can alert if it appears later.").font(.callout)
      }
      if page != nil {
        Text("Changing scrolling, active scope, address, alert or other watch options restarts the baseline and automatic learning, closes open changes and clears pending evidence, similar-line rules, stop-ignoring protections and the delivery-learning opt-out.").font(.callout)
      }
      if let error { Text(error).foregroundStyle(Theme.warning) }
      HStack {
        if mode != .newLinks {
          Button("Preview…") { submit(preview: true) }.disabled(model.sessionBusy || model.clearing)
        }
        Spacer()
        Button("Cancel") { dismiss() }
        Button(page == nil ? "Add page" : "Save changes") { submit(preview: false) }.keyboardShortcut(.defaultAction)
      }
    }.disabled(validating || request != nil).padding(20).frame(width: 520, height: mode == .newLinks ? 620 : 510)
      .onAppear {
        if repairingLinks { repairingLinks = false; submit(edit: true) }
      }
      .onDisappear { active = false; request?.cancel() }
      .confirmationDialog("Reset this watch?", isPresented: Binding(get: { resetting != nil },
        set: { if !$0 { resetting = nil } }), titleVisibility: .visible, presenting: resetting) { draft in
        Button("Reset and save changes", role: .destructive) {
          if commit(draft, confirmLinkReset: true) { dismiss() } else { error = model.error }
        }
        Button("Cancel", role: .cancel) {}
      } message: { draft in
        Text("Saving closes any open change and clears the baseline, pending evidence, automatic learning, similar-line rules and learning preferences. " +
          (page?.mode == .newLinks ? "All seen link history will be lost. " : "") +
          (page?.mode != draft.mode ? "Switching alert modes also resets sign-in history for this watch. " : "") +
          (page?.url != PageAddress.validate(draft.address) ? "Changing address also clears exact ignores and failures. " : "") +
          "The next successful check starts a new baseline silently.")
      }
      .onChange(of: mode) { old, new in
        if old == .newLinks || new == .newLinks { proof = nil; clear(.queryNames) }
      }
      .onChange(of: linkScrolling) { proof = nil; clear(.linkScrolling) }
      .onChange(of: requiredText) { if mode == .newLinks { proof = nil } }
      .onChange(of: ignoredNames) { if mode == .newLinks { proof = nil } }
      .onChange(of: address) {
        request?.cancel()
        linkRule = nil
        proof = nil
        repair = false
        error = nil
      }.background(Theme.card).foregroundStyle(Theme.ink)
  }
  func clear(_ field: PageDraftError) { if errorField == field { error = nil; errorField = nil } }
  func clearIrrelevantError() { if let field = errorField, !field.isRelevant(mode: mode, custom: custom) { clear(field) } }
  func submit(preview: Bool = false, edit: Bool = false) {
    let draft = PageDraft(name: name, address: address, mode: mode, phrase: mode.isPhrase ? phrase : "", interval: custom ? (parseInterval(count, unit) ?? -1) : nil,
      ignoredNames: ignoredNames, retainedNames: mode == .newLinks
        ? (page?.options.retainedImageQueryNames.sorted().joined(separator: ", ") ?? "") : retainedNames,
      requiredText: requiredText,
      regions: rules, savedRegions: RegionDrafts(page),
      scrolling: mode == .newLinks ? linkScrolling : scrolling, linkRule: mode == .newLinks ? linkRule : nil)
    do { _ = try edit ? draft.transport(at: Date()) : draft.preview(at: Date()) }
    catch let issue as PageDraftError { repair = issue == .regions && rules.scope == .entirePage; error = issue.message; errorField = issue; return }
    catch { self.error = error.localizedDescription; return }
    validating = true
    Task {
      defer { validating = false }
      do {
        if let message = try await draft.selectorError() { repair = rules.scope == .entirePage; error = message; return }
        error = nil
        guard active else { return }
        if edit { await open(draft) }
        else if preview { await model.openBrowser?(try draft.preview(at: Date())) }
        else if let page, page.mode == .newLinks || draft.mode == .newLinks,
                let proposed = try? draft.preview(at: Date()),
                page.resetsDefinition(url: proposed.url, mode: proposed.mode, phrase: proposed.phrase, options: proposed.options) {
          if draft.mode == .newLinks, proof == nil || proof?.generation != model.idleGeneration() {
            error = "Choose links and verify this selection before saving."
          } else { resetting = draft }
        } else if commit(draft) { dismiss() }
        else {
          error = model.error
          if error == RegionValidationError.stale.localizedDescription { await open(draft) }
        }
      } catch { self.error = error.localizedDescription }
    }
  }
  private func open(_ draft: PageDraft) async {
    if draft.mode == .newLinks { proof = nil }
    guard request == nil, let edit = model.editRegions, !model.clearing, !model.sessionBusy else {
      error = "Browser unavailable. Wait for the current operation to finish and retry."
      return
    }
    let pending = RegionRequest(draft: draft, owner: owner, original: page) { result, message in
      request = nil
      guard active, address == draft.address else { return }
      if let result {
        if draft.mode == .newLinks { linkRule = result.linkRule } else { rules = result.rules }
        proof = result.proof
      }
      error = message ?? result?.message
    }
    request = pending
    await edit(pending)
  }
  func commit(_ draft: PageDraft, confirmLinkReset: Bool = false) -> Bool {
    model.perform(pageIDs: page.map { [$0.id] } ?? []) {
      let id = try draft.save(store: model.store, pageID: page?.id, original: page, confirmLinkReset: confirmLinkReset, owner: owner,
        generation: model.idleGeneration(), proof: proof, at: Date())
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
