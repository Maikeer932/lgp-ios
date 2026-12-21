import XCTest
@testable import LiuguangPlayer

final class PlaybackPrewarmerTests: XCTestCase {
    private let profile = ServerProfile(id: "gallery", name: "test", urls: ["https://a.example", "https://b.example"], accessToken: "test", userId: "u")

    func testImmediatePlaybackDoesNotWaitForSpeculativeRead() async {
        let warm = PlaybackPrewarmer()
        let expected = PlaybackInfoResponse(playSessionId: "original")
        warm.begin(itemId: "1", server: profile, fetch: {
            try await Task.sleep(nanoseconds: 20_000_000)
            return expected
        }, prewarmHead: { _ in XCTFail("No speculative read on handoff") })
        warm.begin(itemId: "1", server: profile, fetch: {
            XCTFail("Duplicate metadata request")
            return PlaybackInfoResponse()
        }, prewarmHead: { _ in XCTFail() })
        let start = ProcessInfo.processInfo.systemUptime
        let hit = await warm.consumePrewarmedPlayback(itemId: "1", server: profile)
        XCTAssertEqual(hit, expected)
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1.5)
        let second = await warm.consumePrewarmedPlayback(itemId: "1", server: profile)
        XCTAssertNil(second)
    }

    func testNoReuseAfterLineAccountTokenChangeExpiryOrCancellation() async {
        var clock: TimeInterval = 0
        let warm = PlaybackPrewarmer(now: { clock })
        for change in 0...5 {
            var next = profile
            warm.begin(itemId: "1", server: profile, fetch: { PlaybackInfoResponse() }, prewarmHead: { _ in XCTFail() })
            switch change {
            case 0: next.activeUrlIndex = 1
            case 1: next.userId = "other"
            case 2: next.accessToken = "other"
            case 3: next.id = "other"
            case 4: clock += 90
            default: warm.cancelDetailPrewarm(itemId: "1")
            }
            let hit = await warm.consumePrewarmedPlayback(itemId: "1", server: next)
            XCTAssertNil(hit)
        }
    }

    func testPrewarmStartsAfterShortDwellAndHandoffKeepsMetadata() async {
        let warm = PlaybackPrewarmer()
        let ready = expectation(description: "head started")
        warm.begin(itemId: "dwell", server: profile, fetch: {
            PlaybackInfoResponse(playSessionId: "warm")
        }, prewarmHead: { _ in ready.fulfill() })
        await fulfillment(of: [ready], timeout: 1)
        let hit = await warm.consumePrewarmedPlayback(itemId: "dwell", server: profile)
        XCTAssertEqual(hit?.playSessionId, "warm")
    }

    func testResumeWindowUsesRewindAndStaysInsideFile() {
        let mb: Int64 = 1_048_576
        let tick: Int64 = 10_000_000
        let range = ResumeWarmRange.plan(total: 100 * mb, ticks: 53 * tick, duration: 100 * tick)
        XCTAssertEqual(range?.lowerBound, 50 * mb - mb / 2)
        XCTAssertEqual(range?.upperBound, 50 * mb + mb / 2 - 1)
        XCTAssertNil(ResumeWarmRange.plan(total: nil, ticks: 53 * tick, duration: 100 * tick))
        XCTAssertNil(ResumeWarmRange.plan(total: 100 * mb, ticks: 1, duration: 100 * tick))
        XCTAssertNil(ResumeWarmRange.plan(total: 100 * mb, ticks: 53 * tick, duration: 0))
        XCTAssertNil(ResumeWarmRange.plan(total: 100 * mb, ticks: 100 * tick, duration: 100 * tick))
    }
}
