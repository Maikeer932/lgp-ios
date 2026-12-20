import SwiftUI

// MARK: - 一起看大厅页（1:1 对齐安卓 RoomsScreen.kt）

@MainActor
final class RoomsLobbyViewModel: ObservableObject {
    @Published var rooms: [LobbyRoomItem] = []
    @Published var itemsById: [String: EmbyItem] = [:]
    @Published var initialLoading: Bool = true
    @Published var isRefreshing: Bool = false
    @Published var errorMsg: String? = nil
    @Published var accessDeniedMsg: String? = nil

    @Published var loginExpired = false

    /// 返回 false 表示遇到 401/403/426 应停止 10 秒自动轮询。
    func fetchLobby(apiClient: EmbyApiClient, sessionStore: SessionStore, showSpinner: Bool) async -> Bool {
        guard let active = sessionStore.activeServer, active.hasValidSession else {
            initialLoading = false
            isRefreshing = false
            accessDeniedMsg = "请先登录账号"
            return false
        }
        if !active.isGallery {
            initialLoading = false
            isRefreshing = false
            rooms = []
            accessDeniedMsg = "仅流光画廊服务器支持一起看"
            return false
        }
        if showSpinner {
            isRefreshing = true
        }

        defer {
            initialLoading = false
            isRefreshing = false
        }

        do {
            let fetched = try await apiClient.getWatchRooms()
            guard !Task.isCancelled else { return false }
            errorMsg = nil
            accessDeniedMsg = nil
            loginExpired = false
            rooms = fetched
            let missingIds = fetched.map(\.itemId).filter { !$0.isEmpty && itemsById[$0] == nil }
            if !missingIds.isEmpty {
                if let fetchedItems = try? await apiClient.getItemsByIds(userId: active.userId, ids: missingIds) {
                    for it in fetchedItems {
                        itemsById[it.id] = it
                    }
                }
            }
            return true
        } catch let err as ApiError {
            guard !Task.isCancelled else { return false }
            accessDeniedMsg = nil
            loginExpired = err.statusCode == 401
            if err.statusCode == 403 || err.statusCode == 426 {
                accessDeniedMsg = err.serverMessage.isEmpty ? "暂时无法使用一起看" : err.serverMessage
                return false
            }
            if err.statusCode == 401 {
                errorMsg = "登录状态已失效，请重新登录"
                return false
            }
            errorMsg = err.serverMessage.isEmpty ? "加载房间列表失败" : err.serverMessage
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            errorMsg = "网络异常，请稍后重试"
            return true
        }
    }
}

struct RoomsPlaceholderScreen: View {
    @ObservedObject var env: AppEnvironment
    @StateObject private var vm = RoomsLobbyViewModel()
    @State private var refreshNonce: Int = 0

