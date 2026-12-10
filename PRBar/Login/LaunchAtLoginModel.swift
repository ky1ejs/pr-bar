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
    /// The attempt (true for register) behind `errorMessage`, if any.
    @ObservationIgnored private var failedAttempt: Bool?

    /// Reads nothing: the status is `.notRegistered` until the first
    /// `refresh()`, which settings calls when it opens.
    init(service: any LoginItemService = InertLoginItem()) {
        self.service = service
    }

    /// Whether the toggle shows on: registered, even if still waiting for
    /// the user's approval in System Settings.
    var isOn: Bool { status == .enabled || status == .requiresApproval }

    var needsApproval: Bool { status == .requiresApproval }

    /// Reads the real status again. An earlier error stays only while the
    /// status still contradicts the failed attempt: a failed register stays
    /// while the toggle is off, a failed unregister while it is on.
    func refresh() {
        status = service.status
        if let failed = failedAttempt, isOn == failed {
            clearError()
        }
    }

    /// Registers or unregisters. Afterwards the status is read again, so a
    /// failure leaves the toggle matching what the system reports. A throw
    /// that leaves the status where the user wanted it (register denied
    /// pending approval) shows no error: the approval note speaks instead.
    func setEnabled(_ enabled: Bool) {
        var failed = false
        do {
            if enabled {
                try service.register()
            } else {
                try service.unregister()
            }
        } catch {
            failed = true
        }
        status = service.status
        if failed && isOn != enabled {
            failedAttempt = enabled
            errorMessage = enabled
                ? "Couldn't turn on launch at login."
                : "Couldn't turn off launch at login."
        } else {
            clearError()
        }
    }

    private func clearError() {
        errorMessage = nil
        failedAttempt = nil
    }

    func openSystemSettings() {
        service.openSystemSettings()
    }
}
