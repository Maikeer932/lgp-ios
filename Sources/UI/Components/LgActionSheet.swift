import SwiftUI

struct LgActionSheetItem: Identifiable {
    let id = UUID()
    let label: String
    var isDestructive: Bool = false
    let action: () -> Void
}

/// 仿 iOS 底部操作表（1:1 照抄安卓 LgActionSheet.kt）。
struct LgActionSheet: View {
    @Binding var isPresented: Bool
    var title: String? = nil
    var message: String? = nil
    let actions: [LgActionSheetItem]
    var cancelLabel: String = "取消"

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled

    var body: some View {
        if isPresented {
            ZStack(alignment: .bottom) {
                LgColors.modalScrim
                    .ignoresSafeArea()
                    .onTapGesture { dismiss() }

                LgActionSheetContent(
                    title: title,
                    message: message,
                    actions: actions,
                    cancelLabel: cancelLabel,
                    onDismiss: dismiss
                )
                .padding(.horizontal, LgSpacing.s12)
                .padding(.bottom, LgSpacing.s12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            .animation(motionEnabled ? LgMotion.springStandard : LgMotion.fadeFast, value: isPresented)
        }
    }

    private func dismiss() {
        withAnimation(motionEnabled ? LgMotion.fadeFast : nil) {
            isPresented = false
        }
    }
}

struct LgActionSheetContent: View {
    var title: String? = nil
    var message: String? = nil
    let actions: [LgActionSheetItem]
    var cancelLabel: String = "取消"
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: LgSpacing.s8) {
            VStack(spacing: 0) {
                if (title?.isEmpty == false) || (message?.isEmpty == false) {
                    VStack(spacing: LgSpacing.s4) {
                        if let title, !title.isEmpty {
                            Text(title)
                                .lgTextStyle(LgType.footnote)
                                .foregroundColor(LgColors.label2)
                                .multilineTextAlignment(.center)
                        }
                        if let message, !message.isEmpty {
                            Text(message)
                                .lgTextStyle(LgType.caption1)
                                .foregroundColor(LgColors.label3)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, LgSpacing.s16)
                    .padding(.vertical, LgSpacing.s12)

                    Rectangle()
                        .fill(LgColors.separator)
                        .frame(height: LgSpacing.hairline)
                }

                ForEach(Array(actions.enumerated()), id: \.element.id) { index, item in
                    Button {
                        onDismiss()
                        item.action()
                    } label: {
                        Text(item.label)
                            .lgTextStyle(LgType.body)
                            .foregroundColor(item.isDestructive ? LgColors.danger : LgColors.tint)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: LgSpacing.primaryButtonHeight)
                            .padding(.horizontal, LgSpacing.s16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index < actions.count - 1 {
                        Rectangle()
                            .fill(LgColors.separator)
                            .frame(height: LgSpacing.hairline)
                    }
                }
            }
            .background(LgColors.bgElevated)
            .clipShape(LgShapes.m)

            Text(cancelLabel)
                .lgTextStyle(LgType.headline)
                .foregroundColor(LgColors.tint)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: LgSpacing.primaryButtonHeight)
                .lgLiquidGlassButton(
                    shape: LgShapes.m,
                    fill: LgColors.bgElevated,
                    useMaterial: false,
                    interactionScale: 1.02,
                    action: onDismiss
                )
        }
        .frame(maxWidth: .infinity)
    }
}
