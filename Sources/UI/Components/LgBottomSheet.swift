import SwiftUI

enum LgSheetDetent {
    case half
    case full
}

/// 全局统一底部弹出菜单容器：
/// - 单层悬浮圆角玻璃卡片，零外层套娃边框、零多余顶部留白
/// - 无异步 PreferenceKey 二次测量、单一顺滑弹簧动画（无双重动画重叠）
/// - 覆盖全屏并拦截底层交互，仅轻点卡片外空白关闭最上层，无下滑拖拽条、禁止下滑关闭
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
    var maxHeightRatio: CGFloat = 0.82
    var useMaterial: Bool = true
    var topCornerRadius: CGFloat = 24
    @ViewBuilder let content: () -> Content

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var useSlideMotion: Bool {
        motionEnabled && !reduceMotion
    }

    private var sheetAnimation: Animation {
        useSlideMotion
            ? .interactiveSpring(response: 0.24, dampingFraction: 0.94, blendDuration: 0)
            : .easeOut(duration: 0.14)
    }

    var body: some View {
        ZStack {
            if isPresented {
                GeometryReader { proxy in
                    let isLandscape = proxy.size.width > proxy.size.height
                    let horizontalMargin: CGFloat = isLandscape ? 0 : 12
                    let panelWidth: CGFloat = isLandscape
                        ? min(max(proxy.size.width * 0.56, 340), 500)
                        : max(proxy.size.width - horizontalMargin * 2, 260)
                    let bottomLift: CGFloat = proxy.safeAreaInsets.bottom > 0
                        ? max(proxy.safeAreaInsets.bottom - 14, 16)
                        : 14
                    let topAllowance = max(proxy.safeAreaInsets.top + 20, 40)
                    let effectiveRatio: CGFloat = initialDetent == .full
                        ? min(max(maxHeightRatio, 0.80), 0.88)
                        : min(max(maxHeightRatio, 0.68), 0.84)
                    let maxPanelHeight = max(min(proxy.size.height * effectiveRatio, proxy.size.height - topAllowance - bottomLift), 180)
                    let hasHeader = showHeader && (title?.isEmpty == false)
                    let headerReserve: CGFloat = hasHeader ? 56 : 0
                    let maxContentHeight = max(maxPanelHeight - headerReserve, 120)
                    let sheetShape = RoundedRectangle(cornerRadius: topCornerRadius, style: .continuous)

                    ZStack(alignment: .bottom) {
                        // 全屏遮罩：纯淡入淡出，拦截底层操作，轻点空白关闭最上层
                        LgColors.modalScrim
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                requestDismiss()
                            }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel("关闭弹窗")
                            .transition(.opacity)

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
                                                .frame(width: 32, height: 32)
                                                .background(Color.white.opacity(0.10), in: Circle())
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
                                                    .background(Color.white.opacity(0.10), in: Capsule(style: .continuous))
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
                            } else {
                                ViewThatFits(in: .vertical) {
                                    content()
                                        .fixedSize(horizontal: false, vertical: true)
                                    ScrollView(.vertical, showsIndicators: false) {
                                        content()
                                    }
                                    .frame(maxHeight: maxContentHeight)
                                }
                            }
                        }
                        .frame(width: panelWidth, alignment: .leading)
                        .background(LgColors.glassFallbackSheetFill, in: sheetShape)
                        .overlay(
                            sheetShape
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        )
                        .clipShape(sheetShape)
                        .compositingGroup()
                        .shadow(color: Color.black.opacity(0.38), radius: 18, x: 0, y: 6)
                        .padding(.bottom, bottomLift)
                        .contentShape(Rectangle())
                        .transition(
                            useSlideMotion
                                ? .move(edge: .bottom).combined(with: .opacity)
                                : .opacity
                        )
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
                .ignoresSafeArea()
                .accessibilityAction(.escape) {
                    requestDismiss()
                }
            }
        }
        .animation(sheetAnimation, value: isPresented)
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
