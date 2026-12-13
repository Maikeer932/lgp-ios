import SwiftUI
import UIKit

/// 添加其他 Emby 服务器页（1:1 对齐 §4.4：剪贴板识别、候选协议探测、单服自签证书指纹确认）。
struct AddServerScreen: View {
    let apiClient: EmbyApiClient
    let sessionStore: SessionStore
    var onSuccess: () -> Void
    var onBack: () -> Void

    @State private var address = ""
    @State private var port = ""
    @State private var username = ""
    @State private var password = ""
    @State private var remark = ""
    @State private var extraUrls: [String] = []
    @State private var loading = false
    @State private var errorMessage: String? = nil
    @State private var cleartextWarning = false
    @State private var pendingCertError: UntrustedServerCertError? = nil

    var body: some View {
        ZStack {
            LgAmbientBackdrop(preset: .settings)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: LgSpacing.s16) {
                    HStack {
                        LgLiquidGlassIconButton(systemName: "chevron.left", size: 38, iconSize: 18, action: onBack)
                        Text("添加 Emby 服务器")
                            .lgTextStyle(LgType.title2)
                            .foregroundColor(LgColors.label)
                        Spacer()
                        LgTextButton(title: "粘贴识别", action: pasteFromClipboard)
                    }

                    VStack(spacing: LgSpacing.s12) {
                        LgGlassInputField(text: $address, placeholder: "服务器地址（域名或 IP）", enabled: !loading)
                        LgGlassInputField(text: $port, placeholder: "端口（选填，如 8096）", enabled: !loading)
                        LgGlassInputField(text: $username, placeholder: "用户名", enabled: !loading)
                        LgGlassInputField(text: $password, placeholder: "密码", enabled: !loading, isSecure: true)
                        LgGlassInputField(text: $remark, placeholder: "备注名称（选填）", enabled: !loading)
                    }

                    if cleartextWarning {
                        Text("当前使用 HTTP 明文连接（未加密）")
                            .lgTextStyle(LgType.footnote)
                            .foregroundColor(LgColors.warning)
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .lgTextStyle(LgType.footnote)
                            .foregroundColor(LgColors.danger)
                    }

                    LgPrimaryButton(
                        title: loading ? "连接中..." : "添加并登录",
                        enabled: !loading,
                        action: submit
                    )
                }
                .padding(.horizontal, LgSpacing.pageHorizontal)
                .padding(.top, LgSpacing.s12)
                .padding(.bottom, LgSpacing.s32)
            }

            if let certErr = pendingCertError {
                LgGlassDialog(
                    isPresented: Binding(
                        get: { pendingCertError != nil },
                        set: { if !$0 { pendingCertError = nil } }
                    ),
                    title: "信任自签证书？",
                    confirmText: "信任并继续",
                    onConfirm: {
                        apiClient.certTrustStore.trust(
                            hostPortKey: certErr.hostPortKey,
                            sha256Fingerprint: certErr.sha256Fingerprint
                        )
                        pendingCertError = nil
                        submit()
                    },
                    dismissText: "取消",
                    onDismissButton: { pendingCertError = nil }
                ) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("服务器 \(certErr.hostPortKey) 的证书不受系统信任。仅信任此服务器的该张证书：")
                            .lgTextStyle(LgType.footnote)
                            .foregroundColor(LgColors.label2)
                        Text(certErr.sha256Fingerprint)
                            .lgTextStyle(LgType.caption1, tabularNums: true)
                            .foregroundColor(LgColors.label)
                    }
                }
            }
        }
        .onAppear {
            if address.isEmpty {
                pasteFromClipboard()
            }
        }
        .preferredColorScheme(.dark)
    }

    private func pasteFromClipboard() {
        guard let raw = UIPasteboard.general.string, !raw.isEmpty else { return }
        let parsed = ServerUrlParser.parseClipboardText(raw)
        guard parsed.hasAnyField else { return }
        if !parsed.address.isEmpty { address = parsed.address }
        if !parsed.port.isEmpty { port = parsed.port }
        if !parsed.username.isEmpty { username = parsed.username }
        if !parsed.password.isEmpty { password = parsed.password }
        if !parsed.remark.isEmpty { remark = parsed.remark }
        extraUrls = parsed.extraUrls
    }

    private func submit() {
        let candidates = ServerUrlParser.buildCandidateUrls(rawAddress: address, rawPort: port)
        guard !candidates.isEmpty else {
            errorMessage = "请输入有效的服务器地址"
            return
        }
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else {
            errorMessage = "请输入用户名"
            return
        }
        guard !loading else { return }
        loading = true
        errorMessage = nil
        cleartextWarning = false

        Task {
            defer { Task { @MainActor in loading = false } }
            var resolvedBase: String? = nil
            var pubInfo: SystemPublicInfo? = nil
            var lastError: Error? = nil

            for cand in candidates {
                do {
                    pubInfo = try await apiClient.getPublicSystemInfo(baseUrl: cand)
                    resolvedBase = cand
                    break
                } catch let certErr as UntrustedServerCertError {
                    await MainActor.run { pendingCertError = certErr }
                    return
                } catch {
                    lastError = error
                }
            }

            guard let finalBase = resolvedBase else {
                await MainActor.run {
                    errorMessage = (lastError as? ApiError)?.serverMessage ?? "连不上服务器，检查一下地址或换条线路"
                }
                return
            }

            if ServerUrlParser.isCleartextHttp(finalBase) {
                await MainActor.run { cleartextWarning = true }
            }

            do {
                let auth = try await apiClient.authenticateByName(username: user, password: password, baseUrl: finalBase)
                guard !auth.accessToken.isEmpty, !auth.user.id.isEmpty else {
                    await MainActor.run { errorMessage = "登录响应缺少凭据" }
                    return
                }
                var urls = [finalBase]
                for extra in extraUrls {
                    if let normalized = ServerUrlParser.buildCandidateUrls(rawAddress: extra).first, !urls.contains(normalized) {
                        urls.append(normalized)
                    }
                }
                let isGallery = ServerProfile.isGalleryUrl(finalBase)
                let serverId = isGallery ? ServerProfile.galleryServerId : (pubInfo?.id.isEmpty == false ? pubInfo!.id : UUID().uuidString)
                let profile = ServerProfile(
                    id: serverId,
                    name: remark.trimmingCharacters(in: .whitespacesAndNewlines),
                    serverName: pubInfo?.serverName ?? "",
                    serverType: pubInfo?.detectedServerType ?? "emby",
                    serverVersion: pubInfo?.version ?? "",
                    urls: urls,
                    accessToken: auth.accessToken,
                    userId: auth.user.id,
                    username: auth.user.name.isEmpty ? user : auth.user.name
                )
                await MainActor.run {
                    sessionStore.upsertServer(profile, setActive: true)
                    onSuccess()
                }
            } catch let err as ApiError {
                await MainActor.run { errorMessage = err.serverMessage }
            } catch {
                await MainActor.run { errorMessage = "连不上服务器，检查一下地址或换条线路" }
            }
        }
    }
}

