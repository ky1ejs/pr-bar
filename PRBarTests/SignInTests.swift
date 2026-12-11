import Foundation
import Testing
@testable import PRBar

/// A settings model wired as the app wires it, with fakes for everything
/// outside: an in-memory token store, a fake device flow, browser and
/// clipboard, and a defaults suite of its own.
@MainActor
private final class SignInHarness {
    let testDefaults: TestDefaults
    let tokenStore: any TokenStore
    let flow: FakeDeviceFlow
    let opener: FakeURLOpener
    let pasteboard: FakePasteboard
    let settings: SettingsViewModel
    /// How many times settings reported a token change.
    private(set) var changes = 0
    /// The pull request store reload started by the last token change, when
    /// `pullRequests` is set.
    private(set) var reload: Task<Void, Never>?
    let factory: ClientFactory
    let pullRequests: PullRequestStore

    init(
        _ name: String,
        tokenStore: any TokenStore = InMemoryTokenStore(),
        flow: FakeDeviceFlow = FakeDeviceFlow()
    ) {
        testDefaults = TestDefaults("sign-in-\(name)")
        self.tokenStore = tokenStore
        self.flow = flow
        let opener = FakeURLOpener()
        let pasteboard = FakePasteboard()
        let factory = ClientFactory()
        self.opener = opener
        self.pasteboard = pasteboard
        self.factory = factory
        let pullRequests = PullRequestStore(tokenStore: tokenStore, makeClient: factory.make)
        self.pullRequests = pullRequests
        var onChange: () -> Void = {}
        settings = SettingsViewModel(
            store: tokenStore,
            signIn: SignInModel(flow: flow, urlOpener: opener, pasteboard: pasteboard),
            defaults: testDefaults.defaults
        ) { onChange() }
        // The app's own token-change path: the store reloads at once.
        onChange = { [unowned self] in
            changes += 1
            reload = Task { await pullRequests.tokenDidChange() }
        }
    }

    var signIn: SignInModel { settings.signIn }
    var storedSource: String? { testDefaults.defaults.string(forKey: TokenSource.defaultsKey) }

    /// Starts a sign-in and returns once it shows a code and is polling.
    func startAndWaitForCode(polling: Int = 1) async {
        signIn.start()
        await flow.waitUntilPolling(polling)
    }

    /// Finishes the waiting poll with `result` and waits for the sign-in,
    /// and any reload it caused, to end.
    func finishPoll(with result: Result<AccessGrant, DeviceFlowError>) async throws {
        let running = try #require(signIn.running)
        flow.finishPoll(with: result)
        await running.value
        await reload?.value
    }

    /// Whether any value in this test's defaults contains `text`.
    func defaultsContain(_ text: String) -> Bool {
        testDefaults.defaults.persistentDomain(forName: testDefaults.name)?.values
            .contains { "\($0)".contains(text) } ?? false
    }
}

/// A Keychain that refuses every save.
private struct RefusingStore: TokenStore {
    func save(_ token: String) throws { throw KeychainTokenStore.KeychainError(status: errSecAuthFailed) }
    func read() throws -> String? { nil }
    func delete() throws {}
}

