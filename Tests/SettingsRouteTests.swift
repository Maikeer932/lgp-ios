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
    func testActivityIsPerAccountAndSharedAcrossRoutes() async {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ServerActivityStore(defaults: defaults)
        var s = ServerProfile(id: "home", name: "Home", urls: ["https://first.example", "https://second.example"], accessToken: "test", userId: "one")
        store.record(LibraryItemCounts(movieCount: 19, seriesCount: 2, episodeCount: 400), for: s)
        store.watched(s)
        s.activeUrlIndex = 1
        XCTAssertTrue(store.subtitle(for: s).contains("21 部影片"))
        XCTAssertTrue(store.subtitle(for: s).contains("上次观看"))
        s.userId = "two"
        XCTAssertFalse(store.subtitle(for: s).contains("上次观看"))
        XCTAssertFalse(store.subtitle(for: s).contains("21 部影片"))
    }
}