/// 服务器管理页（列出已保存服务器、切换当前服、删除、添加）。
struct ServerManageScreen: View {
    @ObservedObject var sessionStore: SessionStore
    var onAddServer: () -> Void
    var onBack: () -> Void

    @State private var deleteTarget: ServerProfile? = nil

    var body: some View {
        ZStack {
            LgAmbientBackdrop(preset: .settings)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: LgSpacing.s16) {
                    HStack {
                        LgLiquidGlassIconButton(systemName: "chevron.left", size: 38, iconSize: 18, action: onBack)
                        Text("服务器管理")
                            .lgTextStyle(LgType.title2)
                            .foregroundColor(LgColors.label)
                        Spacer()
                        LgTextButton(title: "添加", action: onAddServer)
                    }

                    if sessionStore.servers.isEmpty {
                        LgEmptyState(
                            title: "还没有保存的服务器",
                            description: "添加一个 Emby 服务器开始使用",
                            actionLabel: "添加服务器",
                            onAction: onAddServer
                        )
                    } else {
                        LgGroupedSection(header: "已保存服务器（\(sessionStore.servers.count) 台）") {
                            ForEach(Array(sessionStore.servers.enumerated()), id: \.element.id) { idx, server in
                                let isActive = (server.id == sessionStore.activeServer?.id)
                                LgGroupedRow(
                                    title: server.displayName,
                                    subtitle: "\(server.activeUrl) · \(server.username)",
                                    leadingSystemImage: server.isGallery ? "sparkles" : "server.rack",
                                    trailing: .chevron(value: isActive ? "当前" : nil, showOnlineDot: isActive),
                                    showDivider: idx < sessionStore.servers.count - 1,
                                    onClick: {
                                        sessionStore.setActiveServer(id: server.id)
                                    }
                                )
                                .contextMenu {
                                    Button(role: .destructive) {
                                        deleteTarget = server
                                    } label: {
                                        Label("删除服务器", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, LgSpacing.pageHorizontal)
                .padding(.top, LgSpacing.s12)
            }

            if let target = deleteTarget {
                LgActionSheet(
                    isPresented: Binding(
                        get: { deleteTarget != nil },
                        set: { if !$0 { deleteTarget = nil } }
                    ),
                    title: "确定删除「\(target.displayName)」吗？",
                    message: "删除后需要重新登录",
                    actions: [
                        LgActionSheetItem(label: "删除服务器", isDestructive: true) {
                            sessionStore.removeServer(id: target.id)
                            deleteTarget = nil
                        },
                    ]
                )
            }
        }
        .preferredColorScheme(.dark)
    }
}