private let token = "gho_signed_in_token"
private let repoGrant = AccessGrant(accessToken: token, scopes: ["repo", "read:org"])

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SignInTests {
    // MARK: - Happy path

    @Test func signingInShowsTheCodeThenSavesTheTokenAndReloads() async throws {
        let harness = SignInHarness("happy")
        harness.settings.refresh()
        #expect(harness.settings.status == .notStored)
        #expect(harness.signIn.phase == .idle)

        await harness.startAndWaitForCode()
        let expected = FakeDeviceFlow.authorization()
        #expect(harness.signIn.phase == .waiting(
            userCode: expected.userCode,
            verificationURL: URL(string: "https://github.com/login/device")!,
            expiresAt: expected.expiresAt
        ))
        #expect(harness.signIn.isInProgress)

        try await harness.finishPoll(with: .success(repoGrant))

        #expect(try harness.tokenStore.read() == token)
        #expect(harness.signIn.phase == .idle)
        #expect(harness.settings.status == .stored)
        #expect(harness.settings.tokenSource == .signIn)
        #expect(harness.storedSource == "signIn")
        #expect(!harness.defaultsContain(token))
        #expect(harness.changes == 1)
        // The pull request store reloaded with the new token.
        #expect(harness.pullRequests.tokenState == .present)
        #expect(harness.factory.tokens == [token])
    }

    // MARK: - Signing in again

    @Test func signingInAgainKeepsTheOldTokenUntilTheNewOneIsGranted() async throws {
        let harness = SignInHarness("again", tokenStore: InMemoryTokenStore(token: "gho_old"))
        harness.settings.refresh()
        #expect(harness.settings.status == .stored)

        harness.settings.signInAgain()
        await harness.flow.waitUntilPolling(1)
        #expect(try harness.tokenStore.read() == "gho_old")
        #expect(harness.changes == 0)

        try await harness.finishPoll(with: .success(repoGrant))
        #expect(try harness.tokenStore.read() == token)
        #expect(harness.changes == 1)
    }

    @Test func cancellingSignInAgainLeavesTheOldToken() async throws {
        let harness = SignInHarness("again-cancel", tokenStore: InMemoryTokenStore(token: "gho_old"))
        harness.settings.refresh()
        harness.settings.signInAgain()
        await harness.flow.waitUntilPolling(1)

        harness.signIn.cancel()
        await harness.signIn.replaced?.value
        #expect(harness.signIn.phase == .idle)
        #expect(try harness.tokenStore.read() == "gho_old")
        #expect(harness.settings.status == .stored)
        #expect(harness.changes == 0)
    }

    @Test func signInAgainLeavesARunningSignInAlone() async {
        let harness = SignInHarness("again-running", tokenStore: InMemoryTokenStore(token: "gho_old"))
        harness.settings.refresh()
        harness.settings.signInAgain()
        await harness.flow.waitUntilPolling(1)

        // The popover's banner button, pressed while the code is showing.
        harness.settings.signInAgain()
        #expect(harness.flow.requestCount == 1)
        #expect(harness.flow.cancelledPolls == 0)
        #expect(harness.signIn.isInProgress)
    }

    @Test func copyAndOpenGoThroughTheSeams() async {
        let harness = SignInHarness("copy-open")
        // Nothing to copy or open before a code is shown.
        harness.signIn.copyCode()
        harness.signIn.openVerificationPage()
        #expect(harness.pasteboard.copied.isEmpty)
        #expect(harness.opener.opened.isEmpty)

        await harness.startAndWaitForCode()
        #expect(!harness.signIn.codeCopied)
        harness.signIn.copyCode()
        harness.signIn.openVerificationPage()

        #expect(harness.pasteboard.copied == ["WDJB-MJHT"])
        #expect(harness.signIn.codeCopied)
        #expect(harness.opener.opened == [URL(string: "https://github.com/login/device")!])
        harness.signIn.cancel()
    }

    @Test func timeLeftCountsDownToZero() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(SignInModel.timeLeft(until: now.addingTimeInterval(900), now: now) == "15:00")
        #expect(SignInModel.timeLeft(until: now.addingTimeInterval(845.2), now: now) == "14:06")
        #expect(SignInModel.timeLeft(until: now.addingTimeInterval(9), now: now) == "0:09")
        #expect(SignInModel.timeLeft(until: now, now: now) == "0:00")
        #expect(SignInModel.timeLeft(until: now.addingTimeInterval(-30), now: now) == "0:00")
    }

    // MARK: - Errors

    nonisolated static let finalErrors: [DeviceFlowError] = [
        .expiredToken, .accessDenied, .deviceFlowDisabled, .incorrectClientCredentials,
        .incorrectDeviceCode, .unsupportedGrantType, .codeExpired, .unexpectedError(code: "x"),
        .httpStatus(404), .transport("offline"), .decoding("bad"),
    ]

    @Test(arguments: finalErrors)
    func failedCodeRequestShowsTheErrorAndCanStartAgain(error: DeviceFlowError) async throws {
        let harness = SignInHarness("code-error", flow: FakeDeviceFlow(codes: [
            .failure(error), .success(FakeDeviceFlow.authorization()),
        ]))
        harness.signIn.start()
        #expect(harness.signIn.phase == .requestingCode)
        await harness.signIn.running?.value

        #expect(harness.signIn.phase == .failed(message: try #require(error.errorDescription)))
        #expect(!harness.signIn.isInProgress)
        #expect(harness.flow.pollCount == 0)
        #expect(try harness.tokenStore.read() == nil)
        #expect(harness.changes == 0)

        // "Start again" asks for a new code.
        await harness.startAndWaitForCode()
        #expect(harness.flow.requestCount == 2)
        guard case .waiting = harness.signIn.phase else {
            Issue.record("Expected a code, got \(harness.signIn.phase)")
            return
        }
        harness.signIn.cancel()
    }

    @Test(arguments: finalErrors)
    func failedPollShowsTheErrorAndCanStartAgain(error: DeviceFlowError) async throws {
        let harness = SignInHarness("poll-error")
        await harness.startAndWaitForCode()
        try await harness.finishPoll(with: .failure(error))

        #expect(harness.signIn.phase == .failed(message: try #require(error.errorDescription)))
        #expect(try harness.tokenStore.read() == nil)
        #expect(harness.storedSource == nil)
        #expect(harness.changes == 0)

        await harness.startAndWaitForCode()
        try await harness.finishPoll(with: .success(repoGrant))
        #expect(try harness.tokenStore.read() == token)
        #expect(harness.signIn.phase == .idle)
    }

    @Test func keychainRefusingTheTokenEndsTheSignIn() async throws {
        let harness = SignInHarness("save-fails", tokenStore: RefusingStore())
        await harness.startAndWaitForCode()
        try await harness.finishPoll(with: .success(repoGrant))

        #expect(harness.signIn.phase == .failed(message: SignInModel.saveFailedMessage))
        #expect(harness.settings.status != .stored)
        #expect(harness.storedSource == nil)
        #expect(harness.changes == 0)
    }

    // MARK: - Cancel and restart

    @Test func cancelStopsPolling() async throws {
        let harness = SignInHarness("cancel")
        await harness.startAndWaitForCode()
        harness.signIn.cancel()
        await harness.signIn.replaced?.value

        #expect(harness.signIn.phase == .idle)
        #expect(harness.signIn.running == nil)
        #expect(harness.flow.cancelledPolls == 1)
        #expect(try harness.tokenStore.read() == nil)
        #expect(harness.changes == 0)
    }

    @Test func cancelWhileAskingForACodeNeverPolls() async {
        let harness = SignInHarness("cancel-early")
        harness.signIn.start()
        #expect(harness.signIn.phase == .requestingCode)
        harness.signIn.cancel()
        await harness.signIn.replaced?.value

        #expect(harness.signIn.phase == .idle)
        #expect(harness.flow.pollCount == 0)
    }

    @Test func startingAgainCancelsThePreviousSignIn() async throws {
        let first = FakeDeviceFlow.authorization(userCode: "AAAA-1111")
        let second = FakeDeviceFlow.authorization(userCode: "BBBB-2222")
        let harness = SignInHarness("restart", flow: FakeDeviceFlow(codes: [.success(first), .success(second)]))
        await harness.startAndWaitForCode()
        let firstRun = try #require(harness.signIn.running)

        // Cancelling the first poll takes the waiting count to 0, so this
        // returns once the new sign-in polls.
        harness.signIn.start()
        await harness.flow.waitUntilPolling(1)
        try #require(harness.flow.cancelledPolls == 1)
        await firstRun.value

        // The cancelled sign-in left no error behind: the new code shows.
        #expect(harness.signIn.phase == .waiting(
            userCode: "BBBB-2222", verificationURL: second.verificationURL, expiresAt: second.expiresAt
        ))
        #expect(harness.flow.polledCodes == ["AAAA-1111", "BBBB-2222"])

        try await harness.finishPoll(with: .success(repoGrant))
        #expect(try harness.tokenStore.read() == token)
        #expect(harness.changes == 1)
    }

    // MARK: - A grant that arrives after its sign-in was stopped

    // The real flow can return a grant after its task is cancelled, when
    // the cancel lands after its last check. These flows do just that.

    @Test func lateGrantAfterCancelIsNotSaved() async throws {
        let harness = SignInHarness("late-cancel", flow: FakeDeviceFlow(ignoresCancellation: true))
        await harness.startAndWaitForCode()
        harness.signIn.cancel()
        harness.flow.finishPoll(with: .success(repoGrant))
        await harness.signIn.replaced?.value

        #expect(harness.flow.cancelledPolls == 0)
        #expect(harness.signIn.phase == .idle)
        #expect(try harness.tokenStore.read() == nil)
        #expect(harness.storedSource == nil)
        #expect(harness.changes == 0)
    }

    @Test func lateGrantAfterRestartIsNotSavedAndTheNewSignInGoesOn() async throws {
        let first = FakeDeviceFlow.authorization(userCode: "AAAA-1111")
        let second = FakeDeviceFlow.authorization(userCode: "BBBB-2222")
        let harness = SignInHarness("late-restart", flow: FakeDeviceFlow(
            codes: [.success(first), .success(second)], ignoresCancellation: true
        ))
        await harness.startAndWaitForCode()
        let firstRun = try #require(harness.signIn.running)
        harness.signIn.start()
        await harness.flow.waitUntilPolling(2)
        let secondRun = try #require(harness.signIn.running)

        // The first sign-in's poll started first, so it gets this grant.
        harness.flow.finishPoll(with: .success(repoGrant))
        await firstRun.value

        #expect(try harness.tokenStore.read() == nil)
        #expect(harness.storedSource == nil)
        #expect(harness.changes == 0)
        #expect(harness.signIn.running == secondRun)
        #expect(harness.signIn.phase == .waiting(
            userCode: "BBBB-2222", verificationURL: second.verificationURL, expiresAt: second.expiresAt
        ))

        let secondGrant = AccessGrant(accessToken: "gho_second", scopes: ["repo"])
        try await harness.finishPoll(with: .success(secondGrant))
        #expect(try harness.tokenStore.read() == "gho_second")
        #expect(harness.storedSource == "signIn")
        #expect(harness.changes == 1)
        #expect(harness.signIn.phase == .idle)
    }

    @Test func lateGrantAfterAPastedTokenDoesNotReplaceIt() async throws {
        let harness = SignInHarness("late-paste", flow: FakeDeviceFlow(ignoresCancellation: true))
        await harness.startAndWaitForCode()
        harness.settings.input = "ghp_pasted"
        harness.settings.save()
        await harness.reload?.value
        harness.flow.finishPoll(with: .success(repoGrant))
        await harness.signIn.replaced?.value
        await harness.reload?.value

        #expect(try harness.tokenStore.read() == "ghp_pasted")
        #expect(harness.settings.tokenSource == .pasted)
        #expect(harness.storedSource == "pasted")
        #expect(harness.changes == 1)
        #expect(harness.factory.tokens == ["ghp_pasted"])
        #expect(harness.signIn.phase == .idle)
    }

    // MARK: - Verification page

    nonisolated static let hostileVerificationURLs = [
        "file:///System/Applications/Calculator.app",
        "http://github.com/login/device",
        "https://evil.example/login/device",
        "x-apple.systempreferences:com.apple.preference.security",
        "https://github.com@evil.example/login/device",
        "https://gist.github.com/login/device",
    ]

    @Test(arguments: hostileVerificationURLs)
    func codeWithAPageOffGitHubEndsTheSignInAndOpensNothing(url: String) async throws {
        let authorization = FakeDeviceFlow.authorization(verificationURL: try #require(URL(string: url)))
        let harness = SignInHarness("hostile-url", flow: FakeDeviceFlow(codes: [.success(authorization)]))
        harness.signIn.start()
        let running = try #require(harness.signIn.running)
        // Should the code ever show, press Open and Copy as the user would,
        // then cancel, so the test fails instead of waiting on the poll.
        let user = Task {
            await harness.flow.waitUntilPolling(1)
            guard !Task.isCancelled else { return }
            harness.signIn.openVerificationPage()
            harness.signIn.copyCode()
            harness.signIn.cancel()
        }
        await running.value

        #expect(harness.signIn.phase == .failed(
            message: try #require(DeviceFlowError.untrustedVerificationURL.errorDescription)
        ))
        harness.signIn.openVerificationPage()
        harness.signIn.copyCode()
        user.cancel()
        await user.value
        #expect(harness.opener.opened.isEmpty)
        #expect(harness.pasteboard.copied.isEmpty)
        #expect(harness.flow.pollCount == 0)
    }

    @Test func closingSettingsAndThePopoverKeepsPolling() async throws {
        let harness = SignInHarness("close")
        harness.settings.refresh()
        await harness.startAndWaitForCode()

        // What the popover does as settings closes, the popover closes and
        // opens again, and settings opens again.
        harness.settings.popoverOpened(settingsShowing: false)
        harness.settings.refresh()
        harness.settings.popoverOpened(settingsShowing: true)

        #expect(harness.flow.cancelledPolls == 0)
        guard case .waiting = harness.signIn.phase else {
            Issue.record("Expected the code to still show, got \(harness.signIn.phase)")
            return
        }

        // The token arrives with nothing showing: it is saved and the store reloads.
        try await harness.finishPoll(with: .success(repoGrant))
        #expect(try harness.tokenStore.read() == token)
        #expect(harness.pullRequests.tokenState == .present)
    }

    // MARK: - Scopes

    @Test(arguments: [["public_repo"], [], ["read:org", "gist"]])
    func fewerScopesThanRepoStillSavesTheToken(scopes: [String]) async throws {
        let harness = SignInHarness("scopes")
        await harness.startAndWaitForCode()
        try await harness.finishPoll(with: .success(AccessGrant(accessToken: token, scopes: scopes)))

        #expect(try harness.tokenStore.read() == token)
        #expect(harness.settings.tokenSource == .signInWithoutRepo)
        #expect(harness.storedSource == "signInWithoutRepo")
        #expect(harness.pullRequests.tokenState == .present)

        // Remembered: settings says so again after a restart reads it back.
        let reopened = SettingsViewModel(store: harness.tokenStore, defaults: harness.testDefaults.defaults)
        reopened.refresh()
        #expect(reopened.tokenSource == .signInWithoutRepo)
        #expect(SettingsMessages.missingRepoScope.contains("private repositories"))
    }

    // MARK: - Sign out

    @Test func signOutRemovesTheTokenAndClearsTheList() async throws {
        let harness = SignInHarness("sign-out")
        harness.factory.client.respond(.reviewRequested, with: [makePullRequest(id: "a")])
        await harness.startAndWaitForCode()
        try await harness.finishPoll(with: .success(repoGrant))
        #expect(harness.pullRequests.reviewRequestedCount == 1)

        harness.settings.remove()
        await harness.reload?.value

        #expect(try harness.tokenStore.read() == nil)
        #expect(harness.storedSource == nil)
        #expect(harness.settings.status == .notStored)
        #expect(harness.settings.tokenSource == nil)
        #expect(harness.signIn.phase == .idle)
        #expect(harness.changes == 2)
        #expect(harness.pullRequests.tokenState == .missing)
        #expect(harness.pullRequests.states.isEmpty)
        #expect(harness.pullRequests.reviewRequestedCount == nil)
    }

    // MARK: - Pasted token

    @Test func pastedTokenStillWorksAndIsLabelled() async throws {
        let harness = SignInHarness("pasted")
        harness.settings.refresh()
        harness.settings.input = "  ghp_pasted \n"
        harness.settings.save()
        await harness.reload?.value

        #expect(try harness.tokenStore.read() == "ghp_pasted")
        #expect(harness.settings.status == .stored)
        #expect(harness.settings.tokenSource == .pasted)
        #expect(harness.storedSource == "pasted")
        #expect(!harness.defaultsContain("ghp_pasted"))
        #expect(harness.changes == 1)
        #expect(harness.factory.tokens == ["ghp_pasted"])
        #expect(harness.flow.requestCount == 0)

        harness.settings.remove()
        await harness.reload?.value
        #expect(try harness.tokenStore.read() == nil)
        #expect(harness.storedSource == nil)
        #expect(harness.pullRequests.tokenState == .missing)
    }

    @Test func pastingWhileSigningInCancelsTheSignIn() async throws {
        let harness = SignInHarness("paste-during")
        await harness.startAndWaitForCode()
        harness.settings.input = "ghp_pasted"
        harness.settings.save()
        await harness.signIn.replaced?.value

        #expect(harness.flow.cancelledPolls == 1)
        #expect(harness.signIn.phase == .idle)
        #expect(try harness.tokenStore.read() == "ghp_pasted")
        #expect(harness.settings.tokenSource == .pasted)
    }

    @Test func tokenWithNoSourceRecordedIsAPastedToken() throws {
        // A token pasted before this version has no source in defaults.
        let testDefaults = TestDefaults("sign-in-legacy")
        let store = InMemoryTokenStore(token: "ghp_old")
        let settings = SettingsViewModel(store: store, defaults: testDefaults.defaults)
        settings.refresh()
        #expect(settings.tokenSource == .pasted)

        testDefaults.defaults.set("something-else", forKey: TokenSource.defaultsKey)
        settings.refresh()
        #expect(settings.tokenSource == .pasted)

        testDefaults.defaults.set("signIn", forKey: TokenSource.defaultsKey)
        settings.refresh()
        #expect(settings.tokenSource == .signIn)

        // A source left behind with no token labels nothing.
        try store.delete()
        settings.refresh()
        #expect(settings.status == .notStored)
        #expect(settings.tokenSource == nil)
    }
}

