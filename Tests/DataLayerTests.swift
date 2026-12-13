import XCTest
@testable import LiuguangPlayer

final class DataLayerTests: XCTestCase {
    func testEmbyAuthHeaderSanitizesAndFormats() {
        let noToken = EmbyAuthHeader.build(device: "iPhone 16\"", deviceId: "dev-1\n", version: "0.5.0")
        XCTAssertEqual(
            noToken,
            "MediaBrowser Client=\"LiuguangPlayer\", Device=\"iPhone 16\", DeviceId=\"dev-1\", Version=\"0.5.0\""
        )
        let withToken = EmbyAuthHeader.build(device: "", deviceId: "dev-1", version: "", token: " tok\"123 ")
        XCTAssertEqual(
            withToken,
            "MediaBrowser Client=\"LiuguangPlayer\", Device=\"iPhone\", DeviceId=\"dev-1\", Version=\"0.5.0\", Token=\"tok123\""
        )
    }

    func testTimeTicksConversionAndFormatting() {
        XCTAssertEqual(TimeTicks.secondsToTicks(1.5), 15_000_000)
        XCTAssertEqual(TimeTicks.secondsToTicks(-3), 0)
        XCTAssertEqual(TimeTicks.ticksToSeconds(25_000_000), 2.5, accuracy: 0.0001)
        XCTAssertEqual(TimeTicks.formatSeconds(65), "01:05")
        XCTAssertEqual(TimeTicks.formatSeconds(3661), "1:01:01")
        XCTAssertEqual(TimeTicks.formatTicks(nil), "00:00")
    }

    func testSubtitleSelectorPrioritizesChinese() {
        let tracks = [
            TrackOption(id: 1, title: "English", language: "eng"),
            TrackOption(id: 2, title: "Simplified", language: "zh_CN"),
            TrackOption(id: 3, title: "中文字幕", language: nil),
        ]
        XCTAssertEqual(SubtitleSelector.selectDefaultChineseSubtitle(tracks)?.id, 2)
        XCTAssertTrue(SubtitleSelector.isChineseSubtitle(tracks[2]))
        XCTAssertFalse(SubtitleSelector.isChineseSubtitle(tracks[0]))
    }

    func testServerProfileAndGalleryRoutePolicy() {
        XCTAssertTrue(ServerProfile.isGalleryUrl("https://jf.dqx99999.shop"))
        XCTAssertTrue(ServerProfile.isGalleryUrl("https://line2.dqx99999.shop/emby"))
        XCTAssertFalse(ServerProfile.isGalleryUrl("https://example.com"))
        XCTAssertEqual(ServerProfile.extractHostPortKey("http://demo.local/emby"), "demo.local:80")
        XCTAssertEqual(ServerProfile.extractHostPortKey("demo.local:8096"), "demo.local:8096")

        let gallery = ServerProfile(id: ServerProfile.galleryServerId, name: "流光画廊", urls: [ServerProfile.galleryBaseUrl])
        let withLine2 = GalleryRoutePolicy.applyLine2Entitlement(gallery, hasLine2: true)
        XCTAssertEqual(withLine2.urls, [ServerProfile.galleryBaseUrl, ServerProfile.galleryLine2Url])
        XCTAssertEqual(withLine2.activeUrlIndex, 0)

        XCTAssertTrue(GalleryRoutePolicy.isLine2NotWhitelistedError(statusCode: 403, responseBody: "{\"detail\":\"line2_not_whitelisted\"}"))
        let fallback = GalleryRoutePolicy.fallbackToMainLine(withLine2)
        XCTAssertEqual(fallback.urls, [ServerProfile.galleryBaseUrl])
        XCTAssertEqual(fallback.activeUrlIndex, 0)
    }

    func testServerUrlParserClipboardAndCandidates() {
        let single = ServerUrlParser.parseClipboardText("https://emby.example.com:8920/emby/")
        XCTAssertEqual(single.address, "https://emby.example.com/emby")
        XCTAssertEqual(single.port, "8920")

        let multi = ServerUrlParser.parseClipboardText("""
        备注：测试服
        主线路：https://a.example.com/emby
        备用线路：https://b.example.com:8920
        端口：8920
        账号：alice
        密码：secret123
        """)
        XCTAssertEqual(multi.remark, "测试服")
        XCTAssertEqual(multi.address, "https://a.example.com/emby")
        XCTAssertEqual(multi.port, "8920")
        XCTAssertEqual(multi.extraUrls, ["https://b.example.com:8920"])
        XCTAssertEqual(multi.username, "alice")
        XCTAssertEqual(multi.password, "secret123")

        XCTAssertEqual(ServerUrlParser.buildCandidateUrls(rawAddress: "emby.example.com"), ["https://emby.example.com"])
        XCTAssertEqual(
            ServerUrlParser.buildCandidateUrls(rawAddress: "emby.example.com:8096/emby"),
            ["https://emby.example.com:8096/emby", "http://emby.example.com:8096/emby"]
        )
        XCTAssertEqual(
            ServerUrlParser.buildCandidateUrls(rawAddress: "http://emby.example.com:80/sub/"),
            ["http://emby.example.com/sub"]
        )
    }

