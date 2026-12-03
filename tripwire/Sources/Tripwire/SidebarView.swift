import SwiftUI
import TripwireCore

struct SidebarView: View {
  @Bindable var model: PagesModel
  @State private var deleting: PageDeletion?
  private let labels = ["Changed", "Couldn't check", "Watching", "Paused"]
  func accessibilityLabel(for page: PageRecord) -> String { PagePresentation(page).accessibilityLabel }
  func pages(in group: Int) -> [PageRecord] { model.pages.filter { PagePresentation($0).group == group }.sorted { $0.id < $1.id } }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        Button { model.selection = nil } label: { HStack { Text("All pages"); Spacer(); if model.openChangeCount > 0 { Text(String(model.openChangeCount)) } } }.buttonStyle(.plain).fontWeight(model.selection == nil ? .bold : .regular)
        ForEach(0..<4, id: \.self) { group in
          let pages = pages(in: group)
          if !pages.isEmpty {
            Text(labels[group]).font(.caption.weight(.semibold)).foregroundStyle(Theme.dim).padding(.top, 10)
            ForEach(pages) { page in
              Button { model.selection = page.id } label: {
                HStack(alignment: .top) {
                  StatusMark(page: page)
                  VStack(alignment: .leading) { Text(page.name); Text(page.url.host() ?? "").font(.caption).foregroundStyle(Theme.dim) }
                  Spacer(minLength: 0)
                }.padding(6).background(model.selection == page.id ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 6))
              }.buttonStyle(.plain)
                .simultaneousGesture(TapGesture(count: 2).onEnded { model.selection = page.id; model.editing = page })
                .accessibilityLabel(accessibilityLabel(for: page))
                .contextMenu { PageActions(model: model, page: page, delete: { deleting = PageDeletion(page: page, model: model) }) }
            }
          }
        }
      }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }.frame(width: 210).background(Theme.side)
      .confirmationDialog("Delete this page and its history?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { target in
        Button("Delete page", role: .destructive) { target.confirm() }
      }
  }
}
struct PageActions: View {
  let model: PagesModel
  let page: PageRecord
  let delete: () -> Void
  var body: some View {
    Button("Open page") { model.open(page) }
    if !page.paused { Button("Check now") { model.check(page.id) } }
    if page.openChange != nil { Button("Mark as seen") { model.seen(page.id) } }
    Button(page.paused ? "Resume" : "Pause") { model.pause(page) }
    Button("Edit…") { model.editing = page }
    Button("Delete…", role: .destructive) { delete() }
  }
}
