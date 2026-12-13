import SwiftUI
import UIKit

/// 通用玻璃表面修饰符（照抄安卓 LgGlass.kt 的 lgGlassSurface，用于卡片/横幅/弹层/分组容器）。
struct LgGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let fillColor: Color
    let borderColor: Color
    let useMaterial: Bool

    private var directionalBorderGradient: LinearGradient {
        let baseAlpha = Double(UIColor(borderColor).cgColor.alpha)
        let topAlpha = min(max(baseAlpha * 1.65, 0.32), 0.56)
        let midAlpha = min(max(baseAlpha * 0.45, 0.08), 0.16)
        let bottomAlpha = min(max(baseAlpha * 0.90, 0.16), 0.28)
        return LinearGradient(
            stops: [
                .init(color: Color.white.opacity(topAlpha), location: 0.0),
                .init(color: Color.white.opacity(midAlpha), location: 0.45),
                .init(color: Color.white.opacity(0.06), location: 0.82),
                .init(color: Color.white.opacity(bottomAlpha), location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    if useMaterial {
                        shape.fill(.ultraThinMaterial)
                    }
                    shape.fill(fillColor)
                }
            }
            .clipShape(shape)
            .overlay {
                shape
                    .strokeBorder(directionalBorderGradient, lineWidth: 1)
                    .allowsHitTesting(false)
            }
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
