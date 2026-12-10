import Foundation
import Observation

/// The running app's version, as settings shows it.
struct AppVersion: Equatable {
    /// `CFBundleShortVersionString`, such as "0.1.4".
    let marketing: String?
    /// `CFBundleVersion`: the release workflow's run number, which Sparkle
    /// compares to decide whether an update is newer.
    let build: String?

    init(marketing: String?, build: String?) {
        self.marketing = marketing
        self.build = build
    }

    init(infoDictionary: [String: Any]?) {
        self.init(
            marketing: infoDictionary?["CFBundleShortVersionString"] as? String,
            build: infoDictionary?["CFBundleVersion"] as? String
        )
    }

    static var current: AppVersion { AppVersion(infoDictionary: Bundle.main.infoDictionary) }

    /// "Version 0.1.4 (123)".
    var displayText: String {
        let marketing = marketing.flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        guard let build, !build.isEmpty else { return "Version \(marketing)" }
        return "Version \(marketing) (\(build))"
    }
}

/// State and actions behind settings' update controls. Reads the updater only
/// when asked, so creating the model touches nothing.
@MainActor
@Observable
final class UpdatesModel {
    /// Whether "Check for Updates…" is enabled.
    private(set) var canCheckForUpdates = false
    /// The "Automatically check for updates" toggle's state.
    private(set) var automaticallyChecks = false
    let version: AppVersion

    @ObservationIgnored private let updater: any AppUpdater

    init(updater: any AppUpdater = InertUpdater(), version: AppVersion = .current) {
        self.updater = updater
        self.version = version
        updater.onChange = { [weak self] in self?.refresh() }
    }

    /// Starts the updater. `AppModel.start()` calls this once.
    func start() {
        updater.start()
        refresh()
    }

    /// Reads the updater's state again.
    func refresh() {
        canCheckForUpdates = updater.canCheckForUpdates
        automaticallyChecks = updater.automaticallyChecksForUpdates
    }

    /// "Check for Updates…". Does nothing while a check is already running.
    func checkForUpdates() {
        guard updater.canCheckForUpdates else {
            refresh()
            return
        }
        updater.checkForUpdates()
        refresh()
    }

    /// The user changed "Automatically check for updates".
    func setAutomaticallyChecks(_ enabled: Bool) {
        updater.automaticallyChecksForUpdates = enabled
        refresh()
    }
}