    func testServerRouteSelectorAndCertTrustStore() async {
        let profile = ServerProfile(
            id: "s1",
            name: "Multi",
            urls: ["https://slow.example.com", "https://fast.example.com"]
        )
        XCTAssertTrue(ServerRouteSelector.shouldProbeRoutes(profile, nowMs: 1_000))
        let probed = await ServerRouteSelector.probeAndSelectFastest(profile, nowMs: 10_000) { url in
            url.contains("fast") ? 35 : 180
        }
        XCTAssertEqual(probed.activeUrlIndex, 1)
        XCTAssertFalse(ServerRouteSelector.shouldProbeRoutes(probed, nowMs: 10_000 + 60_000))
        XCTAssertTrue(ServerRouteSelector.shouldProbeRoutes(probed, nowMs: 10_000 + ServerRouteSelector.probeIntervalMs))
        XCTAssertEqual(ServerRouteSelector.nextFailoverIndex(urlsCount: 2, failedIndex: 1, lockedIndex: nil), 0)
        XCTAssertNil(ServerRouteSelector.nextFailoverIndex(urlsCount: 2, failedIndex: 1, lockedIndex: 1))

        let trust = ServerCertTrustStore(userDefaults: nil)
        let fp = ServerCertTrustStore.sha256Fingerprint(of: Data("cert".utf8))
        XCTAssertFalse(trust.isTrusted(hostPortKey: "nas.local:8920", sha256Fingerprint: fp))
        trust.trust(hostPortKey: "NAS.LOCAL:8920", sha256Fingerprint: fp.lowercased())
        XCTAssertTrue(trust.isTrusted(hostPortKey: "nas.local:8920", sha256Fingerprint: fp))
        trust.revoke(hostPortKey: "nas.local:8920")
        XCTAssertFalse(trust.isTrusted(hostPortKey: "nas.local:8920", sha256Fingerprint: fp))
    }

    func testItemRoutingSortingAndSeriesPicker() {
        XCTAssertEqual(ItemNavigator.route(type: "Movie", id: "93715", name: "Item"), .detail(itemId: "93715"))
        XCTAssertEqual(ItemNavigator.route(type: "Series", id: "43963", name: "Show"), .series(seriesId: "43963", title: "Show"))
        XCTAssertEqual(
            ItemNavigator.route(type: "BoxSet", id: "b1", name: "Col"),
            .listView(parentId: "b1", title: "Col", listMode: CategoryListMode.boxsetChildren)
        )

        let q = CategoryQueryBuilder.buildQueryParams(parentId: "v1", listMode: CategoryListMode.movies, startIndex: 50, limit: 50)
        XCTAssertEqual(q["EnableTotalRecordCount"], "false")
        XCTAssertEqual(q["SortBy"], "DateCreated")
        XCTAssertEqual(q["IncludeItemTypes"], "Movie")

        let eps = [
            EmbyItem(id: "e1", name: "Ep1", type: "Episode", parentIndexNumber: 1, indexNumber: 1, userData: UserData(played: true)),
            EmbyItem(id: "e2", name: "Ep2", type: "Episode", parentIndexNumber: 1, indexNumber: 2, userData: UserData(playbackPositionTicks: 20_000_000, played: false)),
        ]
        let action = SeriesEpisodePickerPolicy.resolvePrimaryAction(eps)
        XCTAssertEqual(action?.episode.id, "e2")
        XCTAssertEqual(action?.kind, .continue)

        XCTAssertEqual(PosterImageResolver.normalizeMaxWidth(120), 180)
        XCTAssertEqual(PosterImageResolver.normalizeMaxWidth(300), 360)
        XCTAssertEqual(PosterImageResolver.normalizeMaxWidth(800), 720)
        XCTAssertEqual(PosterImageResolver.normalizeMaxWidth(1080), 1440)
        XCTAssertTrue(CardLayoutPolicy.shouldUseLandscapeRatios([1.77, 1.5, 0.67]))
        XCTAssertFalse(CardLayoutPolicy.shouldUseLandscapeRatios([0.67, 0.7, 1.77]))
    }

