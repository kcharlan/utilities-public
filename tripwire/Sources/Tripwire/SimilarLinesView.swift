import SwiftUI
import TripwireCore

struct SimilarLinesButton: View {
  let page: PageRecord
  let source: LineRuleSource
  let action: (LineRuleSource) -> Void
  var body: some View {
    let reason = LineRulePreview.unavailable(page, key: source.key)
    Button("Ignore similar lines…") { action(source) }
      .disabled(reason != nil)
      .help(reason ?? "Preview a rule for this line")
      .accessibilityHint(reason ?? "Preview a rule for this line")
  }
}

struct SimilarLinesDraft: Identifiable {
  let id = UUID()
  let page: PageRecord
  let noise: [NoiseRecord]
  let source: LineRuleSource

  static func remaining(after rule: LineRule, page: PageRecord, noise: [NoiseRecord]) -> String {
    let matches = LineRuleMatches(page: page, noise: noise, source: rule.source, template: rule.template,
                                  landing: rule.landing, excluding: rule.id)
    let exact = matches.ignored.count { $0.source == .user }
    return "Stopped ignoring similar lines. Matching exact ignores remaining: \(exact). Other rules covering these examples: \(matches.overlaps.count)."
  }
}

struct TemplateText: View {
  let template: LineTemplate
  var body: some View {
    let field = template.field == .words ? "Words" : "Delivery destination"
    Text("\(template.prefix)\(Text("[\(field)]").bold().foregroundStyle(Color.accentColor))\(template.suffix)")
      .accessibilityLabel("Fixed prefix \(template.prefix), variable \(field), fixed suffix \(template.suffix)")
  }
}

struct SimilarLinesView: View {
  let model: PagesModel
  let draft: SimilarLinesDraft
  @Environment(\.dismiss) private var dismiss
  @State private var field: LineTemplate.Field
  @State private var start: Int
  @State private var end: Int
  let words: [String]
  let delivery: LineTemplate?

  init(model: PagesModel, draft: SimilarLinesDraft) {
    self.model = model
    self.draft = draft
    words = draft.source.key.split(separator: " ").map(String.init)
    delivery = LineTemplate.delivery(draft.source.key)
    _field = State(initialValue: delivery == nil ? .words : .delivery)
    let last = max(0, words.count - 1)
    _start = State(initialValue: last)
    _end = State(initialValue: last)
  }

  var template: LineTemplate? {
    if field == .delivery { return delivery }
    guard start <= end else { return nil }
    return LineTemplate.words(draft.source.key, range: start...end)
  }

  private func matches(_ title: String, _ values: [String]) -> some View {
    DisclosureGroup("\(title) (\(values.count))") {
      LazyVStack(alignment: .leading) {
        ForEach(values.indices, id: \.self) { index in
          Text(values[index]).textSelection(.enabled).accessibilityLabel("\(title), \(values[index])")
        }
      }
    }
  }

  var body: some View {
    let result = Result {
      guard let template else {
        throw StoreError.invalidData("Choose one or more whole words, up to 80 characters. Leave at least two fixed words with eight letters in total.")
      }
      return try LineRulePreview(page: draft.page, noise: draft.noise, source: draft.source, template: template)
    }
    VStack(alignment: .leading, spacing: 14) {
      Text("Ignore similar lines on \(draft.page.name)").font(.title2.bold())
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          Text("Only at the accepted destination").font(.headline)
          Text(draft.page.baseline?.finalURL ?? "").textSelection(.enabled)
          Text("Any matching complete line anywhere on the included page will be hidden, including future copies and meaningful state changes.")
          Text(draft.source.key).textSelection(.enabled)
          if delivery != nil {
            Picker("Variable field", selection: $field) {
              Text("Delivery destination").tag(LineTemplate.Field.delivery)
              Text("Words").tag(LineTemplate.Field.words)
            }
          }
          if field == .words {
            ForEach([true, false], id: \.self) { first in
              Picker(first ? "First variable word" : "Last variable word", selection: first ? $start : $end) {
                ForEach(words.indices, id: \.self) { index in
                  Text("\(index + 1). \(words[index])").tag(index)
                }
              }
            }
            Text("Letters, spaces and internal apostrophes, periods or hyphens. Numbers stay fixed.")
          } else {
            Text("One to six words followed by five digits, up to 80 characters in total. The last word can end in an ellipsis (… or ...).")
          }
          if let template { TemplateText(template: template).font(.headline) }
          switch result {
          case .success(let preview):
            matches("Accepted baseline", preview.baselineMatches)
            matches("Confirmed change", preview.cardMatches)
            matches("Exact ignores", preview.ignoredMatches.filter { $0.source == .user }.map(\.value))
            matches("Automatic history", preview.ignoredMatches.filter { $0.source == .auto }.map(\.value))
            matches("Other rules covering these examples", preview.overlaps.map(\.source.key))
            Text("Exact ignores and overlapping rules stay in effect after removal.")
          case .failure(let error): Text(error.localizedDescription).foregroundStyle(.secondary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Ignore similar lines") {
          if case .success(let preview) = result {
            model.ignoreSimilar(preview)
            dismiss()
          }
        }.disabled((try? result.get()) == nil)
      }
    }.padding(22).frame(width: 540, height: 520)
  }
}
