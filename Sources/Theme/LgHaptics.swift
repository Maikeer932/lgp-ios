import UIKit

/// 触感反馈类型（1:1 照抄安卓 ui/theme/LgHaptics.kt）。
enum LgHapticType {
    case toggle
    case tick
    case longPress
    case refreshTrigger
}

enum LgHaptics {
    @MainActor
    static func perform(_ type: LgHapticType) {
        switch type {
        case .toggle, .tick:
            let generator = UISelectionFeedbackGenerator()
            generator.prepare()
            generator.selectionChanged()
        case .longPress:
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.prepare()
            generator.impactOccurred()
        case .refreshTrigger:
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.prepare()
            generator.impactOccurred()
        }
    }
}
