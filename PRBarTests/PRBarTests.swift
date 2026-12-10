import Foundation
import Testing
@testable import PRBar

struct MenuBarLabelTests {
    @Test func unknownOrZeroCountShowsAppName() {
        #expect(MenuBarLabel.title(reviewRequestCount: nil) == "PR Bar")
        #expect(MenuBarLabel.title(reviewRequestCount: 0) == "PR Bar")
    }

    @Test func positiveCountShowsNumber() {
        #expect(MenuBarLabel.title(reviewRequestCount: 1) == "1")
        #expect(MenuBarLabel.title(reviewRequestCount: 99) == "99")
    }

    @Test func largeCountIsCapped() {
        #expect(MenuBarLabel.title(reviewRequestCount: 100) == "99+")
    }
}

/// The tests run inside the app (TEST_HOST), so `Bundle.main` is PRBar.app.
struct AppBundleTests {
    @Test func bundleIdentifier() {
        #expect(Bundle.main.bundleIdentifier == "com.kylejs.prbar")
    }

    @Test func hasNoDockIcon() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true)
    }
}
