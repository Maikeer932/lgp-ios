import SwiftUI

/// 流光画廊登录页（1:1 照抄安卓 LoginScreen.kt，对应截图 01b_login）。
struct LoginScreen: View {
    var apiClient: EmbyApiClient?
    var sessionStore: SessionStore?
    var posterUrls: [URL]
    var onLoginSuccess: () -> Void
    var onBack: (() -> Void)?

    @State private var username: String
    @State private var password: String
    @State private var loading: Bool = false
    @State private var errorMessage: String? = nil

    init(
        apiClient: EmbyApiClient? = nil,
        sessionStore: SessionStore? = nil,
        posterUrls: [URL] = [],
        initialUsername: String = "",
        initialPassword: String = "",
        onLoginSuccess: @escaping () -> Void = {},
        onBack: (() -> Void)? = nil
    ) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
        self.posterUrls = posterUrls
        self.onLoginSuccess = onLoginSuccess
        self.onBack = onBack
        _username = State(initialValue: initialUsername)
        _password = State(initialValue: initialPassword)
    }

    var body: some View {
        ZStack {
            LgColors.detailDarkMatteBg.ignoresSafeArea()

            AnimatedPosterWall(posterUrls: posterUrls, wallOpacity: 0.52)
                .ignoresSafeArea()

            LinearGradient(
                stops: [
                    .init(color: LgColors.detailDarkMatteBg.opacity(0.62), location: 0.0),
                    .init(color: LgColors.detailDarkMatteBg.opacity(0.84), location: 0.45),
                    .init(color: LgColors.detailDarkMatteBg.opacity(0.96), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            if let onBack {
                VStack {
                    HStack {
                        LgLiquidGlassIconButton(
                            systemName: "chevron.left",
                            size: 36,
                            iconSize: 18,
                            iconTint: LgColors.label,
                            action: onBack
                        )
                        Spacer()
                    }
                    .padding(.leading, 16)
                    .padding(.top, 10)
                    Spacer()
                }
            }

            VStack(spacing: 0) {
                LgBrandIconView(size: 64)
                Spacer().frame(height: 14)
                Text("流光画廊")
                    .lgTextStyle(LgType.displayMedium)
                    .foregroundColor(LgColors.label)

                Spacer().frame(height: 32)

                LgGlassInputField(
                    text: $username,
                    placeholder: "用户名",
                    enabled: !loading,
                    accessibilityId: "login_username_field"
                )
                Spacer().frame(height: 12)
                LgGlassInputField(
                    text: $password,
                    placeholder: "密码",
                    enabled: !loading,
                    isSecure: true,
                    accessibilityId: "login_password_field",
                    onSubmit: submit
                )

                if let errorMessage, !errorMessage.isEmpty {
                    Spacer().frame(height: 12)
                    Text(errorMessage)
                        .lgTextStyle(LgType.footnote)
                        .foregroundColor(LgColors.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer().frame(height: 24)

                LgPrimaryButton(
                    title: loading ? "登录中..." : "登录",
                    enabled: !loading,
                    cornerRadius: 26,
                    action: submit
                )
                .accessibilityIdentifier("login_submit_button")
            }
            .padding(.horizontal, 24)
        }
        .preferredColorScheme(.dark)
    }

    private func submit() {
        let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.isEmpty {
            errorMessage = "请输入用户名"
            return
        }
        guard !loading, let apiClient, let sessionStore else { return }
        loading = true
        errorMessage = nil
        Task {
            defer { Task { @MainActor in loading = false } }
            do {
                let resp = try await apiClient.authenticateByName(
                    username: u,
                    password: password,
                    baseUrl: EmbyApiClient.galleryBaseUrl
                )
                if resp.accessToken.isEmpty || resp.user.id.isEmpty {
                    await MainActor.run { errorMessage = "登录响应缺少凭据" }
                } else {
                    await MainActor.run {
                        sessionStore.saveGallerySession(
                            UserSession(
                                accessToken: resp.accessToken,
                                userId: resp.user.id,
                                username: resp.user.name.isEmpty ? u : resp.user.name
                            )
                        )
                    }
                    _ = await apiClient.refreshGalleryLine2Entitlement()
                    await MainActor.run { onLoginSuccess() }
                }
            } catch let err as ApiError {
                await MainActor.run { errorMessage = err.serverMessage }
            } catch is UntrustedServerCertError {
                await MainActor.run { errorMessage = "证书校验失败（网络可能被拦截）" }
            } catch {
                await MainActor.run { errorMessage = "连不上服务器，检查一下地址或换条线路" }
            }
        }
    }
}

struct LgGlassInputField: View {
    @Binding var text: String
    let placeholder: String
    var enabled: Bool = true
    var isSecure: Bool = false
    var accessibilityId: String? = nil
    var onSubmit: (() -> Void)? = nil

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(placeholder)
                    .lgTextStyle(LgType.callout)
                    .foregroundColor(LgColors.label3)
            }
            if isSecure {
                SecureField("", text: $text)
                    .font(LgType.callout.font)
                    .foregroundColor(LgColors.label)
                    .disabled(!enabled)
                    .submitLabel(.done)
                    .onSubmit { onSubmit?() }
                    .accessibilityIdentifier(accessibilityId ?? "")
            } else {
                TextField("", text: $text)
                    .font(LgType.callout.font)
                    .foregroundColor(LgColors.label)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(!enabled)
                    .submitLabel(.next)
                    .onSubmit { onSubmit?() }
                    .accessibilityIdentifier(accessibilityId ?? "")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .frame(maxWidth: .infinity)
        .lgGlassSurface(
            shape: RoundedRectangle(cornerRadius: 16, style: .continuous),
            fillColor: LgColors.glassFill,
            borderColor: LgColors.glassBorder,
            useMaterial: false
        )
    }
}
