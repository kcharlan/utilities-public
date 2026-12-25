import SwiftUI
import TripwireCore

struct DifferenceRow: Identifiable {
  let id: Int
  let label: String
  let value: String
  let kind: NoiseKind?
  let key: String?
}
extension Difference {
  var rows: [DifferenceRow] {
    var values: [(String, String, NoiseKind?)] = []
    struct Preview: Hashable {
      let region: Int
      let text: String
    }
    let textKeys = keys(.text)
    func preview(_ line: String, at index: Int) -> Preview? {
      guard line.count == Capture.maxLineLength, textKeys[index].count > Capture.maxLineLength else { return nil }
      return Preview(region: rowRegions?[index] ?? 0, text: line)
    }
    // Each removal can explain at most one addition in its own region.
    var removed: [Preview: [String]] = [:]
    for (offset, line) in removedLines.enumerated() {
      let index = addedLines.count + offset
      if let key = preview(line, at: index) { removed[key, default: []].append(textKeys[index]) }
    }
    for (index, line) in addedLines.enumerated() {
      var label = "Added"
      if let key = preview(line, at: index), let old = removed[key]?.last, old != textKeys[index] {
        removed[key]?.removeLast()
        label = "Changed beyond preview"
      }
      values.append((label, line, .text))
    }
    values += removedLines.map { ("Removed", $0, .text) }
    values += addedImages.map { ("Image added", $0, .image) }
    values += removedImages.map { ("Image removed", $0, .image) }
    if let before = statusBefore, let after = statusAfter { values.append(("Status", "\(before) → \(after)", nil)) }
    if let phrase, let watchedText { values.append(("Text", "“\(watchedText)” \(phrase == .appeared ? "appeared" : "disappeared")", nil)) }
    let identities = textKeys + keys(.image)
    return values.enumerated().map { index, row in
      let key = identities.indices.contains(index) ? identities[index] : nil
      var label = row.0
      if let rowRegions, rowRegions.indices.contains(index) { label = "Region \(rowRegions[index] + 1) · " + label }
      return DifferenceRow(id: index, label: label, value: row.1, kind: row.2, key: key)
    }
  }
}
struct DifferenceList: View {
  let difference: Difference
  var limit: Int? = nil
  var openLink: ((String) -> Void)?
  var ignore: ((DifferenceRow) -> Void)? = nil
  var similarPage: PageRecord?
  var similar: ((LineRuleSource) -> Void)?
  var body: some View {
    let rows = difference.rows
    VStack(alignment: .leading, spacing: 5) {
      if let links = difference.addedLinks, let openLink {
        ForEach(Array(links.prefix(limit ?? links.count)), id: \.self) { key in
          HStack(alignment: .firstTextBaseline) {
            Text(verbatim: key).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button("Open link") { openLink(key) }
              .accessibilityLabel(PagePresentation.openLinkLabel(key))
              .accessibilityHint("Opens in your external browser")
          }
        }
        if let limit, links.count > limit { Text("and \(links.count - limit) more in Details").foregroundStyle(Theme.dim) }
      }
      ForEach(Array(rows.prefix(limit ?? rows.count))) { row in
        HStack(alignment: .top) {
          let removed = row.label.localizedCaseInsensitiveContains("removed")
          let added = row.label.localizedCaseInsensitiveContains("added")
          Text(row.label).accessibilityLabel(row.label).font(.caption.weight(.semibold)).foregroundStyle(removed ? Theme.dim : added ? Theme.wire : Theme.flag).padding(.horizontal, 7).padding(.vertical, 2).background(removed ? Theme.side : added ? Theme.addedBackground : Theme.modifiedBackground, in: RoundedRectangle(cornerRadius: 4)).frame(width: 90, alignment: .leading)
          Text(row.value).strikethrough(removed).foregroundStyle(removed ? Theme.dim : Theme.ink).textSelection(.enabled)
          Spacer()
          VStack(alignment: .trailing) {
            if row.kind != nil, row.key?.isEmpty == false, let ignore { Button("Ignore this line") { ignore(row) } }
            if row.kind == .text, let similarPage, let card = similarPage.openChange, let similar {
              SimilarLinesButton(page: similarPage,
                source: .card(key: row.key ?? "", id: card.id, revision: card.revision), action: similar)
            }
          }
        }
      }
      if let limit, rows.count > limit { Text("and \(rows.count - limit) more").foregroundStyle(Theme.dim) }
    }
  }
}
struct PageReviewActions<Controls: View>: View {
  let model: PagesModel
  let page: PageRecord
  let seen: () -> Void
  @ViewBuilder var controls: Controls

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack { review; controls }
      VStack(alignment: .leading) {
        HStack { review }
        HStack { controls }
      }
    }
  }

  @ViewBuilder private var review: some View {
    Button("Open page") { model.open(page) }
    if page.openChange != nil {
      Button("Mark as seen", action: seen)
      let hint = "Keep the existing baseline. The alert may return if the change persists."
      Button("Dismiss false alert") { model.dismissFalseAlert(page) }
        .help(hint).accessibilityHint(Text(hint))
    }
  }
}
struct AuthWarning: View {
  let model: PagesModel
  let page: PageRecord
  var body: some View {
    if let warning = Copy.authWarning(page) {
      ViewThatFits(in: .horizontal) {
        HStack { label(warning); action }
        VStack(alignment: .leading) { label(warning); action }
      }
    }
  }
  private func label(_ warning: String) -> some View {
    Label(warning, systemImage: "lock.fill").foregroundStyle(Theme.warning)
  }
  private var action: some View {
    Button("Open Tripwire Browser") {
      if let head = page.auth.episode?.head(for: page.id) {
        model.dispatchAuth(page, request: head.id, episode: head.episode)
      } else { Task { await model.openBrowser?(page) } }
    }.disabled(page.auth.episode == nil
      ? model.openBrowser == nil || model.clearing || model.sessionBusy : !model.canOpenAuth(page))
  }
}