    var body: some View {
        ZStack {
            LgAmbientBackdrop(preset: .home)

            VStack(spacing: 0) {
                HStack(alignment: .center) {
                    Text("房间")
                        .lgTextStyle(LgType.displayMedium)
                        .foregroundColor(LgColors.label)
                    Spacer()
                    LgLiquidGlassIconButton(
                        systemName: "arrow.clockwise",
                        size: 44,
                        iconSize: 16,
                        iconTint: LgColors.label
                    ) {
                        refreshNonce += 1
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 10)

                if vm.initialLoading && vm.rooms.isEmpty {
                    Spacer()
                    ProgressView()
                        .tint(LgColors.tint)
                    Spacer()
                } else if let denied = vm.accessDeniedMsg {
                    Spacer()
                    LgEmptyState(
                        title: "暂不可用",
                        description: denied,
                        systemImage: "person.2.slash"
                    )
                    .padding(.bottom, 100)
                    Spacer()
                } else if vm.loginExpired {
                    Spacer()
                    LgEmptyState(
                        title: "登录已失效",
                        description: "重新登录后才能查看和加入房间",
                        systemImage: "person.crop.circle.badge.exclamationmark"
                    )
                    LgPrimaryButton(title: "重新登录", fullWidth: false) {
                        env.navPath.append(.login(serverId: ServerProfile.galleryServerId))
                    }
                    .padding(.bottom, 100)
                    Spacer()
                } else if let err = vm.errorMsg, vm.rooms.isEmpty {
                    Spacer()
                    VStack(spacing: 16) {
                        LgEmptyState(
                            title: "加载失败",
                            description: err,
                            systemImage: "wifi.exclamationmark"
                        )
                        LgPrimaryButton(title: "重试", fullWidth: false) {
                            refreshNonce += 1
                        }
                    }
                    .padding(.bottom, 100)
                    Spacer()
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        if vm.rooms.isEmpty {
                            LgEmptyState(
                                title: "现在没有人在一起看",
                                description: "去详情页点「一起看」开一个房间吧",
                                systemImage: "person.2.fill"
                            )
                            .padding(.top, 120)
                            .padding(.bottom, 120)
                        } else {
                            if let error = vm.errorMsg {
                                LgGroupedSection {
                                    LgGroupedRow(
                                        title: "房间列表未更新，点此重试",
                                        subtitle: error,
                                        leadingSystemImage: "arrow.clockwise",
                                        showDivider: false,
                                        onClick: { refreshNonce += 1 }
                                    )
                                }
                                .padding(.horizontal, 16)
                            }
                            LazyVStack(spacing: 12) {
                                ForEach(vm.rooms) { room in
                                    let item = vm.itemsById[room.itemId]
                                    let coverURL: URL? = {
                                        if let item {
                                            return env.apiClient.primaryImageURL(for: item, maxWidth: 480, preferThumb: true)
                                                ?? env.apiClient.primaryImageURL(for: item, maxWidth: 360, preferThumb: false)
                                        }
                                        return env.apiClient.imageURL(itemId: room.itemId, maxWidth: 360, imageType: "Primary", tag: nil)
                                    }()
                                    let title = (item?.name.isEmpty == false) ? item!.name : "影片 #\(room.itemId)"
                                    let durationSec: Double? = (item?.runTimeTicks ?? 0) > 0
                                        ? TimeTicks.ticksToSeconds(item!.runTimeTicks!)
                                        : nil
                                    let progressText = WatchRoomFormatter.formatLobbyProgress(
                                        positionSec: room.positionSec,
                                        durationSec: durationSec,
                                        paused: room.paused
                                    )
                                    RoomLobbyCardView(
                                        title: title,
                                        coverURL: coverURL,
                                        hostUserId: room.hostUserId,
                                        hostName: room.hostName.isEmpty ? "房主" : room.hostName,
                                        hostAvatarUrl: room.avatarUrl,
                                        memberCount: room.memberCount,
                                        progressText: progressText
                                    ) {
                                        guard vm.errorMsg == nil else { return }
                                        env.openPlayer(
                                            itemId: room.itemId,
                                            title: title,
                                            resumeTicks: TimeTicks.secondsToTicks(room.positionSec),
                                            seriesId: item?.seriesId,
                                            createWatchRoom: false,
                                            joinWatchRoomCode: room.roomCode,
                                            initialPaused: room.paused,
                                            initialSpeed: room.speed
                                        )
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .disabled(vm.errorMsg != nil)
                            .opacity(vm.errorMsg == nil ? 1 : 0.55)
                            .padding(.top, 4)
                            .padding(.bottom, 128)
                        }
                    }
                    .refreshable {
                        _ = await vm.fetchLobby(apiClient: env.apiClient, sessionStore: env.sessionStore, showSpinner: true)
                    }
                }
            }
        }
        .task(id: "\(env.selectedTab == .rooms)-\(refreshNonce)-\(env.sessionStore.activeServer?.id ?? "")") {
            guard env.selectedTab == .rooms else { return }
            let keepPolling = await vm.fetchLobby(
                apiClient: env.apiClient,
                sessionStore: env.sessionStore,
                showSpinner: refreshNonce > 0
            )
            guard keepPolling else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled, env.selectedTab == .rooms else { break }
                let ok = await vm.fetchLobby(apiClient: env.apiClient, sessionStore: env.sessionStore, showSpinner: false)
                if !ok { break }
            }
        }
    }
}

private struct RoomLobbyCardView: View {
    let title: String
    let coverURL: URL?
    let hostUserId: String
    let hostName: String
    let hostAvatarUrl: String?
    let memberCount: Int
    let progressText: String
    var onClick: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Rectangle().fill(LgColors.bgElevated2)
                if let coverURL {
                    LgCachedImage(url: coverURL, contentMode: .fill)
                }
            }
            .frame(width: 128, height: 85)
            .clipShape(LgShapes.s)

            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .lgTextStyle(LgType.headline)
                    .foregroundColor(LgColors.label)
                    .lineLimit(2)

                HStack(spacing: 6) {
                    WatchPartyAvatarView(
                        userId: hostUserId,
                        displayName: hostName,
                        avatarUrl: hostAvatarUrl,
                        size: 20
                    )
                    Text("\(hostName) · \(memberCount)人在看")
                        .lgTextStyle(LgType.footnote)
                        .foregroundColor(LgColors.label2)
                        .lineLimit(1)
                }

                Text(progressText)
                    .lgTextStyle(LgType.caption1, tabularNums: true)
                    .foregroundColor(LgColors.tint)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(LgColors.bgElevated, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .lgPressScale(action: onClick)
    }
}

// MARK: - 设置占位页（含 RequestCounter 诊断信息与线路切换，T11/T12 完善）

/// 设置页纯展示视图（供 SettingsPlaceholderScreen 与 06_settings 截图共用，严格限制在屏幕宽度内）。
struct SettingsRouteRowUi: Identifiable, Equatable {
    let id: Int
    let title: String
    let url: String
    let isSelected: Bool
}

struct SettingsScreenContent: View {
    let serverName: String
    let activeUrl: String
    let username: String?
    let isConnected: Bool
    let routes: [SettingsRouteRowUi]
    let diskCacheMB: Double
    var decodeMode: DecodeModeOption = .hardware
    var subtitlePref: SubtitlePreference = .chinese
    var longPressSpeed: Double = SessionStore.defaultLongPressSpeed
    var doubleTapSeekSec: Int = SessionStore.defaultDoubleTapSeekSeconds
    var playerMaxCacheText: String = "已禁用"
    var localProxyEnabled: Bool = true
    var showDiagnostics: Bool = false
    var totalApiCount: Int = 0
    var imageNetworkCount: Int = 0
    var worstPerMinutePath: String = ""
    var worstPerMinuteCount: Int = 0
    var versionName: String = "0.5.1"
    var scrollToTopToken: Int = 0

