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

/// One material per modal; avoid glass over a second blurred sheet.
struct LgModalSurface: ViewModifier {
    var radius: CGFloat
    var useMaterial: Bool = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if reduceTransparency || !useMaterial {
                    shape.fill(Color(white: 0.145))
                } else {
                    shape.fill(.regularMaterial)
                        .overlay(shape.fill(Color(white: 0.12).opacity(0.54)))
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.23), .white.opacity(0.05)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.8
                )
                .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
    }
}

/// Keep long forms in their own scroll view; compact sheets measure the rows.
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
    var topCornerRadius: CGFloat = 28
    @ViewBuilder let content: () -> Content

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var measuredContentHeight: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var offset: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            panel(in: proxy)
                .animation(motionEnabled && !reduceMotion ? LgMotion.springStandard : nil, value: isPresented)
        }
        .allowsHitTesting(isPresented)
    }

    private func panel(in proxy: GeometryProxy) -> some View {
        ZStack {
            if isPresented {
                let wide = proxy.size.width > proxy.size.height
                let inset: CGFloat = wide ? 14 : 8
                let width = min(max(1, proxy.size.width - 2 * inset), wide ? 390 : 560)
                let full = initialDetent == .full && !fitContent
                let height = max(60, proxy.size.height * ((wide || full) ? 0.96 : maxHeightRatio) - 104)
                ZStack(alignment: wide ? .trailing : .bottom) {
                    LgColors.modalScrim
                        .ignoresSafeArea()
                        .onTapGesture { dismiss() }
                        .accessibilityHidden(true)
                        .transition(.opacity)

                    VStack(alignment: .leading, spacing: 0) {
                        handle
                        if let title, !title.isEmpty {
                            header(title)
                        }
                        if full {
                            content()
                                .frame(height: height)
                        } else {
                            ScrollView(.vertical, showsIndicators: true) {
                                measuredBody
                            }
                            .frame(height: measuredContentHeight > 0 ? min(measuredContentHeight, height) : height)
                            .onPreferenceChange(LgPopupContentHeightKey.self) { value in
                                if abs(value - measuredContentHeight) > 1 {
                                    measuredContentHeight = value
                                }
                            }
                        }
                    }
                    .padding(.bottom, 14)
                    .frame(width: width)
                    .modifier(LgModalSurface(radius: topCornerRadius, useMaterial: useMaterial))
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { dismiss() }
                    .padding(inset)
                    .offset(y: offset)
                    .transition(motionEnabled && !reduceMotion ? .move(edge: wide ? .trailing : .bottom) : .opacity)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .frame(width: proxy.size.width, height: proxy.size.height)
    }

    private var handle: some View {
        Capsule()
            .fill(Color.white.opacity(0.34))
            .frame(width: 42, height: 5)
            .frame(maxWidth: .infinity, minHeight: 28)
            .contentShape(Rectangle())
            .accessibilityHidden(true)
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .updating($offset) { drag, value, _ in
                        value = max(0, drag.translation.height)
                    }
                    .onEnded { drag in
                        if drag.translation.height > 76 ||
                            (drag.translation.height > 22 && drag.predictedEndTranslation.height > 150) {
                            dismiss()
                        }
                    }
            )
    }

    private func header(_ title: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .lgTextStyle(LgType.headline)
                .foregroundColor(LgColors.label)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let trailingTitle, let onTrailingTap {
                Button(action: onTrailingTap) {
                    Text(trailingTitle)
                        .lgTextStyle(LgType.footnote.withWeight(.medium))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 36)
                        .background(Color.white.opacity(0.12), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.12), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
        .foregroundColor(LgColors.label)
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.bottom, 8)
    }

    private var measuredBody: some View {
        VStack(spacing: 0) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                GeometryReader { contentGeo in
                    Color.clear.preference(key: LgPopupContentHeightKey.self, value: contentGeo.size.height)
                }
            )
    }

    private func dismiss() {
        withAnimation(motionEnabled && !reduceMotion ? LgMotion.fadeFast : nil) {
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
        .modifier(LgModalSurface(radius: 28, useMaterial: useMaterial))
    }
}
