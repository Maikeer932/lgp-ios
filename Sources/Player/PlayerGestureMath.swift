import CoreGraphics
import Foundation

/// 1:1 复刻安卓 `player/PlayerGestureMath.kt` 的手势方向枚举。
enum PlayerGestureDirection: Equatable, Sendable {
    case none
    case horizontalSeek
    case leftBrightness
    case rightVolume
}

/// 1:1 复刻安卓 `player/PlayerGestureMath.kt` 与 `PlayerActivity.kt` 的播放页手势判定和数学计算。
enum PlayerGestureMath {
    static let minFullScreenSeekSec: Double = 90.0
    static let maxFullScreenSeekSec: Double = 600.0
    static let cancelSeekThresholdSec: Double = 1.0
    /// 方向锁定阈值（对应安卓 16dp）
    static let gestureThresholdPt: CGFloat = 16.0
    /// 长按判定时长（400ms）
    static let longPressTimeoutSec: TimeInterval = 0.40
    /// 双击时间窗（对应安卓 280L ms）
    static let doubleTapWindowSec: TimeInterval = 0.28
    /// 单击延迟确认时间（对应安卓 260L ms）
    static let singleTapDelaySec: TimeInterval = 0.26
    /// 长按期间左右拖动切换倍速档位的步长（56pt）
    static let longPressStepPt: CGFloat = 56.0
    /// 垂直手势满幅占比（对应安卓 containerHeightPx * 0.65f）
    static let verticalDragHeightFraction: CGFloat = 0.65

    static func determineGestureDirection(
        dx: CGFloat,
        dy: CGFloat,
        startX: CGFloat,
        containerWidth: CGFloat,
        threshold: CGFloat = gestureThresholdPt
    ) -> PlayerGestureDirection {
        if abs(dx) < threshold && abs(dy) < threshold {
            return .none
        }
        if abs(dx) >= abs(dy) {
            return .horizontalSeek
        }
        return startX < (containerWidth / 2.0) ? .leftBrightness : .rightVolume
    }

    static func fullScreenSeekSeconds(durationSec: Double) -> Double {
        guard durationSec.isFinite, durationSec > 0 else { return minFullScreenSeekSec }
        return min(max(durationSec / 10.0, minFullScreenSeekSec), maxFullScreenSeekSec)
    }

    static func calculateSeekDeltaSeconds(
        dx: CGFloat,
        containerWidth: CGFloat,
        durationSec: Double
    ) -> Double {
        guard containerWidth > 0, durationSec.isFinite, durationSec > 0 else { return 0 }
        let fraction = Double(dx) / Double(containerWidth)
        return fraction * fullScreenSeekSeconds(durationSec: durationSec)
    }

    static func calculateTargetSeekSeconds(
        startPosSec: Double,
        dx: CGFloat,
        containerWidth: CGFloat,
        durationSec: Double
    ) -> Double {
        let delta = calculateSeekDeltaSeconds(dx: dx, containerWidth: containerWidth, durationSec: durationSec)
        let upper = max(durationSec, 0)
        return min(max(startPosSec + delta, 0), upper)
    }

    static func isSeekCancelled(deltaSec: Double) -> Bool {
        abs(deltaSec) < cancelSeekThresholdSec
    }

    static func formatSignedDelta(_ deltaSec: Double) -> String {
        let total = Int64(abs(deltaSec))
        let sign = deltaSec >= 0 ? "+" : "-"
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%@%lld:%02lld:%02lld", sign, hours, minutes, seconds)
        }
        return String(format: "%@%lld:%02lld", sign, minutes, seconds)
    }

    static func formatSpeedBadge(_ speed: Double) -> String {
        if abs(speed - speed.rounded()) < 0.01 {
            return String(format: "%.0fx", speed)
        }
        return String(format: "%.1fx", speed)
    }
}

/// 1:1 复刻安卓 `PlaybackSpeedSession`：常驻倍速 + 临时长按倍速（1.5x / 2.0x / 3.0x），松手恢复原倍速。
final class PlaybackSpeedSession {
    static let defaultLongPressSpeed: Double = 2.0
    static let longPressTiers: [Double] = [1.5, 2.0, 3.0]
    static let presetSpeeds: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0]

    private(set) var baseSpeed: Double
    private(set) var isLongPressActive: Bool = false
    private(set) var longPressSpeed: Double = defaultLongPressSpeed
    private var longPressAnchorSpeed: Double = defaultLongPressSpeed

    var activeSpeed: Double {
        isLongPressActive ? longPressSpeed : baseSpeed
    }

    init(initialBaseSpeed: Double = 1.0) {
        self.baseSpeed = min(max(initialBaseSpeed, 0.5), 3.0)
    }

    @discardableResult
    func setBaseSpeed(_ speed: Double) -> Double {
        baseSpeed = min(max(speed, 0.5), 3.0)
        return activeSpeed
    }

    @discardableResult
    func startLongPress(initialSpeed: Double = defaultLongPressSpeed) -> Double {
        isLongPressActive = true
        let clamped = min(max(initialSpeed, 1.5), 3.0)
        longPressAnchorSpeed = clamped
        longPressSpeed = clamped
        return activeSpeed
    }

    @discardableResult
    func updateLongPressDrag(dxFromAnchor: CGFloat, step: CGFloat = PlayerGestureMath.longPressStepPt) -> Double {
        guard isLongPressActive else { return activeSpeed }
        let threshold = max(step, 1.0)
        let anchorIdx = Self.longPressTiers.indices.min(by: {
            abs(Self.longPressTiers[$0] - longPressAnchorSpeed) < abs(Self.longPressTiers[$1] - longPressAnchorSpeed)
        }) ?? 1
        let stepDelta = Int(dxFromAnchor / threshold)
        let targetIdx = min(max(anchorIdx + stepDelta, 0), Self.longPressTiers.count - 1)
        longPressSpeed = Self.longPressTiers[targetIdx]
        return activeSpeed
    }

    @discardableResult
    func endLongPress() -> Double {
        isLongPressActive = false
        longPressAnchorSpeed = Self.defaultLongPressSpeed
        longPressSpeed = Self.defaultLongPressSpeed
        return activeSpeed
    }
}
