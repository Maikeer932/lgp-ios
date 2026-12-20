import XCTest
@testable import LiuguangPlayer

final class StartupGuardTests: XCTestCase {
    func testUpstreamBudgetPrecedesFallbackAndLeavesTimeForDirect() {
        let proxy = PlaybackStartupPolicy.proxyDeadlineNs
        XCTAssertEqual(PlaybackStartupPolicy.upstreamTimeoutMs, 6500)
        XCTAssertGreaterThan(proxy, UInt64(PlaybackStartupPolicy.upstreamTimeoutMs) * 1_000_000)
        XCTAssertEqual(PlaybackStartupPolicy.diagnosticDeadlineNs, 15_000_000_000)
        XCTAssertGreaterThanOrEqual(PlaybackStartupPolicy.diagnosticDeadlineNs - proxy, 6_500_000_000)
    }

    func testDirectStartPreservesResumeAndWatchPartyWithoutRewindingTwice() {
        for room in [true, false] {
            let start = ResumeOffsetPolicy.effectiveStartSeconds(
                resumePositionTicks: 1_000_000_000, isJoiningWatchRoom: room
            )
            let direct = PlaybackStartupPolicy.directStart(initial: start, position: 0, started: false, seek: nil)
            XCTAssertEqual(direct, room ? 100 : 97)
        }
    }

    func testDirectStartHonorsZeroSeekAndPositionAfterPlayback() {
        XCTAssertEqual(PlaybackStartupPolicy.directStart(initial: 90, position: 97, started: false, seek: 0), 0)
        XCTAssertEqual(PlaybackStartupPolicy.directStart(initial: 90, position: 97, started: true, seek: 0.5), 0.5)
        XCTAssertEqual(PlaybackStartupPolicy.directStart(initial: 90, position: 97, started: true, seek: nil), 97)
        XCTAssertEqual(PlaybackStartupPolicy.directStart(initial: 90, position: 0, started: true, seek: nil), 0)
    }
}
