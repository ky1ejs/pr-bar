import SwiftUI

@main
struct PRBarApp: App {
    /// Created once. It reads the Keychain only when the user opens settings.
    @State private var settings = SettingsViewModel(store: KeychainTokenStore())

    var body: some Scene {
        MenuBarExtra {
            PlaceholderView(settings: settings)
        } label: {
            Label(MenuBarLabel.title(reviewRequestCount: nil), systemImage: "arrow.triangle.pull")
        }
        .menuBarExtraStyle(.window)
    }
}