    var onManageServers: () -> Void = {}
    var onSelectRoute: (Int) -> Void = { _ in }
    var onDecode: (DecodeModeOption) -> Void = { _ in }
    var onSubtitle: (SubtitlePreference) -> Void = { _ in }
    var onSpeed: (Double) -> Void = { _ in }
    var onSeek: (Int) -> Void = { _ in }
    var onRefreshDiagnostics: () -> Void = {}
    var onClickDiagnostics: () -> Void = {}
    var onClickPlayerMaxCache: () -> Void = {}
    var onToggleLocalProxy: (Bool) -> Void = { _ in }
    var onClearDiskCache: () -> Void = {}
    var onLogout: () -> Void = {}
    @State private var confirmClear = false
    @State private var confirmLogout = false

    private func selectionRow<Value: Hashable>(
        _ title: String, icon: String, value: Value, options: [Value],
        text: @escaping (Value) -> String, select: @escaping (Value) -> Void
    ) -> some View {
        Menu {
            Picker(title, selection: Binding(get: { value }, set: select)) {
                ForEach(options, id: \.self) { item in
                    Text(text(item)).tag(item)
                }
            }
            .pickerStyle(.inline)
        } label: {
            LgGroupedRow(
                title: title,
                leadingSystemImage: icon,
                trailing: .chevron(value: text(value))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(text(value)))
    }

    @State private var showSubtitlePreview = false

    private var playbackChoices: some View {
        Group {
            selectionRow("解码方式", icon: "cpu", value: decodeMode, options: DecodeModeOption.allCases,
                         text: { $0.label }, select: onDecode)
                .accessibilityIdentifier("settings_decode_row")
            LgGroupedRow(title: "字幕", leadingSystemImage: "captions.bubble",
                trailing: .chevron(value: subtitlePref.label),
                onClick: { showSubtitlePreview = true })
                .accessibilityIdentifier("settings_subtitle_row")
                .fullScreenCover(isPresented: $showSubtitlePreview) {
                    LgSubtitlePreview(initial: subtitlePref, onSelect: onSubtitle)
                }
            selectionRow("长按倍速", icon: "forward.fill", value: longPressSpeed, options: SessionStore.allowedLongPressSpeeds,
                         text: { MpvPipPolicy.formatSpeedValue($0) }, select: onSpeed)
                .accessibilityIdentifier("settings_speed_row")
            selectionRow("双击快进 / 快退", icon: "goforward.10", value: doubleTapSeekSec, options: SessionStore.allowedDoubleTapSeekSeconds,
                         text: { "\($0) 秒" }, select: onSeek)
                .accessibilityIdentifier("settings_double_tap_row")
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                LgAmbientBackdrop(preset: .settings)

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 20) {
                            Color.clear.frame(height: 0).id("settings_top")

                            Text("设置")
                                .lgTextStyle(LgType.displayMedium)
                                .foregroundColor(LgColors.label)

                            // 当前服务器与线路（不暴露原始服务器/线路域名）
                            LgGroupedSection(header: "当前服务器") {
                                LgGroupedRow(
                                    title: serverName,
                                    subtitle: isConnected ? "点击管理或切换服务器" : "未连接 · 点击管理服务器",
                                    leadingSystemImage: "server.rack",
                                    trailing: .chevron(value: username, showOnlineDot: isConnected),
                                    showDivider: routes.count > 1,
                                    onClick: onManageServers
                                )
                                if routes.count > 1 {
                                    ForEach(Array(routes.enumerated()), id: \.element.id) { idx, route in
                                        LgGroupedRow(
                                            title: route.title,
                                            leadingSystemImage: route.isSelected ? "checkmark.circle.fill" : "circle",
                                            trailing: route.isSelected ? .value(text: "当前", color: LgColors.success) : .none,
                                            showDivider: idx < routes.count - 1,
                                            onClick: { onSelectRoute(route.id) }
                                        )
                                    }
                                }
                            }

                            LgGroupedSection(header: "播放") {
                                playbackChoices
                                LgGroupedRow(
                                    title: "最大缓存",
                                    subtitle: "按 Wi-Fi / 移动网络预缓存，退出播放自动清除",
                                    leadingSystemImage: "internaldrive",
                                    trailing: .chevron(value: playerMaxCacheText),
                                    showDivider: false,
                                    onClick: onClickPlayerMaxCache
                                )
                                .accessibilityIdentifier("settings_max_cache_row")
                            }

                            // 诊断信息（仅在 E2E 模式下直接展开，常规模式在下方“缓存与诊断”点击查看）
                            if showDiagnostics {
                                LgGroupedSection(header: "诊断信息（请求计数）") {
                                    LgGroupedRow(
                                        title: "API 请求总数",
                                        leadingSystemImage: "waveform.path.ecg",
                                        trailing: .value(text: "\(totalApiCount)")
                                    )
                                    .accessibilityIdentifier("diag_total_api_count")
                                    LgGroupedRow(
                                        title: "图片网络请求数",
                                        leadingSystemImage: "photo",
                                        trailing: .value(text: "\(imageNetworkCount)")
                                    )
                                    LgGroupedRow(
                                        title: "单接口 1 分钟峰值",
                                        subtitle: worstPerMinutePath.isEmpty ? "无" : worstPerMinutePath,
                                        leadingSystemImage: "gauge",
                                        trailing: .value(text: "\(worstPerMinuteCount)")
                                    )
                                    LgGroupedRow(
                                        title: "刷新统计",
                                        leadingSystemImage: "arrow.clockwise",
                                        showDivider: false,
                                        onClick: onRefreshDiagnostics
                                    )
                                }
                            }

                            // 缓存与诊断
                            LgGroupedSection(header: "缓存与诊断") {
                                LgGroupedRow(
                                    title: "本地流媒体中转",
                                    subtitle: localProxyEnabled ? "支持预热与瞬时起播" : "直连源站 · 下次播放生效",
                                    leadingSystemImage: "arrow.triangle.branch",
                                    trailing: .toggle(isOn: Binding(
                                        get: { localProxyEnabled },
                                        set: { next in
                                            if next != localProxyEnabled { onToggleLocalProxy(next) }
                                        }
                                    ))
                                )
                                .accessibilityIdentifier("settings_local_proxy_row")
                                LgGroupedRow(
                                    title: "清理缓存",
                                    subtitle: String(format: "图片缓存占用 %.1f MB", diskCacheMB),
                                    leadingSystemImage: "trash",
                                    onClick: { confirmClear = true }
                                )
                                .alert("清理缓存？", isPresented: $confirmClear) {
                                    Button("取消", role: .cancel) {}
                                    Button("清理", role: .destructive, action: onClearDiskCache)
                                } message: {
                                    Text("将清理图片缓存、视频片段缓存和播放预热的重定向缓存。")
                                }
                                LgGroupedRow(
                                    title: "诊断信息",
                                    leadingSystemImage: "waveform.path.ecg",
                                    trailing: .chevron(value: nil),
                                    showDivider: false,
                                    onClick: onClickDiagnostics
                                )
                                .accessibilityIdentifier("settings_diagnostics_row")
                            }

                            // 账号与关于
                            LgGroupedSection(header: "账号与关于") {
                                LgGroupedRow(
                                    title: "版本",
                                    leadingSystemImage: "info.circle",
                                    trailing: .value(text: "v\(versionName)", color: LgColors.label2)
                                )
                                LgGroupedRow(
                                    title: "退出当前账号",
                                    leadingSystemImage: "rectangle.portrait.and.arrow.right",
                                    showDivider: false,
                                    onClick: { confirmLogout = true }
                                )
                                .alert("退出当前账号？", isPresented: $confirmLogout) {
                                    Button("取消", role: .cancel) {}
                                    Button("退出", role: .destructive, action: onLogout)
                                } message: {
                                    Text("仅退出当前服务器的账号，其他服务器不受影响。")
                                }
                                .accessibilityIdentifier("settings_logout_button")
                            }
                        }
                        .padding(.horizontal, LgSpacing.pageHorizontal)
                        .padding(.top, 16)
                        .padding(.bottom, LgBottomBarMetrics.homeContentBottomPadding + 24)
                        .frame(width: w, alignment: .leading)
                    }
                    .onChange(of: scrollToTopToken) { _ in
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo("settings_top", anchor: .top)
                        }
                    }
                }
            }
            .frame(width: w, height: geo.size.height)
            .clipped()
        }
    }
}

