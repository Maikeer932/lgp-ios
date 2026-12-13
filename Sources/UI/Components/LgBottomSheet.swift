import SwiftUI

enum LgSheetDetent {
    case half
    case full
}

/// 底部弹层（1:1 照抄安卓 LgBottomSheet.kt & 规格 §4.14）。
struct LgBottomSheet<Content: View>: View {
    @Binding var isPresented: Bool
    var title: String? = nil
    var initialDetent: LgSheetDetent = .half
    var allowFullExpand: Bool = true
    var useMaterial: Bool = true
    var topCornerRadius: CGFloat = LgShapes.sheetTopRadius
    @ViewBuilder let content: () -> Content

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var detent: LgSheetDetent = .half
    @State private var dragTranslation: CGFloat = 0

    var body: some View {
        if isPresented {
            GeometryReader { proxy in
                let sheetHeight = proxy.size.height * 0.92
                let halfOffset = sheetHeight * 0.45
                let baseOffset = (detent == .full && allowFullExpand) ? 0 : halfOffset
                let currentOffset = max(0, baseOffset + dragTranslation)
                let sheetShape = LgTopRoundedRectangle(radius: topCornerRadius)

                ZStack(alignment: .bottom) {
                    LgColors.modalScrim
                        .ignoresSafeArea()
                        .onTapGesture {
                            dismiss()
                        }

                    VStack(alignment: .leading, spacing: 0) {
                        // 顶部拖动条 36×5
                        HStack {
                            Spacer()
                            Capsule(style: .continuous)
                                .fill(LgColors.sheetHandleColor)
                                .frame(width: LgSpacing.sheetHandleWidth, height: LgSpacing.sheetHandleHeight)
                            Spacer()
                        }
                        .padding(.top, LgSpacing.s8)
                        .padding(.bottom, LgSpacing.s12)

                        if let title, !title.isEmpty {
                            Text(title)
                                .lgTextStyle(LgType.title3)
                                .foregroundColor(LgColors.label)
                                .padding(.horizontal, LgSpacing.pageHorizontal)
                                .padding(.vertical, LgSpacing.s4)
                            Spacer().frame(height: LgSpacing.s8)
                        }

                        content()
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: sheetHeight)
                    .background {
                        if useMaterial {
                            ZStack {
                                sheetShape.fill(.ultraThinMaterial)
                                sheetShape.fill(LgColors.glassSheetBg)
                            }
                        } else {
                            sheetShape.fill(LgColors.glassFallbackSheetFill)
                        }
                    }
                    .clipShape(sheetShape)
                    .overlay {
                        sheetShape
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                    .offset(y: currentOffset)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                dragTranslation = value.translation.height
                            }
                            .onEnded { value in
                                let predicted = baseOffset + value.predictedEndTranslation.height
                                let dismissThreshold = halfOffset + (sheetHeight - halfOffset) * 0.30
                                withAnimation(motionEnabled ? LgMotion.springStandard : LgMotion.fadeFast) {
                                    dragTranslation = 0
                                    if predicted > dismissThreshold || value.translation.height > 140 {
                                        isPresented = false
                                    } else if allowFullExpand && predicted < halfOffset * 0.55 {
                                        detent = .full
                                    } else {
                                        detent = .half
                                    }
                                }
                            }
                    )
                }
                .onAppear {
                    detent = initialDetent
                    dragTranslation = 0
                }
            }
            .ignoresSafeArea(edges: .bottom)
            .transition(.opacity)
        }
    }

    private func dismiss() {
        withAnimation(motionEnabled ? LgMotion.fadeFast : nil) {
            isPresented = false
        }
    }
}

/// 静态预览用底部弹层卡片（供组件总览页展示样式）。
struct LgBottomSheetCardPreview: View {
    var title: String
    var bodyText: String
    var useMaterial: Bool = true

    var body: some View {
        let shape = LgShapes.sheetTop
        VStack(alignment: .leading, spacing: LgSpacing.s8) {
            HStack {
                Spacer()
                Capsule(style: .continuous)
                    .fill(LgColors.sheetHandleColor)
                    .frame(width: LgSpacing.sheetHandleWidth, height: LgSpacing.sheetHandleHeight)
                Spacer()
            }
            .padding(.top, LgSpacing.s8)
            Text(title)
                .lgTextStyle(LgType.title3)
                .foregroundColor(LgColors.label)
            Text(bodyText)
                .lgTextStyle(LgType.body)
                .foregroundColor(LgColors.label2)
        }
        .padding(.horizontal, LgSpacing.pageHorizontal)
        .padding(.bottom, LgSpacing.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if useMaterial {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(LgColors.glassSheetBg)
                }
            } else {
                shape.fill(LgColors.glassFallbackSheetFill)
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
    }
}
