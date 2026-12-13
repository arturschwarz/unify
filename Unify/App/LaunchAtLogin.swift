import Observation
import ServiceManagement

/// Unify opening by itself when the user logs in. The system keeps this, not Unify: it is listed in
/// System Settings › General › Login Items, where it can be turned off as well, so it is read from
/// there each time it is shown.
@MainActor
@Observable
final class LaunchAtLogin {
    static let shared = LaunchAtLogin()

    private(set) var status: SMAppService.Status
    /// Why the last change was refused, until the next one.
    private(set) var failure: String?

    private init() { status = SMAppService.mainApp.status }

    /// On, or asked for and waiting for the user's approval in System Settings.
    var isOn: Bool { status == .enabled || status == .requiresApproval }
    var needsApproval: Bool { status == .requiresApproval }

    func refresh() { status = SMAppService.mainApp.status }

    func set(_ on: Bool) {
        failure = nil
        let service = SMAppService.mainApp
        do {
            if on {
                try service.register()
            } else if service.status != .notRegistered && service.status != .notFound {
                try service.unregister()
            }
        } catch {
            failure = error.localizedDescription
        }
        refresh()
    }

    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }
}