struct SettingsPlaceholderScreen: View {
    @ObservedObject var env: AppEnvironment
    @State private var snapshot: RequestCounterSnapshot = RequestCounterSnapshot(
        apiCounts: [:], imageNetworkCount: 0, otherTopPaths: [], playbackInfoByReason: [:]
    )
    @State private var worstPerMinute: (path: String, count: Int) = ("", 0)
    @State private var showMaxCacheSheet: Bool = false
    @State private var showDiagnosticsSheet: Bool = false

    @State private var decodeMode: DecodeModeOption = .hardware
    @State private var subtitlePref: SubtitlePreference = .chinese
    @State private var longPressSpeed: Double = SessionStore.defaultLongPressSpeed
    @State private var doubleTapSeekSec: Int = SessionStore.defaultDoubleTapSeekSeconds
    @State private var maxCacheEnabled: Bool = false
    @State private var maxCacheWifiMb: Int = SessionStore.defaultPlayerMaxCacheWifiMb
    @State private var maxCacheMobileMb: Int = SessionStore.defaultPlayerMaxCacheMobileMb
    @State private var localProxyEnabled: Bool = true
    @State private var playerDiagOverlayEnabled: Bool = false

    private var isE2EMode: Bool {
        CommandLine.arguments.contains("-e2e-reset")
            || ProcessInfo.processInfo.environment["LG_E2E_RESET"] == "1"
    }

