import SwiftUI
import UIKit

/// 统一动效参数与降级策略（1:1 照抄安卓 ui/theme/LgMotion.kt）。
enum LgMotion {
    static let springSnappyDamping: Double = 0.85
    static let springSnappyStiffness: Double = 700

    static let springStandardDamping: Double = 0.90
    static let springStandardStiffness: Double = 380

    static let springBouncyDamping: Double = 0.60
    static let springBouncyStiffness: Double = 500

    static let fadeFastSeconds: Double = 0.15

    static var springSnappy: Animation {
        .interpolatingSpring(
            mass: 1,
            stiffness: springSnappyStiffness,
            damping: 2 * springSnappyDamping * sqrt(springSnappyStiffness)
        )
    }

    static var springStandard: Animation {
        .interpolatingSpring(
            mass: 1,
            stiffness: springStandardStiffness,
            damping: 2 * springStandardDamping * sqrt(springStandardStiffness)
        )
    }

    static var springBouncy: Animation {
        .interpolatingSpring(
            mass: 1,
            stiffness: springBouncyStiffness,
            damping: 2 * springBouncyDamping * sqrt(springBouncyStiffness)
        )
    }

    static var fadeFast: Animation {
        .easeInOut(duration: fadeFastSeconds)
    }

    static func isDecorativeMotionEnabled(
        reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled,
        isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled,
        isPlaybackActive: Bool = false
    ) -> Bool {
        if reduceMotion || isLowPowerMode || isPlaybackActive {
            return false
        }
        return true
    }
}

private struct LgDecorativeMotionOverrideKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    var lgDecorativeMotionOverride: Bool? {
        get { self[LgDecorativeMotionOverrideKey.self] }
        set { self[LgDecorativeMotionOverrideKey.self] = newValue }
    }

    var lgDecorativeMotionEnabled: Bool {
        if let override = lgDecorativeMotionOverride {
            return override
        }
        return LgMotion.isDecorativeMotionEnabled()
    }
}
