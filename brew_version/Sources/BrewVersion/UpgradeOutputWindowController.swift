import AppKit
import SwiftUI
import BrewVersionCore

@MainActor final class UpgradeOutputWindowController: NSObject, NSWindowDelegate {
    let model: UpgradeOutputModel
    private(set) var ownedWindow: NSWindow?
    private let activate: () -> Void
    private let present: (NSWindow) -> Void
    init(controller: WatchController, store: UpgradeLogStore = UpgradeLogStore(home: FileManager.default.homeDirectoryForCurrentUser),
         activate: @escaping () -> Void = { NSApp.activate(ignoringOtherApps: true) },
         present: @escaping (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) }) {
        model = UpgradeOutputModel(controller: controller, store: store); self.activate = activate; self.present = present; super.init()
    }
    func show(_ selected: URL? = nil) {
        if let selected { model.select(selected) } else { model.selectLatest() }
        if ownedWindow == nil {
            let hosting = NSHostingController(rootView: UpgradeOutputView(model: model)); hosting.sizingOptions = []
            let created = NSWindow(contentViewController: hosting)
            created.title = "Brew Version upgrade output"
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            created.isReleasedWhenClosed = false; created.collectionBehavior.insert(.moveToActiveSpace)
            created.setContentSize(NSSize(width: 640, height: 420)); created.delegate = self; created.center(); ownedWindow = created
        }
        activate(); if let ownedWindow { present(ownedWindow); updateVisibility(ownedWindow) }
        model.requestActiveTail()
    }
    func windowWillClose(_ notification: Notification) { model.setVisible(false) }
    func windowWillMiniaturize(_ notification: Notification) { model.setVisible(false) }
    func windowDidMiniaturize(_ notification: Notification) { model.setVisible(false) }
    func windowDidDeminiaturize(_ notification: Notification) { if let window = notification.object as? NSWindow { updateVisibility(window) } }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        updateVisibility(window)
    }
    private func updateVisibility(_ window: NSWindow) {
        model.setVisible(window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible))
    }
}
