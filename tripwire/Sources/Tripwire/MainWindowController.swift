import AppKit
import SwiftUI
import TripwireCore

@MainActor final class MainWindowController: NSObject, NSWindowDelegate {
  static let defaultSize = NSSize(width: 1060, height: 700)
  static let minimumSize = NSSize(width: 820, height: 560)
  let model: PagesModel
  private(set) var window: NSWindow?
  private let present: (NSWindow) -> Void
  init(model: PagesModel, present: @escaping (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil); NSApp.activate() }) {
    self.model = model; self.present = present
  }
  func show() {
    if window == nil {
      let hosting = NSHostingController(rootView: MainView(model: model)); hosting.sizingOptions = []
      let new = NSWindow(contentViewController: hosting)
      new.title = "Tripwire"; new.styleMask = [.titled, .closable, .miniaturizable, .resizable]
      new.isReleasedWhenClosed = false; new.collectionBehavior.insert(.moveToActiveSpace)
      new.delegate = self
      new.setContentSize(Self.defaultSize); new.contentMinSize = Self.minimumSize; new.center(); window = new
    }
    window?.appearance = Theme.appearance(model.appearance)
    if let window { present(window) }
  }
  func showSettings() { show(); if model.hasSnapshot { model.showSettings = true } }
  func updateAppearance(_ appearance: Appearance) { window?.appearance = Theme.appearance(appearance) }
  func windowDidBecomeKey(_ notification: Notification) { model.login?.refresh() }
}