    private func reloadPlaybackPrefs() {
        decodeMode = env.sessionStore.decodeMode
        subtitlePref = env.sessionStore.subtitlePreference
        longPressSpeed = env.sessionStore.longPressSpeed
        doubleTapSeekSec = env.sessionStore.doubleTapSeekSeconds
        maxCacheEnabled = env.sessionStore.isPlayerMaxCacheEnabled
        maxCacheWifiMb = env.sessionStore.playerMaxCacheWifiMb
        maxCacheMobileMb = env.sessionStore.playerMaxCacheMobileMb
        localProxyEnabled = env.sessionStore.isLocalProxyEnabled
        playerDiagOverlayEnabled = env.sessionStore.isDiagnosticsEnabled
    }

    private var playerMaxCacheSummary: String {
        if maxCacheEnabled {
            return "Wi-Fi \(SessionStore.formatPlayerCacheMb(maxCacheWifiMb)) / 移动 \(SessionStore.formatPlayerCacheMb(maxCacheMobileMb))"
        }
        return "已禁用"
    }

    private func reloadDiagnostics() {
        let sid = env.apiClient.activeServerId()
        snapshot = env.requestCounter.snapshot(serverId: sid)
        worstPerMinute = env.requestCounter.maxRequestsInOneMinute(serverId: sid)
    }

