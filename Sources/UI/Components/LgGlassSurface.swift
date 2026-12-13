import SwiftUI
import UIKit

/// 通用玻璃表面修饰符（照抄安卓 LgGlass.kt 的 lgGlassSurface，用于卡片/横幅/弹层/分组容器）。
struct LgGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let fillColor: Color
    let borderColor: Color
    let useMaterial: Bool

    func body(content: Content) -> some View {
        content
            .lgNativeGlass(
                in: shape,
                tint: nil,
                interactive: false,
                fallbackFill: fillColor,
                fallbackBorder: borderColor,
                fallbackUseMaterial: useMaterial
            )
    }
}

extension View {
    func lgGlassSurface<S: InsettableShape>(
        shape: S = RoundedRectangle(cornerRadius: 24, style: .continuous),
        fillColor: Color = LgColors.glassFill,
        borderColor: Color = LgColors.glassBorder,
        useMaterial: Bool = false
    ) -> some View {
        modifier(
            LgGlassSurfaceModifier(
                shape: shape,
                fillColor: fillColor,
                borderColor: borderColor,
                useMaterial: useMaterial
            )
        )
    }
}
