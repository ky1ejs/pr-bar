import Foundation
import Sparkle

/// The real updater: Sparkle's standard updater and its own windows. The
/// feed, the public key and automatic checks come from `Info.plist`
/// (`SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks`).
///
/// Built only by `PRBarApp`, through `LiveServices.makeUpdater`, and only
/// for a live launch. Creating it does not start Sparkle; `start()` does.
@MainActor
final class SparkleUpdater: AppUpdater {
    private let controller: SPUStandardUpdaterController
    private var observation: NSKeyValueObservation?
    var onChange: (() -> Void)?

    init() {
        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
    }

    func start() {
        guard observation == nil else { return }
        controller.startUpdater()
        // Sparkle documents canCheckForUpdates as observable with KVO.
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.onChange?() }
        }
    }

    var canCheckForUpdates: Bool { controller.updater.canCheckForUpdates }

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }
}
