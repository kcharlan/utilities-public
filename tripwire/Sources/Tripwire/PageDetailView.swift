import SwiftUI
import TripwireCore

@MainActor struct PageDeletion {
  let page: PageRecord
  let model: PagesModel
  func confirm() { model.delete(page.id) }
}
struct PageDetailView: View {
  let model: PagesModel
  let page: PageRecord
  let now: Date
  @State private var deleting: PageDeletion?
  @State private var showIgnored = false
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack { Text(page.name).font(.title2.weight(.semibold)); StatusMark(page: page) }
      PageStatusText(model: model, page: page, relativeTime: (page.openChange?.detectedAt ?? page.lastCheckAt)?.formatted(.relative(presentation: .named)) ?? "never", now: now).foregroundStyle(Theme.dim)
      if PagePresentation(page).hasSecondaryFailure, let failure = Copy.failureDetail(for: page) { Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning) }
      HStack {
        Button("Open page") { model.open(page) }
        if page.openChange != nil { Button("Mark as seen") { seen() } }
        if page.consecutiveFailures > 0 && !page.failureAcknowledged { Button("Acknowledge") { acknowledge() } }
        if !page.paused { Button("Check now") { model.check(page.id) }.disabled(model.activity.isChecking(page.id)) }
        Button(page.paused ? "Resume" : "Pause") { model.pause(page) }
        Button("Edit") { model.editing = page }
        Button("Delete", role: .destructive) { deleting = PageDeletion(page: page, model: model) }
      }
      if let change = page.openChange {
        Text("What changed since you last looked").font(.headline)
        DifferenceList(difference: change.difference) { row in
          model.ignore(row, on: page)
        }
      }
      Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
        GridRow { Text("Page address").foregroundStyle(Theme.dim); Text(page.url.absoluteString).textSelection(.enabled) }
        if let destination = page.failureKind == .redirected ? page.failureDetail : page.observedURL {
          GridRow { Text("Last destination").foregroundStyle(Theme.dim); Text(destination).textSelection(.enabled) }
        }
        if let coverage { GridRow { Text("Coverage").foregroundStyle(Theme.dim); Text(coverage) } }
        GridRow { Text("Alert me when").foregroundStyle(Theme.dim); Text(modeDescription) }
        if let regionDescription { GridRow { Text("Region").foregroundStyle(Theme.dim); Text(regionDescription).textSelection(.enabled) } }
        GridRow { Text("Check").foregroundStyle(Theme.dim); Text(intervalDescription) }
        GridRow { Text("Next check").foregroundStyle(Theme.dim); Text(model.sessionPaused ? "Paused for sign-in" : ActivityCopy.nextCheck(page: page, now: now, checking: model.activity.isChecking(page.id), screenPaused: model.checksPaused)) }
      }
      Button("Open in Tripwire's browser") { Task { await model.openBrowser?(page) } }.disabled(model.clearing || model.sessionBusy)
      Button("Start fresh from the page as it is now") { model.perform(pageIDs: [page.id]) { try model.store.resetBaseline(pageID: page.id, at: Date()) } }
      let noise = (try? model.store.noise(pageID: page.id)) ?? []
      DisclosureGroup("Ignored lines (\(noise.count))", isExpanded: $showIgnored) {
        ForEach(Array(noise.enumerated()), id: \.offset) { _, row in
          HStack {
            VStack(alignment: .leading) {
              Text(row.kind == .text ? Capture.preview(row.value) : row.value)
              Text(row.source == .auto ? "Automatic history · Paired loads differed. Matching loads still count." : "Manual · You ignored this value.")
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Stop ignoring") {
              model.perform { try model.store.stopIgnoring(value: row.value, kind: row.kind, pageID: page.id, at: Date()) }
            }
          }
        }
        if noise.contains(where: { $0.source == .auto }) { Button("Stop ignoring all automatic ones") { model.perform { try model.store.clearAutoNoise(pageID: page.id, at: Date()) } } }
      }
      Text("History").font(.headline)
      ForEach((try? model.store.events(pageID: page.id)) ?? []) { event in HStack { Text(event.at, style: .relative).foregroundStyle(Theme.dim); Text(event.text) } }
    }.confirmationDialog("Delete this page and its history?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { target in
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
    let rules = page.options.regions
    guard rules != RegionRules() else { return nil }
    let path = (rules.frames + [rules.watch ?? "Whole document"]).joined(separator: " → ")
    return ([path] + rules.exclude.map { "Exclude " + $0 }).joined(separator: "\n")
  }
  var modeDescription: String {
    switch page.mode {
    case .any: "Anything changes"
    case .textAppears: "“\(page.phrase ?? "")” appears"
    case .textDisappears: "“\(page.phrase ?? "")” disappears"
    }
  }
  var intervalDescription: String {
    if let seconds = page.intervalSeconds { return "Custom (\(Interval(seconds: seconds)?.phrase ?? ""))" }
    return "Default (\(Interval(seconds: model.defaultInterval)?.phrase ?? ""))"
  }
}
