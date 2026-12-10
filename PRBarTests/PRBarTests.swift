import Foundation
import Testing
@testable import PRBar

struct MenuBarLabelTests {
    @Test func unknownOrZeroCountShowsIconOnly() {
        #expect(MenuBarLabel.countText(reviewRequestCount: nil) == nil)
        #expect(MenuBarLabel.countText(reviewRequestCount: 0) == nil)
    }

    @Test func positiveCountShowsNumber() {
        #expect(MenuBarLabel.countText(reviewRequestCount: 1) == "1")
        #expect(MenuBarLabel.countText(reviewRequestCount: 99) == "99")
    }

    @Test func largeCountIsCapped() {
        #expect(MenuBarLabel.countText(reviewRequestCount: 100) == "99+")
    }

    @Test func accessibilityLabelSaysTheCount() {
        #expect(MenuBarLabel.accessibilityLabel(reviewRequestCount: nil) == "PR Bar")
        #expect(MenuBarLabel.accessibilityLabel(reviewRequestCount: 0) == "PR Bar")
        #expect(MenuBarLabel.accessibilityLabel(reviewRequestCount: 1) == "PR Bar, 1 review requested")
        #expect(MenuBarLabel.accessibilityLabel(reviewRequestCount: 4) == "PR Bar, 4 reviews requested")
    }
}

/// The tests run inside the app (TEST_HOST), so `Bundle.main` is PRBar.app.
struct AppBundleTests {
    @Test func bundleIdentifier() {
        #expect(Bundle.main.bundleIdentifier == "dev.kylejs.prbar")
    }

    @Test func hasNoDockIcon() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true)
    }
}