    var body: some View {
        let active = env.activeServer
        let routes: [SettingsRouteRowUi] = (active?.urls ?? []).enumerated().map { idx, url in
            SettingsRouteRowUi(
                id: idx,
                title: ServerProfile.isGalleryLine2Url(url) ? "流光白线" : "主线路 \(idx + 1)",
                url: url,
                isSelected: active?.activeUrlIndex == idx
            )
        }

        ZStack {
            SettingsScreenContent(
                serverName: active?.displayName ?? "未连接",
                activeUrl: active?.activeUrl ?? "点击管理或切换服务器",
                username: active?.username,
                isConnected: active?.hasValidSession == true,
                routes: routes,
                diskCacheMB: Double(LgImageCache.shared.currentDiskUsageBytes()) / (1024 * 1024),
                decodeMode: decodeMode,
                subtitlePref: subtitlePref,
                longPressSpeed: longPressSpeed,
                doubleTapSeekSec: doubleTapSeekSec,
                playerMaxCacheText: playerMaxCacheSummary,
                localProxyEnabled: localProxyEnabled,
                showDiagnostics: isE2EMode,
                totalApiCount: snapshot.totalApiCount,
                imageNetworkCount: snapshot.imageNetworkCount,
                worstPerMinutePath: worstPerMinute.path,
                worstPerMinuteCount: worstPerMinute.count,
                versionName: env.sessionStore.appVersion,
                scrollToTopToken: env.scrollToTopToken[.settings, default: 0],
                onManageServers: { env.navPath.append(.manageServers) },
                onSelectRoute: { idx in
                    guard let active else { return }
                    env.sessionStore.updateServer(id: active.id) { cur in
                        var copy = cur
                        copy.activeUrlIndex = idx
                        copy.lockedUrlIndex = idx
                        return copy
                    }
                    env.activeServerVersion += 1
                    env.bannerState.show("已切换线路", tone: .success)
                },
                onDecode: { mode in
                    decodeMode = mode
                    env.sessionStore.decodeMode = mode
                },
                onSubtitle: { preference in
                    subtitlePref = preference
                    env.sessionStore.subtitlePreference = preference
                },
                onSpeed: { speed in
                    longPressSpeed = speed
                    env.sessionStore.longPressSpeed = speed
                },
                onSeek: { seconds in
                    doubleTapSeekSec = seconds
                    env.sessionStore.doubleTapSeekSeconds = seconds
                },
                onRefreshDiagnostics: { reloadDiagnostics() },
                onClickDiagnostics: {
                    reloadDiagnostics()
                    reloadPlaybackPrefs()
                    showDiagnosticsSheet = true
                },
                onClickPlayerMaxCache: {
                    reloadPlaybackPrefs()
                    showMaxCacheSheet = true
                },
                onToggleLocalProxy: { next in
                    env.sessionStore.isLocalProxyEnabled = next
                    localProxyEnabled = next
                    env.bannerState.show(next ? "已开启本地中转（支持预热秒播）" : "已切为直连模式（下次播放生效）", tone: .success)
                },
                onClearDiskCache: {
                    LgImageCache.shared.clearAll()
                    ShortTermRangeCache.shared.clearAll()
                    PlaybackPrewarmer.shared.redirectCache.clearAll()
                    env.bannerState.show("已发起缓存清理", tone: .success)
                },
                onLogout: { env.logoutActiveServer() }
            )

            LgBottomSheet(
                isPresented: $showDiagnosticsSheet,
                title: "诊断信息",
                fitContent: true,
                maxHeightRatio: 0.68
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    LgGroupedSection(header: "播放页") {
                        LgGroupedRow(
                            title: "播放页诊断浮层",
                            subtitle: "开启后播放视频时默认显示解码/帧率/缓存信息",
                            trailing: .toggle(isOn: Binding(
                                get: { playerDiagOverlayEnabled },
                                set: { next in
                                    playerDiagOverlayEnabled = next
                                    env.sessionStore.isDiagnosticsEnabled = next
                                }
                            )),
                            showDivider: false
                        )
                    }
                    LgGroupedSection(header: "本次会话请求计数") {
                        LgGroupedRow(
                            title: "API 请求总数",
                            trailing: .value(text: "\(snapshot.totalApiCount)")
                        )
                        LgGroupedRow(
                            title: "图片网络请求数",
                            trailing: .value(text: "\(snapshot.imageNetworkCount)")
                        )
                        LgGroupedRow(
                            title: "单接口 1 分钟峰值",
                            subtitle: worstPerMinute.path.isEmpty ? "无" : worstPerMinute.path,
                            trailing: .value(text: "\(worstPerMinute.count)")
                        )
                        LgGroupedRow(
                            title: "刷新统计",
                            leadingSystemImage: "arrow.clockwise",
                            showDivider: false,
                            onClick: { reloadDiagnostics() }
                        )
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            }

            LgBottomSheet(
                isPresented: $showMaxCacheSheet,
                title: "播放器最大缓存",
                fitContent: true,
                maxHeightRatio: 0.86
            ) {
                PlayerMaxCacheSheetContent(
                    enabled: $maxCacheEnabled,
                    wifiMb: $maxCacheWifiMb,
                    mobileMb: $maxCacheMobileMb,
                    onToggleEnabled: { next in
                        maxCacheEnabled = next
                        env.sessionStore.isPlayerMaxCacheEnabled = next
                    },
                    onSelectWifiMb: { mb in
                        maxCacheWifiMb = mb
                        env.sessionStore.playerMaxCacheWifiMb = mb
                    },
                    onSelectMobileMb: { mb in
                        maxCacheMobileMb = mb
                        env.sessionStore.playerMaxCacheMobileMb = mb
                    }
                )
            }
        }
        .onAppear {
            reloadDiagnostics()
            reloadPlaybackPrefs()
        }
        .onChange(of: env.selectedTab) { tab in
            if tab == .settings {
                reloadDiagnostics()
                reloadPlaybackPrefs()
            }
        }
    }
}

/// 1:1 对齐安卓 SettingsScreen.kt:1010-1120：Wi-Fi / 移动网络最大缓存弹层。
private struct PlayerMaxCacheSheetContent: View {
    @Binding var enabled: Bool
    @Binding var wifiMb: Int
    @Binding var mobileMb: Int
    var onToggleEnabled: (Bool) -> Void
    var onSelectWifiMb: (Int) -> Void
    var onSelectMobileMb: (Int) -> Void

    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LgGroupedSection {
                LgGroupedRow(
                    title: "启用播放器最大缓存",
                    subtitle: "开启后按网络类型预缓存视频，退出播放后自动清除",
                    trailing: .toggle(isOn: Binding(
                        get: { enabled },
                        set: { onToggleEnabled($0) }
                    )),
                    showDivider: false
                )
            }

