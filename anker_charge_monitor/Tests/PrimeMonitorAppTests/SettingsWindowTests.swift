// Port: BV NativeActionsTests.settingsWindowOpensOnActiveSpace and
// settingsReuseRefreshAndLoginApprovalAction, 579ebb7. Credential form replaces BV rows.
import AppKit
import ServiceManagement
import SwiftUI
import Testing
import PrimeMonitorCore
@testable import PrimeMonitor

@MainActor final class LoginServiceStub: LoginService {
    var status: SMAppService.Status = .notRegistered
    var fail = false
    var settingsOpened = false
    func register() throws { if fail { throw CocoaError(.fileWriteUnknown) }; status = .requiresApproval }
    func unregister() throws { status = .notRegistered }
    func openSettings() { settingsOpened = true }
}
@MainActor private final class TrackedEventFixture { var event: NSEvent?; var active = true }
@MainActor private final class FeedbackTimerFixture { var actions: [@MainActor () -> Void] = [] }
@MainActor private final class CloseWriteObservation { var value: Int?; var visible = false }
@MainActor private final class ClippedHeaderFixture: NSView {
    var exposed = NSRect.zero
    override var visibleRect: NSRect { exposed }
}
@MainActor private final class RetiredHeaderFixture {
    var view: NSView?
    weak var retired: NSView?
}
@MainActor private final class DetachableHeaderFixture: NSView {
    weak var owner: NSWindow?
    override var window: NSWindow? { owner }
    override var visibleRect: NSRect { bounds }
}
@MainActor private final class QuitMenuTarget: NSObject {
    let delegate: AppDelegate
    var calls = 0
    init(_ delegate: AppDelegate) { self.delegate = delegate }
    @objc func quit(_ sender: Any?) { calls += 1; _ = delegate.applicationShouldTerminate(NSApp) }
}
final class SettingsWriteCounter {
    var attempts = 0
    var afterWrite: ((URL) -> Void)?
    func write(_ url: URL, _ data: Data) throws { attempts += 1; try PrivateFile.replace(url, with: data, temporaryPrefix: ".state-"); afterWrite?(url) }
}
@MainActor struct SettingsWindowTests {
    @Test func settingsWindowPassesCatalogToView() throws {
        let rig = try ControllerRig(configured: false)
        let catalog = DeviceCatalogStore()
        var window: NSWindow?
        let settings = SettingsWindowController(controller: rig.controller, catalog: catalog, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0 })
        settings.show()
        let hosting = try #require(window?.contentViewController as? NSHostingController<SettingsView>)
        #expect(hosting.rootView.catalog === catalog)
    }
    @Test func settingsWindowOpensOnActiveSpace() throws {
        let rig = try ControllerRig(configured: false)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        var windows: [NSWindow] = []
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { windows.append($0) })
        settings.show()
        #expect(windows.first?.collectionBehavior.contains(.moveToActiveSpace) == true)
        #expect(windows.first?.collectionBehavior.contains(.canJoinAllSpaces) == false)
        #expect((windows.first?.contentLayoutRect.height ?? 0) >= 581)
    }
    @Test func settingsReuseRefreshAndLoginApprovalAction() throws {
        let rig = try ControllerRig(configured: false)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let service = LoginServiceStub()
        let actualLogin = LoginItem(service: service)
        var windows: [NSWindow] = [], activations = 0
        let settings = SettingsWindowController(controller: rig.controller, login: actualLogin, activate: { activations += 1 }, present: { windows.append($0) })
        settings.setAppearance(NSAppearance(named: .darkAqua)); settings.show(); settings.show()
        #expect(windows[0].contentLayoutRect.height >= 400 && windows[0].contentLayoutRect.width == 460)
        #expect(windows[0].contentMinSize.height >= 400)
        windows[0].contentView?.layoutSubtreeIfNeeded()
        let scrolls = windows[0].contentView.map(nativeScrollViews) ?? []
        #expect(!scrolls.isEmpty && (scrolls.first?.frame.height ?? 0) > 300)
        #expect(windows[0].effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        settings.setAppearance(NSAppearance(named: .aqua))
        #expect(windows[0].effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
        #expect(windows[0] === windows[1] && !windows[0].isReleasedWhenClosed && activations == 2)
        actualLogin.setEnabled(true); #expect(actualLogin.requiresApproval)
        actualLogin.openSettings(); #expect(service.settingsOpened)
        service.status = .enabled; settings.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        #expect(actualLogin.description == "Enabled")
        service.fail = true; actualLogin.setEnabled(true); #expect(actualLogin.error != nil)
        actualLogin.setEnabled(false); #expect(!actualLogin.enabled && actualLogin.error == nil)
    }
}
@MainActor private func nativeScrollViews(_ view: NSView) -> [NSScrollView] {
    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(nativeScrollViews)
}
@MainActor func nativeAccessibilityLabels(_ view: NSView) -> [String] {
    [view.accessibilityLabel()].compactMap { $0 } + view.subviews.flatMap(nativeAccessibilityLabels)
}
@MainActor func focusedThreshold(in window: NSWindow, value: String) async throws -> NSTextField {
    let content = try #require(window.contentView)
    let scroll = try #require(nativeScrollViews(content).first)
    let document = try #require(scroll.documentView)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.maxY - scroll.contentView.bounds.height))
    scroll.reflectScrolledClipView(scroll.contentView); await pumpRunLoop()
    let field = try #require(editableTextFields(in: content).first { $0.stringValue == value })
    #expect(window.makeFirstResponder(field)); await pumpRunLoop()
    return field
}

