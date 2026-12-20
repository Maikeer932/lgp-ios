import SwiftUI

enum LgSheetDetent {
    case half
    case full
}

/// 居中自适应玻璃弹出弹窗（紧凑精致，内容少时紧贴高度、超长时自动内部滚动）。
/// 保留原有参数签名以零破坏兼容所有设置页、播放页与截图调用点。
struct LgBottomSheet<Content: View>: View {
    @Binding var isPresented: Bool
    var title: String? = nil
    var trailingTitle: String? = nil
    var onTrailingTap: (() -> Void)? = nil
    var initialDetent: LgSheetDetent = .half
    var allowFullExpand: Bool = true
    var fitContent: Bool = false
    var maxHeightRatio: CGFloat = 0.68
    var useMaterial: Bool = true
    var topCornerRadius: CGFloat = 20
    @ViewBuilder let content: () -> Content

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled

    var body: some View {
        if isPresented {
            GeometryReader { proxy in
                let isLandscape = proxy.size.width > proxy.size.height
                let dialogWidth: CGFloat = isLandscape
                    ? min(max(proxy.size.width * 0.42, 300), 360)
                    : min(max(proxy.size.width - 56, 260), 330)
                let heightRatio: CGFloat = isLandscape ? 0.72 : min(maxHeightRatio, 0.66)
                let dialogMaxHeight = max(proxy.size.height * heightRatio, 200)
                let dialogShape = RoundedRectangle(cornerRadius: topCornerRadius, style: .continuous)

                ZStack {
                    LgColors.modalScrim
                        .ignoresSafeArea()
                        .onTapGesture {
                            dismiss()
                        }

                    VStack(alignment: .leading, spacing: 0) {
                        if let title, !title.isEmpty {
                            HStack(alignment: .center, spacing: 8) {
                                Text(title)
                                    .lgTextStyle(LgType.headline)
                                    .foregroundColor(LgColors.label)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                if let trailingTitle, let onTrailingTap {
                                    Text(trailingTitle)
                                        .lgTextStyle(LgType.footnote.withWeight(.medium))
                                        .foregroundColor(LgColors.label)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .lgLiquidGlassButton(
                                            shape: Capsule(style: .continuous),
                                            fill: LgLiquidGlassDefaults.clearFill,
                                            useMaterial: false,
                                            action: onTrailingTap
                                        )
                                }
                                Button(action: dismiss) {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(LgColors.label2)
                                        .frame(width: 28, height: 28)
                                        .background(Color.white.opacity(0.10), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("关闭")
                            }
                            .padding(.leading, 16)
                            .padding(.trailing, 10)
                            .padding(.top, 12)
                            .padding(.bottom, 8)
                        } else {
                            Spacer().frame(height: 10)
                        }

                        // 内容放得下时紧凑贴合高度，不撑大弹窗；超出上限时自动切换滚动
                        ViewThatFits(in: .vertical) {
                            content()
                                .fixedSize(horizontal: false, vertical: true)
                            ScrollView(.vertical, showsIndicators: false) {
                                content()
                            }
                        }
                        .padding(.bottom, 10)
                    }
                    .frame(width: dialogWidth, alignment: .leading)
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
                    .shadow(color: Color.black.opacity(0.45), radius: 20, x: 0, y: 10)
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
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: LgSpacing.s8) {
            Text(title)
                .lgTextStyle(LgType.headline)
                .foregroundColor(LgColors.label)
            Text(bodyText)
                .lgTextStyle(LgType.body)
                .foregroundColor(LgColors.label2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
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
