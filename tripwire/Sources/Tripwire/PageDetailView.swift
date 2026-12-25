import SwiftUI
import TripwireCore

@MainActor struct PageDeletion {
  let page: PageRecord
  let model: PagesModel
  func confirm() { model.delete(page.id) }
}
struct DeliveryControls: View {
  let model: PagesModel
  let page: PageRecord

  static func status(_ rules: LineRuleState) -> String {
    if rules.deliveryStopped == true { return "Stopped for this watch." }
    guard let slot = rules.delivery else { return "Waiting for a verified delivery control." }
    let progress = switch slot.activation {
    case .splits: "Learned from two pairs of different destinations."
    case .rotation: "Learned from three checks with consecutive changes."
    case nil: "Learning · \(slot.checks) of 6 recent checks, \(slot.splits) split pairs."
    }
    return progress + (slot.suspension.map { " Suspended · " + $0 } ?? "")
  }

  var body: some View {
    let rules = page.lineRules
    let stopped = rules.deliveryStopped == true
    VStack(alignment: .leading, spacing: 6) {
      Text("Automatic delivery learning").font(.headline)
      Text(Self.status(rules))
      if let slot = rules.delivery {
        Text("Filtered last check: \(slot.lastCheckFiltered ? "yes" : "no") · Last applied: \(slot.lastApplied?.formatted() ?? "never")")
        Text("A real change confined to this control can be hidden.").foregroundStyle(.secondary)
      }
      Button(stopped ? "Allow automatic learning" : "Stop automatically ignoring") {
        model.perform(pageIDs: [page.id]) {
          try model.store.setDeliveryLearning(stopped, pageID: page.id, expectedRevision: page.revision, at: Date())
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct PageDetailView: View {
  let model: PagesModel
  let page: PageRecord
  let now: Date
  var nextCheck: String {
    if model.sessionPaused { return ActivityCopy.signInPause }
    return ActivityCopy.nextCheck(page: page, now: now, checking: model.activity.isChecking(page.id),
      screenPaused: model.checksPaused, retryAt: model.activity.backoff.delay(for: page.id, at: now)?.until)
  }
  @State private var deleting: PageDeletion?
  @State private var restarting: PageRecord?
  @State var showIgnored = false
  @State private var draft: SimilarLinesDraft?
  @State private var undoMessage: String?
  var body: some View {
    let noise = page.mode == .newLinks ? [] : (try? model.store.noise(pageID: page.id)) ?? []
    let preview: (LineRuleSource) -> Void = { draft = SimilarLinesDraft(page: page, noise: noise, source: $0) }
    VStack(alignment: .leading, spacing: 15) {
      HStack { Text(page.name).font(.title2.weight(.semibold)); StatusMark(page: page) }
      AuthWarning(model: model, page: page)
      PageStatusText(model: model, page: page, relativeTime: (page.openChange?.detectedAt ?? page.lastCheckAt)?.formatted(.relative(presentation: .named)) ?? "never", now: now).foregroundStyle(Theme.dim)
      if PagePresentation(page).hasSecondaryFailure, let failure = Copy.failureDetail(for: page) { Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning) }
      PageReviewActions(model: model, page: page, seen: seen) {
        if page.consecutiveFailures > 0 && !page.failureAcknowledged { Button("Acknowledge") { acknowledge() } }
        if !page.paused { Button("Check now") { model.check(page.id) }.disabled(model.activity.isChecking(page.id)) }
        Button(page.paused ? "Resume" : "Pause") { model.pause(page) }
        Button("Edit") { model.editing = page }
        Button("Delete", role: .destructive) { deleting = PageDeletion(page: page, model: model) }
      }
      if let change = page.openChange {
        Text("What changed since you last looked").font(.headline)
        DifferenceList(difference: change.difference, openLink: { model.openLink($0, on: page) }, ignore: { model.ignore($0, on: page) },
                       similarPage: page, similar: preview)
      }
      Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
        GridRow { Text("Page address").foregroundStyle(Theme.dim); Text(page.url.absoluteString).textSelection(.enabled) }
        if let destination = page.failureKind == .redirected ? page.failureDetail : page.observedURL {
          GridRow { Text("Last destination").foregroundStyle(Theme.dim); Text(destination).textSelection(.enabled) }
        }
        if let coverage { GridRow { Text("Coverage").foregroundStyle(Theme.dim); Text(coverage) } }
        GridRow { Text("Alert me when").foregroundStyle(Theme.dim); Text(modeDescription) }
        GridRow { Text("Scrolling").foregroundStyle(Theme.dim); Text(page.options.scrolling.label) }
        if let regionDescription { GridRow { Text("Region").foregroundStyle(Theme.dim); Text(regionDescription).textSelection(.enabled) } }
        GridRow { Text("Check").foregroundStyle(Theme.dim); Text(intervalDescription) }
        GridRow { Text("Next check").foregroundStyle(Theme.dim); Text(nextCheck) }
      }
      if let rule = page.options.linkRule {
        VStack(alignment: .leading, spacing: 7) {
          Text("Selected links").font(.headline)
          Text(verbatim: rule.summary).textSelection(.enabled)
          if let pending = PagePresentation(page).pendingDescription {
            Text(pending).foregroundStyle(Theme.warning)
            ForEach(page.pendingLinks, id: \.self) { Text(verbatim: $0).textSelection(.enabled) }
          }
          if let inventory = page.linkInventory {
            Text("Last matching links (\(inventory.keys.count)) · \(inventory.capturedAt.formatted(date: .abbreviated, time: .standard))")
              .font(.headline)
            ForEach(inventory.keys, id: \.self) { Text(verbatim: $0).textSelection(.enabled) }
          } else { Text("Waiting for the first successful check.") }
          Text(Copy.browserEffects).font(.callout)
          Button("Repair selection") { model.repairingLinks = page }.disabled(model.clearing || model.sessionBusy)
        }
      }
      Button("Open in Tripwire's browser") { Task { await model.openBrowser?(page) } }.disabled(model.clearing || model.sessionBusy)
      Button("Start fresh from the page as it is now") {
        if page.mode == .newLinks { restarting = page } else { model.startFresh(page.id) }
      }
      .confirmationDialog("Clear all seen link history?", isPresented: Binding(get: { restarting != nil },
        set: { if !$0 { restarting = nil } }), titleVisibility: .visible, presenting: restarting) { target in
        Button("Start fresh", role: .destructive) {
          model.startFresh(target.id, confirmedLinkRevision: target.revision)
        }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text("This closes any open change and clears the baseline, pending links, last inventory and sign-in history. The next successful check accepts visible links silently. Older links can alert if they appear later.")
      }
      if page.mode != .newLinks {
      DisclosureGroup("Ignored lines (\(noise.count + page.lineRules.manual.count + (page.lineRules.delivery?.filtering == true ? 1 : 0)))", isExpanded: $showIgnored) {
        if page.mode == .any { DeliveryControls(model: model, page: page) }
        if let undoMessage { Text(undoMessage).foregroundStyle(.secondary) }
        if page.lineRules.manual.count >= LineRuleState.limit {
          Text("This watch has 32 similar-line rules. Remove a rule before adding another.")
        }
        if !page.lineRules.manual.isEmpty { Text("Similar lines").font(.headline) }
        ForEach(page.lineRules.manual) { rule in
          HStack {
            VStack(alignment: .leading) {
              TemplateText(template: rule.template)
              Text("From \(rule.source.key)").textSelection(.enabled)
              Text("Destination \(rule.landing)").textSelection(.enabled)
              Text("Last matched \(rule.lastMatched?.formatted() ?? "never")").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Stop ignoring") {
              if model.stopIgnoringSimilar(rule, on: page) {
                undoMessage = SimilarLinesDraft.remaining(after: rule, page: page, noise: noise)
              }
            }
          }
        }
        ForEach(Array(noise.enumerated()), id: \.offset) { _, row in
          HStack {
            VStack(alignment: .leading) {
              Text(row.kind == .text ? Capture.preview(row.value) : row.value)
              Text(row.source == .auto ? "Diagnostic history · Paired loads differed. History alone never hides a line." : "Exact ignore · You ignored this value.")
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if row.kind == .text && row.source == .user {
              SimilarLinesButton(page: page, source: .exact(key: row.value, source: row.source, addedAt: row.addedAt),
                                 action: preview)
            }
            Button("Stop ignoring") {
              model.perform(pageIDs: [page.id]) { try model.store.stopIgnoring(value: row.value, kind: row.kind, pageID: page.id, at: Date()) }
            }
          }
        }
        if noise.contains(where: { $0.source == .auto }) {
          Button("Clear history and stop automatic learning") {
            model.perform(pageIDs: [page.id]) { try model.store.clearAutoNoise(pageID: page.id, at: Date()) }
          }
        }
      }
      }
      Text("History").font(.headline)
      ForEach((try? model.store.events(pageID: page.id)) ?? []) { event in HStack { Text(event.at, style: .relative).foregroundStyle(Theme.dim); Text(event.text) } }
    }.onChange(of: page.id) { undoMessage = nil }
    .sheet(item: $draft) { SimilarLinesView(model: model, draft: $0) }
    .confirmationDialog("Delete this page and its history?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { target in
      Button("Delete page", role: .destructive) { target.confirm() }
    }
  }
  var coverage: String? {
    if page.failureDetail?.hasPrefix("incomplete page") == true {
      return "Incomplete capture. The last accepted page is unchanged."
    }
    if (page.openChange?.capture ?? page.baseline)?.textLines.contains(where: { $0.count == Capture.maxLineLength }) == true {
      return "Line previews show the first 500 characters."
    }
    return nil
  }
  func seen() { model.seen(page) }
  func acknowledge() { model.acknowledge(page.id) }
  var regionDescription: String? {
    guard page.mode != .newLinks else { return nil }
    let rules = page.options.effectiveRegions
    guard rules.scope == .selectedRegions else { return "Entire page" }
    func path(_ entry: RegionRules.Entry) -> String {
      (entry.frames + [entry.selector ?? "Whole document"]).joined(separator: " → ")
    }
    var rows = rules.watches.enumerated().map { i, row in
      (rules.watches.count > 1 ? "Region \(i + 1) · " : "") + path(row)
    }
    if rows.isEmpty { rows.append("Whole document") }
    return ([rules.summary] + rows + rules.exclusions.map { ($0.global ? "Exclude everywhere " : "Exclude ") + path($0) }).joined(separator: "\n")
  }
  var modeDescription: String {
    switch page.mode {
    case .any: "Anything changes"
    case .newLinks: "New links appear"
    case .textAppears: "“\(page.phrase ?? "")” appears"
    case .textDisappears: "“\(page.phrase ?? "")” disappears"
    }
  }
  var intervalDescription: String {
    if let seconds = page.intervalSeconds { return "Custom (\(Interval(seconds: seconds)?.phrase ?? ""))" }
    return "Default (\(Interval(seconds: model.defaultInterval)?.phrase ?? ""))"
  }
}
