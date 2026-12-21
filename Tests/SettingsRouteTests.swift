import XCTest
@testable import LiuguangPlayer

final class SettingsRouteTests: XCTestCase {
    func testThirdPartyManualAndAutomaticRoutes() throws {
        let server = ServerProfile(id: "home", name: "Home", urls: ["https://first.example", "https://second.example"])
        XCTAssertEqual(SettingsRoutePolicy.choices(server).map { $0.id }, [-1, 0, 1])
        let pinned = try XCTUnwrap(SettingsRoutePolicy.select(1, profile: server, measured: nil))
        XCTAssertEqual(pinned.activeUrl, server.urls[1])
        XCTAssertEqual(pinned.lockedUrlIndex, 1)
        XCTAssertNil(SettingsRoutePolicy.select(-1, profile: pinned, measured: nil))
        var measured = server
        measured.lastMeasuredLatencyMs = [server.urls[0]: 10]
        let automatic = try XCTUnwrap(SettingsRoutePolicy.select(-1, profile: pinned, measured: measured))
        XCTAssertNil(automatic.lockedUrlIndex)
        XCTAssertEqual(automatic.activeUrl, server.urls[0])
        measured.id = "unrelated"
        XCTAssertNil(SettingsRoutePolicy.select(-1, profile: pinned, measured: measured))
    }

    func testGalleryOnlyShowsGrantedRoutes() {
        let gallery = ServerProfile(id: "gallery", name: "Gallery", urls: [ServerProfile.galleryBaseUrl])
        XCTAssertEqual(SettingsRoutePolicy.choices(gallery).map { $0.title }, ["主线路"])
        XCTAssertNil(SettingsRoutePolicy.select(1, profile: gallery, measured: nil))
        let allowed = GalleryRoutePolicy.applyLine2Entitlement(gallery, hasLine2: true)
        XCTAssertEqual(SettingsRoutePolicy.choices(allowed).map { $0.title }, ["主线路", "流光白线"])
        XCTAssertEqual(SettingsRoutePolicy.select(1, profile: allowed, measured: nil)?.activeUrl, ServerProfile.galleryLine2Url)
        XCTAssertNil(SettingsRoutePolicy.select(-1, profile: allowed, measured: nil))
    }

    @MainActor
    func testActivityRelativeTimeBoundariesAndAcrossMidnight() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = utc.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 0, minute: 5, second: 0))!

        XCTAssertEqual(
            ServerActivityStore.format(watchedAt: now.addingTimeInterval(-59), movieCount: 12_846, seriesCount: 2_391, now: now),
            "刚刚 · 电影 12,846 部 · 剧集 2,391 部"
        )
        XCTAssertEqual(
            ServerActivityStore.format(watchedAt: now.addingTimeInterval(-60), movieCount: 12_846, seriesCount: 2_391, now: now),
            "1分钟前 · 电影 12,846 部 · 剧集 2,391 部"
        )
        XCTAssertEqual(
            ServerActivityStore.format(watchedAt: now.addingTimeInterval(-(59 * 60 + 59)), movieCount: 12_846, seriesCount: 2_391, now: now),
            "59分钟前 · 电影 12,846 部 · 剧集 2,391 部"
        )
        XCTAssertEqual(
            ServerActivityStore.format(watchedAt: now.addingTimeInterval(-3_600), movieCount: 12_846, seriesCount: 2_391, now: now),
            "1小时前 · 电影 12,846 部 · 剧集 2,391 部"
        )
        XCTAssertEqual(
            ServerActivityStore.format(watchedAt: now.addingTimeInterval(-(23 * 3_600 + 59 * 60)), movieCount: 12_846, seriesCount: 2_391, now: now),
            "23小时前 · 电影 12,846 部 · 剧集 2,391 部"
        )
        XCTAssertEqual(
            ServerActivityStore.format(watchedAt: now.addingTimeInterval(-86_400), movieCount: 12_846, seriesCount: 2_391, now: now),
            "1天前 · 电影 12,846 部 · 剧集 2,391 部"
        )
        XCTAssertEqual(
            ServerActivityStore.format(watchedAt: now.addingTimeInterval(-(3 * 86_400 + 4_000)), movieCount: 12_846, seriesCount: 2_391, now: now),
            "3天前 · 电影 12,846 部 · 剧集 2,391 部"
        )

        // 跨午夜（23:55 -> 次日 00:05）按时长算 10分钟前
        let acrossMidnight = utc.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 23, minute: 55, second: 0))!
        let text = ServerActivityStore.format(watchedAt: acrossMidnight, movieCount: 12_846, seriesCount: 2_391, now: now)
        XCTAssertEqual(text, "10分钟前 · 电影 12,846 部 · 剧集 2,391 部")
        XCTAssertFalse(text.contains("上次观看"))
        XCTAssertFalse(text.contains("部影片"))
    }

    @MainActor
    func testActivityZeroCountsLegacyUpgradeAndAccountIsolation() async {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ServerActivityStore(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_790_000_000)

        var s = ServerProfile(id: "home", name: "Home", urls: ["https://first.example", "https://second.example"], accessToken: "test", userId: "one")

        // 旧缓存仅存在合计 .count 与观看时间 .watched：不能拆分，显示“影片数待同步”并保留原观看时间
        let legacyKey = "activity.v1.\(s.id.utf8.count).\(s.id).\(s.userId)"
        defaults.set(now.addingTimeInterval(-480), forKey: legacyKey + ".watched")
        defaults.set(999, forKey: legacyKey + ".count")
        XCTAssertEqual(store.subtitle(for: s, now: now), "8分钟前 · 影片数待同步")

        // 真实 0 正常显示
        store.record(LibraryItemCounts(movieCount: 0, seriesCount: 0, episodeCount: 0), for: s)
        XCTAssertEqual(store.subtitle(for: s, now: now), "8分钟前 · 电影 0 部 · 剧集 0 部")

        // 两个不同数字保持“电影 · 剧集”顺序且不计单集
        store.record(LibraryItemCounts(movieCount: 12_846, seriesCount: 2_391, episodeCount: 40_000), for: s)

        // 缺字段或非法负数不覆盖已有有效分项
        store.record(LibraryItemCounts(movieCount: -1, seriesCount: 10, episodeCount: 0), for: s)
        store.record(LibraryItemCounts(movieCount: 10, seriesCount: -1, episodeCount: 0), for: s)

        // 切换线路共享同一账号统计
        s.activeUrlIndex = 1
        let activeSubtitle = store.subtitle(for: s, now: now)
        XCTAssertEqual(activeSubtitle, "8分钟前 · 电影 12,846 部 · 剧集 2,391 部")
        XCTAssertFalse(activeSubtitle.contains("上次观看"))

        // 换账号必须返回完整空状态，验证账号隔离
        s.userId = "two"
        XCTAssertEqual(store.subtitle(for: s, now: now), "暂无观看记录 · 影片数待同步")
    }
}
