import SwiftUI

enum LgSheetDetent {
    case half
    case full
}

/// 居中自适应玻璃弹出弹窗（与安卓 0.5.9 LgBottomSheet 1:1 同步，彻底解决横竖屏设置弹出不全与截断问题）。
/// 保留原有参数签名以零破坏兼容所有设置页、播放页与截图调用点。
struct LgBottomSheet<Content: View>: View {
    @Binding var isPresented: Bool
    var title: String? = nil
    var trailingTitle: String? = nil
    var onTrailingTap: (() -> Void)? = nil
    var initialDetent: LgSheetDetent = .half
    var allowFullExpand: Bool = true
    var fitContent: Bool = false
    var maxHeightRatio: CGFloat = 0.86
    var useMaterial: Bool = true
    var topCornerRadius: CGFloat = 24
    @ViewBuilder let content: () -> Content

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled

    var body: some View {
        if isPresented {
            GeometryReader { proxy in
                let isLandscape = proxy.size.width > proxy.size.height
                let dialogWidth: CGFloat = isLandscape
                    ? min(max(proxy.size.width * 0.60, 340), 460)
                    : min(max(proxy.size.width - 36, 280), 460)
                let effectiveMaxRatio = max(maxHeightRatio, 0.84)
                let dialogMaxHeight = max(proxy.size.height * effectiveMaxRatio, 240)
                let dialogShape = RoundedRectangle(cornerRadius: topCornerRadius, style: .continuous)

                ZStack {
                    LgColors.modalScrim
                        .ignoresSafeArea()
                        .onTapGesture {
                            dismiss()
                        }

                    VStack(alignment: .leading, spacing: 0) {
                        if let title, !title.isEmpty {
                            HStack(alignment: .center, spacing: 10) {
                                Text(title)
                                    .lgTextStyle(LgType.title3)
                                    .foregroundColor(LgColors.label)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                if let trailingTitle, let onTrailingTap {
                                    Text(trailingTitle)
                                        .lgTextStyle(LgType.subhead.withWeight(.medium))
                                        .foregroundColor(LgColors.label)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .lgLiquidGlassButton(
                                            shape: Capsule(style: .continuous),
                                            fill: LgLiquidGlassDefaults.clearFill,
                                            useMaterial: false,
                                            action: onTrailingTap
                                        )
                                }
                                Button(action: dismiss) {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(LgColors.label2)
                                        .frame(width: 32, height: 32)
                                        .background(Color.white.opacity(0.10), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("关闭")
                            }
                            .padding(.leading, LgSpacing.pageHorizontal)
                            .padding(.trailing, LgSpacing.s12)
                            .padding(.top, LgSpacing.s16)
                            .padding(.bottom, LgSpacing.s12)
                        } else {
                            Spacer().frame(height: LgSpacing.s12)
                        }

                        content()
                            .padding(.bottom, LgSpacing.s12)
                    }
                    .frame(width: dialogWidth, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxHeight: dialogMaxHeight, alignment: .top)
                    .lgNativeGlass(
                        in: dialogShape,
                        tint: LgColors.glassSheetBg,
                        interactive: false,
                        fallbackFill: useMaterial ? LgColors.glassSheetBg : LgColors.glassFallbackSheetFill,
                        fallbackBorder: Color.white.opacity(0.14),
                        fallbackUseMaterial: useMaterial
                    )
                    .clipShape(dialogShape)
                    .shadow(color: Color.black.opacity(0.45), radius: 24, x: 0, y: 12)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .ignoresSafeArea()
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
        }
    }

    private func dismiss() {
        withAnimation(motionEnabled ? LgMotion.fadeFast : nil) {
            isPresented = false
        }
    }
}

/// 静态预览用弹窗卡片（供组件总览页展示样式）。
struct LgBottomSheetCardPreview: View {
    var title: String
    var bodyText: String
    var useMaterial: Bool = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(alignment: .leading, spacing: LgSpacing.s8) {
            Text(title)
                .lgTextStyle(LgType.title3)
                .foregroundColor(LgColors.label)
            Text(bodyText)
                .lgTextStyle(LgType.body)
                .foregroundColor(LgColors.label2)
        }
        .padding(.horizontal, LgSpacing.pageHorizontal)
        .padding(.vertical, LgSpacing.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lgNativeGlass(
            in: shape,
            tint: LgColors.glassSheetBg,
            interactive: false,
            fallbackFill: useMaterial ? LgColors.glassSheetBg : LgColors.glassFallbackSheetFill,
            fallbackBorder: Color.white.opacity(0.14),
            fallbackUseMaterial: useMaterial
        )
    }
}
