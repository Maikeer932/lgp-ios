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

/// 服务器管理页（列出已保存服务器、点击行弹出编辑弹层、更换图标、切换当前服、删除、添加）。
struct ServerManageScreen: View {
    @ObservedObject private var serverActivity = ServerActivityStore.shared
    @ObservedObject var sessionStore: SessionStore
    var apiClient: EmbyApiClient? = nil
    var onSwitchServer: ((String) -> Void)? = nil
    var onBanner: ((String, LgBannerTone) -> Void)? = nil
    var onAddServer: () -> Void
    var onBack: () -> Void

    @State private var editingServer: ServerProfile? = nil
    @State private var showServerIconPicker: Bool = false
    @State private var deleteTarget: ServerProfile? = nil
    @State private var savingEdit: Bool = false
    @State private var editError: String? = nil
    @State private var activityNow: Date = Date()

    var body: some View {
        ZStack {
            LgAmbientBackdrop(preset: .settings)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: LgSpacing.s16) {
                    HStack {
                        LgLiquidGlassIconButton(systemName: "chevron.left", size: 38, iconSize: 18, useMaterial: false, action: onBack)
                        Text("服务器管理")
                            .task(id: sessionStore.servers.map { [$0.id, $0.userId] }) {
                                if let apiClient { await serverActivity.refresh(sessionStore.servers, client: apiClient) }
                            }
                            .lgTextStyle(LgType.title2)
                            .foregroundColor(LgColors.label)
                        Spacer()
                        LgTextButton(title: "添加", useMaterial: false, action: onAddServer)
                    }

                    if sessionStore.servers.isEmpty {
                        LgEmptyState(
                            title: "还没有保存的服务器",
                            description: "添加一个 Emby 服务器开始使用",
                            actionLabel: "添加服务器",
                            onAction: onAddServer
                        )
                    } else {
                        VStack(alignment: .leading, spacing: LgSpacing.s8) {
                            Text("已添加服务器（\(sessionStore.servers.count) 台）")
                                .lgTextStyle(LgType.footnote)
                                .foregroundColor(LgColors.label2)
                                .padding(.horizontal, 4)

                            VStack(spacing: 0) {
                                ForEach(Array(sessionStore.servers.enumerated()), id: \.element.id) { idx, server in
                                    let isActive = (server.id == sessionStore.activeServer?.id)
                                    Button {
                                        editError = nil
                                        editingServer = server
                                    } label: {
                                        HStack(spacing: 12) {
                                            ServerAvatarBadge(
                                                iconUrl: server.iconUrl,
                                                letter: String(server.displayName.prefix(1)).uppercased(),
                                                backgroundColor: server.isGallery ? LgColors.galleryAvatar : LgColors.otherServerAvatar,
                                                size: 40,
                                                fontSize: 16
                                            )

                                            let activityParts = serverActivity.parts(for: server, now: activityNow)
                                            VStack(alignment: .leading, spacing: 4) {
                                                HStack(alignment: .center, spacing: 6) {
                                                    Text(server.displayName)
                                                        .lgTextStyle(LgType.headline)
                                                        .foregroundColor(LgColors.label)
                                                        .lineLimit(1)
                                                    if isActive {
                                                        Text("当前")
                                                            .lgTextStyle(LgType.caption2.withWeight(.semibold))
                                                            .foregroundColor(LgColors.success)
                                                            .padding(.horizontal, 7)
                                                            .padding(.vertical, 2)
                                                            .background(LgColors.success.opacity(0.16))
                                                            .clipShape(Capsule(style: .continuous))
                                                    }
                                                    Spacer(minLength: 4)
                                                    if let timeText = activityParts?.time {
                                                        Text(timeText)
                                                            .lgTextStyle(LgType.caption1, tabularNums: true)
                                                            .foregroundColor(LgColors.label3)
                                                            .lineLimit(1)
                                                    }
                                                }
                                                Text(activityParts?.counts ?? "未登录")
                                                    .lgTextStyle(LgType.footnote, tabularNums: true)
                                                    .foregroundColor(LgColors.label2)
                                                    .lineLimit(2)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundColor(LgColors.label3)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 12)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if idx < sessionStore.servers.count - 1 {
                                        Rectangle()
                                            .fill(LgColors.glassSeparator)
                                            .frame(height: 1)
                                            .padding(.leading, 66)
                                            .padding(.trailing, 14)
                                    }
                                }
                            }
                            .lgGlassSurface(
                                shape: RoundedRectangle(cornerRadius: 20, style: .continuous),
                                fillColor: LgColors.glassFillGroup,
                                borderColor: LgColors.glassBorderSubtle,
                                useMaterial: false
                            )
                        }
                    }
                }
                .padding(.horizontal, LgSpacing.pageHorizontal)
                .padding(.top, LgSpacing.s12)
                .padding(.bottom, 40)
            }

            // 编辑服务器弹层
            LgBottomSheet(
                isPresented: Binding(
                    get: { editingServer != nil },
                    set: { if !$0 { showServerIconPicker = false; editingServer = nil; editError = nil } }
                ),
                title: "编辑服务器",
                initialDetent: .full
            ) {
                if let server = editingServer {
                    ServerEditSheetContent(
                        serverName: server.serverName.isEmpty ? server.displayName : server.serverName,
                        initialRemark: server.name,
                        initialUrls: server.urls,
                        initialLockedIndex: server.lockedUrlIndex,
                        initialUsername: server.username,
                        isGallery: server.isGallery,
                        isActiveServer: server.id == sessionStore.activeServer?.id,
                        saving: savingEdit,
                        errorMessage: editError,
                        initialIconUrl: server.iconUrl,
                        urlSession: apiClient?.urlSession ?? .shared,
                        onOpenIconPicker: { showServerIconPicker = true },
                        onSwitchToServer: {
                            showServerIconPicker = false
                            editingServer = nil
                            if let onSwitchServer {
                                onSwitchServer(server.id)
                            } else {
                                sessionStore.setActiveServer(id: server.id)
                            }
                            onBanner?("已切换至「\(server.displayName)」", .success)
                        },
                        onIconUrlChange: { newIconUrl in
                            var updated = server
                            updated.iconUrl = newIconUrl
                            sessionStore.upsertServer(updated, setActive: updated.id == sessionStore.activeServer?.id)
                            editingServer = updated
                        },
                        onSave: { remark, urls, lockedIndex, username, password, iconUrl in
                            saveServerChanges(
                                original: server,
                                remark: remark,
                                urls: urls,
                                lockedIndex: lockedIndex,
                                username: username,
                                password: password,
                                iconUrl: iconUrl
                            )
                        },
                        onRequestDelete: {
                            deleteTarget = server
                        }
                    )
                }
            }

            // 图标选择子菜单（挂载于根视图，不裁切且关闭时不影响父级编辑菜单）
            LgBottomSheet(
                isPresented: $showServerIconPicker,
                title: "选择服务器图标",
                initialDetent: .full
            ) {
                if let server = editingServer {
                    ServerIconPickerSheetContent(
                        currentIconUrl: server.iconUrl ?? "",
                        urlSession: apiClient?.urlSession ?? .shared,
                        onSelectIcon: { selected in
                            var updated = server
                            updated.iconUrl = selected
                            sessionStore.upsertServer(updated, setActive: updated.id == sessionStore.activeServer?.id)
                            editingServer = updated
                            showServerIconPicker = false
                        }
                    )
                }
            }

            if let target = deleteTarget {
                LgGlassDialog(
                    isPresented: Binding(
                        get: { deleteTarget != nil },
                        set: { if !$0 { deleteTarget = nil } }
                    ),
                    title: "确定删除「\(target.displayName)」吗？",
                    confirmText: "删除服务器",
                    onConfirm: {
                        sessionStore.removeServer(id: target.id)
                        deleteTarget = nil
                        if editingServer?.id == target.id {
                            showServerIconPicker = false
                            editingServer = nil
                        }
                        onBanner?("已删除「\(target.displayName)」", .info)
                    },
                    dismissText: "取消",
                    onDismissButton: { deleteTarget = nil },
                    destructive: true
                ) {
                    Text("删除后需要重新登录才能访问该服务器。")
                        .lgTextStyle(LgType.subhead)
                        .foregroundColor(LgColors.label2)
                }
            }
        }
        .serverActivityMinuteRefresh(isActive: true, now: $activityNow)
    }

