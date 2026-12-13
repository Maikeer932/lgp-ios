import UIKit

/// 间距与基础尺寸常量（1:1 照抄安卓 ui/theme/LgSpacing.kt）。
enum LgSpacing {
    static let s4: CGFloat = 4
    static let s8: CGFloat = 8
    static let s12: CGFloat = 12
    static let s16: CGFloat = 16
    static let s20: CGFloat = 20
    static let s24: CGFloat = 24
    static let s32: CGFloat = 32
    static let s44: CGFloat = 44

    // 语义间距
    static let pageHorizontal: CGFloat = s16
    static let sectionGap: CGFloat = s24
    static let cardGap: CGFloat = s12
    static let posterRowGap: CGFloat = 10

    // 交互与控件标准尺寸
    static let minTouchTarget: CGFloat = s44
    static let listRowMinHeight: CGFloat = s44
    static let groupedRowMinHeight: CGFloat = 52
    static let bottomBarHeight: CGFloat = 49
    static let primaryButtonHeight: CGFloat = 50
    static let sheetHandleWidth: CGFloat = 36
    static let sheetHandleHeight: CGFloat = 5

    // 图标尺寸
    static let iconBottomBar: CGFloat = 24
    static let iconTopBar: CGFloat = 22
    static let iconListRow: CGFloat = 20

    static var hairline: CGFloat {
        1.0 / max(UIScreen.main.scale, 1.0)
    }
}
