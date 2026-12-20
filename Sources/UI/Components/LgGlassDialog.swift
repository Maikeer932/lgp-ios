import SwiftUI

/// Shared confirmation card for security and destructive operations.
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
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape) { isPresented = false }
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
            ViewThatFits(in: .vertical) {
                content().fixedSize(horizontal: false, vertical: true)
                ScrollView { content() }
            }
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
                    Button(role: .destructive, action: onConfirm) {
                        Text(confirmText)
                            .lgTextStyle(LgType.headline)
                            .foregroundColor(LgColors.danger)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(LgColors.danger.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!confirmEnabled)
                    .opacity(confirmEnabled ? 1 : 0.5)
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
        .frame(maxWidth: 380)
        .modifier(LgModalSurface(radius: 28))
    }
}
