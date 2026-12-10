import SwiftUI

/// How tall the popover is. The window of a `MenuBarExtra` takes its
/// content's ideal size, and a `ScrollView` has none of its own, so the
/// popover measures what is inside the scroll view and gives the scroll view
/// exactly that height, within these limits.
enum PopoverSizing {
    static let width: CGFloat = 360
    /// The tallest the whole popover gets: header, list and footer. A 13-inch
    /// MacBook shows at least 775 points below the menu bar (the 1280 by 800
    /// scaled mode), so this leaves room even there.
    static let maxHeight: CGFloat = 600
    /// The shortest the scrolling part makes the whole popover, so a window
    /// with almost nothing in it is not a sliver.
    static let minHeight: CGFloat = 120

    /// The height of the scrolling part, given the height of what it holds
    /// and the height of everything around it (header, footer, dividers).
    /// Grows with the content, never below what keeps the whole popover at
    /// `minHeight`, never above what keeps it at `maxHeight`.
    static func scrollHeight(content: CGFloat, chrome: CGFloat) -> CGFloat {
        let chrome = max(chrome, 0)
        let lowest = max(minHeight - chrome, 0)
        let highest = max(maxHeight - chrome, 0)
        return min(max(content, lowest), highest)
    }

    /// Whether the content is taller than the scrolling part, so it scrolls.
    static func scrolls(content: CGFloat, chrome: CGFloat) -> Bool {
        content > scrollHeight(content: content, chrome: chrome) + 0.5
    }
}

/// Reports the height of the view it is the background of.
private struct HeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value += nextValue()
    }
}

extension View {
    /// Reports this view's height to `onChange`.
    func reportHeight(_ onChange: @escaping (CGFloat) -> Void) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(key: HeightKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(HeightKey.self) { onChange($0) }
    }
}

/// A scroll view that is as tall as its content, up to the popover's limit.
struct SizedScrollView<Content: View>: View {
    /// The height of everything in the popover outside this view.
    let chrome: CGFloat
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content.reportHeight { contentHeight = $0 }
        }
        .frame(height: PopoverSizing.scrollHeight(content: contentHeight, chrome: chrome))
    }
}