// MARK: - Wiring

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SignInWiringTests {
    let testDefaults = TestDefaults("sign-in-wiring")

    @Test func liveUsesTheSignInServicesItIsGiven() {
        let flow = FakeDeviceFlow()
        let opener = FakeURLOpener()
        let pasteboard = FakePasteboard()
        let model = AppModel(mode: .live, live: .fakes(
            defaults: testDefaults, deviceFlow: flow, urlOpener: opener, pasteboard: pasteboard
        ))
        #expect(model.settings.signIn.flow as? FakeDeviceFlow === flow)
        #expect(model.settings.signIn.urlOpener as? FakeURLOpener === opener)
        #expect(model.settings.signIn.pasteboard as? FakePasteboard === pasteboard)
        // Built only: nothing asked GitHub for a code.
        #expect(flow.requestCount == 0)
    }

    @Test func nonLiveModesNeverStartARealDeviceFlow() async throws {
        var modes: [LaunchMode] = [.testHost]
        #if DEBUG
        modes.append(.debugFakeData(reviewCount: 1))
        #endif
        for mode in modes {
            let flow = FakeDeviceFlow()
            let opener = FakeURLOpener()
            let pasteboard = FakePasteboard()
            let model = AppModel(mode: mode, live: .fakes(
                defaults: testDefaults, deviceFlow: flow, urlOpener: opener, pasteboard: pasteboard
            ))
            let signIn = model.settings.signIn
            // Required: a sign-in started with the live fake would wait forever.
            try #require(signIn.flow is InertDeviceFlow)
            #expect(signIn.urlOpener is InertURLOpener)
            #expect(signIn.pasteboard is InertPasteboard)

            signIn.start()
            await signIn.running?.value
            #expect(signIn.phase == .failed(message: DeviceFlowError.transport(InertDeviceFlow.message).localizedDescription))
            #expect(flow.requestCount == 0)
            #expect(opener.opened.isEmpty)
            #expect(pasteboard.copied.isEmpty)
        }
    }

    @Test func theAppModelSavesAGrantInItsOwnTokenStore() throws {
        // The test host's own wiring, with an in-memory store: a granted
        // token goes to the same store a pasted one does.
        let model = AppModel(mode: .testHost, live: .fakes(defaults: testDefaults))
        try model.settings.signIn.onGrant(repoGrant)
        #expect(try model.tokenStore.read() == token)
        #expect(model.settings.status == .stored)
        #expect(model.settings.tokenSource == .signIn)
    }
}
