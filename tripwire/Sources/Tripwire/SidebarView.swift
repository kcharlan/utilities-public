import SwiftUI
import UniformTypeIdentifiers
import TripwireCore

struct SidebarDrop {
  static func targetIndex(dragged: Int64, over: Int64, below: Bool, order: [Int64]) -> Int {
    guard let source = order.firstIndex(of: dragged) else { return -1 }
    if dragged == over { return source }
    var remaining = order
    remaining.remove(at: source)
    guard let target = remaining.firstIndex(of: over) else { return -1 }
    return target + (below ? 1 : 0)
  }
}

private struct DropTarget: Equatable { let id: Int64; let below: Bool }
struct SidebarDrag: Equatable {
  static let type = UTType(exportedAs: "\(TripwireRelease.bundleIdentifier).sidebar-page", conformingTo: .data)
  let id: Int64
  let token = UUID()
  var payload: String { "tripwire-page:\(id):\(token.uuidString)" }
  func provider() -> NSItemProvider {
    let provider = NSItemProvider()
    let data = Data(payload.utf8)
    provider.registerDataRepresentation(forTypeIdentifier: Self.type.identifier, visibility: .ownProcess) { completion in
      completion(data, nil)
      return nil
    }
    return provider
  }
  static func complete(expected: Self, data: Data?, active: inout Self?) -> Bool {
    guard active == expected else { return false }
    active = nil
    return data == Data(expected.payload.utf8)
  }
}

private struct SidebarDropDelegate: DropDelegate {
  let model: PagesModel
  let pageID: Int64?
  let height: CGFloat
  @Binding var dragging: SidebarDrag?
  @Binding var target: DropTarget?
  func validateDrop(info: DropInfo) -> Bool {
    dragging != nil && info.hasItemsConforming(to: [SidebarDrag.type])
  }
  func dropUpdated(info: DropInfo) -> DropProposal? {
    guard validateDrop(info: info) else { target = nil; return DropProposal(operation: .cancel) }
    if let pageID { target = DropTarget(id: pageID, below: info.location.y >= height / 2) }
    else if let last = model.pages.last { target = DropTarget(id: last.id, below: true) }
    return DropProposal(operation: .move)
  }
  func dropExited(info: DropInfo) { target = nil }
  func performDrop(info: DropInfo) -> Bool {
    guard validateDrop(info: info), let expected = dragging, let provider = info.itemProviders(for: [SidebarDrag.type]).first else { target = nil; return false }
    let destination = pageID
    let below = pageID == nil || info.location.y >= height / 2
    provider.loadDataRepresentation(forTypeIdentifier: SidebarDrag.type.identifier) { data, _ in
      Task { @MainActor in
        guard dragging == expected else { return }
        target = nil
        guard SidebarDrag.complete(expected: expected, data: data, active: &dragging) else { return }
        let order = model.pages.map(\.id)
        guard order.contains(expected.id) else { return }
        if let destination {
          guard destination != expected.id else { return }
          let index = SidebarDrop.targetIndex(dragged: expected.id, over: destination, below: below, order: order)
          if index >= 0 { model.move(expected.id, to: index) }
        } else { model.moveToBottom(expected.id) }
      }
    }
    return true
  }
}

struct SidebarView: View {
  @Bindable var model: PagesModel
  @State private var deleting: PageDeletion?
  @State private var dragging: SidebarDrag?
  @State private var target: DropTarget?
  var rows: [PageRecord] { model.pages }
  func accessibilityLabel(for page: PageRecord) -> String {
    let base = ActivityCopy.accessibilityLabel(for: page, activity: model.activity, now: Date())
    if let current = model.activity.current, current.pageID != page.id, current.nextPageID == page.id { return "\(base), checked next" }
    return base
  }
  func background(for page: PageRecord) -> Color {
    if model.activity.isChecking(page.id) { return Theme.addedBackground }
    return model.selection == page.id ? Theme.card : .clear
  }
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        Button { model.selection = nil } label: { HStack { Text("All pages"); Spacer(); if model.openChangeCount > 0 { Text(String(model.openChangeCount)) } } }.buttonStyle(.plain).fontWeight(model.selection == nil ? .bold : .regular)
        ForEach(rows) { page in
          SidebarRow(model: model, page: page, background: background(for: page), accessibilityLabel: accessibilityLabel(for: page), deleting: $deleting, dragging: $dragging, target: $target)
        }
        Color.clear.frame(height: 20).contentShape(Rectangle())
          .onDrop(of: [SidebarDrag.type], delegate: SidebarDropDelegate(model: model, pageID: nil, height: 20, dragging: $dragging, target: $target))
      }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.side)
      .confirmationDialog("Delete this page and its history?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { target in
        Button("Delete page", role: .destructive) { target.confirm() }
      }
  }
}

