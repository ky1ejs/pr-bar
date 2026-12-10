import ServiceManagement

/// Where the app stands as a login item. Mirrors `SMAppService.Status`.
enum LoginItemStatus: Equatable {
    case notRegistered
    case enabled
    /// Registered, but the user has to allow it in System Settings.
    case requiresApproval
    case notFound
}

/// The part of `SMAppService` the app uses, so tests can swap in a fake.
protocol LoginItemService {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
    /// Opens the Login Items pane of System Settings.
    func openSystemSettings()
}

/// The real service: the app's own bundle as a login item.
struct MainAppLoginItem: LoginItemService {
    private var service: SMAppService { .mainApp }

    var status: LoginItemStatus {
        switch service.status {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .notFound
        }
    }

    func register() throws { try service.register() }
    func unregister() throws { try service.unregister() }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// A service that touches nothing: always off, and registering does nothing.
/// Used while hosting tests and as the default, so no code path reaches
/// `SMAppService` unless the app wires in `MainAppLoginItem` on a live launch.
struct InertLoginItem: LoginItemService {
    var status: LoginItemStatus { .notRegistered }
    func register() throws {}
    func unregister() throws {}
    func openSystemSettings() {}
}
