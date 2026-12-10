import Foundation
import Testing
@testable import PRBar

/// The node count has to survive the whole path from the client's result
/// through the store to the tracker, not just the tracker on its own.
@MainActor
struct NodeCountPathTests {
    private func page(_ range: Range<Int>, nodeCount: Int) -> SearchResults {
        SearchResults(
            pullRequests: range.map { makePullRequest(id: "r\($0)") },
            partialErrors: [PartialError(type: "FORBIDDEN", message: "SAML")],
            nodeCount: nodeCount
        )
    }

    @Test func fullPageWithNullNodesNotifiesOnlyTheNewRequest() async {
        let factory = ClientFactory()
        let center = FakeNotificationCenter()
        let testDefaults = TestDefaults("node-count")
        let notifications = NotificationsModel(center: center, defaults: testDefaults.defaults)
        let store = PullRequestStore(
            tokenStore: InMemoryTokenStore(token: "ghp_test"),
            makeClient: factory.make,
            observer: notifications
        )
        let size = GitHubClient.pageSize

        // 46 pull requests and 4 null nodes: a full page of 50 nodes.
        let sequence = [0..<46, 1..<47, 0..<46]
        for range in sequence {
            factory.client.respond(.reviewRequested, with: .success(page(range, nodeCount: size)))
            await store.refresh()
            await notifications.pendingWork?.value
        }
        #expect(center.posted.map(\.id) == ["reviewRequested-r46"])
    }
}
