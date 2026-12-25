import SwiftUI
import TripwireCore

struct MainView: View {
  @Bindable var model: PagesModel
  var body: some View {
    VStack(spacing: 0) {
      TimelineView(.periodic(from: .now, by: 5)) { timeline in
        HStack(spacing: 12) {
          Text("Tripwire").font(.headline)
          CheckStatusLine(model: model, now: timeline.date)
          Spacer()
          Button("Check all now") { model.checkAll() }.disabled(!model.hasSnapshot || model.pages.isEmpty)
          Button("Add page") { model.adding = true }.disabled(!model.hasSnapshot)
          Button { model.showSettings = true } label: { Image(systemName: "gearshape") }.help("Settings").disabled(!model.hasSnapshot)
        }.padding(12).background(Theme.card)
      }
      Theme.line.frame(height: 1)
      MainSplit(model: model)
      Theme.line.frame(height: 1)
      TimelineView(.periodic(from: .now, by: 30)) { timeline in MainFooter(model: model, now: timeline.date) }
    }.foregroundStyle(Theme.ink)
      .sheet(isPresented: $model.adding) { PageEditorView(model: model, page: nil) }
      .sheet(item: $model.editing) { PageEditorView(model: model, page: $0) }
      .sheet(item: $model.repairingLinks) { PageEditorView(model: model, page: $0, presentation: .init(repairLinks: true)) }
      .sheet(isPresented: Binding(get: { model.showSettings && model.hasSnapshot }, set: { model.showSettings = $0 && model.hasSnapshot })) { SettingsView(model: model) }
      .alert("Tripwire", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
  }
}

/// The content side of the split: overview, page detail or the load error.
struct MainContent: View {
  let model: PagesModel
  var body: some View {
    ScrollView {
      // Refreshes the confirmation countdown every five seconds while it is visible.
      TimelineView(.periodic(from: .now, by: 5)) { timeline in
        Group {
          if !model.hasSnapshot { VStack(alignment: .leading, spacing: 12) { Text("Couldn't load pages").font(.title2.weight(.semibold)); Text("Tripwire couldn't read its saved pages."); Button("Try again") { model.retryLoad() } } }
          else if let id = model.selection, let page = model.pages.first(where: { $0.id == id }) { PageDetailView(model: model, page: page, now: timeline.date) }
          else { OverviewView(model: model, now: timeline.date) }
        }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
      }
    }.background(Theme.paper).foregroundStyle(Theme.ink)
  }
}
