import XCTest
@testable import LiuguangPlayer

final class BootstrapTests: XCTestCase {
    func testMpvKitLinksAndReportsVersion() {
        XCTAssertGreaterThan(MpvKitRuntime.clientAPIVersion(), 0)
        let version = MpvKitRuntime.probeVersion()
        print("[BootstrapTests] libmpv mpv-version=\(version ?? "<nil>")")
        XCTAssertNotNil(version)
        XCTAssertFalse(version?.isEmpty ?? true)
    }

    func testSnapshotScenesMatchAndroidParityList() {
        XCTAssertEqual(SnapshotRouter.resolveLaunchScene(arguments: ["app", "-ui-snapshot", "02_home_gallery"], environment: [:]), .homeGallery)
        XCTAssertEqual(SnapshotRouter.resolveLaunchScene(arguments: ["app"], environment: ["LG_UI_SNAPSHOT": "18_player_controls"]), .playerControls)
        XCTAssertNil(SnapshotRouter.resolveLaunchScene(arguments: ["app"], environment: [:]))
    }
}