            if enabled {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Wi-Fi 网络最大缓存")
                        .lgTextStyle(LgType.caption1.withWeight(.medium))
                        .foregroundColor(LgColors.label2)
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(SessionStore.allowedPlayerMaxCacheMb, id: \.self) { mb in
                            cacheOptionChip(mb: mb, selected: mb == wifiMb) {
                                onSelectWifiMb(mb)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("移动网络最大缓存")
                        .lgTextStyle(LgType.caption1.withWeight(.medium))
                        .foregroundColor(LgColors.label2)
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(SessionStore.allowedPlayerMaxCacheMb, id: \.self) { mb in
                            cacheOptionChip(mb: mb, selected: mb == mobileMb) {
                                onSelectMobileMb(mb)
                            }
                        }
                    }
                }
            }

            Text("缓存仅在当前播放期间有效，退出播放页后将自动彻底删除，不会长期占用手机存储。")
                .lgTextStyle(LgType.caption2)
                .foregroundColor(LgColors.label3)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private func cacheOptionChip(mb: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(SessionStore.formatPlayerCacheMb(mb))
                .lgTextStyle(LgType.subhead.withWeight(selected ? .semibold : .regular), tabularNums: true)
                .foregroundColor(LgColors.label)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
                .background(selected ? Color.white.opacity(0.22) : Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(selected ? Color.white.opacity(0.54) : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