    private func saveServerChanges(
        original: ServerProfile,
        remark: String,
        urls: [String],
        lockedIndex: Int?,
        username: String,
        password: String,
        iconUrl: String?
    ) {
        let cleanedUrls = urls.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanedUrls.isEmpty else {
            editError = "请至少保留一条有效服务器地址"
            return
        }
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPass = password
        let isActive = (original.id == sessionStore.activeServer?.id)

        var updated = original
        updated.name = remark.trimmingCharacters(in: .whitespacesAndNewlines)
        if !original.isGallery {
            updated.urls = cleanedUrls
            updated.lockedUrlIndex = lockedIndex.map { min(max($0, 0), cleanedUrls.count - 1) }
            if updated.activeUrlIndex >= cleanedUrls.count {
                updated.activeUrlIndex = 0
            }
        }
        updated.username = trimmedUser
        updated.iconUrl = iconUrl

        if trimmedPass.isEmpty {
            sessionStore.upsertServer(updated, setActive: isActive)
            editingServer = nil
            editError = nil
            onBanner?("已保存修改", .success)
            return
        }

        guard let apiClient else {
            sessionStore.upsertServer(updated, setActive: isActive)
            editingServer = nil
            editError = nil
            onBanner?("已保存修改", .success)
            return
        }

        savingEdit = true
        editError = nil
        Task {
            do {
                let auth = try await apiClient.authenticateByName(
                    username: trimmedUser,
                    password: trimmedPass,
                    baseUrl: updated.activeUrl
                )
                updated.accessToken = auth.accessToken
                updated.userId = auth.user.id
                updated.username = auth.user.name.isEmpty ? trimmedUser : auth.user.name
                await MainActor.run {
                    sessionStore.upsertServer(updated, setActive: isActive)
                    savingEdit = false
                    editingServer = nil
                    editError = nil
                    onBanner?("已保存并重新登录", .success)
                }
            } catch {
                await MainActor.run {
                    savingEdit = false
                    editError = "重新登录失败，请检查账号或密码"
                }
            }
        }
    }
}
