import SwiftUI
import UIKit

/// M2-D 统一液态玻璃容器：iOS 26+ 使用原生 GlassEffectContainer 实现相邻玻璃元素融合；iOS 16–25 透传布局。
struct LgGlassContainer<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// M2-D 统一液态玻璃材质修饰符：
/// - iOS 26+：系统原生 `.glassEffect(.regular..., in: shape)`，保留系统折射、镜面高光与按压交互反馈；
/// - iOS 16–25：降级为半透明填充 + 可选 ultraThinMaterial + 方向光描边。
struct LgNativeGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool
    let fallbackFill: Color
    let fallbackBorder: Color
    let fallbackUseMaterial: Bool
    @Environment(\.accessibilityReduceTransparency) private var solid

    private var directionalBorderGradient: LinearGradient {
        let baseAlpha = Double(UIColor(fallbackBorder).cgColor.alpha)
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

    @ViewBuilder
    func body(content: Content) -> some View {
        if solid {
            content.background(shape.fill(LgColors.bgElevated))
                .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1).allowsHitTesting(false))
        } else if #available(iOS 26.0, *) {
            content
                .glassEffect(nativeGlassSpec, in: shape)
        } else {
            content
                .background {
                    ZStack {
                        if fallbackUseMaterial {
                            shape.fill(.ultraThinMaterial)
                        }
                        shape.fill(fallbackFill)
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

    @available(iOS 26.0, *)
    private var nativeGlassSpec: Glass {
        var glass: Glass = .regular
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }
}

extension View {
    /// 统一液态玻璃材质入口（全项目禁止在业务页面直接写 ultraThinMaterial/thinMaterial）。
    func lgNativeGlass<S: InsettableShape>(
        in shape: S,
        tint: Color? = nil,
        interactive: Bool = false,
        fallbackFill: Color = LgColors.glassFill,
        fallbackBorder: Color = LgColors.glassBorder,
        fallbackUseMaterial: Bool = false
    ) -> some View {
        modifier(
            LgNativeGlassModifier(
                shape: shape,
                tint: tint,
                interactive: interactive,
                fallbackFill: fallbackFill,
                fallbackBorder: fallbackBorder,
                fallbackUseMaterial: fallbackUseMaterial
            )
        )
    }
}
