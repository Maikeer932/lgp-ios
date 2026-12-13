import XCTest
@testable import LiuguangPlayer

final class DesignSystemTests: XCTestCase {
    func testLiquidGlassRubberDampingAndAsymptote() {
        XCTAssertEqual(LgLiquidGlassMath.rubber(0), 0, accuracy: 0.0001)
        let small = LgLiquidGlassMath.rubber(10)
        XCTAssertEqual(small, 0.5 * 10 / (1.0 + 0.08 * 10 / 4.0), accuracy: 0.0001)
        XCTAssertLessThan(LgLiquidGlassMath.rubber(10000), 25.0)
        XCTAssertEqual(LgLiquidGlassMath.rubber(-10), -small, accuracy: 0.0001)
    }

    func testLiquidGlassStretchTransformClampingAndReduceMotion() {
        let rest = LgLiquidGlassMath.stretchTransform(press: 0, drag: .zero, size: CGSize(width: 100, height: 50))
        XCTAssertEqual(rest.scaleX, 1.0, accuracy: 0.0001)
        XCTAssertEqual(rest.scaleY, 1.0, accuracy: 0.0001)

        let pressed = LgLiquidGlassMath.stretchTransform(press: 1, drag: .zero, size: CGSize(width: 100, height: 50))
        XCTAssertEqual(pressed.scaleX, 1.05, accuracy: 0.0001)
        XCTAssertEqual(pressed.scaleY, 1.05, accuracy: 0.0001)

        let stretched = LgLiquidGlassMath.stretchTransform(press: 1, drag: CGSize(width: 200, height: 0), size: CGSize(width: 100, height: 50))
        XCTAssertEqual(stretched.scaleX, 1.30, accuracy: 0.0001)
        XCTAssertEqual(stretched.scaleY, 0.85, accuracy: 0.0001)
        XCTAssertEqual(stretched.offsetX, 120, accuracy: 0.0001)

        let reduced = LgLiquidGlassMath.stretchTransform(
            press: 1,
            drag: CGSize(width: 40, height: 20),
            size: CGSize(width: 100, height: 50),
            motionEnabled: false
        )
        XCTAssertEqual(reduced, LgLiquidStretchTransform(scaleX: 1, scaleY: 1, offsetX: 0, offsetY: 0))
    }

    func testSegmentedControlLogic() {
        XCTAssertEqual(LgSegmentedLogic.clampIndex(-1, count: 3), 0)
        XCTAssertEqual(LgSegmentedLogic.clampIndex(5, count: 3), 2)
        XCTAssertEqual(LgSegmentedLogic.clampIndex(0, count: 0), -1)
        XCTAssertNil(LgSegmentedLogic.resolveSelectionChange(currentIndex: 1, targetIndex: 1, count: 3))
        XCTAssertEqual(LgSegmentedLogic.resolveSelectionChange(currentIndex: 1, targetIndex: 2, count: 3), 2)
    }

    @MainActor
    func testBannerStateAutoDismissTiming() {
        var now: Int64 = 1_000
        let state = LgBannerState(clockMillis: { now })
        let msg = state.show("已复制", tone: .success, durationMillis: 2_000)
        XCTAssertEqual(state.current, msg)
        XCTAssertEqual(state.remainingAutoDismissMillis(nowMillis: 1_500), 1_500)
        XCTAssertFalse(state.autoDismissIfExpired(nowMillis: 2_999))
        XCTAssertNotNil(state.current)
        XCTAssertTrue(state.autoDismissIfExpired(nowMillis: 3_000))
        XCTAssertNil(state.current)
    }

    func testDecorativeMotionPolicy() {
        XCTAssertTrue(LgMotion.isDecorativeMotionEnabled(reduceMotion: false, isLowPowerMode: false, isPlaybackActive: false))
        XCTAssertFalse(LgMotion.isDecorativeMotionEnabled(reduceMotion: true, isLowPowerMode: false, isPlaybackActive: false))
        XCTAssertFalse(LgMotion.isDecorativeMotionEnabled(reduceMotion: false, isLowPowerMode: true, isPlaybackActive: false))
        XCTAssertFalse(LgMotion.isDecorativeMotionEnabled(reduceMotion: false, isLowPowerMode: false, isPlaybackActive: true))
    }

    func testDesignTokensAndPlaceholderTones() {
        XCTAssertEqual(LgColors.placeholderTones.count, 10)
        XCTAssertEqual(LgColors.placeholderTone(forKey: "93715"), LgColors.placeholderTone(forKey: "93715"))
        XCTAssertEqual(LgType.largeTitle.size, 34)
        XCTAssertEqual(LgType.largeTitle.lineHeight, 41)
        XCTAssertEqual(LgType.microBadge.size, 10)
        XCTAssertEqual(LgSpacing.minTouchTarget, 44)
        XCTAssertEqual(LgShapes.xsRadius, 6)
        XCTAssertEqual(LgShapes.lRadius, 22)
    }
}
