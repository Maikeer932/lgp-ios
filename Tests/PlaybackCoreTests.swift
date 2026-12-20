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

        // 预读策略 0 -> 30 / 300
        XCTAssertEqual(PlaybackReadaheadPolicy.initialReadaheadSecs(startPositionSec: 0), "30")
        XCTAssertEqual(PlaybackReadaheadPolicy.initialReadaheadSecs(startPositionSec: 12), "0")
        XCTAssertEqual(PlaybackReadaheadPolicy.steadyStateReadaheadSecs(maxCacheEnabled: false), "30")
        XCTAssertEqual(PlaybackReadaheadPolicy.steadyStateReadaheadSecs(maxCacheEnabled: true), "300")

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

    func testPlayerGestureMathAndSpeedSessionMatchAndroid() {
        // 16pt 阈值内保持 none
        XCTAssertEqual(
            PlayerGestureMath.determineGestureDirection(dx: 10, dy: 12, startX: 100, containerWidth: 800),
            .none
        )
        // 水平优先
        XCTAssertEqual(
            PlayerGestureMath.determineGestureDirection(dx: 20, dy: 18, startX: 100, containerWidth: 800),
            .horizontalSeek
        )
        // 左侧上下亮度、右侧上下音量
        XCTAssertEqual(
            PlayerGestureMath.determineGestureDirection(dx: 4, dy: -24, startX: 200, containerWidth: 800),
            .leftBrightness
        )
        XCTAssertEqual(
            PlayerGestureMath.determineGestureDirection(dx: 4, dy: -24, startX: 600, containerWidth: 800),
            .rightVolume
        )
        // 满屏拖动时长夹紧在 90s..600s
        XCTAssertEqual(PlayerGestureMath.fullScreenSeekSeconds(durationSec: 300), 90.0, accuracy: 0.001)
        XCTAssertEqual(PlayerGestureMath.fullScreenSeekSeconds(durationSec: 3600), 360.0, accuracy: 0.001)
        XCTAssertEqual(PlayerGestureMath.fullScreenSeekSeconds(durationSec: 9000), 600.0, accuracy: 0.001)
        // <1s 取消阈值
        XCTAssertTrue(PlayerGestureMath.isSeekCancelled(deltaSec: 0.9))
        XCTAssertFalse(PlayerGestureMath.isSeekCancelled(deltaSec: 1.0))
        XCTAssertEqual(PlayerGestureMath.formatSignedDelta(85), "+1:25")
        XCTAssertEqual(PlayerGestureMath.formatSignedDelta(-12), "-0:12")

        // 长按倍速 1.5/2.0/3.0 与松手恢复
        let session = PlaybackSpeedSession(initialBaseSpeed: 1.25)
        XCTAssertEqual(session.startLongPress(initialSpeed: 2.0), 2.0, accuracy: 0.001)
        XCTAssertEqual(session.updateLongPressDrag(dxFromAnchor: -60), 1.5, accuracy: 0.001)
        XCTAssertEqual(session.updateLongPressDrag(dxFromAnchor: 0), 2.0, accuracy: 0.001)
        XCTAssertEqual(session.updateLongPressDrag(dxFromAnchor: 60), 3.0, accuracy: 0.001)
        XCTAssertEqual(session.endLongPress(), 1.25, accuracy: 0.001)
    }

    func testVideoAspectModeCycleAndMpvProperties() {
        XCTAssertEqual(VideoAspectMode.allCases.map(\.label), ["适应屏幕", "填满屏幕", "拉伸铺满", "16:9", "4:3", "原始大小"])
        XCTAssertEqual(VideoAspectMode.fit.next(), .fill)
        XCTAssertEqual(VideoAspectMode.fill.next(), .stretch)
        XCTAssertEqual(VideoAspectMode.stretch.next(), .ratio16_9)
        XCTAssertEqual(VideoAspectMode.ratio16_9.next(), .ratio4_3)
        XCTAssertEqual(VideoAspectMode.ratio4_3.next(), .original)
        XCTAssertEqual(VideoAspectMode.original.next(), .fit)
        XCTAssertEqual(VideoAspectMode.fromId("16_9"), .ratio16_9)
        XCTAssertEqual(VideoAspectMode.fromId("unknown"), .fit)
        XCTAssertEqual(VideoAspectMode.fill.mpvProperties.panscan, "1.0")
        XCTAssertEqual(VideoAspectMode.stretch.mpvProperties.keepaspect, "no")
        XCTAssertEqual(VideoAspectMode.ratio16_9.mpvProperties.aspectOverride, "16:9")
        XCTAssertEqual(VideoAspectMode.original.mpvProperties.unscaled, "yes")
    }

    func testMpvPipPolicyAndFixedSpeedFormatting() {
        let fillSize = MpvPipPolicy.computePreferredContentSize(
            aspectMode: .fill,
            videoWidth: 1920,
            videoHeight: 1080,
            fullscreenAspect: 2400.0 / 1080.0
        )
        XCTAssertEqual(Double(fillSize.width / fillSize.height), 2.222, accuracy: 0.01)

        let fitSize = MpvPipPolicy.computePreferredContentSize(
            aspectMode: .fit,
            videoWidth: 1920,
            videoHeight: 1080,
            fullscreenAspect: 2400.0 / 1080.0
        )
        XCTAssertEqual(Double(fitSize.width / fitSize.height), 16.0 / 9.0, accuracy: 0.01)

        XCTAssertFalse(MpvPipPolicy.isCustomFixedSpeed(1.0))
        XCTAssertEqual(MpvPipPolicy.formatFixedSpeedButtonLabel(1.0), "倍速")
        XCTAssertTrue(MpvPipPolicy.isCustomFixedSpeed(1.5))
        XCTAssertEqual(MpvPipPolicy.formatFixedSpeedButtonLabel(1.5), "1.5x")
        XCTAssertEqual(MpvPipPolicy.formatFixedSpeedButtonLabel(0.75), "0.75x")
        XCTAssertEqual(MpvPipPolicy.formatFixedSpeedButtonLabel(2.0), "2.0x")

        // iOS 系统把 PiP 窗口钳制在 16:9 时，.fill 模式需要额外 video-zoom 补齐 19.5:9 全屏裁切幅度
        let zoomWhenClamped169 = MpvPipPolicy.computePipExtraVideoZoom(
            aspectMode: .fill,
            videoWidth: 1920,
            videoHeight: 1080,
            fullscreenAspect: 852.0 / 393.0,
            pipContainerWidth: 320,
            pipContainerHeight: 180
        )
        XCTAssertEqual(zoomWhenClamped169, log2((852.0 / 393.0) / (16.0 / 9.0)), accuracy: 0.005)

        // 若系统 PiP 窗口本身已是全屏比例，则不再叠加额外缩放
        let zoomWhenMatched = MpvPipPolicy.computePipExtraVideoZoom(
            aspectMode: .fill,
            videoWidth: 1920,
            videoHeight: 1080,
            fullscreenAspect: 852.0 / 393.0,
            pipContainerWidth: 852,
            pipContainerHeight: 393
        )
        XCTAssertEqual(zoomWhenMatched, 0.0, accuracy: 0.001)

        // 非 .fill 模式不叠加额外缩放
        let zoomWhenFit = MpvPipPolicy.computePipExtraVideoZoom(
            aspectMode: .fit,
            videoWidth: 1920,
            videoHeight: 1080,
            fullscreenAspect: 852.0 / 393.0,
            pipContainerWidth: 320,
            pipContainerHeight: 180
        )
        XCTAssertEqual(zoomWhenFit, 0.0, accuracy: 0.001)
    }
}
