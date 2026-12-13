import SwiftUI
import UIKit

/// 五档圆角规范（1:1 照抄安卓 ui/theme/LgShapes.kt，统一 .continuous）。
enum LgShapes {
    static let xsRadius: CGFloat = 6
    static let sRadius: CGFloat = 10
    static let mRadius: CGFloat = 14
    static let lRadius: CGFloat = 22
    static let sheetTopRadius: CGFloat = 22
    static let playerSheetTopRadius: CGFloat = 28

    static let xs = RoundedRectangle(cornerRadius: xsRadius, style: .continuous)
    static let s = RoundedRectangle(cornerRadius: sRadius, style: .continuous)
    static let m = RoundedRectangle(cornerRadius: mRadius, style: .continuous)
    static let l = RoundedRectangle(cornerRadius: lRadius, style: .continuous)
    static let full = Capsule(style: .continuous)
    static let circle = Circle()
    static let sheetTop = LgTopRoundedRectangle(radius: sheetTopRadius)
    static let playerSheetTop = LgTopRoundedRectangle(radius: playerSheetTopRadius)
}

/// 仅顶部两角圆角（iOS 16+ 全版本兼容，不依赖 iOS 16+ 新增的 UnevenRoundedRectangle）。
struct LgTopRoundedRectangle: InsettableShape {
    var radius: CGFloat
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let insetRect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let r = max(0, radius - insetAmount)
        let bezier = UIBezierPath(
            roundedRect: insetRect,
            byRoundingCorners: [.topLeft, .topRight],
            cornerRadii: CGSize(width: r, height: r)
        )
        return Path(bezier.cgPath)
    }

    func inset(by amount: CGFloat) -> LgTopRoundedRectangle {
        var copy = self
        copy.insetAmount += amount
        return copy
    }
}
