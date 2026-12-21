import SwiftUI

enum LgSheetDetent {
    case half
    case full
}

private struct LgPopupContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

/// 全局统一底部弹出菜单容器（以「播放线路」菜单为视觉基准）：
/// - 短菜单按内容自适应高度，长菜单限高并内部滚动，标题与关闭按钮始终固定可见
/// - 覆盖全屏并拦截底层交互，仅轻点面板外空白关闭最上层，无下滑拖拽条、禁止下滑关闭
/// - 打开 0.18s / 关闭 0.14s 短位移配透明度，减少动态效果时仅淡变
struct LgBottomSheet<Content: View>: View {
    @Binding var isPresented: Bool
    var title: String? = nil
    var trailingTitle: String? = nil
    var trailingDisabled: Bool = false
    var onTrailingTap: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil
    var initialDetent: LgSheetDetent = .half
    var allowFullExpand: Bool = true
    var fitContent: Bool = false
    var maxHeightRatio: CGFloat = 0.84
    var useMaterial: Bool = true
    var topCornerRadius: CGFloat = 28
    @ViewBuilder let content: () -> Content

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var measuredContentHeight: CGFloat = 0
    @State private var isRendered: Bool = false
    @State private var isVisible: Bool = false
    @State private var transitionToken: Int = 0

    private var useSlideMotion: Bool {
        motionEnabled && !reduceMotion
    }

    var body: some View {
        ZStack {
            if isRendered {
                GeometryReader { proxy in
                    let isLandscape = proxy.size.width > proxy.size.height
                    let panelWidth: CGFloat = isLandscape
                        ? min(max(proxy.size.width * 0.62, 360), 540)
                        : proxy.size.width
                    let bottomInset = max(proxy.safeAreaInsets.bottom, 16)
                    let topAllowance = max(proxy.safeAreaInsets.top + 24, 44)
                    let effectiveRatio: CGFloat = {
                        if initialDetent == .full { return min(max(maxHeightRatio, 0.82), 0.90) }
                        return isLandscape ? min(max(maxHeightRatio, 0.78), 0.88) : min(max(maxHeightRatio, 0.72), 0.86)
                    }()
                    let maxPanelHeight = max(min(proxy.size.height * effectiveRatio, proxy.size.height - topAllowance), 200)
                    let headerReserve: CGFloat = (title?.isEmpty == false) ? 62 : 12
                    let maxContentHeight = max(maxPanelHeight - headerReserve - bottomInset, 120)
                    let needsScroll = measuredContentHeight > maxContentHeight + 1
                    let sheetShape = UnevenRoundedRectangle(
                        topLeadingRadius: topCornerRadius,
                        bottomLeadingRadius: isLandscape ? 22 : 0,
                        bottomTrailingRadius: isLandscape ? 22 : 0,
                        topTrailingRadius: topCornerRadius,
                        style: .continuous
                    )

                    ZStack(alignment: .bottom) {
                        // 全屏遮罩：拦截底层一切操作，仅轻点面板外空白关闭最上层
                        LgColors.modalScrim
                            .opacity(isVisible ? 1 : 0)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                requestDismiss()
                            }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel("关闭弹窗")

                        VStack(alignment: .leading, spacing: 0) {
                            if let title, !title.isEmpty {
                                ZStack {
                                    Text(title)
                                        .lgTextStyle(LgType.headline)
                                        .foregroundColor(LgColors.label)
                                        .lineLimit(1)
                                        .padding(.horizontal, 52)

                                    HStack(spacing: 8) {
                                        Button(action: requestDismiss) {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundColor(LgColors.label)
                                                .frame(width: 36, height: 36)
                                                .background(.thinMaterial, in: Circle())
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
                                                    .padding(.vertical, 7)
                                                    .background(.thinMaterial, in: Capsule(style: .continuous))
                                            }
                                            .buttonStyle(.plain)
                                            .disabled(trailingDisabled)
                                        }
                                    }
                                }
                                .padding(.horizontal, 18)
                                .padding(.top, 16)
                                .padding(.bottom, 12)
                            } else {
                                Spacer().frame(height: 12)
                            }

                            if needsScroll {
                                ScrollView(.vertical, showsIndicators: false) {
                                    measuredBody
                                }
                                .frame(height: maxContentHeight)
                            } else {
                                measuredBody
                            }
                        }
                        .padding(.bottom, isLandscape ? 16 : bottomInset)
                        .frame(width: panelWidth, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(
                            sheetShape
                                .fill(useMaterial ? LgColors.glassSheetBg : LgColors.glassFallbackSheetFill)
                                .background(
                                    Group {
                                        if useMaterial {
                                            sheetShape.fill(.ultraThinMaterial)
                                        }
                                    }
                                )
                        )
                        .overlay(
                            sheetShape
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        )
                        .clipShape(sheetShape)
                        .shadow(color: Color.black.opacity(0.45), radius: 24, x: 0, y: -4)
                        .padding(.bottom, isLandscape ? max(proxy.safeAreaInsets.bottom, 12) : 0)
                        .contentShape(Rectangle())
                        .opacity(isVisible ? 1 : 0)
                        .offset(y: (useSlideMotion && !isVisible) ? 28 : 0)
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .onPreferenceChange(LgPopupContentHeightKey.self) { h in
                        if abs(h - measuredContentHeight) > 1 {
                            measuredContentHeight = h
                        }
                    }
                }
                .ignoresSafeArea()
                .accessibilityAction(.escape) {
                    requestDismiss()
                }
            }
        }
        .onAppear {
            if isPresented {
                isRendered = true
                isVisible = true
            }
        }
        .onChange(of: isPresented) { presented in
            if presented {
                presentSheet()
            } else {
                hideSheet()
            }
        }
    }

    private var measuredBody: some View {
        content()
            .background(
                GeometryReader { contentGeo in
                    Color.clear.preference(key: LgPopupContentHeightKey.self, value: contentGeo.size.height)
                }
            )
    }

    private func presentSheet() {
        transitionToken += 1
        measuredContentHeight = 0
        isRendered = true
        if useSlideMotion {
            isVisible = false
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.18)) {
                    isVisible = true
                }
            }
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                isVisible = true
            }
        }
    }

    private func hideSheet() {
        guard isRendered else { return }
        transitionToken += 1
        let token = transitionToken
        let duration: Double = 0.14
        withAnimation(.easeIn(duration: duration)) {
            isVisible = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.02) {
            if transitionToken == token && !isPresented {
                isRendered = false
            }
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
