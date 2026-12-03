import AppKit
import SwiftUI
import Foundation
import Testing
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
  let location = NSPoint(x: 70, y: 400 - 100)
  for count in 1...2 {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count, pressure: 1))
      window.sendEvent(event)
    }
  }
  #expect(model.selection == page.id)
  #expect(model.editing?.id == page.id)
}