struct OverviewView: View {
  let model: PagesModel
  let now: Date
  var noChangeHeadline: String {
    model.pages.contains(where: { Copy.authWarning($0) != nil || interrupted($0) }) ? "No confirmed changes" : "Nothing has changed"
  }
  private func interrupted(_ page: PageRecord) -> Bool {
    model.activity.visibilityRetry(for: page, now: now) != nil
  }
  private func kind(_ page: PageRecord) -> PagePresentation.OverviewKind {
    if page.openChange == nil && interrupted(page) { return .warning }
    return PagePresentation(page).overviewKind
  }
  var changePages: [PageRecord] { model.pages.filter { kind($0) == .change } }
  var warningPages: [PageRecord] { model.pages.filter { kind($0) == .warning } }
  var quietPages: [PageRecord] { model.pages.filter { kind($0) == .quiet } }
  var body: some View {
    let changed = changePages
    let warnings = warningPages
    let quiet = quietPages
    VStack(alignment: .leading, spacing: 16) {
      WireStripView(model: model)
      Text(model.pages.isEmpty ? "Add a page to start watching" : changed.isEmpty ? noChangeHeadline : "\(changed.count) \(changed.count == 1 ? "page has" : "pages have") changed since you last looked").font(.title2.weight(.semibold))
      if model.pages.isEmpty { Text("Paste the address of a page to start watching.").foregroundStyle(Theme.dim) }
      if model.pages.isEmpty { Button("Add page") { model.adding = true } }
      if changed.count > 1 { Button("Mark all as seen") { model.seenAll() } }
      ForEach(changed) { page in
        VStack(alignment: .leading, spacing: 10) {
          HStack { Text(page.name).font(.headline); Spacer(); StatusMark(page: page) }
          Text(page.url.host() ?? "").foregroundStyle(Theme.dim)
          if model.activity.isChecking(page.id) || interrupted(page) { PageStatusText(model: model, page: page, relativeTime: relative(page.openChange?.detectedAt), now: now) }
          AuthWarning(model: model, page: page)
          if let change = page.openChange { DifferenceList(difference: change.difference, limit: 8, openLink: { model.openLink($0, on: page) }) }
          if let failure = Copy.failureDetail(for: page) { Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning) }
          PageReviewActions(model: model, page: page, seen: { model.seen(page) }) {
            if page.consecutiveFailures > 0 && !page.failureAcknowledged { Button("Acknowledge") { model.acknowledge(page.id) } }
            if !page.paused { Button("Check now") { model.check(page.id) }.disabled(model.activity.isChecking(page.id)) }
            Button("Details") { model.selection = page.id }
          }
        }.cardStyle(rail: Theme.flag)
      }
      ForEach(warnings) { page in
        VStack(alignment: .leading, spacing: 10) {
          HStack { Text(page.name).font(.headline); Spacer(); StatusMark(page: page) }
          AuthWarning(model: model, page: page)
          if page.consecutiveFailures > 0 || model.activity.isChecking(page.id) || interrupted(page) {
            PageStatusText(model: model, page: page, relativeTime: relative(page.lastCheckAt), now: now,
                           idleText: Copy.failureDetail(for: page)).foregroundStyle(Theme.warning)
          }
          HStack {
            if page.consecutiveFailures > 0 && !page.failureAcknowledged {
              Button("Acknowledge") { model.acknowledge(page.id) }
            }
            Button("Check now") { model.check(page.id) }.disabled(model.activity.isChecking(page.id))
            Button("Open page") { model.open(page) }
          }
        }.cardStyle(rail: Theme.warning)
      }
      if !quiet.isEmpty {
        Text("Everything else").font(.headline)
        ForEach(quiet) { page in
          AuthWarning(model: model, page: page)
          QuietPageRow(model: model, page: page, relativeTime: relative(page.lastCheckAt), now: now)
          Divider()
        }
      }
    }
  }
  func relative(_ date: Date?) -> String {
    guard let date else { return "never" }
    return date.formatted(.relative(presentation: .named))
  }
}
struct QuietPageRow: View {
  let model: PagesModel
  let page: PageRecord
  let relativeTime: String
  let now: Date
  var body: some View {
    Button { model.selection = page.id } label: {
      HStack { StatusMark(page: page); Text(page.name); Spacer(); VStack(alignment: .trailing) { PageStatusText(model: model, page: page, relativeTime: relativeTime, now: now, alignment: .trailing); if page.paused, let failure = Copy.failureDetail(for: page) { Text(failure).foregroundStyle(Theme.warning) } } }.frame(maxWidth: .infinity)
    }.buttonStyle(.plain).accessibilityLabel(ActivityCopy.accessibilityLabel(for: page, activity: model.activity, now: now))
  }
}
extension View {
  func cardStyle(rail: Color) -> some View { self.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Theme.card, in: RoundedRectangle(cornerRadius: 10)).overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(rail).frame(width: 4) }.overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line)) }
}
