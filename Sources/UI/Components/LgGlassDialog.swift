import SwiftUI

/// 统一液态玻璃对话框（1:1 照抄安卓 LgGlassDialog.kt：仅用于发现新版本 & 删除观看记录）。
struct LgGlassDialog<Content: View>: View {
    @Binding var isPresented: Bool
    let title: String
    let confirmText: String
    let onConfirm: () -> Void
    var dismissText: String? = nil
    var onDismissButton: (() -> Void)? = nil
    var confirmEnabled: Bool = true
    var destructive: Bool = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        if isPresented {
            ZStack {
                LgColors.modalScrim
                    .ignoresSafeArea()
                    .onTapGesture {
                        isPresented = false
                    }

                LgGlassDialogCard(
                    title: title,
                    confirmText: confirmText,
                    onConfirm: onConfirm,
                    dismissText: dismissText,
                    onDismissButton: onDismissButton ?? { isPresented = false },
                    confirmEnabled: confirmEnabled,
                    destructive: destructive,
                    content: content
                )
                .padding(.horizontal, 24)
            }
            .transition(.opacity)
        }
    }
}

struct LgGlassDialogCard<Content: View>: View {
    let title: String
    let confirmText: String
    let onConfirm: () -> Void
    var dismissText: String? = nil
    var onDismissButton: () -> Void = {}
    var confirmEnabled: Bool = true
    var destructive: Bool = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .lgTextStyle(LgType.title3)
                .foregroundColor(LgColors.label)

            Spacer().frame(height: 12)
            content()
            Spacer().frame(height: 18)

            HStack(spacing: 10) {
                if let dismissText, !dismissText.isEmpty {
                    LgSecondaryButton(
                        title: dismissText,
                        cornerRadius: LgShapes.mRadius,
                        useMaterial: false,
                        action: onDismissButton
                    )
                }
                if destructive {
                    LgSecondaryButton(
                        title: confirmText,
                        enabled: confirmEnabled,
                        cornerRadius: LgShapes.mRadius,
                        useMaterial: false,
                        action: onConfirm
                    )
                } else {
                    LgPrimaryButton(
                        title: confirmText,
                        enabled: confirmEnabled,
                        cornerRadius: LgShapes.mRadius,
                        useMaterial: false,
                        action: onConfirm
                    )
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lgGlassSurface(
            shape: RoundedRectangle(cornerRadius: 24, style: .continuous),
            fillColor: LgColors.glassSheetBg,
            borderColor: Color.white.opacity(0.18),
            useMaterial: true
        )
    }
}
