import Foundation
import SwiftUI
import Testing
@testable import PRBar

struct RowFormattingTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    static let day: Double = 86_400
    static let ages: [(Double, String)] = [
        (-30.0, "now"),
        (0, "now"),
        (59, "now"),
        (60, "1m"),
        (59 * 60, "59m"),
        (3600, "1h"),
        (23 * 3600, "23h"),
        (day, "1d"),
        (13 * day, "13d"),
        (14 * day, "2w"),
        (59 * day, "8w"),
        (60 * day, "2mo"),
        (364 * day, "12mo"),
        (365 * day, "1y"),
        (800 * day, "2y"),
    ]

    @Test(arguments: ages)
    func age(secondsAgo: Double, expected: String) {
        #expect(PullRequestRowModel.age(from: now.addingTimeInterval(-secondsAgo), to: now) == expected)
    }

    @Test func ciStatusMapsToIconAndLabel() {
        #expect(PullRequestRowModel.badge(for: CIStatus.success) == StatusBadge(symbol: "checkmark.circle.fill", label: "Checks passed", tint: .green))
        #expect(PullRequestRowModel.badge(for: CIStatus.failure) == StatusBadge(symbol: "xmark.circle.fill", label: "Checks failed", tint: .red))
        #expect(PullRequestRowModel.badge(for: CIStatus.pending) == StatusBadge(symbol: "clock.fill", label: "Checks running", tint: .orange))
        #expect(PullRequestRowModel.badge(for: CIStatus.none) == StatusBadge(symbol: "circle.dashed", label: "No checks", tint: .secondary))
    }

    @Test func reviewStateMapsToLabel() {
        #expect(PullRequestRowModel.badge(for: ReviewState.approved)?.label == "Approved")
        #expect(PullRequestRowModel.badge(for: ReviewState.changesRequested)?.label == "Changes requested")
        #expect(PullRequestRowModel.badge(for: ReviewState.reviewRequired)?.label == "Review required")
        #expect(PullRequestRowModel.badge(for: ReviewState.none) == nil)
    }

    @Test func everySymbolExists() {
        let symbols = [CIStatus.success, .failure, .pending, .none].map { PullRequestRowModel.badge(for: $0).symbol }
            + [ReviewState.approved, .changesRequested, .reviewRequired].compactMap { PullRequestRowModel.badge(for: $0)?.symbol }
            + [MenuBarLabel.symbol]
        for symbol in symbols {
            #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "\(symbol)")
        }
    }

    @Test func rowShowsEveryField() {
        let pullRequest = makePullRequest(
            id: "PR_1",
            number: 42,
            repository: "octo/widgets",
            createdAt: now.addingTimeInterval(-3 * 86_400),
            isDraft: true,
            ciStatus: .failure,
            reviewState: .approved
        )
        let row = PullRequestRowModel(pullRequest, now: now)
        #expect(row.title == "PR PR_1")
        #expect(row.reference == "octo/widgets#42")
        #expect(row.ci.label == "Checks failed")
        #expect(row.review?.label == "Approved")
        #expect(row.isDraft)
        #expect(row.age == "3d")
        #expect(row.url == URL(string: "https://github.com/octo/widgets/pull/42"))
    }
}

struct PopoverMessagesTests {
    @Test func eachConditionHasADistinctMessage() {
        let messages = [
            PopoverMessages.noToken,
            PopoverMessages.tokenUnreadable,
            PopoverMessages.empty(.reviewRequested),
            PopoverMessages.empty(.authored),
            PopoverMessages.error(.unauthorized),
            PopoverMessages.error(.rateLimited(resetAt: nil)),
            PopoverMessages.error(.offline),
            PopoverMessages.error(.other("GitHub returned HTTP 502.")),
        ]
        #expect(Set(messages).count == messages.count)
        #expect(PopoverMessages.error(.unauthorized).contains("rejected the token"))
        #expect(PopoverMessages.error(.rateLimited(resetAt: nil)).contains("rate limit"))
        #expect(PopoverMessages.error(.offline).contains("Can't reach GitHub"))
        #expect(PopoverMessages.noToken.contains("Settings"))
    }

    @Test func rateLimitSaysWhenItResets() {
        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        let message = PopoverMessages.error(.rateLimited(resetAt: reset))
        #expect(message.contains(reset.formatted(date: .omitted, time: .shortened)))
    }

    @Test func refreshFailureSaysTheListIsTheLastLoaded() {
        let message = PopoverMessages.refreshFailed(.offline)
        #expect(message.contains("last loaded"))
        #expect(message.contains(PopoverMessages.error(.offline)))
    }

    @Test func partialResultsExplainSAML() {
        let message = PopoverMessages.partial([
            PartialError(type: "FORBIDDEN", message: "Resource protected by organization SAML enforcement. You must grant your Personal Access token access to this organization."),
        ])
        #expect(message.hasPrefix("Some pull requests are hidden"))
        #expect(message.contains("SAML"))
    }

    @Test func partialResultsShowOtherReasons() {
        let message = PopoverMessages.partial([
            PartialError(type: nil, message: "Something went wrong."),
            PartialError(type: nil, message: "Something went wrong."),
        ])
        #expect(message.hasPrefix("Some pull requests are hidden"))
        #expect(message.hasSuffix("Something went wrong."))
        #expect(!message.contains("Something went wrong. Something went wrong."))
    }

    @Test func loadErrorFromGitHubError() {
        #expect(LoadError(.unauthorized) == .unauthorized)
        #expect(LoadError(.rateLimited(resetAt: nil)) == .rateLimited(resetAt: nil))
        #expect(LoadError(.transport("The Internet connection appears to be offline.")) == .offline)
        #expect(LoadError(.decoding("bad")) == .other(GitHubError.decoding("bad").description))
        #expect(LoadError(.graphQL(messages: ["x"])) == .other(GitHubError.graphQL(messages: ["x"]).description))
    }
}

@MainActor
struct MenuBarLabelRenderingTests {
    /// Renders the label the way SwiftUI lays it out and checks the count
    /// takes up space beside the icon, so it isn't icon-only.
    @Test func countIsRenderedBesideTheIcon() throws {
        func width(_ count: Int?) throws -> CGFloat {
            let renderer = ImageRenderer(content: MenuBarLabel(reviewRequestCount: count))
            return try #require(renderer.nsImage).size.width
        }
        let iconOnly = try width(nil)
        #expect(try width(0) == iconOnly)
        #expect(try width(3) > iconOnly + 4)
        #expect(try width(100) > width(3))
    }
}

/// Looks at the real status item the app made while hosting these tests.
/// Hosting tests, the app has no token, so the count is unknown and the
/// item shows the icon only.
@MainActor
struct StatusItemTests {
    private func statusBarButtons() -> [NSStatusBarButton] {
        func find(_ view: NSView) -> [NSStatusBarButton] {
            if let button = view as? NSStatusBarButton { return [button] }
            return view.subviews.flatMap(find)
        }
        return NSApp.windows.compactMap(\.contentView).flatMap(find)
    }

    @Test func showsIconOnlyWithoutACount() async {
        await waitUntil { !statusBarButtons().isEmpty }
        let buttons = statusBarButtons()
        #expect(buttons.count == 1)
        let button = buttons.first
        #expect(button?.image != nil)
        #expect(button?.title == "")
    }
}
