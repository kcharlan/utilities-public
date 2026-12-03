// Port: brew_version/Sources/BrewVersion/LoginItem.swift, LoginItem, fbd3e03.
// Adaptation: expose the native status through an injectable service; Tripwire never registers
// at launch or persists a separate login preference.
import Foundation
import Observation
import ServiceManagement
import TripwireCore

typealias LoginStatus = SMAppService.Status

@MainActor protocol LoginService {
    var status: LoginStatus { get }
    func register() throws
    func unregister() throws
    func openSettings()
}
@MainActor private struct NativeLoginService: LoginService {
    var status: LoginStatus { SMAppService.mainApp.status }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}
@MainActor @Observable final class LoginItem {
    private let service: any LoginService
    private(set) var status: LoginStatus
    private(set) var error: String?
    init(service: any LoginService = NativeLoginService()) { self.service = service; status = service.status }
    var enabled: Bool { status == .enabled || status == .requiresApproval }
    var requiresApproval: Bool { status == .requiresApproval }
    var description: String {
        switch status {
        case .enabled: "Enabled"
        case .requiresApproval: "Approval required in System Settings"
        case .notRegistered: "Off"
        case .notFound: "App service unavailable"
        @unknown default: "Unknown status"
        }
    }
    func refresh() { status = service.status }
    func openSettings() { service.openSettings() }
    func setEnabled(_ enabled: Bool) {
        do {
            if enabled { try service.register() } else { try service.unregister() }
            error = nil
        } catch { self.error = error.localizedDescription }
        refresh()
    }

}
