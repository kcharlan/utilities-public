import SwiftUI
import TripwireCore

struct SidebarView: View {
  @Bindable var model: PagesModel
  @State private var deleting: PageDeletion?
  private let labels = ["Changed", "Couldn't check", "Watching", "Paused"]
  func accessibilityLabel(for page: PageRecord) -> String {
    let base = ActivityCopy.accessibilityLabel(for: page, activity: model.activity, now: Date())
    if let current = model.activity.current, current.pageID != page.id, current.nextPageID == page.id {
      return "\(base), checked next"
    }
    return base
  }
  func background(for page: PageRecord) -> Color {
    if model.activity.isChecking(page.id) { return Theme.addedBackground }
    return model.selection == page.id ? Theme.card : .clear
  }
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
                  if model.activity.isChecking(page.id) { ActivityRing(label: "Checking").accessibilityHidden(true) } else { StatusMark(page: page) }
                  VStack(alignment: .leading) { Text(page.name); Text(page.url.host() ?? "").font(.caption).foregroundStyle(Theme.dim) }
                  Spacer(minLength: 0)
                  if let current = model.activity.current, current.nextPageID == page.id, current.pageID != page.id {
                    Text("next").font(.caption2).foregroundStyle(Theme.dim).padding(.horizontal, 5).padding(.vertical, 1).overlay(Capsule().stroke(Theme.line)).accessibilityHidden(true)
                  }
                }.padding(6).background(background(for: page), in: RoundedRectangle(cornerRadius: 6))
              }.buttonStyle(.plain)
                .simultaneousGesture(TapGesture(count: 2).onEnded { model.selection = page.id; model.editing = page })
                .accessibilityLabel(accessibilityLabel(for: page))
                .contextMenu { PageActions(model: model, page: page, delete: { deleting = PageDeletion(page: page, model: model) }) }
            }
          }
        }
      }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.side)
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
    if !page.paused { Button("Check now") { model.check(page.id) }.disabled(model.activity.isChecking(page.id)) }
    if page.openChange != nil { Button("Mark as seen") { model.seen(page.id) } }
    Button(page.paused ? "Resume" : "Pause") { model.pause(page) }
    Button("Edit…") { model.editing = page }
    Button("Delete…", role: .destructive) { delete() }
  }
}
