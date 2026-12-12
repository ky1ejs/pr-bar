import AppKit
import Testing
@testable import PRBar

@MainActor
struct SleepStateTests {
    @Test func followsSleepAndWake() {
        let center = NotificationCenter()
        let state = SleepState()
        state.start(center: center)
        #expect(!state.isAsleep)

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(state.isAsleep)

        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(!state.isAsleep)
    }

    @Test func startingTwiceWatchesOnce() {
        let center = NotificationCenter()
        let state = SleepState()
        state.start(center: center)
        state.start(center: center)

        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(state.isAsleep)
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(!state.isAsleep)
    }
}

struct RenewalOutcomeTests {
    @Test func descriptionHidesTheToken() {
        let outcome = RenewalOutcome.renewed("gho_secret")
        #expect(!String(describing: outcome).contains("gho_secret"))
        #expect(!String(reflecting: outcome).contains("gho_secret"))
        #expect(!"\(outcome)".contains("gho_secret"))
        var dumped = ""
        dump(outcome, to: &dumped)
        #expect(!dumped.contains("gho_secret"))
    }
}
