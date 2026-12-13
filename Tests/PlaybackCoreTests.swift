import XCTest
@testable import LiuguangPlayer

final class PlaybackCoreTests: XCTestCase {
    func testDeviceNameReturnsHardwareModelIdentifier() {
        let store = SessionStore(
            userDefaults: UserDefaults(suiteName: "test_device_name_\(UUID().uuidString)")!,
            keychain: InMemoryTokenStore()
        )
        let name = store.deviceName
        XCTAssertNotEqual(name, "iPhone", "deviceName 不应退化为泛称 iPhone，实际为：\(name)")
        let regex = try! NSRegularExpression(pattern: #"^(iPhone|iPad)\d+,\d+$"#)
        let range = NSRange(name.startIndex..., in: name)
        XCTAssertNotNil(regex.firstMatch(in: name, range: range), "deviceName 应符合硬件型号格式，实际为：\(name)")

        // 验证环境回退逻辑
        let fallback = SessionStore.resolveHardwareModelIdentifier(environment: ["SIMULATOR_MODEL_IDENTIFIER": "iPhone17,1"])
        XCTAssertTrue(fallback == "iPhone17,1" || regex.firstMatch(in: fallback, range: NSRange(fallback.startIndex..., in: fallback)) != nil)
    }

    func testEmbyDeviceProfileForMpv() {
        let profile = EmbyDeviceProfile.forMpv()
        XCTAssertEqual(profile.maxStreamingBitrate, 140_000_000)
        XCTAssertEqual(profile.directPlayProfiles.count, 1)
        XCTAssertTrue(profile.directPlayProfiles[0].container.contains("mkv"))
        XCTAssertTrue(profile.directPlayProfiles[0].videoCodec.contains("hevc"))
        XCTAssertEqual(profile.transcodingProfiles.first?.protocolType, "hls")
        XCTAssertEqual(profile.subtitleProfiles.count, 14)
    }

    func testPlaybackStreamResolverDirectAndTranscode() {
        let directSource = MediaSource(
            id: "ms1",
            supportsDirectPlay: true,
            supportsDirectStream: true,
            supportsTranscoding: true,
            directStreamUrl: nil,
            transcodingUrl: "/Videos/93715/master.m3u8?MediaSourceId=ms1"
        )
        let directRes = PlaybackStreamResolver.resolve(
            baseUrl: "https://emby.example.com/",
            itemId: "93715",
            mediaSource: directSource,
            playSessionId: "ps1",
            token: "tok123",
            startTimeTicks: 300_000_000
        )
        XCTAssertFalse(directRes.isTranscoding)
        XCTAssertTrue(directRes.url.contains("/Videos/93715/stream?static=true"))
        XCTAssertTrue(directRes.url.contains("MediaSourceId=ms1"))
        XCTAssertTrue(directRes.url.contains("api_key=tok123"))

        let transcodeSource = MediaSource(
            id: "ms2",
            supportsDirectPlay: false,
            supportsDirectStream: false,
            supportsTranscoding: true,
            transcodingUrl: "/Videos/93715/master.m3u8?MediaSourceId=ms2"
        )
        let transRes = PlaybackStreamResolver.resolve(
            baseUrl: "https://emby.example.com",
            itemId: "93715",
            mediaSource: transcodeSource,
            playSessionId: "ps2",
            token: "tok123",
            startTimeTicks: 600_000_000
        )
        XCTAssertTrue(transRes.isTranscoding)
        XCTAssertTrue(transRes.url.contains("StartTimeTicks=600000000"))
        XCTAssertTrue(transRes.url.contains("api_key=tok123"))
    }

    func testResumeOffsetAndReadaheadAnd403RetryPolicies() {
        // 续播退 3 秒，不小于 0；一起看进房不退
        XCTAssertEqual(ResumeOffsetPolicy.effectiveStartSeconds(resumePositionTicks: 100_000_000), 7.0, accuracy: 0.01)
        XCTAssertEqual(ResumeOffsetPolicy.effectiveStartSeconds(resumePositionTicks: 20_000_000), 0.0, accuracy: 0.01)
        XCTAssertEqual(ResumeOffsetPolicy.effectiveStartSeconds(resumePositionTicks: 100_000_000, isJoiningWatchRoom: true), 10.0, accuracy: 0.01)

        // 预读策略 0 -> 5
        XCTAssertEqual(PlaybackReadaheadPolicy.initialReadaheadSecs(startPositionSec: 0), "5")
        XCTAssertEqual(PlaybackReadaheadPolicy.initialReadaheadSecs(startPositionSec: 12), "0")
        XCTAssertEqual(PlaybackReadaheadPolicy.steadyStateReadaheadSecs(maxCacheEnabled: false), "5")
        XCTAssertEqual(PlaybackReadaheadPolicy.steadyStateReadaheadSecs(maxCacheEnabled: true), "3600")

        // 403 只重试一次
        XCTAssertTrue(Http403RetryPolicy.shouldRetryAfterEndFileError(lastUpstreamStatusCode: 403, alreadyRetried: false))
        XCTAssertFalse(Http403RetryPolicy.shouldRetryAfterEndFileError(lastUpstreamStatusCode: 403, alreadyRetried: true))
        XCTAssertFalse(Http403RetryPolicy.shouldRetryAfterEndFileError(lastUpstreamStatusCode: 500, alreadyRetried: false))
    }

    func testProgressReportPolicyCadenceAndCoalescing() {
        let policy = ProgressReportPolicy()
        XCTAssertTrue(policy.shouldReportPeriodic(nowMs: 1_000))
        XCTAssertFalse(policy.shouldReportPeriodic(nowMs: 25_000))
        XCTAssertTrue(policy.shouldReportPeriodic(nowMs: 31_000))

        // 1 秒内事件合并
        XCTAssertFalse(policy.shouldReportEvent(nowMs: 31_500))
        XCTAssertTrue(policy.shouldReportEvent(nowMs: 32_100))
    }

    func testLongPressSpeedNewPolicy() {
        // 档位 1.5 / 2.0 / 3.0，默认起点 2.0，左右拖 56pt 换一档
        XCTAssertEqual(LongPressSpeedPolicy.resolvedSpeed(preferredSpeed: 2.0, horizontalDragPt: 0), 2.0)
        XCTAssertEqual(LongPressSpeedPolicy.resolvedSpeed(preferredSpeed: 2.0, horizontalDragPt: -56), 1.5)
        XCTAssertEqual(LongPressSpeedPolicy.resolvedSpeed(preferredSpeed: 2.0, horizontalDragPt: -140), 1.5)
        XCTAssertEqual(LongPressSpeedPolicy.resolvedSpeed(preferredSpeed: 2.0, horizontalDragPt: 56), 3.0)
        XCTAssertEqual(LongPressSpeedPolicy.resolvedSpeed(preferredSpeed: 1.5, horizontalDragPt: 0), 1.5)
        XCTAssertEqual(LongPressSpeedPolicy.resolvedSpeed(preferredSpeed: 1.5, horizontalDragPt: 56), 2.0)
        XCTAssertEqual(LongPressSpeedPolicy.resolvedSpeed(preferredSpeed: 1.5, horizontalDragPt: 112), 3.0)
        // 受本次播放最高流畅倍速限制
        XCTAssertEqual(LongPressSpeedPolicy.resolvedSpeed(preferredSpeed: 2.0, horizontalDragPt: 60, maxSmoothSpeed: 2.0), 2.0)
    }

    func testHttpHeaderFieldsPreservesCommaInDeviceName() {
        let authHeader = EmbyAuthHeader.build(
            device: "iPhone17,1",
            deviceId: "dev-test-1",
            version: "0.5.0",
            token: "tok-abc"
        )
        let expectedLine = "X-Emby-Authorization: \(authHeader)"
        guard let headers = MpvHeaderPropertyHelper.testRoundTripSingleHttpHeader(expectedLine) else {
            XCTFail("MpvHeaderPropertyHelper.testRoundTripSingleHttpHeader failed")
            return
        }
        XCTAssertEqual(headers.count, 1, "带逗号的 Device 头必须保持为完整 1 行，实际被拆成 \(headers.count) 行")
        XCTAssertEqual(headers.first, expectedLine)
        XCTAssertTrue(headers.first?.contains("Device=\"iPhone17,1\"") == true)
    }

    func testMpvQuitAndDestroyReducesActiveInstanceCountToZero() {
        let before = MpvLifecycleTracker.activeCount
        XCTAssertTrue(MpvLifecycleTracker.testQuitLifecycleRoundTrip(), "mpv quit 应在 3 秒内触发 MPV_EVENT_SHUTDOWN 并完成销毁")
        XCTAssertEqual(MpvLifecycleTracker.activeCount, before, "销毁后全局存活 mpv 实例计数必须恢复原值")
    }
}
