import Foundation
import Testing
@testable import PRBar

private func results(_ pullRequests: [PullRequest], partial: Bool = false) -> SearchResults {
    SearchResults(
        pullRequests: pullRequests,
        partialErrors: partial ? [PartialError(type: "FORBIDDEN", message: "SAML")] : []
    )
}

private func review(_ ids: String...) -> SearchResults {
    results(ids.map { makePullRequest(id: $0) })
}

private func authored(_ statuses: KeyValuePairs<String, CIStatus>, partial: Bool = false) -> SearchResults {
    results(statuses.map { makePullRequest(id: $0.key, ciStatus: $0.value) }, partial: partial)
}

private extension [PullRequestNotification] {
    var summary: [String] { map(\.id) }
}

struct NotificationTrackerTests {
    // MARK: - Baseline

    @Test func firstLoadOnlySetsTheBaseline() {
        var tracker = NotificationTracker()
        let posted = tracker.update(reviewRequested: review("r1", "r2"), authored: authored(["a1": .failure]))
        #expect(posted.isEmpty)
        #expect(tracker.reviewRequested == ["r1", "r2"])
        #expect(tracker.failingChecks == ["a1"])
    }

    @Test func nothingChangedNotifiesNothing() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: review("r1"), authored: authored(["a1": .success]))
        #expect(tracker.update(reviewRequested: review("r1"), authored: authored(["a1": .success])).isEmpty)
    }

    @Test func resetMakesTheNextLoadABaselineAgain() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: review("r1"), authored: authored(["a1": .success]))
        tracker = NotificationTracker()
        let posted = tracker.update(reviewRequested: review("r1", "r2"), authored: authored(["a1": .failure]))
        #expect(posted.isEmpty)
    }

    // MARK: - Failed sections

    @Test func aFailedLoadBeforeTheFirstSuccessSetsNoBaseline() {
        var tracker = NotificationTracker()
        #expect(tracker.update(reviewRequested: nil, authored: nil).isEmpty)
        #expect(tracker.reviewRequested == nil)
        #expect(tracker.failingChecks == nil)
        // The first success is still only a baseline.
        #expect(tracker.update(reviewRequested: review("r1"), authored: authored(["a1": .failure])).isEmpty)
    }

    @Test func aFailedLoadKeepsTheBaselineAndNotifiesNothing() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: review("r1"), authored: authored(["a1": .failure]))
        let before = tracker
        #expect(tracker.update(reviewRequested: nil, authored: nil).isEmpty)
        #expect(tracker == before)
        // The same lists after the failure: nothing is new.
        #expect(tracker.update(reviewRequested: review("r1"), authored: authored(["a1": .failure])).isEmpty)
    }

    @Test func oneSectionFailingLeavesItsBaselineWhileTheOtherNotifies() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: review("r1"), authored: authored(["a1": .success]))

        // Review requests fail; authored loads with a new failure.
        let posted = tracker.update(reviewRequested: nil, authored: authored(["a1": .failure]))
        #expect(posted.summary == ["checksFailed-a1"])
        #expect(tracker.reviewRequested == ["r1"])

        // Authored fails; review requests load with a new one.
        let next = tracker.update(reviewRequested: review("r1", "r2"), authored: nil)
        #expect(next.summary == ["reviewRequested-r2"])
        #expect(tracker.failingChecks == ["a1"])
    }

    @Test func aSectionFirstLoadingLaterOnlySetsItsBaseline() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: review("r1"), authored: nil)
        let posted = tracker.update(reviewRequested: review("r1"), authored: authored(["a1": .failure]))
        #expect(posted.isEmpty)
        #expect(tracker.failingChecks == ["a1"])
    }

    // MARK: - Review requests

    @Test func aNewReviewRequestNotifies() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: review("r1"), authored: nil)
        let posted = tracker.update(reviewRequested: review("r2", "r1", "r3"), authored: nil)
        #expect(posted.summary == ["reviewRequested-r2", "reviewRequested-r3"])
        #expect(posted.allSatisfy { $0.kind == .reviewRequested })
    }

    @Test func aReviewRequestThatLeavesAndComesBackNotifiesAgain() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: review(), authored: nil)
        #expect(tracker.update(reviewRequested: review("r1"), authored: nil).summary == ["reviewRequested-r1"])
        #expect(tracker.update(reviewRequested: review("r1"), authored: nil).isEmpty)
        #expect(tracker.update(reviewRequested: review(), authored: nil).isEmpty)
        #expect(tracker.update(reviewRequested: review("r1"), authored: nil).summary == ["reviewRequested-r1"])
    }

    @Test func ciStatusInReviewRequestsNeverNotifiesAFailure() {
        var tracker = NotificationTracker()
        let pr = makePullRequest(id: "r1", ciStatus: .success)
        _ = tracker.update(reviewRequested: results([pr]), authored: nil)
        let failing = makePullRequest(id: "r1", ciStatus: .failure)
        #expect(tracker.update(reviewRequested: results([failing]), authored: nil).isEmpty)
    }

    // MARK: - Failed checks

    @Test func checksChangingToFailureNotify() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: nil, authored: authored(["a1": .success, "a2": .pending, "a3": .none]))
        let posted = tracker.update(reviewRequested: nil, authored: authored(["a1": .failure, "a2": .failure, "a3": .pending]))
        #expect(posted.summary == ["checksFailed-a1", "checksFailed-a2"])
        #expect(posted.allSatisfy { $0.kind == .checksFailed })
    }

    @Test func checksThatStayFailedNotifyOnce() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: nil, authored: authored(["a1": .pending]))
        #expect(tracker.update(reviewRequested: nil, authored: authored(["a1": .failure])).summary == ["checksFailed-a1"])
        #expect(tracker.update(reviewRequested: nil, authored: authored(["a1": .failure])).isEmpty)
        #expect(tracker.update(reviewRequested: nil, authored: authored(["a1": .failure])).isEmpty)
    }

    @Test func checksFailingAgainAfterPassingNotifyAgain() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: nil, authored: authored(["a1": .failure]))
        #expect(tracker.update(reviewRequested: nil, authored: authored(["a1": .pending])).isEmpty)
        #expect(tracker.update(reviewRequested: nil, authored: authored(["a1": .failure])).summary == ["checksFailed-a1"])
    }

    @Test func aFailingAuthoredPullRequestAtLaunchDoesNotNotify() {
        var tracker = NotificationTracker()
        #expect(tracker.update(reviewRequested: nil, authored: authored(["a1": .failure])).isEmpty)
        #expect(tracker.update(reviewRequested: nil, authored: authored(["a1": .failure])).isEmpty)
    }

    @Test func aNewAuthoredPullRequestThatAlreadyFailedNotifies() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: nil, authored: authored(["a1": .success]))
        let posted = tracker.update(reviewRequested: nil, authored: authored(["a1": .success, "a2": .failure]))
        #expect(posted.summary == ["checksFailed-a2"])
    }

    // MARK: - Partial results

    @Test func partialResultsDoNotDropHiddenReviewRequests() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: review("r1", "r2"), authored: nil)
        // r2 is hidden this time: it isn't taken as having left.
        let partial = results([makePullRequest(id: "r1"), makePullRequest(id: "r3")], partial: true)
        #expect(tracker.update(reviewRequested: partial, authored: nil).summary == ["reviewRequested-r3"])
        #expect(tracker.reviewRequested == ["r1", "r2", "r3"])
        // Shown again: no second notification.
        #expect(tracker.update(reviewRequested: review("r1", "r2", "r3"), authored: nil).isEmpty)
    }

    @Test func partialResultsUpdateTheChecksTheyShow() {
        var tracker = NotificationTracker()
        _ = tracker.update(reviewRequested: nil, authored: authored(["a1": .failure, "a2": .failure]))
        // a1 shows as passing, a2 is hidden.
        _ = tracker.update(reviewRequested: nil, authored: authored(["a1": .success], partial: true))
        #expect(tracker.failingChecks == ["a2"])
        let posted = tracker.update(reviewRequested: nil, authored: authored(["a1": .failure, "a2": .failure]))
        #expect(posted.summary == ["checksFailed-a1"])
    }

    // MARK: - Content

    @Test func reviewRequestContent() {
        let pr = makePullRequest(id: "PR_1", number: 42, repository: "octo/app")
        let notification = PullRequestNotification(.reviewRequested, pr)
        #expect(notification.title == "Review requested")
        #expect(notification.body == "octo/app#42: PR PR_1")
        #expect(notification.url == URL(string: "https://github.com/octo/app/pull/42")!)
        #expect(notification.id == "reviewRequested-PR_1")
    }

    @Test func checksFailedContent() {
        let pr = makePullRequest(id: "PR_2", number: 7, repository: "octo/lib", ciStatus: .failure)
        let notification = PullRequestNotification(.checksFailed, pr)
        #expect(notification.title == "Checks failed")
        #expect(notification.body == "octo/lib#7: PR PR_2")
        #expect(notification.url == URL(string: "https://github.com/octo/lib/pull/7")!)
        #expect(notification.id == "checksFailed-PR_2")
    }

    // MARK: - Clicks

    @Test func clickingOpensThePullRequestURL() {
        let pr = makePullRequest(id: "PR_1", number: 42, repository: "octo/app")
        let notification = PullRequestNotification(.reviewRequested, pr)
        var opened: [URL] = []
        NotificationClick.handle(userInfo: notification.userInfo) { opened.append($0) }
        #expect(opened == [URL(string: "https://github.com/octo/app/pull/42")!])
    }

    @Test func clickWithoutAWebURLOpensNothing() {
        var opened: [URL] = []
        NotificationClick.handle(userInfo: [:]) { opened.append($0) }
        NotificationClick.handle(userInfo: ["url": "file:///etc/passwd"]) { opened.append($0) }
        NotificationClick.handle(userInfo: ["url": 3]) { opened.append($0) }
        #expect(opened.isEmpty)
    }
}
