import SwiftUI

@main
struct PRBarApp: App {
    /// Created once. While hosting unit tests it uses no Keychain item and
    /// no network, and loads nothing (see `LaunchMode.testHost`).
    @State private var model: AppModel

    init() {
        let model = AppModel(mode: LaunchMode.detect())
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
