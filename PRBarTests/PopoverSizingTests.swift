import AppKit
import SwiftUI
import Testing
@testable import PRBar

/// The size rules, as numbers.
struct PopoverSizingTests {
    /// Header, footer and their dividers, about as tall as they are.
    let chrome: CGFloat = 90

    @Test func noRowsIsTheMinimum() {
        let height = PopoverSizing.scrollHeight(content: 0, chrome: chrome)
        #expect(height + chrome == PopoverSizing.minHeight)
    }

    @Test func fewRowsFitWithoutScrolling() {
        // Two sections with a heading and three rows each, about.
        let content: CGFloat = 330
        #expect(PopoverSizing.scrollHeight(content: content, chrome: chrome) == content)
        #expect(!PopoverSizing.scrolls(content: content, chrome: chrome))
    }

    @Test func manyRowsAreClampedAndScroll() {
        let height = PopoverSizing.scrollHeight(content: 5_000, chrome: chrome)
        #expect(height + chrome == PopoverSizing.maxHeight)
        #expect(PopoverSizing.scrolls(content: 5_000, chrome: chrome))
    }

    @Test func contentExactlyAtTheLimitDoesNotScroll() {
        let room = PopoverSizing.maxHeight - chrome
        #expect(PopoverSizing.scrollHeight(content: room, chrome: chrome) == room)
        #expect(!PopoverSizing.scrolls(content: room, chrome: chrome))
        #expect(PopoverSizing.scrolls(content: room + 1, chrome: chrome))
    }

    @Test func growsOneForOneBetweenTheLimits() {
        var last: CGFloat = 0
        for content in stride(from: CGFloat(0), through: 700, by: 10) {
            let height = PopoverSizing.scrollHeight(content: content, chrome: chrome)
            #expect(height >= last)
            #expect(height + chrome >= PopoverSizing.minHeight)
            #expect(height + chrome <= PopoverSizing.maxHeight)
            last = height
        }
    }

    @Test func noChromeIsClampedToTheSameLimits() {
        // Settings has none of its own.
        #expect(PopoverSizing.scrollHeight(content: 10, chrome: 0) == PopoverSizing.minHeight)
        #expect(PopoverSizing.scrollHeight(content: 9_000, chrome: 0) == PopoverSizing.maxHeight)
    }

    @Test func absurdChromeNeverGivesANegativeHeight() {
        #expect(PopoverSizing.scrollHeight(content: 100, chrome: 10_000) == 0)
        #expect(PopoverSizing.scrollHeight(content: 100, chrome: -5) == 120)
    }

    @Test func maximumFitsASmall13InchScreen() {
        // 1280 by 800 minus the menu bar is the smallest 13-inch layout.
        #expect(PopoverSizing.maxHeight <= 775)
    }
}

/// The real views in a real `NSHostingView`, laid out without a screen. The
/// sizes are printed so a PR can quote them.
@MainActor
struct PopoverHostedSizeTests {
    private func pullRequests(_ section: String, _ count: Int) -> [PullRequest] {
        (0..<count).map { index in
            PullRequest(
                id: "\(section)-\(index)",
                number: 100 + index,
                // Long enough to wrap to two lines at the popover's width.
                title: "Make the sync engine retry failed uploads with backoff and report it (\(index))",
                url: URL(string: "https://github.com/octo/widgets/pull/\(100 + index)")!,
                repository: "octo/widgets",
                authorLogin: "octocat",
                isDraft: index == 1,
                createdAt: Date().addingTimeInterval(-86_400),
                updatedAt: Date().addingTimeInterval(-Double(index) * 60),
                ciStatus: .success,
                reviewState: index % 2 == 0 ? .reviewRequired : .approved
            )
        }
    }

    private func loadedStore(review: Int, authored: Int) async -> PullRequestStore {
        let client = FakeClient()
        client.respond(.reviewRequested, with: pullRequests("r", review))
        client.respond(.authored, with: pullRequests("a", authored))
        let store = PullRequestStore(tokenStore: InMemoryTokenStore(token: "ghp_test"), makeClient: { _ in client })
        await store.refresh()
        return store
    }

    private func settingsModel(_ defaults: TestDefaults) -> SettingsViewModel {
        SettingsViewModel(store: InMemoryTokenStore(), defaults: defaults.defaults)
    }

