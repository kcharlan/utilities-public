import AppKit
import SwiftUI
import PrimeMonitorCore

@MainActor final class HistoryWindowController: NSObject, NSWindowDelegate {
    static let minimumContentSize = NSSize(width: 720, height: 480)
    private let monitor: MonitorController
    private let recorder: ChargeHistoryRecorder
    let model: HistoryBrowserModel
    private let activate: () -> Void
    private let present: (NSWindow) -> Void
    private let now: () -> Date
    private let scheduler: any PollScheduler
    private var window: NSWindow?
    private var appearance: NSAppearance?
    private var clockTick: (any Cancellable)?
    private var clockGeneration = UUID()
    init(monitor: MonitorController, recorder: ChargeHistoryRecorder, now: @escaping () -> Date = Date.init, scheduler: any PollScheduler = TimerPollScheduler(), activate: @escaping () -> Void = { NSApp.activate() }, present: @escaping (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) }) {
        self.monitor = monitor; self.recorder = recorder; self.model = HistoryBrowserModel(recorder: recorder); self.now = now; self.scheduler = scheduler; self.activate = activate; self.present = present
    }
    func show(_ selection: HistorySelection?) {
        if window == nil {
            model.range = monitor.appState.historyRange.map(HistoryRange.init) ?? .day
            let hosting = NSHostingController(rootView: HistoryView(monitor: monitor, recorder: recorder, model: model))
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.title = "History"; window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false; window.collectionBehavior.insert(.moveToActiveSpace)
            window.setContentSize(NSSize(width: 880, height: 620)); window.contentMinSize = Self.minimumContentSize
            window.appearance = appearance; window.delegate = self; window.center(); self.window = window
        }
        clockTick?.cancel(); clockGeneration = UUID()
        let generation = clockGeneration, current = now(), charger = monitor.appState.charger?.serial
        Task { guard generation == clockGeneration else { return }; await model.open(selection, charger: charger, now: current) }
        scheduleTick(generation)
        activate(); if let window { present(window) }
    }
    private func scheduleTick(_ generation: UUID) {
        clockTick = scheduler.schedule(after: 1) { [weak self] in
            guard let self, self.clockGeneration == generation else { return }
            self.model.tick(self.now()); self.scheduleTick(generation)
        }
    }
    func setAppearance(_ appearance: NSAppearance?) { self.appearance = appearance; window?.appearance = appearance }
    func windowWillClose(_ notification: Notification) { clockGeneration = UUID(); clockTick?.cancel(); clockTick = nil; model.close() }
}
