/// Text for the menu bar item.
enum MenuBarLabel {
    /// The number of PRs waiting on the user's review, or a plain title
    /// when the count is unknown (not loaded yet) or zero.
    static func title(reviewRequestCount: Int?) -> String {
        guard let count = reviewRequestCount, count > 0 else {
            return "PR Bar"
        }
        return count > 99 ? "99+" : String(count)
    }
}