    /// Lays the view out in an off-screen window until its size stops changing.
    private func size<V: View>(_ view: V) async -> CGSize {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        var last = CGSize.zero
        var stable = 0
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            let now = host.fittingSize
            stable = now == last ? stable + 1 : 0
            last = now
            if stable >= 5 { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        window.contentView = nil
        return last
    }

    private func popoverSize(review: Int, authored: Int) async -> CGSize {
        let defaults = TestDefaults("sizing")
        let store = await loadedStore(review: review, authored: authored)
        let measured = await size(PopoverView(store: store, settings: settingsModel(defaults)))
        print("popover size: \(review) review requests + \(authored) authored = \(review + authored) rows: \(Int(measured.width)) x \(Int(measured.height))")
        return measured
    }

    @Test func heightFollowsRowCountUpToTheMaximum() async {
        let none = await popoverSize(review: 0, authored: 0)
        let three = await popoverSize(review: 2, authored: 1)
        let five = await popoverSize(review: 3, authored: 2)
        let eight = await popoverSize(review: 4, authored: 4)
        let forty = await popoverSize(review: 20, authored: 20)

        #expect(none.width == PopoverSizing.width)
        #expect(three.width == PopoverSizing.width)
        #expect(forty.width == PopoverSizing.width)
        #expect(none.height >= PopoverSizing.minHeight)
        #expect(none.height < three.height)
        #expect(three.height < five.height)
        #expect(five.height < eight.height)
        #expect(forty.height == PopoverSizing.maxHeight)
        // Eight two-line rows are taller than the old window, which held
        // about two and a half.
        #expect(eight.height > 400)
    }

    @Test func manyRowsStopAtTheMaximumNoMatterHowMany() async {
        let forty = await popoverSize(review: 20, authored: 20)
        let more = await popoverSize(review: 60, authored: 60)
        #expect(forty.height == PopoverSizing.maxHeight)
        #expect(more.height == PopoverSizing.maxHeight)
    }

    @Test func signedOutIsShortAndWithinTheLimits() async {
        let defaults = TestDefaults("sizing-signed-out")
        let store = PullRequestStore(tokenStore: InMemoryTokenStore(), makeClient: { _ in OfflineClient() })
        await store.refresh()
        #expect(store.tokenState == .missing)
        let measured = await size(PopoverView(store: store, settings: settingsModel(defaults)))
        print("popover size: signed out: \(Int(measured.width)) x \(Int(measured.height))")
        #expect(measured.height >= PopoverSizing.minHeight)
        #expect(measured.height < 250)
    }

    @Test func errorStateIsShortAndWithinTheLimits() async {
        let defaults = TestDefaults("sizing-error")
        let client = FakeClient()
        client.respond(.reviewRequested, with: .failure(.transport("offline")))
        client.respond(.authored, with: .failure(.unauthorized))
        let store = PullRequestStore(tokenStore: InMemoryTokenStore(token: "ghp_test"), makeClient: { _ in client })
        await store.refresh()
        let measured = await size(PopoverView(store: store, settings: settingsModel(defaults)))
        print("popover size: both sections failed: \(Int(measured.width)) x \(Int(measured.height))")
        #expect(measured.height >= PopoverSizing.minHeight)
        #expect(measured.height <= PopoverSizing.maxHeight)
        #expect(measured.height < 350)
    }

    @Test func rejectedTokenBannerIsWithinTheLimits() async {
        let defaults = TestDefaults("sizing-token-rejected")
        let client = FakeClient()
        client.respond(.reviewRequested, with: .failure(.unauthorized))
        client.respond(.authored, with: .failure(.unauthorized))
        let store = PullRequestStore(tokenStore: InMemoryTokenStore(token: "ghp_test"), makeClient: { _ in client })
        await store.refresh()
        #expect(store.needsNewToken)
        let measured = await size(PopoverView(store: store, settings: settingsModel(defaults)))
        print("popover size: token rejected: \(Int(measured.width)) x \(Int(measured.height))")
        #expect(measured.height >= PopoverSizing.minHeight)
        #expect(measured.height <= PopoverSizing.maxHeight)
    }

    @Test func settingsFitsWithoutClippingInEachSignInState() async {
        // Settings is shown by PopoverView inside a SizedScrollView with no
        // header or footer; this builds the same thing, at its width.
        let defaults = TestDefaults("sizing-settings")
        let idle = settingsModel(defaults)
        _ = idle.refresh()
        let signedIn = SettingsViewModel(store: InMemoryTokenStore(token: "ghp_x"), defaults: defaults.defaults)
        _ = signedIn.refresh()

        let flow = FakeDeviceFlow()
        let waitingModel = SettingsViewModel(
            store: InMemoryTokenStore(),
            signIn: SignInModel(flow: flow, urlOpener: FakeURLOpener(), pasteboard: FakePasteboard()),
            defaults: defaults.defaults
        )
        _ = waitingModel.refresh()
        waitingModel.signIn.start()
        await flow.waitUntilPolling(1)

        let failedFlow = FakeDeviceFlow(codes: [.failure(.accessDenied)])
        let failedModel = SettingsViewModel(
            store: InMemoryTokenStore(),
            signIn: SignInModel(flow: failedFlow, urlOpener: FakeURLOpener(), pasteboard: FakePasteboard()),
            defaults: defaults.defaults
        )
        _ = failedModel.refresh()
        failedModel.signIn.start()
        for _ in 0..<100 {
            if case .failed = failedModel.signIn.phase { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        // The measurements below mean nothing unless each state was reached.
        guard case .waiting = waitingModel.signIn.phase else {
            Issue.record("waiting model never reached .waiting: \(waitingModel.signIn.phase)")
            return
        }
        guard case .failed = failedModel.signIn.phase else {
            Issue.record("failed model never reached .failed: \(failedModel.signIn.phase)")
            return
        }

        for (name, model) in [("signed out", idle), ("signed in", signedIn), ("waiting for code", waitingModel), ("sign-in failed", failedModel)] {
            let view = SizedScrollView(chrome: 0) {
                SettingsView(model: model, onClose: {}).padding()
            }
            .frame(width: PopoverSizing.width, alignment: .leading)
            let measured = await size(view)
            print("settings size: \(name): \(Int(measured.width)) x \(Int(measured.height))")
            #expect(measured.height >= PopoverSizing.minHeight)
            #expect(measured.height <= PopoverSizing.maxHeight)
        }
        waitingModel.signIn.cancel()
    }
}
