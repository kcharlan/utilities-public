// Port: BrewVersion/Sources/BrewVersion/SettingsWindowController.swift, SettingsWindowController, 579ebb7.
// Adaptation: MonitorController and charger content replace BV watches/notifications; no custom interval.
// Unlike BV's interval control, threshold drafts also settle on close and quit,
// so this owned window reserves pointer boundaries and finalizes native text first.
import AppKit
import SwiftUI
import PrimeMonitorCore

typealias SettingsEventTracker = @MainActor (NSWindow, @MainActor (NSEvent?) -> Bool) -> Void

@MainActor private final class SettingsWindow: NSWindow {
    var settle: (() -> Void)?
    var commits: SettingsEditCommits?
    var applicationActive: () -> Bool = { NSApp.isActive }
    var windowActive: (NSWindow) -> Bool = { $0.isKeyWindow }
    var track: SettingsEventTracker = { window, handle in
        window.trackEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown], timeout: 0.25, mode: .eventTracking) { event, stop in
            stop.pointee = ObjCBool(handle(event))
        }
    }
    private var closing = false
    override func sendEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown, let commits else { super.sendEvent(event); return }
        let point = event.locationInWindow
        let button = standardWindowButton(.closeButton)
        let closeHit = button.map { !$0.isHiddenOrHasHiddenAncestor && $0.isEnabled && SettingsEditCommits.hit($0, at: point) } ?? false
        let header = closeHit ? nil : commits.header(at: point, in: self)
        guard closeHit || header != nil else { super.sendEvent(event); return }
        guard isVisible, applicationActive(), windowActive(self) else { super.sendEvent(event); return }
        let scope = header?.scope ?? commits.keys
        commits.reserve(scope)
        defer { commits.release(scope) }
        var finished = false
        var capturedKey: NSEvent?
        var activate = false
        func trackedControl() -> NSView? {
            if let header { return header.view }
            return button
        }
        func live() -> Bool {
            guard isVisible, applicationActive(), windowActive(self), let control = trackedControl(),
                  control.window === self, !control.isHiddenOrHasHiddenAncestor, !SettingsEditCommits.visibleArea(control).isEmpty,
                  (control as? NSControl)?.isEnabled != false else { return false }
            return header.map { commits.containsHeader($0) } ?? true
        }
        while !finished && isVisible && applicationActive() {
            guard live() else { break }
            track(self) { tracked in
                guard let tracked else { if !live() { finished = true }; return finished }
                switch tracked.type {
                case .leftMouseUp:
                    let view = trackedControl()
                    activate = tracked.windowNumber == self.windowNumber && live() && (view.map { $0.window === self && !$0.isHiddenOrHasHiddenAncestor && ($0 as? NSControl)?.isEnabled != false && SettingsEditCommits.hit($0, at: tracked.locationInWindow) } ?? false)
                    finished = true
                case .keyDown:
                    finished = true; capturedKey = tracked
                default: break
                }
                return finished
            }
        }
        if activate && live() {
            if let header { header.activate() } else { performClose(nil) }
        }
        if let capturedKey {
            if capturedKey.keyCode == 53 { super.sendEvent(capturedKey) }
            else { NSApp.sendEvent(capturedKey) }
        }
    }
    override func performClose(_ sender: Any?) {
        guard !closing else { super.performClose(sender); return }
        closing = true; defer { closing = false }
        settle?(); super.performClose(sender)
    }
    override func close() {
        guard !closing else { super.close(); return }
        closing = true; defer { closing = false }
        settle?(); super.close()
    }
}

@MainActor final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let controller: MonitorController
    private let catalog: DeviceCatalogStore
    private let history: ChargeHistoryRecorder?
    private let notifications: NotificationControls?
    let login: LoginItem
    private let activate: () -> Void
    private let present: (NSWindow) -> Void
    private let applicationActive: () -> Bool
    private let windowActive: (NSWindow) -> Bool
    private let track: SettingsEventTracker?
    private var ownedWindow: NSWindow?
    private var appearance: NSAppearance?
    private let commits: SettingsEditCommits
    private let initialExpanded: Set<DeviceRuleRowID>
    private let initialSavedExpanded: Bool
    private let testShortcutRow: DeviceRuleRowID?
    private let testShortcutSavedGroup: Bool
    init(controller: MonitorController, catalog: DeviceCatalogStore = DeviceCatalogStore(), login: LoginItem = LoginItem(), history: ChargeHistoryRecorder? = nil, notifications: NotificationControls? = nil,
         activate: @escaping () -> Void = { NSApp.activate() },
         present: @escaping (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) },
         applicationActive: @escaping () -> Bool = { NSApp.isActive }, windowActive: @escaping (NSWindow) -> Bool = { $0.isKeyWindow }, track: SettingsEventTracker? = nil,
         commits: SettingsEditCommits = SettingsEditCommits(), initialExpanded: Set<DeviceRuleRowID> = [], initialSavedExpanded: Bool = false, testShortcutRow: DeviceRuleRowID? = nil, testShortcutSavedGroup: Bool = false) {
        self.controller = controller; self.catalog = catalog; self.login = login; self.history = history; self.notifications = notifications
        self.activate = activate; self.present = present; self.applicationActive = applicationActive; self.windowActive = windowActive; self.track = track; self.commits = commits
        self.initialExpanded = initialExpanded; self.initialSavedExpanded = initialSavedExpanded
        self.testShortcutRow = testShortcutRow; self.testShortcutSavedGroup = testShortcutSavedGroup
    }
    func show() {
        if ownedWindow == nil {
            let hosting = NSHostingController(rootView: SettingsView(monitor: controller, login: login, catalog: catalog, history: history, notifications: notifications, commits: commits, expanded: initialExpanded, savedExpanded: initialSavedExpanded, testShortcutRow: testShortcutRow, testShortcutSavedGroup: testShortcutSavedGroup))
            // A grouped Form is flexible vertically and reports only its footer
            // as intrinsic height. The actual AppKit window owns its viewport.
            hosting.sizingOptions = []
            let window = SettingsWindow(contentViewController: hosting)
            window.commits = commits
            window.applicationActive = applicationActive
            window.windowActive = windowActive
            if let track { window.track = track }
            window.settle = { [weak self] in self?.settlePendingEdits() }
            window.title = "\(PrimeMonitorRelease.displayName) Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            // The window is reused, so it keeps the Space it was first shown on.
            // Bring it to the current Space instead of switching the user there.
            window.collectionBehavior.insert(.moveToActiveSpace)
            window.titlebarAppearsTransparent = true
            window.toolbarStyle = .unifiedCompact
            window.setContentSize(NSSize(width: 460, height: 600))
            window.contentMinSize = NSSize(width: 460, height: 440)
            window.appearance = appearance
            window.delegate = self
            window.center()
            ownedWindow = window
        }
        activate()
        if let ownedWindow { present(ownedWindow) }
    }
    func setAppearance(_ appearance: NSAppearance?) {
        self.appearance = appearance
        ownedWindow?.appearance = appearance
    }
    func windowDidBecomeKey(_ notification: Notification) { login.refresh() }
    func settlePendingEdits() {
        let keys = commits.keys
        commits.beginBoundary(keys)
        defer { commits.endBoundary(keys) }
        commits.settleAll()
        _ = ownedWindow?.makeFirstResponder(nil)
    }
}
