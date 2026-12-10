import Observation

/// State and actions behind the "Launch at login" toggle. The toggle always
/// follows the service's real status, never the user's last click.
@MainActor
@Observable
final class LaunchAtLoginModel {
    private(set) var status: LoginItemStatus = .notRegistered
    /// A message for the user when the last register or unregister failed.
    private(set) var errorMessage: String?

    @ObservationIgnored private let service: any LoginItemService

    init(service: any LoginItemService = InertLoginItem()) {
        self.service = service
        status = service.status
    }

    /// Whether the toggle shows on: registered, even if still waiting for
    /// the user's approval in System Settings.
    var isOn: Bool { status == .enabled || status == .requiresApproval }

    var needsApproval: Bool { status == .requiresApproval }

    /// Reads the real status again, for when settings opens.
    func refresh() {
        status = service.status
    }

    /// Registers or unregisters. Afterwards the status is read again, so a
    /// failure leaves the toggle matching what the system reports.
    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
            errorMessage = nil
        } catch {
            errorMessage = enabled
                ? "Couldn't turn on launch at login."
                : "Couldn't turn off launch at login."
        }
        status = service.status
    }

    func openSystemSettings() {
        service.openSystemSettings()
    }
}