private struct SidebarRow: View {
  let model: PagesModel
  let page: PageRecord
  let background: Color
  let accessibilityLabel: String
  @Binding var deleting: PageDeletion?
  @Binding var dragging: SidebarDrag?
  @Binding var target: DropTarget?
  @State private var hovered = false
  @State private var height: CGFloat = 40
  var showActions: Bool { hovered || model.selection == page.id }
  var body: some View {
    HStack(alignment: .top, spacing: 2) {
      Button { model.selection = page.id } label: {
        HStack(alignment: .top, spacing: 6) {
          if model.activity.isChecking(page.id) { ActivityRing(label: "Checking").accessibilityHidden(true) } else { StatusMark(page: page) }
          VStack(alignment: .leading) {
            Text(page.name).foregroundStyle(page.paused ? Theme.dim : Theme.ink).lineLimit(1)
            Text(page.url.host() ?? "").font(.caption).foregroundStyle(Theme.dim).lineLimit(1)
          }.frame(maxWidth: .infinity, alignment: .leading)
          if !showActions, let current = model.activity.current, current.nextPageID == page.id, current.pageID != page.id {
            Text("next").font(.caption2).foregroundStyle(Theme.dim).padding(.horizontal, 5).padding(.vertical, 1).overlay(Capsule().stroke(Theme.line)).accessibilityHidden(true)
          }
        }.contentShape(Rectangle())
      }.buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.selection = page.id; model.editing = page })
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAction(named: "Move Up") { model.move(page.id, by: -1) }
        .accessibilityAction(named: "Move Down") { model.move(page.id, by: 1) }
      if showActions {
        Menu { PageActions(model: model, page: page, delete: { deleting = PageDeletion(page: page, model: model) }) } label: { Image(systemName: "ellipsis") }
          .menuIndicator(.hidden).buttonStyle(.plain).accessibilityLabel("Actions for \(page.name)")
      }
    }.padding(6).background(background, in: RoundedRectangle(cornerRadius: 6))
      .overlay(alignment: target?.below == true ? .bottom : .top) {
        if target?.id == page.id {
          HStack(spacing: 0) { Circle().fill(Theme.wire).frame(width: 5, height: 5); Rectangle().fill(Theme.wire).frame(height: 2) }
            .allowsHitTesting(false)
        }
      }
      .onHover { hovered = $0 }
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
      .onDrag { let drag = SidebarDrag(id: page.id); dragging = drag; return drag.provider() }
      .onDrop(of: [SidebarDrag.type], delegate: SidebarDropDelegate(model: model, pageID: page.id, height: height, dragging: $dragging, target: $target))
      .contextMenu { PageActions(model: model, page: page, delete: { deleting = PageDeletion(page: page, model: model) }) }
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
    Divider()
    Button("Move Up") { model.move(page.id, by: -1) }.disabled(!model.canMove(page.id, by: -1))
    Button("Move Down") { model.move(page.id, by: 1) }.disabled(!model.canMove(page.id, by: 1))
    Button("Move to Top") { model.moveToTop(page.id) }.disabled(!model.canMove(page.id, by: -1))
    Button("Move to Bottom") { model.moveToBottom(page.id) }.disabled(!model.canMove(page.id, by: 1))
    Divider()
    Button("Delete…", role: .destructive) { delete() }
  }
}
