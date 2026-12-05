import AppKit
import SwiftUI
import Foundation
import Testing
import Vision
import TripwireCore
@testable import Tripwire

@MainActor @Test func doubleClickSidebarRowOpensItsEditor() throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-sidebar-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  let page = try store.addPage(name: "Synthetic", url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let model = try PagesModel(store: store, kick: {}, openURL: { _ in })
  let hosting = NSHostingView(rootView: SidebarView(model: model))
  let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 210, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = hosting
  window.orderFront(nil)
  defer { window.orderOut(nil); window.contentView = nil }
  hosting.layoutSubtreeIfNeeded()
  RunLoop.current.run(until: Date().addingTimeInterval(0.1))
  let location = NSPoint(x: 70, y: 400 - 65)
  for count in 1...2 {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count, pressure: 1))
      window.sendEvent(event)
    }
  }
  #expect(model.selection == page.id)
  #expect(model.editing?.id == page.id)
}

@Test func dropIndicesHandleEdgesAndStaleTargets() {
  let order: [Int64] = [1, 2, 3, 4]
  #expect(SidebarDrop.targetIndex(dragged: 3, over: 1, below: false, order: order) == 0)
  #expect(SidebarDrop.targetIndex(dragged: 3, over: 1, below: true, order: order) == 1)
  #expect(SidebarDrop.targetIndex(dragged: 1, over: 4, below: false, order: order) == 2)
  #expect(SidebarDrop.targetIndex(dragged: 1, over: 4, below: true, order: order) == 3)
  #expect(SidebarDrop.targetIndex(dragged: 2, over: 2, below: true, order: order) == 1)
  #expect(SidebarDrop.targetIndex(dragged: 2, over: 9, below: true, order: order) == -1)
  #expect(SidebarDrop.targetIndex(dragged: 9, over: 2, below: true, order: order) == -1)
}

@MainActor @Test func movingPagesPreservesStateAndPersistsOrder() throws {
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-moves-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let path = TripwirePaths(home: home).database
  let store = try Store.open(path, mode: .readWrite)
  let a = try store.addPage(name: "Synthetic A", url: #require(URL(string: "https://example.invalid/a")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let b = try store.addPage(name: "Synthetic B", url: #require(URL(string: "https://example.invalid/b")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  let c = try store.addPage(name: "Synthetic C", url: #require(URL(string: "https://example.invalid/c")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
  try store.setPaused(true, pageID: b.id, at: Date())
  var kicks = 0
  let model = try PagesModel(store: store, kick: { kicks += 1 })
  model.selection = a.id
  #expect(!model.canMove(a.id, by: -1))
  #expect(!model.canMove(c.id, by: 1))
  model.move(c.id, by: -1)
  #expect(model.pages.map(\.id) == [a.id, c.id, b.id])
  model.moveToTop(b.id)
  #expect(model.pages.map(\.id) == [b.id, a.id, c.id])
  model.moveToBottom(b.id)
  #expect(model.pages.map(\.id) == [a.id, c.id, b.id])
  #expect(SidebarView(model: model).rows.map(\.id) == [a.id, c.id, b.id])
  #expect(model.selection == a.id)
  #expect(try store.page(a.id)?.revision == a.revision)
  #expect(try store.page(a.id)?.nextCheckAt == a.nextCheckAt)
  #expect(kicks == 0)
  let reopened = try Store.open(path, mode: .readWrite)
  #expect(try reopened.pages().map(\.id) == [a.id, c.id, b.id])
}

@Test func dragPayloadDistinguishesSuccessiveDragsOfSamePage() {
  let first = SidebarDrag(id: 7)
  let second = SidebarDrag(id: 7)
  #expect(first != second)
  #expect(first.payload != second.payload)
  #expect(first.payload.hasPrefix("tripwire-page:7:"))
}

@Test func sidebarDragDoesNotExposePlainText() {
  let drag = SidebarDrag(id: 7)
  let provider = drag.provider()
  #expect(!provider.hasItemConformingToTypeIdentifier("public.plain-text"))
  #expect(provider.hasItemConformingToTypeIdentifier("local.utilities.tripwire.sidebar-page"))
  #expect(SidebarDrag.type.identifier == "local.utilities.tripwire.sidebar-page")
}

@Test func dragCompletionRejectsReplaysAndPreservesNewOwner() {
  let first = SidebarDrag(id: 7)
  let second = SidebarDrag(id: 7)
  var active: SidebarDrag? = second
  #expect(!SidebarDrag.complete(expected: first, data: Data(first.payload.utf8), active: &active))
  #expect(active == second)
  #expect(!SidebarDrag.complete(expected: second, data: Data(first.payload.utf8), active: &active))
  #expect(active == nil)
  active = second
  #expect(SidebarDrag.complete(expected: second, data: Data(second.payload.utf8), active: &active))
  #expect(active == nil)
  #expect(!SidebarDrag.complete(expected: second, data: Data(second.payload.utf8), active: &active))
}

@Test func localDragProviderLoadsItsToken() async {
  let drag = SidebarDrag(id: 7)
  let provider = drag.provider()
  let data: Data? = await withCheckedContinuation { continuation in
    provider.loadDataRepresentation(forTypeIdentifier: SidebarDrag.type.identifier) { value, _ in
      continuation.resume(returning: value)
    }
  }
  var active: SidebarDrag? = drag
  #expect(SidebarDrag.complete(expected: drag, data: data, active: &active))
  #expect(active == nil)
}

@MainActor @Test func hostedSidebarExposesRowsWithoutStatusHeadings() async throws {
  _ = NSApplication.shared
  let home = FileManager.default.temporaryDirectory.appending(path: "tripwire-accessible-sidebar-\(UUID())")
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: home) }
  let store = try Store.open(TripwirePaths(home: home).database, mode: .readWrite)
  for name in ["Synthetic alpha", "Synthetic beta"] {
    let page = try store.addPage(name: name, url: #require(URL(string: "https://example.invalid")), mode: .any, phrase: nil, intervalSeconds: nil, at: Date())
    if name == "Synthetic beta" { try store.setPaused(true, pageID: page.id, at: Date()) }
  }
  let model = try PagesModel(store: store, kick: {})
  let hosting = NSHostingView(rootView: SidebarView(model: model))
  let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 180, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = hosting
  window.orderFront(nil)
  defer { window.orderOut(nil); window.contentView = nil }
  hosting.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(100))
  window.displayIfNeeded(); hosting.display()
  let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
  hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
  let image = try #require(bitmap.cgImage)
  let values = try await Task.detached {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
  }.value
  #expect(values.contains { $0.localizedCaseInsensitiveContains("Synthetic alpha") })
  #expect(values.contains { $0.localizedCaseInsensitiveContains("Synthetic beta") })
  for heading in ["Changed", "Couldn't check", "Watching", "Paused"] { #expect(!values.contains(heading)) }
}
