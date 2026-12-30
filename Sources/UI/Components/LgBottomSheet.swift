import SwiftUI

enum LgSheetDetent {
    case half
    case full
}

/// 全局统一液态玻璃居中弹出容器：
/// - 原生 iOS 26 `.lgNativeGlass` 液态玻璃材质（绝不使用 `.compositingGroup()` 破坏折射）
/// - 居中紧凑包裹，短菜单无冗余顶部栏/外框，长内容限高自动内部滚动
/// - 遮罩纯淡入淡出、卡片独立快速微缩淡入（0.18s）/ 淡出（0.14s），零双动效重叠
/// - 覆盖全屏并拦截底层交互，仅轻点卡片外空白关闭最上层，无下滑关闭
struct LgBottomSheet<Content: View>: View {
    @Binding var isPresented: Bool
    var title: String? = nil
    var showHeader: Bool = true
    var trailingTitle: String? = nil
    var trailingDisabled: Bool = false
    var onTrailingTap: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil
    var initialDetent: LgSheetDetent = .half
    var allowFullExpand: Bool = true
    var fitContent: Bool = false
    var maxHeightRatio: CGFloat = 0.78
    var useMaterial: Bool = true
    var topCornerRadius: CGFloat = 24
    @ViewBuilder let content: () -> Content

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var useScaleMotion: Bool {
        motionEnabled && !reduceMotion
    }

    private var openAnimation: Animation {
        .easeOut(duration: 0.18)
    }

    private var closeAnimation: Animation {
        .easeIn(duration: 0.14)
    }

    private var useAnimatedTransition: Bool {
        if #available(iOS 17.0, *) {
            return true
        }
        // iOS 16.0–16.1 SwiftUI 在弹层退场 transition 期间若底层大面积重绘（如切服）易触发 ViewGraph SIGTRAP
        return false
    }

    var body: some View {
        GeometryReader { proxy in
            let isLandscape = proxy.size.width > proxy.size.height
            let dialogWidth: CGFloat = isLandscape
                ? min(max(proxy.size.width * 0.50, 320), 440)
                : min(max(proxy.size.width - 48, 280), 356)
            let effectiveRatio: CGFloat = initialDetent == .full
                ? (isLandscape ? 0.84 : min(max(maxHeightRatio, 0.76), 0.82))
                : (isLandscape ? 0.76 : min(max(maxHeightRatio, 0.66), 0.74))
            let hasHeader = showHeader && (title?.isEmpty == false)
            let headerReserve: CGFloat = hasHeader ? 56 : 0
            let maxPanelHeight = max(proxy.size.height * effectiveRatio, 180)
            let maxContentHeight = max(maxPanelHeight - headerReserve, 120)
            let sheetShape = RoundedRectangle(cornerRadius: topCornerRadius, style: .continuous)

            ZStack {
                if isPresented {
                    ZStack {
                        // 全屏遮罩：纯淡入淡出，拦截底层操作，轻点空白关闭最上层
                        LgColors.modalScrim
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                requestDismiss()
                            }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel("关闭弹窗")
                            .zIndex(1)

                        // 居中原生液态玻璃卡片
                        VStack(alignment: .leading, spacing: 0) {
                            if hasHeader, let title {
                                ZStack {
                                    Text(title)
                                        .lgTextStyle(LgType.headline)
                                        .foregroundColor(LgColors.label)
                                        .lineLimit(1)
                                        .padding(.horizontal, 48)

                                    HStack(spacing: 8) {
                                        Button(action: requestDismiss) {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundColor(LgColors.label)
                                                .frame(width: 30, height: 30)
                                                .background(Color.white.opacity(0.12), in: Circle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("关闭")

                                        Spacer(minLength: 0)

                                        if let trailingTitle, let onTrailingTap {
                                            Button(action: onTrailingTap) {
                                                Text(trailingTitle)
                                                    .lgTextStyle(LgType.footnote.withWeight(.medium))
                                                    .foregroundColor(trailingDisabled ? LgColors.label3 : LgColors.tint)
                                                    .padding(.horizontal, 12)
                                                    .padding(.vertical, 6)
                                                    .background(Color.white.opacity(0.12), in: Capsule(style: .continuous))
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(trailingDisabled)
                                        }
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.top, 14)
                                .padding(.bottom, 10)
                            }

                            if initialDetent == .full {
                                ScrollView(.vertical, showsIndicators: false) {
                                    content()
                                }
                                .frame(maxHeight: maxContentHeight)
                            } else if fitContent {
                                content()
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxHeight: maxContentHeight)
                            } else {
                                content()
                                    .frame(maxHeight: maxContentHeight)
                            }
                        }
                        .frame(width: dialogWidth, alignment: .leading)
                        .lgNativeGlass(
                            in: sheetShape,
                            tint: LgColors.glassSheetBg,
                            interactive: false,
                            fallbackFill: useMaterial ? LgColors.glassSheetBg : LgColors.glassFallbackSheetFill,
                            fallbackBorder: Color.white.opacity(0.18),
                            fallbackUseMaterial: useMaterial
                        )
                        .clipShape(sheetShape)
                        .shadow(color: Color.black.opacity(0.42), radius: 22, x: 0, y: 10)
                        .contentShape(Rectangle())
                        .zIndex(2)
                    }
                    .transition(
                        useAnimatedTransition
                            ? (useScaleMotion ? .opacity.combined(with: .scale(scale: 0.94)) : .opacity)
                            : .identity
                    )
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .animation(useAnimatedTransition ? (isPresented ? openAnimation : closeAnimation) : nil, value: isPresented)
        }
        .ignoresSafeArea()
        .allowsHitTesting(isPresented)
        .accessibilityAction(.escape) {
            requestDismiss()
        }
    }

    private func requestDismiss() {
        guard isPresented else { return }
        isPresented = false
        onDismiss?()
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
