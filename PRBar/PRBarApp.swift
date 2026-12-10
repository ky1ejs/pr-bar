import SwiftUI

@main
struct PRBarApp: App {
    var body: some Scene {
        MenuBarExtra {
            PlaceholderView()
        } label: {
            Label(MenuBarLabel.title(reviewRequestCount: nil), systemImage: "arrow.triangle.pull")
        }
        .menuBarExtraStyle(.window)
    }
}
