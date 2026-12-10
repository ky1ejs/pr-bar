import SwiftUI

/// The menu bar item: the icon, and beside it the number of PRs waiting on
/// the user's review when there are any.
///
/// An `HStack` of `Image` and `Text`, not a `Label`: a `Label` in a
/// `MenuBarExtra` label renders icon-only, which would hide the count.
struct MenuBarLabel: View {
    nonisolated static let symbol = "arrow.triangle.pull"

    let reviewRequestCount: Int?

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: Self.symbol)
            if let text = Self.countText(reviewRequestCount: reviewRequestCount) {
                Text(text)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(reviewRequestCount: reviewRequestCount))
    }

    /// The count shown beside the icon, or nil for icon only: when the count
    /// is unknown (not loaded, no token) or zero.
    nonisolated static func countText(reviewRequestCount: Int?) -> String? {
        guard let count = reviewRequestCount, count > 0 else { return nil }
        return count > 99 ? "99+" : String(count)
    }

    nonisolated static func accessibilityLabel(reviewRequestCount: Int?) -> String {
        switch reviewRequestCount {
        case let count? where count == 1: "PR Bar, 1 review requested"
        case let count? where count > 1: "PR Bar, \(count) reviews requested"
        default: "PR Bar"
        }
    }
}
