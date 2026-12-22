import SwiftUI
import TripwireCore

extension RegionRules {
  static let deletion = "Entire page will be monitored and saved rules forgotten on Save."
  var empty: Bool { watches.isEmpty && exclusions.isEmpty }
  var summary: String {
    if scope == .entirePage { return "Entire page" }
    if watches.isEmpty && !exclusions.isEmpty { return "Whole page minus exclusions · \(exclusions.count) ignored" }
    return "Selected regions · \(watches.count) watched, \(exclusions.count) ignored"
  }
}

struct AdvancedRegions: View {
  @Binding var rules: RegionRules
  let deleted: () -> Void
  var body: some View {
    Text("Use one CSS selector per row. Commas stay within the selector. List iframe selectors one per line, outermost first. Editing a generated rule makes it manual.")
    rows($rules.watches, exclude: false)
    rows($rules.exclusions, exclude: true)
  }
  static func editing(_ entries: Binding<[RegionRules.Entry]>, at i: Int) -> Binding<RegionRules.Entry> {
    Binding(get: {
      entries.wrappedValue.indices.contains(i) ? entries.wrappedValue[i] : .init(selector: "")
    }, set: { value in
      guard entries.wrappedValue.indices.contains(i) else { return }
      var manual = value
      manual.signatures = nil
      entries.wrappedValue[i] = manual
    })
  }
  func rows(_ entries: Binding<[RegionRules.Entry]>, exclude: Bool) -> some View {
    let title = exclude ? "Exclude" : "Watch"
    return Group {
      ForEach(entries.wrappedValue.indices, id: \.self) { i in
        let row = Self.editing(entries, at: i)
        HStack {
          Text("\(title) \(i + 1) · \(row.wrappedValue.signatures == nil ? "Manual" : "Generated")")
          Spacer()
          Button("Move up") { entries.wrappedValue.swapAt(i, i - 1) }.disabled(i == 0)
          Button("Remove") {
            entries.wrappedValue.remove(at: i)
            if rules.empty { rules.scope = .entirePage; deleted() }
          }
        }
        if exclude {
          Picker("Apply in", selection: Binding(get: { row.wrappedValue.global }, set: {
            if $0 { row.wrappedValue.frames = [] }
            row.wrappedValue.global = $0
          })) {
            Text("This document").tag(false)
            Text("All visited documents").tag(true)
          }
        } else {
          Toggle("Watch frame body", isOn: Binding(get: { row.wrappedValue.selector == nil },
            set: { row.wrappedValue.selector = $0 ? nil : "" }))
        }
        if row.wrappedValue.selector != nil {
          TextField("CSS selector", text: Binding(get: { row.wrappedValue.selector ?? "" },
            set: { row.wrappedValue.selector = $0 }))
        }
        if !row.wrappedValue.global {
          LabeledContent("Iframe path") {
            TextEditor(text: Binding(get: { row.wrappedValue.frames.joined(separator: "\n") },
              set: { row.wrappedValue.frames = $0.isEmpty ? [] : $0.components(separatedBy: "\n") })).frame(height: 44)
          }
        }
      }
      Button("Add \(title.lowercased()) rule") { entries.wrappedValue.append(.init(selector: "")) }
    }
  }
}
