import Foundation

/// The part of Sparkle's updater the app uses, so tests and non-live launches
/// can swap in one that does nothing. Creating one must touch nothing: the
/// real one starts only when `start()` is called.
@MainActor
protocol AppUpdater: AnyObject {
    /// Starts the updater, which then checks on its own schedule when
    /// automatic checks are on. Called once, when the app starts.
    func start()
    /// False while a check or an update is already running, or before
    /// `start()`.
    var canCheckForUpdates: Bool { get }
    /// "Automatically check for updates". Set it only when the user changes
    /// the setting: the real updater keeps it in the app's defaults.
    var automaticallyChecksForUpdates: Bool { get set }
    /// A check the user asked for, with the updater's own windows.
    func checkForUpdates()
    /// Called on the main actor when `canCheckForUpdates` may have changed.
    var onChange: (() -> Void)? { get set }
}

/// An updater that touches nothing: never checks, and its setting lives only
/// in memory. Used while hosting tests, in DEBUG fake-data launches and as
/// the default, so no code path reaches Sparkle unless the app wires in
/// `SparkleUpdater` on a live launch.
@MainActor
final class InertUpdater: AppUpdater {
    var automaticallyChecksForUpdates = false
    var onChange: (() -> Void)?
    var canCheckForUpdates: Bool { false }

    init() {}

    func start() {}
    func checkForUpdates() {}
}