extension SettingsWindowTests {
    @Test func disclosureBindingSettlesUnderReduceMotion() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig(configured: false), key = DeviceKey(vendorID: 1, productID: 2)
        var rules = rig.controller.chargeAlertSettings; rules.devices[key] = .custom(42)
        #expect(rig.controller.setChargeAlertSettings(rules) == .saved)
        let commits = SettingsEditCommits()
        let view = SettingsView(monitor: rig.controller, login: LoginItem(service: LoginServiceStub()), commits: commits, expanded: [.saved(key)], savedExpanded: true, reduceMotionOverride: true, testShortcutRow: .saved(key))
        let hosting = NSHostingController(rootView: view); hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.setContentSize(NSSize(width: 460, height: 600)); window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        await pumpRunLoop()
        let content = try #require(window.contentView), scroll = try #require(nativeScrollViews(content).first), document = try #require(scroll.documentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.maxY - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView); await pumpRunLoop()
        let field = try #require(editableTextFields(in: content).first { $0.stringValue == "0.42" })
        field.scrollToVisible(field.bounds); await pumpRunLoop()
        #expect(window.makeFirstResponder(field)); await pumpRunLoop()
        try await typeIntoFieldEditor(window, "0.55")
        let space = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        #expect(hosting.view.performKeyEquivalent(with: space)); await pumpRunLoop()
        #expect(rig.controller.chargeAlertSettings.devices[key] == .custom(55))
        #expect(!commits.keys.contains(.saved(key)))
        await rig.finish()
    }
    @Test(arguments: [false, true], [0, 1, 2, 3, 4, 5, 6]) func savedDisclosureSettlesFocusedEditor(group: Bool, scenario: Int) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter(), rig = try ControllerRig(configured: false, write: writes.write)
        let key = DeviceKey(vendorID: 1, productID: 2), other = DeviceKey(vendorID: 1, productID: 3)
        var rules = rig.controller.chargeAlertSettings; rules.devices[key] = .custom(42); rules.devices[other] = .off
        #expect(rig.controller.setChargeAlertSettings(rules) == .saved)
        let delivered = TrackedEventFixture()
        var window: NSWindow?, announcements: [String] = [], queued: [@MainActor () -> Void] = []
        let feedback = SettingsFeedback(announce: { announcements.append($0) }, schedule: { _ in {} })
        let actualCommits = SettingsEditCommits(feedback: feedback, enqueue: { queued.append($0) })
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, applicationActive: { true }, windowActive: { _ in true }, track: { window, handle in
            if scenario == 5 || scenario == 6 {
                _ = window.makeFirstResponder(nil)
                #expect(actualCommits.hasPendingConfirmation(.saved(key)))
                let actions = queued; queued.removeAll(); actions.forEach { $0() }
                #expect(announcements.isEmpty && !feedback.visible(.saved(key)))
            }
            _ = handle(delivered.event)
        }, commits: actualCommits, initialExpanded: [.saved(key)], initialSavedExpanded: true, testShortcutRow: group ? nil : .saved(key), testShortcutSavedGroup: group)
        settings.show()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        await pumpRunLoop()
        let content = try #require(owned.contentView)
        let scroll = try #require(nativeScrollViews(content).first)
        let document = try #require(scroll.documentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.maxY - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView); await pumpRunLoop()
        let field = try #require(editableTextFields(in: content).first { $0.stringValue == "0.42" })
        let oldDelegate = try #require(field.delegate)
        var writtenWhileMounted = false, diskAtWrite: ChargeAlertRule?
        writes.afterWrite = { url in
            writtenWhileMounted = actualCommits.keys.contains(.saved(key))
            diskAtWrite = StateStore(fileURL: url).load().state.chargeAlerts?.devices[key]
        }
        field.scrollToVisible(field.bounds); await pumpRunLoop()
        #expect(owned.makeFirstResponder(field)); await pumpRunLoop()
        try await typeIntoFieldEditor(owned, scenario == 1 ? "bad" : "0.55")
        // Hold the original delegate's active focus session across the boundary.
        // AppKit cannot consume its end callback while the delegate is detached.
        if scenario == 0 {
            #expect(field.currentEditor() != nil && actualCommits.currentDraft(.saved(key)) == "0.55")
            field.delegate = nil
        }
        let path = rig.directory.appending(path: "state.json")
        if scenario == 2 {
            try FileManager.default.removeItem(at: path)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        }
        if scenario == 3 || scenario == 4 {
            _ = owned.makeFirstResponder(nil)
            #expect(actualCommits.hasPendingConfirmation(.saved(key)))
        }
        let scope: Set<SettingsEditCommits.Key> = group ? [.saved(key), .saved(other)] : [.saved(key)]
        // Added sections below these rules can make scrolling the field into
        // view leave its disclosure header just outside the viewport. Find a
        // position where both the field and the actual target remain visible.
        var candidate: NSPoint?
        let maximumScroll = max(0, document.bounds.height - scroll.contentView.bounds.height)
        for step in 0...40 {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: maximumScroll * CGFloat(step) / 40))
            scroll.reflectScrolledClipView(scroll.contentView); await pumpRunLoop()
            guard !SettingsEditCommits.visibleArea(field).isEmpty else { continue }
            candidate = stride(from: 0.0, through: owned.contentView!.bounds.height, by: 4).flatMap { y in
                stride(from: 0.0, through: owned.contentView!.bounds.width, by: 4).map { NSPoint(x: $0, y: y) }
            }.first { actualCommits.header(at: $0, in: owned)?.scope == scope }
            if candidate != nil { break }
        }
        let point = try #require(candidate)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        delivered.event = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: scenario == 4 || scenario == 6 ? .zero : point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        owned.sendEvent(down); await pumpRunLoop()
        if scenario == 4 || scenario == 6 {
            #expect(rig.controller.chargeAlertSettings.devices[key] == .custom(55))
            #expect(actualCommits.keys.contains(.saved(key)) && announcements == ["Updated"])
            await rig.finish(); return
        }
        if scenario == 1 || scenario == 2 {
            #expect(actualCommits.currentDraft(.saved(key)) == (scenario == 1 ? "bad" : "0.55"))
            if scenario == 2 { try FileManager.default.removeItem(at: path) }
            #expect(owned.makeFirstResponder(field)); await pumpRunLoop()
            try await typeIntoFieldEditor(owned, "0.60")
            _ = owned.makeFirstResponder(nil); queued.forEach { $0() }; queued.removeAll(); await pumpRunLoop()
            #expect(rig.controller.chargeAlertSettings.devices[key] == .custom(60))
            #expect(writes.attempts == (scenario == 2 ? 3 : 2) && announcements == ["Updated"])
            await rig.finish(); return
        }
        #expect(rig.controller.chargeAlertSettings.devices[key] == .custom(55))
        #expect(writes.attempts == 2 && !actualCommits.keys.contains(.saved(key)))
        #expect(writtenWhileMounted && diskAtWrite == .custom(55))
        if scenario == 0 { #expect(field.delegate == nil) }
        oldDelegate.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        let actions = queued; queued.removeAll(); actions.forEach { $0() }; await pumpRunLoop()
        #expect(writes.attempts == 2 && announcements.isEmpty && !feedback.visible(.saved(key)))
        #expect(!nativeAccessibilityLabels(content).contains("Updated"))
        let hosting = try #require(owned.contentViewController as? NSHostingController<SettingsView>)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.maxY - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView); await pumpRunLoop()
        let space = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        #expect(hosting.view.performKeyEquivalent(with: space))
        for _ in 0..<10 where actualCommits.currentDraft(.saved(key)) == nil { await pumpRunLoop() }
        #expect(actualCommits.currentDraft(.saved(key)) == "0.55")
        await rig.finish()
    }
    @Test(arguments: [false, true]) func retiredHeaderNeverFallsBackToCloseButton(_ timeout: Bool) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig(configured: false)
        let commits = SettingsEditCommits(), tracked = TrackedEventFixture(), header = RetiredHeaderFixture()
        var window: NSWindow?, activations = 0
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, applicationActive: { true }, windowActive: { _ in true }, track: { _, handle in
            header.view = nil
            #expect(header.retired == nil)
            let stopped = handle(timeout ? nil : tracked.event)
            #expect(stopped)
            if !stopped { _ = handle(tracked.event) }
        }, commits: commits)
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        func registerHeader() -> (UUID, NSPoint) {
            let view = DetachableHeaderFixture(frame: NSRect(x: 10, y: 10, width: 100, height: 40))
            view.owner = owned; header.view = view; header.retired = view
            let point = view.convert(NSPoint(x: 50, y: 20), to: nil)
            return (commits.registerHeader(view, scope: [.defaultThreshold]) { activations += 1 }, point)
        }
        let (registration, point) = registerHeader()
        defer { commits.unregisterHeader(registration) }
        let registered = try #require(commits.header(at: point, in: owned))
        let button = try #require(owned.standardWindowButton(.closeButton))
        let closePoint = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        tracked.event = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: closePoint, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        owned.sendEvent(down)
        #expect(commits.containsHeader(registered) && header.retired == nil)
        #expect(activations == 0 && owned.isVisible)
        await rig.finish()
    }
    @Test(arguments: [0, 1, 2]) func clippedHeaderCannotCaptureOrActivate(_ phase: Int) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig(configured: false)
        let commits = SettingsEditCommits(), tracked = TrackedEventFixture()
        var window: NSWindow?, activations = 0, tracking = 0
        let header = ClippedHeaderFixture(frame: NSRect(x: 10, y: 10, width: 100, height: 40))
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, applicationActive: { true }, windowActive: { _ in true }, track: { _, handle in
            tracking += 1
            header.exposed = phase == 2 ? .zero : NSRect(x: 0, y: 0, width: 40, height: 40)
            let stopped = handle(phase == 2 ? nil : tracked.event)
            #expect(stopped)
            if !stopped { _ = handle(tracked.event) }
        }, commits: commits)
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        let content = try #require(owned.contentView)
        content.addSubview(header)
        header.exposed = phase == 0 ? NSRect(x: 0, y: 0, width: 40, height: 40) : header.bounds
        let registration = commits.registerHeader(header, scope: [.defaultThreshold]) { activations += 1 }
        defer { commits.unregisterHeader(registration); header.removeFromSuperview() }
        let point = header.convert(NSPoint(x: 75, y: 20), to: nil)
        #expect(header.bounds.contains(header.convert(point, from: nil)))
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        tracked.event = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        owned.sendEvent(down)
        #expect(tracking == (phase == 0 ? 0 : 1))
        #expect(activations == 0)
        await rig.finish()
    }
    @Test(arguments: [0, 1, 2]) func untouchedNativeThresholdDoesNotOverwriteSharedUpdate(_ boundary: Int) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter()
        let rig = try ControllerRig(configured: false, write: writes.write)
        var window: NSWindow?
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) })
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        let field = try await focusedThreshold(in: owned, value: "0.20")
        var changed = rig.controller.chargeAlertSettings; changed.thresholdCentiwatts = 42
        #expect(rig.controller.setChargeAlertSettings(changed) == .saved)
        let before = writes.attempts
        await pumpRunLoop()
        #expect(field.currentEditor()?.string == "0.20")
        if boundary == 0 {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            owned.sendEvent(key)
        } else if boundary == 1 { owned.close() }
        else { owned.performClose(nil) }
        #expect(writes.attempts == before)
        #expect(rig.controller.chargeAlertSettings.thresholdCentiwatts == 42)
        #expect(StateStore(fileURL: rig.directory.appending(path: "state.json")).load().state.chargeAlerts?.thresholdCentiwatts == 42)
        await rig.finish()
    }
    @Test(arguments: [false, true]) func undeliveredNativeEditSurvivesSharedUpdate(_ close: Bool) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter()
        let rig = try ControllerRig(configured: false, write: writes.write)
        var window: NSWindow?
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) })
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        let field = try await focusedThreshold(in: owned, value: "0.20")
        var changed = rig.controller.chargeAlertSettings; changed.thresholdCentiwatts = 42
        #expect(rig.controller.setChargeAlertSettings(changed) == .saved)
        await pumpRunLoop()
        let before = writes.attempts
        let native = try #require(field.currentEditor())
        native.string = "0.55"
        if close { owned.close() } else {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            owned.sendEvent(key)
        }
        #expect(writes.attempts == before + 1 && rig.controller.chargeAlertSettings.thresholdCentiwatts == 55)
        await rig.finish()
    }
    @Test func undeliveredReturnToOriginalTextRemainsAnEdit() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter()
        let rig = try ControllerRig(configured: false, write: writes.write)
        var window: NSWindow?
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) })
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        let field = try await focusedThreshold(in: owned, value: "0.20")
        try await typeIntoFieldEditor(owned, "0.55")
        var changed = rig.controller.chargeAlertSettings; changed.thresholdCentiwatts = 42
        #expect(rig.controller.setChargeAlertSettings(changed) == .saved); await pumpRunLoop()
        let native = try #require(field.currentEditor())
        native.string = "0.20"
        owned.close()
        #expect(rig.controller.chargeAlertSettings.thresholdCentiwatts == 20)
        await rig.finish()
    }
    @Test func hostedThresholdFeedbackReportsOnlySuccessfulChangesAndExpires() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter(), timer = FeedbackTimerFixture()
        let rig = try ControllerRig(configured: false, write: writes.write)
        var announcements: [String] = [], window: NSWindow?
        let feedback = SettingsFeedback(announce: { announcements.append($0) }, schedule: { action in timer.actions.append(action); return {} })
        let commits = SettingsEditCommits(feedback: feedback)
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, commits: commits)
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        let field = try await focusedThreshold(in: owned, value: "0.20")
        let returnKey = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        try await typeIntoFieldEditor(owned, "0.2"); owned.sendEvent(returnKey); await pumpRunLoop()
        #expect(writes.attempts == 0 && announcements.isEmpty)
        #expect(owned.makeFirstResponder(field)); await pumpRunLoop()
        try await typeIntoFieldEditor(owned, "0"); owned.sendEvent(returnKey); await pumpRunLoop()
        #expect(writes.attempts == 0 && announcements.isEmpty)
        let path = rig.directory.appending(path: "state.json")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        #expect(owned.makeFirstResponder(field)); await pumpRunLoop()
        try await typeIntoFieldEditor(owned, "0.42"); owned.sendEvent(returnKey); await pumpRunLoop()
        #expect(writes.attempts == 1 && announcements.isEmpty && !feedback.visible(.defaultThreshold))
        #expect(rig.controller.alertSettingsProblem != nil)
        #expect(field.currentEditor() == nil)
        try FileManager.default.removeItem(at: path)
        #expect(field.window === owned)
        #expect(owned.makeFirstResponder(field)); await pumpRunLoop()
        #expect(field.currentEditor() != nil)
        #expect(field.currentEditor()?.string == "0.42")
        owned.sendEvent(returnKey); await pumpRunLoop()
        #expect(writes.attempts == 2)
        #expect(announcements == ["Updated"])
        #expect(feedback.visible(.defaultThreshold))
        let hosting = try #require(owned.contentViewController as? NSHostingController<SettingsView>)
        hosting.rootView = SettingsView(monitor: rig.controller, login: LoginItem(service: LoginServiceStub()), commits: commits)
        await pumpRunLoop()
        #expect(announcements == ["Updated"] && feedback.visible(.defaultThreshold))
        let expire = try #require(timer.actions.first)
        expire()
        hosting.rootView = SettingsView(monitor: rig.controller, login: LoginItem(service: LoginServiceStub()), commits: commits)
        await pumpRunLoop()
        #expect(announcements == ["Updated"] && !feedback.visible(.defaultThreshold))
        await rig.finish()
    }
    @Test(arguments: [false, true]) func closeSilencesFocusedOrQueuedConfirmation(queued: Bool) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter()
        let rig = try ControllerRig(configured: false, write: writes.write)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        var announcements: [String] = [], pendingPublishers: [@MainActor () -> Void] = []
        let feedback = SettingsFeedback(announce: { announcements.append($0) }, schedule: { _ in {} })
        let commits = SettingsEditCommits(feedback: feedback, enqueue: { pendingPublishers.append($0) })
        var window: NSWindow?
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, commits: commits)
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        let field = try await focusedThreshold(in: owned, value: "0.20")
        try await typeIntoFieldEditor(owned, "0.42")
        let oldDelegate = try #require(field.delegate)
        if queued {
            _ = owned.makeFirstResponder(nil)
            #expect(commits.hasPendingConfirmation(.defaultThreshold))
        } else {
            #expect(field.currentEditor() != nil && commits.currentDraft(.defaultThreshold) == "0.42")
            field.delegate = nil
        }
        owned.close()
        if !queued {
            #expect(field.delegate == nil)
            oldDelegate.controlTextDidEndEditing?(Notification(name: NSControl.textDidEndEditingNotification, object: field))
        }
        let actions = pendingPublishers; pendingPublishers.removeAll(); actions.forEach { $0() }
        await pumpRunLoop()
        #expect(writes.attempts == 1 && rig.controller.chargeAlertSettings.thresholdCentiwatts == 42)
        #expect(StateStore(fileURL: rig.directory.appending(path: "state.json")).load().state.chargeAlerts?.thresholdCentiwatts == 42)
        #expect(announcements.isEmpty && !feedback.visible(.defaultThreshold))
        #expect(!nativeAccessibilityLabels(try #require(owned.contentView)).contains("Updated"))
        field.delegate = oldDelegate
        settings.show(); await pumpRunLoop()
        #expect(owned.makeFirstResponder(field)); await pumpRunLoop()
        try await typeIntoFieldEditor(owned, "0.50")
        _ = owned.makeFirstResponder(nil)
        let later = pendingPublishers; pendingPublishers.removeAll(); later.forEach { $0() }; await pumpRunLoop()
        #expect(writes.attempts == 2 && announcements == ["Updated"] && feedback.visible(.defaultThreshold))
    }
    @Test(arguments: [false, true]) func titleBarClosePressSettlesThreshold(queued: Bool) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter()
        let rig = try ControllerRig(configured: false, write: writes.write)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        var window: NSWindow?, announcements: [String] = []
        let feedback = SettingsFeedback(announce: { announcements.append($0) }, schedule: { _ in {} })
        let commits = SettingsEditCommits(feedback: feedback)
        let delivered = TrackedEventFixture()
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, applicationActive: { true }, windowActive: { _ in true }, track: { _, handle in _ = handle(delivered.event) }, commits: commits)
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        let content = try #require(owned.contentView)
        let scroll = try #require(nativeScrollViews(content).first)
        let document = try #require(scroll.documentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.maxY - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView); await pumpRunLoop()
        let field = try #require(editableTextFields(in: content).first { $0.stringValue == "0.20" })
        #expect(owned.makeFirstResponder(field)); await pumpRunLoop()
        try await typeIntoFieldEditor(owned, "0.42")
        if queued {
            _ = owned.makeFirstResponder(nil)
            #expect(commits.hasPendingConfirmation(.defaultThreshold))
        }
        let button = try #require(owned.standardWindowButton(.closeButton))
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        delivered.event = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        owned.sendEvent(down); await pumpRunLoop()
        #expect(!owned.isVisible)
        #expect(rig.controller.chargeAlertSettings.thresholdCentiwatts == 42 && writes.attempts == 1)
        #expect(announcements.isEmpty && !feedback.visible(.defaultThreshold))
    }
    @Test func cancelledClosePressReleasesOrdinaryFocusConfirmation() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig(configured: false)
        var window: NSWindow?, announcements: [String] = []
        let feedback = SettingsFeedback(announce: { announcements.append($0) }, schedule: { _ in {} })
        let commits = SettingsEditCommits(feedback: feedback), delivered = TrackedEventFixture()
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, applicationActive: { true }, windowActive: { _ in true }, track: { window, handle in
            _ = window.makeFirstResponder(nil)
            #expect(commits.hasPendingConfirmation(.defaultThreshold))
            #expect(announcements.isEmpty)
            _ = handle(delivered.event)
        }, commits: commits)
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        _ = try await focusedThreshold(in: owned, value: "0.20")
        try await typeIntoFieldEditor(owned, "0.42")
        let button = try #require(owned.standardWindowButton(.closeButton))
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        delivered.event = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        owned.sendEvent(down); await pumpRunLoop()
        #expect(owned.isVisible && rig.controller.chargeAlertSettings.thresholdCentiwatts == 42)
        #expect(announcements == ["Updated"] && feedback.visible(.defaultThreshold))
        await rig.finish()
    }
    @Test(arguments: [false, true]) func closePressCancelsForOtherWindowOrLostKey(_ loseKey: Bool) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig(configured: false)
        let tracked = TrackedEventFixture()
        var window: NSWindow?
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, applicationActive: { true }, windowActive: { _ in tracked.active }, track: { _, handle in
            if loseKey { tracked.active = false; #expect(handle(nil)) }
            else { #expect(handle(tracked.event)) }
        })
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        _ = try await focusedThreshold(in: owned, value: "0.20")
        try await typeIntoFieldEditor(owned, "0.42")
        let button = try #require(owned.standardWindowButton(.closeButton))
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        tracked.event = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber + 1, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        owned.sendEvent(down)
        #expect(owned.isVisible && rig.controller.chargeAlertSettings.thresholdCentiwatts == 20)
        await rig.finish()
    }
    @Test(arguments: [false, true]) func closeShortcutDuringTrackedPressUsesApplicationMenu(queued: Bool) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter()
        let rig = try ControllerRig(configured: false, write: writes.write)
        _ = NSApplication.shared
        let oldMenu = NSApp.mainMenu; defer { NSApp.mainMenu = oldMenu }
        NSApp.mainMenu = ApplicationMenu.make()
        var window: NSWindow?
        var announcements: [String] = [], pendingPublishers: [@MainActor () -> Void] = []
        let feedback = SettingsFeedback(announce: { announcements.append($0) }, schedule: { _ in {} })
        let commits = SettingsEditCommits(feedback: feedback, enqueue: { pendingPublishers.append($0) })
        let delivered = TrackedEventFixture()
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, applicationActive: { true }, windowActive: { _ in true }, track: { window, handle in
            if queued {
                _ = window.makeFirstResponder(nil)
                #expect(commits.hasPendingConfirmation(.defaultThreshold))
                let actions = pendingPublishers; pendingPublishers.removeAll(); actions.forEach { $0() }
                #expect(commits.hasPendingConfirmation(.defaultThreshold) && announcements.isEmpty && !feedback.visible(.defaultThreshold))
            }
            _ = handle(delivered.event)
        }, commits: commits)
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        let closeItem = try #require(NSApp.mainMenu?.items.first { $0.submenu?.items.contains(where: { $0.keyEquivalent == "w" }) == true }?.submenu?.items.first { $0.keyEquivalent == "w" })
        closeItem.target = owned
        _ = try await focusedThreshold(in: owned, value: "0.20")
        try await typeIntoFieldEditor(owned, "0.42")
        let button = try #require(owned.standardWindowButton(.closeButton))
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        delivered.event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: owned.windowNumber, context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
        owned.sendEvent(down)
        #expect(!owned.isVisible && rig.controller.chargeAlertSettings.thresholdCentiwatts == 42 && writes.attempts == 1)
        #expect(StateStore(fileURL: rig.directory.appending(path: "state.json")).load().state.chargeAlerts?.thresholdCentiwatts == 42)
        #expect(announcements.isEmpty && !feedback.visible(.defaultThreshold))
        let up = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        owned.sendEvent(up)
        await pumpRunLoop()
        #expect(rig.controller.chargeAlertSettings.thresholdCentiwatts == 42 && writes.attempts == 1)
        #expect(announcements.isEmpty && !feedback.visible(.defaultThreshold))
        await rig.finish()
    }
    @Test(arguments: [false, true]) func quitShortcutDuringTrackedPressSettlesThroughDelegate(queued: Bool) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter()
        let rig = try ControllerRig(configured: false, write: writes.write)
        _ = NSApplication.shared
        let oldMenu = NSApp.mainMenu; defer { NSApp.mainMenu = oldMenu }
        NSApp.mainMenu = ApplicationMenu.make()
        var announcements: [String] = [], replies = 0, window: NSWindow?, pendingPublishers: [@MainActor () -> Void] = []
        let feedback = SettingsFeedback(announce: { announcements.append($0) }, schedule: { _ in {} })
        let commits = SettingsEditCommits(feedback: feedback, enqueue: { pendingPublishers.append($0) }), delivered = TrackedEventFixture()
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, applicationActive: { true }, windowActive: { _ in true }, track: { window, handle in
            if queued {
                _ = window.makeFirstResponder(nil)
                #expect(commits.hasPendingConfirmation(.defaultThreshold))
                let actions = pendingPublishers; pendingPublishers.removeAll(); actions.forEach { $0() }
                #expect(commits.hasPendingConfirmation(.defaultThreshold) && announcements.isEmpty && !feedback.visible(.defaultThreshold))
            }
            _ = handle(delivered.event)
        }, commits: commits)
        let delegate = AppDelegate(controller: rig.controller, acquireLease: { AppInstanceLease {} }, statusFactory: {
            StatusItemController(controller: rig.controller, settings: settings, monitorGlobalMouse: { _ in nil }, activate: {})
        }, reply: { _ in replies += 1 })
        let target = QuitMenuTarget(delegate)
        let quitItem = try #require(NSApp.mainMenu?.items.first?.submenu?.items.first { $0.keyEquivalent == "q" })
        quitItem.target = target; quitItem.action = #selector(QuitMenuTarget.quit(_:))
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        await delegate.startupTask?.value; await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        _ = try await focusedThreshold(in: owned, value: "0.20")
        let before = writes.attempts
        try await typeIntoFieldEditor(owned, "0.42")
        let button = try #require(owned.standardWindowButton(.closeButton))
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        delivered.event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0, windowNumber: owned.windowNumber, context: nil, characters: "q", charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12))
        owned.sendEvent(down)
        #expect(target.calls == 1 && writes.attempts == before + 1 && rig.controller.chargeAlertSettings.thresholdCentiwatts == 42)
        #expect(StateStore(fileURL: rig.directory.appending(path: "state.json")).load().state.chargeAlerts?.thresholdCentiwatts == 42)
        #expect(announcements.isEmpty && !feedback.visible(.defaultThreshold))
        let up = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0))
        owned.sendEvent(up)
        #expect(owned.isVisible && writes.attempts == before + 1)
        await delegate.terminationTask?.value; await pumpRunLoop()
        #expect(replies == 1 && announcements.isEmpty && !feedback.visible(.defaultThreshold))
        await rig.finish()
    }
    @Test func failedThresholdSettleStillClosesWindow() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig(configured: false)
        let path = rig.directory.appending(path: "state.json")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        var window: NSWindow?
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) })
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        _ = try await focusedThreshold(in: owned, value: "0.20")
        try await typeIntoFieldEditor(owned, "0.42")
        owned.close()
        #expect(!owned.isVisible && rig.controller.alertSettingsProblem != nil)
        #expect(rig.controller.chargeAlertSettings.thresholdCentiwatts == 42)
        await rig.finish()
    }
    @Test func escapeInCredentialFieldKeepsThresholdUntouched() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let rig = try ControllerRig(configured: false)
        var window: NSWindow?
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) })
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        let content = try #require(owned.contentView)
        let field = try #require(editableTextFields(in: content).first { $0.stringValue == "Anker" })
        #expect(owned.makeFirstResponder(field)); await pumpRunLoop()
        try await typeIntoFieldEditor(owned, "Synthetic Credential")
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        owned.sendEvent(event); await pumpRunLoop()
        #expect(rig.controller.chargeAlertSettings.thresholdCentiwatts == 20)
        #expect(owned.isVisible)
        await rig.finish()
    }
    @Test func escapeCancelsHostedThreshold() async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter()
        let rig = try ControllerRig(configured: false, write: writes.write)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        let commits = SettingsEditCommits()
        var window: NSWindow?
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) }, commits: commits)
        settings.show(); await pumpRunLoop()
        let owned = try #require(window); defer { owned.orderOut(nil) }
        let content = try #require(owned.contentView)
        let scroll = try #require(nativeScrollViews(content).first)
        let document = try #require(scroll.documentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.maxY - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView); await pumpRunLoop()
        let field = try #require(editableTextFields(in: content).first { $0.stringValue == "0.20" })
        #expect(owned.makeFirstResponder(field)); await pumpRunLoop()
        try await typeIntoFieldEditor(owned, "0.42")
        #expect(commits.currentDraft(.defaultThreshold) == "0.42")
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: owned.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        owned.sendEvent(event); await pumpRunLoop()
        #expect(field.stringValue == "0.20")
        #expect(field.currentEditor() == nil)
        #expect(rig.controller.chargeAlertSettings.thresholdCentiwatts == 20 && writes.attempts == 0)
        #expect(owned.makeFirstResponder(field)); await pumpRunLoop()
        let native = try #require(field.currentEditor())
        native.string = "0.50"
        owned.close()
        #expect(rig.controller.chargeAlertSettings.thresholdCentiwatts == 50 && writes.attempts == 1)
    }
    @Test(arguments: [false, true]) func closingSettingsSettlesFocusedThreshold(performClose: Bool) async throws {
        await HostedFieldLock.shared.acquire(); defer { HostedFieldLock.shared.release() }
        let writes = SettingsWriteCounter(), observation = CloseWriteObservation()
        let rig = try ControllerRig(configured: false, write: writes.write)
        defer { try? FileManager.default.removeItem(at: rig.directory) }
        var window: NSWindow?
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), activate: {}, present: { window = $0; $0.makeKeyAndOrderFront(nil) })
        settings.show(); await pumpRunLoop()
        let owned = try #require(window)
        defer { owned.orderOut(nil) }
        writes.afterWrite = { url in
            MainActor.assumeIsolated {
                observation.visible = owned.isVisible
                observation.value = StateStore(fileURL: url).load().state.chargeAlerts?.thresholdCentiwatts
            }
        }
        let content = try #require(owned.contentView)
        let scroll = try #require(nativeScrollViews(content).first)
        let document = try #require(scroll.documentView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.maxY - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView); await pumpRunLoop()
        let field = try #require(editableTextFields(in: content).first { $0.stringValue == "0.20" })
        #expect(owned.makeFirstResponder(field)); await pumpRunLoop()
        try await typeIntoFieldEditor(owned, "0.42")
        let nativeEditor = try #require(owned.firstResponder as? NSTextView)
        nativeEditor.string = "0.43" // deliberately bypass the binding notification
        if performClose { owned.performClose(nil) } else { owned.close() }
        #expect(rig.controller.chargeAlertSettings.thresholdCentiwatts == 43)
        #expect(writes.attempts == 1 && observation.visible && observation.value == 43)
    }
    @Test func reusedWindowReadsLiveNotificationErrorAndRetries() async throws {
        let rig = try ControllerRig(configured: false)
        let service = SyntheticNotificationService(), notifier = ChargeAlertNotifier(service: service)
        let delegate = AppDelegate(controller: rig.controller, notifier: notifier, acquireLease: { AppInstanceLease {} },
                                   statusFactory: { NotificationSettingsStatus() }, reply: { _ in })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        await delegate.startupTask?.value
        var alertSettings = rig.controller.chargeAlertSettings
        alertSettings.notify = false
        #expect(rig.controller.setChargeAlertSettings(alertSettings) == .saved)
        let controls = try #require(delegate.notificationControls)
        var windows: [NSWindow] = []
        let settings = SettingsWindowController(controller: rig.controller, login: LoginItem(service: LoginServiceStub()), notifications: controls,
                                                 activate: {}, present: { windows.append($0) })
        settings.show()
        let hosting = try #require(windows.first?.contentViewController as? NSHostingController<SettingsView>)
        #expect(hosting.rootView.notifications?.error() == nil)
        service.failPost = true; hosting.rootView.notifications?.sendTest(); await settle()
        #expect(!rig.controller.chargeAlertSettings.notify && hosting.rootView.notifications?.error() != nil && service.posts.count == 1)
        settings.show(); #expect(windows[0] === windows[1])
        #expect(!rig.controller.chargeAlertSettings.notify && hosting.rootView.notifications?.error() != nil)
        service.failPost = false; hosting.rootView.notifications?.retry(); await settle()
        #expect(!rig.controller.chargeAlertSettings.notify && hosting.rootView.notifications?.error() == nil && service.posts.count == 2)
        #expect(service.posts.allSatisfy { $0.identifier != ChargeAlertNotifier.identifier })
        #expect(service.posts.first?.identifier == service.posts.last?.identifier)
        #expect(service.posts.last?.content.title == "Anker Charge Monitor test notification")
        #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater)
        await delegate.terminationTask?.value
    }
}

@MainActor private final class NotificationSettingsStatus: PopoverPresenting {
    func showPopover() {}
}
