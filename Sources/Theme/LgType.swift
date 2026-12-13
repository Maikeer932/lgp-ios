import SwiftUI

/// 字号与排版规范（1:1 照抄安卓 ui/theme/LgType.kt）。
struct LgTextStyle: Equatable {
    let size: CGFloat
    let lineHeight: CGFloat
    let weight: Font.Weight
    let letterSpacing: CGFloat

    init(size: CGFloat, lineHeight: CGFloat, weight: Font.Weight, letterSpacing: CGFloat = 0) {
        self.size = size
        self.lineHeight = lineHeight
        self.weight = weight
        self.letterSpacing = letterSpacing
    }

    var font: Font {
        .system(size: size, weight: weight)
    }

    var lineSpacing: CGFloat {
        max(0, lineHeight - size)
    }

    func withWeight(_ newWeight: Font.Weight) -> LgTextStyle {
        LgTextStyle(size: size, lineHeight: lineHeight, weight: newWeight, letterSpacing: letterSpacing)
    }
}

enum LgType {
    static let largeTitle = LgTextStyle(size: 34, lineHeight: 41, weight: .bold)
    static let title1 = LgTextStyle(size: 28, lineHeight: 34, weight: .bold)
    static let pageTitle = LgTextStyle(size: 24, lineHeight: 30, weight: .bold)
    static let title2 = LgTextStyle(size: 22, lineHeight: 28, weight: .bold)
    static let detailTitle = LgTextStyle(size: 22, lineHeight: 28, weight: .bold)
    static let detailSectionTitle = LgTextStyle(size: 22, lineHeight: 28, weight: .bold)
    static let title3 = LgTextStyle(size: 20, lineHeight: 25, weight: .semibold)
    static let headline = LgTextStyle(size: 17, lineHeight: 22, weight: .semibold)
    static let body = LgTextStyle(size: 17, lineHeight: 22, weight: .regular)
    static let callout = LgTextStyle(size: 16, lineHeight: 21, weight: .regular)
    static let subhead = LgTextStyle(size: 15, lineHeight: 20, weight: .regular)
    static let overviewBody = LgTextStyle(size: 15, lineHeight: 22, weight: .regular)
    static let detailMeta = LgTextStyle(size: 14, lineHeight: 20, weight: .regular)
    static let cardTitle = LgTextStyle(size: 14, lineHeight: 18, weight: .semibold)
    static let footnote = LgTextStyle(size: 13, lineHeight: 18, weight: .regular)
    static let caption1 = LgTextStyle(size: 12, lineHeight: 16, weight: .regular)
    static let caption2 = LgTextStyle(size: 11, lineHeight: 13, weight: .medium)
    static let microBadge = LgTextStyle(size: 10, lineHeight: 13, weight: .bold)
    static let displayMedium = LgTextStyle(size: 30, lineHeight: 36, weight: .bold)
    static let displaySmall = LgTextStyle(size: 26, lineHeight: 32, weight: .bold)

    static let tightLetterSpacing: CGFloat = -0.3
    static let badgeLetterSpacing: CGFloat = 0.6
}

private struct LgTextStyleModifier: ViewModifier {
    let style: LgTextStyle
    let tabularNums: Bool

    func body(content: Content) -> some View {
        let styled = content
            .font(style.font)
            .lineSpacing(style.lineSpacing)
            .tracking(style.letterSpacing)
        if tabularNums {
            styled.monospacedDigit()
        } else {
            styled
        }
    }
}

extension View {
    func lgTextStyle(_ style: LgTextStyle, tabularNums: Bool = false) -> some View {
        modifier(LgTextStyleModifier(style: style, tabularNums: tabularNums))
    }
}
