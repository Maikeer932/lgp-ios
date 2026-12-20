import SwiftUI

/// 卡片、海报、列表行按下缩放样式（照抄安卓 LgButtons.kt 的 lgPressScale：0.96 缩放 + 0.92 透明度）。
struct LgPressScaleButtonStyle: ButtonStyle {
    var enabled: Bool = true
    var pressedScale: CGFloat = 0.96
    var pressedAlpha: Double = 0.92
    var onPressDown: (() -> Void)? = nil

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        configuration.label
            .scaleEffect(pressed && motionEnabled ? pressedScale : 1.0)
            .opacity(pressed ? pressedAlpha : 1.0)
            .animation(motionEnabled ? LgMotion.springSnappy : LgMotion.fadeFast, value: pressed)
            .onChange(of: pressed) { isNowPressed in
                if isNowPressed {
                    onPressDown?()
                }
            }
    }
}

extension View {
    func lgPressScale(
        enabled: Bool = true,
        pressedScale: CGFloat = 0.96,
        pressedAlpha: Double = 0.92,
        onPressDown: (() -> Void)? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            self
        }
        .buttonStyle(
            LgPressScaleButtonStyle(
                enabled: enabled,
                pressedScale: pressedScale,
                pressedAlpha: pressedAlpha,
                onPressDown: onPressDown
            )
        )
    }
}

/// 液态玻璃图标圆钮（照抄安卓 LgLiquidGlassIconButton / LgGlassCircleButton）。
struct LgLiquidGlassIconButton: View {
    let systemName: String
    var size: CGFloat = 40
    var iconSize: CGFloat = 20
    var iconTint: Color = .white
    var enabled: Bool = true
    var darkScrim: Bool = false
    var useMaterial: Bool = false
    let action: () -> Void

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: iconSize, weight: .regular))
            .foregroundColor(iconTint)
            .frame(width: max(44, size), height: max(44, size))
            .lgLiquidGlassButton(
                shape: Circle(),
                fill: darkScrim ? LgLiquidGlassDefaults.darkFill : LgLiquidGlassDefaults.clearFill,
                useMaterial: useMaterial,
                enabled: enabled,
                action: action
            )
    }
}

/// 主液态玻璃按钮（照抄安卓 LgPrimaryButton：高 52pt，圆角 26，白 16% 底，rim 1.1）。
struct LgPrimaryButton: View {
    let title: String
    var systemImage: String? = nil
    var enabled: Bool = true
    var cornerRadius: CGFloat = 26
    var useMaterial: Bool = false
    var fullWidth: Bool = true
    let action: () -> Void

    var body: some View {
        HStack(spacing: LgSpacing.s8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
            }
            Text(title)
                .lgTextStyle(LgType.headline.withWeight(.semibold))
                .lineLimit(1)
        }
        .foregroundColor(enabled ? .white : LgColors.label3)
        .padding(.horizontal, LgSpacing.s20)
        .frame(maxWidth: fullWidth ? .infinity : nil)
        .frame(height: 52)
        .lgLiquidGlassButton(
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            fill: LgLiquidGlassDefaults.prominentFill,
            rim: 1.1,
            useMaterial: useMaterial,
            enabled: enabled,
            action: action
        )
    }
}

/// 次液态玻璃按钮（照抄安卓 LgSecondaryButton：高 52pt，圆角 26，白 8% 通透底）。
struct LgSecondaryButton: View {
    let title: String
    var systemImage: String? = nil
    var enabled: Bool = true
    var cornerRadius: CGFloat = 26
    var useMaterial: Bool = false
    var fullWidth: Bool = true
    let action: () -> Void

    var body: some View {
        HStack(spacing: LgSpacing.s8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .regular))
            }
            Text(title)
                .lgTextStyle(LgType.headline)
                .lineLimit(1)
        }
        .foregroundColor(enabled ? LgColors.label.opacity(0.90) : LgColors.label3)
        .padding(.horizontal, LgSpacing.s20)
        .frame(maxWidth: fullWidth ? .infinity : nil)
        .frame(height: 52)
        .lgLiquidGlassButton(
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            fill: LgLiquidGlassDefaults.clearFill,
            rim: 1.0,
            useMaterial: useMaterial,
            enabled: enabled,
            action: action
        )
    }
}

/// 文字按钮（照抄安卓 LgTextButton：高 36pt 全圆玻璃胶囊，点击区 ≥ 44×44）。
struct LgTextButton: View {
    let title: String
    var enabled: Bool = true
    var destructive: Bool = false
    var useMaterial: Bool = false
    let action: () -> Void

    private var contentColor: Color {
        if !enabled { return LgColors.label3 }
        return destructive ? LgColors.danger : LgColors.accentBlue
    }

    var body: some View {
        ZStack {
            Text(title)
                .lgTextStyle(LgType.subhead.withWeight(.semibold))
                .foregroundColor(contentColor)
                .lineLimit(1)
                .padding(.horizontal, LgSpacing.s12)
                .frame(height: 44)
                .lgLiquidGlassButton(
                    shape: Capsule(style: .continuous),
                    fill: LgLiquidGlassDefaults.clearFill,
                    useMaterial: useMaterial,
                    enabled: enabled,
                    action: action
                )
        }
        .frame(minWidth: LgSpacing.minTouchTarget, minHeight: LgSpacing.minTouchTarget)
    }
}
