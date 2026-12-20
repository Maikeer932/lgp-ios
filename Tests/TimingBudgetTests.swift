import XCTest
@testable import LiuguangPlayer

final class TimingBudgetTests: XCTestCase {
    private func isolatedDefaults() -> UserDefaults {
        let suite = "TimingBudgetTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testPriorityAndWindowAcrossRestarts() {
        let defaults = isolatedDefaults()
        let budget = TimingBudget(defaults: defaults)
        for kind in ["IOSDetailPushTiming", "IOSSeekTiming"] {
            XCTAssertTrue(budget.reserve(kind, now: 100))
            XCTAssertFalse(budget.reserve(kind, now: 101))
        }
        for _ in 0..<14 { XCTAssertTrue(budget.reserve("IOSStartupTiming", now: 110)) }
        let reopened = TimingBudget(defaults: defaults)
        XCTAssertFalse(reopened.reserve("IOSStartupTiming", now: 111))
        for _ in 0..<4 { XCTAssertTrue(reopened.reserve("IOSPlaybackError", now: 112)) }
        XCTAssertFalse(reopened.reserve("IOSPlaybackError", now: 3699))
        XCTAssertTrue(reopened.reserve("IOSStartupTiming", now: 3700))
        XCTAssertTrue(reopened.reserve("IOSPlaybackError", now: 3700))
        XCTAssertFalse(reopened.reserve("IOSPlaybackError", now: 3700))
    }

    func testServerLimitSuppressesNewUploadsUntilWindowExpires() {
        let defaults = isolatedDefaults()
        TimingBudget(defaults: defaults).recordRateLimit(now: 200)
        let reopened = TimingBudget(defaults: defaults)
        XCTAssertFalse(reopened.reserve("IOSStartupTiming", now: 201))
        XCTAssertFalse(reopened.reserve("IOSPlaybackError", now: 3799))
        XCTAssertTrue(reopened.reserve("IOSPlaybackError", now: 3800))
    }
}
