import SwiftUI

@main
struct PRBarApp: App {
    /// Created once. While hosting unit tests it uses no Keychain item and
    /// no network, and loads nothing (see `LaunchMode.testHost`).
    @State private var model: AppModel

    init() {
        // The only place the real services are built. Creating them reads
        // nothing; a non-live mode never uses them, and never calls
        // makeUpdater, so Sparkle is never created in a test process.
        let deviceFlow = DeviceFlow()
        let live = LiveServices(
            tokenStore: KeychainTokenStore(),
            loginItem: MainAppLoginItem(),
            notificationCenter: SystemNotificationCenter(),
            defaults: .standard,
            deviceFlow: deviceFlow,
            urlOpener: WorkspaceURLOpener(),
            pasteboard: GeneralPasteboard(),
            tokenRefresher: deviceFlow,
            logSaver: SavePanelLogSaver(),
            makeUpdater: { SparkleUpdater() }
        )
        let model = AppModel(mode: LaunchMode.detect(), live: live)
        _model = State(initialValue: model)
        model.start()
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(store: model.store, settings: model.settings)
        } label: {
            MenuBarLabel(reviewRequestCount: model.store.reviewRequestedCount)
        }
        .menuBarExtraStyle(.window)
    }
}