    func testRequestCounterAndCoalescerAndSessionKeychainIsolation() async throws {
        let counter = RequestCounter()
        counter.recordUrl("https://jf.dqx99999.shop/Users/u1/Views", serverId: "gallery")
        counter.recordUrl("https://jf.dqx99999.shop/Users/u1/Items/Resume", serverId: "gallery")
        counter.recordUrl("https://jf.dqx99999.shop/Users/u1/Items/93715", serverId: "gallery")
        counter.recordUrl("https://jf.dqx99999.shop/Items/93715/Images/Primary?maxWidth=360", serverId: "gallery")
        XCTAssertEqual(counter.totalApiCount(serverId: "gallery"), 3)
        XCTAssertEqual(counter.imageNetworkCount(serverId: "gallery"), 1)
        XCTAssertEqual(counter.countOf(.itemDetail, serverId: "gallery"), 1)
        XCTAssertEqual(
            RequestCounter.normalizePathTemplate("https://jf.dqx99999.shop/Users/abc1234567890def/Items/93715"),
            "/Users/{id}/Items/{id}"
        )

        let coalescer = InFlightRequestCoalescer()
        let callCount = CounterBox()
        async let r1: Int = coalescer.execute(key: "same") {
            callCount.inc()
            try await Task.sleep(nanoseconds: 60_000_000)
            return 42
        }
        async let r2: Int = coalescer.execute(key: "same") {
            callCount.inc()
            try await Task.sleep(nanoseconds: 60_000_000)
            return 42
        }
        let values = try await [r1, r2]
        XCTAssertEqual(values, [42, 42])
        XCTAssertEqual(callCount.value, 1)

        // 验证令牌只存在 Keychain，不落盘 UserDefaults 明文 JSON
        let suiteName = "lg_test_\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let memKeychain = InMemoryTokenStore()
        let store = SessionStore(userDefaults: defaults, keychain: memKeychain)
        store.saveGallerySession(UserSession(accessToken: "secret-tok", userId: "u1", username: "tester"))
        XCTAssertEqual(memKeychain.loadToken(forServerId: ServerProfile.galleryServerId), "secret-tok")
        let rawJson = String(data: defaults.data(forKey: "lg_servers_json_v1") ?? Data(), encoding: .utf8) ?? ""
        XCTAssertFalse(rawJson.contains("secret-tok"))
    }

    func testDetailPoliciesStripCodeCleanOverviewAndExtractStills() {
        XCTAssertEqual(DetailCodeStripper.stripLeadingCode("SSIS-888 海边来信", code: "SSIS-888"), "海边来信")
        XCTAssertEqual(DetailOverviewSanitizer.clean("SSIS-888 夏末物语。发行日期：2024-06-15 片商：测试", code: "SSIS-888"), "夏末物语。")
        let tags = (0..<20).map { "tag_\($0)" }
        let stills = DetailStillsPolicy.extractStillEntries(backdropImageTags: tags)
        XCTAssertEqual(stills.count, 7)
        XCTAssertEqual(stills.first?.index, 1)
        XCTAssertEqual(stills.last?.index, 7)
    }

    func testDetailLayoutPolicyHeroHeightAndExtendedHeight() {
        // 竖版封面：screenHeight * 0.44，限幅 320..390
        let portraitH = DetailLayoutPolicy.heroHeight(screenWidth: 393, screenHeight: 852, posterAspectRatio: 0.67)
        XCTAssertEqual(portraitH, 852 * 0.44, accuracy: 0.5)
        XCTAssertEqual(DetailLayoutPolicy.extendedPosterHeight(heroHeight: portraitH, isLandscapeCover: false), portraitH + 300, accuracy: 0.5)

        // 横版封面：screenWidth / clamp(ar, 1.25..1.90) + 14，限幅 210..300
        let landscapeH = DetailLayoutPolicy.heroHeight(screenWidth: 393, screenHeight: 852, posterAspectRatio: 1.78)
        XCTAssertEqual(landscapeH, 393.0 / 1.78 + 14.0, accuracy: 0.5)
        XCTAssertEqual(DetailLayoutPolicy.extendedPosterHeight(heroHeight: landscapeH, isLandscapeCover: true), landscapeH + 40, accuracy: 0.5)
    }

    func testRequestCounterMaxRequestsInOneMinute() {
        let counter = RequestCounter()
        for _ in 0..<4 {
            counter.recordUrl("https://emby.example.com/Users/u1/Views", serverId: "s1")
        }
        counter.recordUrl("https://emby.example.com/Users/u1/Items/Resume", serverId: "s1")
        // 不同 ParentId 的 Latest 分别计入不同键，不累加在一起
        for pid in ["p1", "p2", "p3", "p4", "p5", "p6"] {
            counter.recordUrl("https://emby.example.com/Users/u1/Items/Latest?ParentId=\(pid)&Limit=16", serverId: "s1")
        }
        let worst = counter.maxRequestsInOneMinute(serverId: "s1")
        XCTAssertEqual(worst.count, 4)
        XCTAssertTrue(worst.path.lowercased().contains("views"))

        let latestStats = counter.latestParentIdStats(serverId: "s1")
        XCTAssertEqual(latestStats.distinctCount, 6)
        XCTAssertEqual(latestStats.maxPerParent, 1)

        // 同一 ParentId 再请求一次（不同 Limit 参数忽略），maxPerParent 应变为 2
        counter.recordUrl("https://emby.example.com/Users/u1/Items/Latest?ParentId=p1&Limit=20", serverId: "s1")
        let latestStats2 = counter.latestParentIdStats(serverId: "s1")
        XCTAssertEqual(latestStats2.distinctCount, 6)
        XCTAssertEqual(latestStats2.maxPerParent, 2)
    }
}

private final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }
    func inc() {
        lock.lock()
        _value += 1
        lock.unlock()
    }
}
