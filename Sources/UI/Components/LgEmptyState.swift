import SwiftUI

/// 空状态组件（1:1 照抄安卓 LgEmptyState.kt）。
struct LgEmptyState: View {
    let title: String
    var description: String? = nil
    var systemImage: String = "film"
    var actionLabel: String? = nil
    var onAction: (() -> Void)? = nil
    var isVisible: Bool = true

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var floatUp = false

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: systemImage)
                .font(.system(size: 52, weight: .light))
                .foregroundColor(LgColors.label2)
                .frame(width: 64, height: 64)
                .offset(y: (isVisible && motionEnabled && floatUp) ? -4 : (isVisible && motionEnabled ? 4 : 0))
                .onAppear {
                    guard isVisible && motionEnabled else { return }
                    withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: true)) {
                        floatUp = true
                    }
                }

            Spacer().frame(height: LgSpacing.s16)

            Text(title)
                .lgTextStyle(LgType.title3)
                .foregroundColor(LgColors.label)
                .multilineTextAlignment(.center)

            if let description, !description.isEmpty {
                Spacer().frame(height: LgSpacing.s8)
                Text(description)
                    .lgTextStyle(LgType.footnote)
                    .foregroundColor(LgColors.label2)
                    .multilineTextAlignment(.center)
            }

            if let actionLabel, !actionLabel.isEmpty, let onAction {
                Spacer().frame(height: LgSpacing.s20)
                LgSecondaryButton(
                    title: actionLabel,
                    fullWidth: false,
                    action: onAction
                )
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, LgSpacing.s32)
        .padding(.vertical, LgSpacing.s32)
    }
}
