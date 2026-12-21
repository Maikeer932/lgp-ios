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
        errorMsg = nil
        accessDeniedMsg = nil
        defer {
            initialLoading = false
            isRefreshing = false
        }

        do {
            let fetched = try await apiClient.getWatchRooms()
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
                        size: 38,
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
    var decodeModeText: String = "硬解"
    var subtitlePrefText: String = "优先中文"
    var longPressSpeedText: String = "2.0x"
    var doubleTapSeekText: String = "10 秒"
    var playerMaxCacheText: String = "已禁用"
    var localProxyEnabled: Bool = true
    var showDiagnostics: Bool = false
    var totalApiCount: Int = 0
    var imageNetworkCount: Int = 0
    var worstPerMinutePath: String = ""
    var worstPerMinuteCount: Int = 0
    var versionName: String = "0.5.1"
    var scrollToTopToken: Int = 0

    var serverCount = 0
    var serverSummary = ""
    var serverTimeText: String? = nil
    var serverIcon: String? = nil
    var isGallery = false
    var appIconIndex: Int? = nil
    var showSpeed: Binding<Bool> = .constant(true)
    var onSwitchServer: () -> Void = {}
    var onManageServers: () -> Void = {}
    var onOpenRoutes: () -> Void = {}
    var onClickAppIcon: () -> Void = {}
    var onClickCache: () -> Void = {}
    var onClickDecodeMode: () -> Void = {}
    var onClickSubtitlePref: () -> Void = {}
    var onClickLongPressSpeed: () -> Void = {}
    var onClickDoubleTapSeek: () -> Void = {}
    var onRefreshDiagnostics: () -> Void = {}
    var onClickDiagnostics: () -> Void = {}
    var onClickPlayerMaxCache: () -> Void = {}
    var onToggleLocalProxy: () -> Void = {}
    var onClearDiskCache: () -> Void = {}
    var onLogout: () -> Void = {}

    private var routeLabel: String {
        guard let route = routes.first(where: { $0.isSelected }) else { return "未连接" }
        return route.id == -1 ? "自动" : route.title
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                LgAmbientBackdrop(preset: .settings).ignoresSafeArea()

                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 20) {
                            Color.clear.frame(height: 0).id("settings_top")

                            Text("设置")
                                .lgTextStyle(LgType.displayMedium)
                                .foregroundColor(LgColors.label)

                            Button(action: onSwitchServer) {
                                HStack(spacing: 12) {
                                    ServerAvatarBadge(iconUrl: serverIcon, letter: String(serverName.prefix(1)),
                                        backgroundColor: isGallery ? LgColors.galleryAvatar : LgColors.otherServerAvatar,
                                        size: 44, fontSize: 17)
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(alignment: .center, spacing: 8) {
                                            Text(serverName).lgTextStyle(LgType.headline).lineLimit(1)
                                            Spacer(minLength: 4)
                                            if let serverTimeText, !serverTimeText.isEmpty {
                                                Text(serverTimeText)
                                                    .lgTextStyle(LgType.caption1, tabularNums: true)
                                                    .foregroundColor(LgColors.label3)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Text(serverSummary).lgTextStyle(LgType.footnote, tabularNums: true)
                                            .foregroundColor(LgColors.label2)
                                            .lineLimit(2)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                                .lgGlassSurface(shape: RoundedRectangle(cornerRadius: 24, style: .continuous),
                                                fillColor: LgColors.tintSoft, borderColor: LgColors.glassBorderSubtle,
                                                useMaterial: false)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("切换服务器")
                            .accessibilityHint("切换服务器")

                            LgGroupedSection(header: "服务器与网络") {
                                LgGroupedRow(title: "服务器管理", leadingSystemImage: "server.rack",
                                             leadingIconTint: .blue, trailing: .chevron(value: "\(serverCount) 个"),
                                             onClick: onManageServers)
                                LgGroupedRow(title: "播放线路", leadingSystemImage: "cellularbars",
                                             leadingIconTint: .teal, trailing: .chevron(value: routeLabel),
                                             onClick: onOpenRoutes)
                                LgGroupedRow(title: "本地播放代理", leadingSystemImage: "arrow.triangle.branch",
                                             leadingIconTint: .blue,
                                             trailing: .toggle(isOn: Binding(get: { localProxyEnabled },
                                                set: { newValue in if newValue != localProxyEnabled { onToggleLocalProxy() } })),
                                             showDivider: false)
                                    .accessibilityIdentifier("settings_local_proxy_row")
                            }

                            LgGroupedSection(header: "播放与手势") {
                                LgGroupedRow(
                                    title: "视频解码",
                                    leadingSystemImage: "cpu",
                                    leadingIconTint: .blue,
                                    trailing: .chevron(value: decodeModeText),
                                    onClick: onClickDecodeMode
                                )
                                .accessibilityIdentifier("settings_decode_row")
                                LgGroupedRow(
                                    title: "字幕偏好",
                                    leadingSystemImage: "captions.bubble",
                                    leadingIconTint: .purple,
                                    trailing: .chevron(value: subtitlePrefText),
                                    onClick: onClickSubtitlePref
                                )
                                .accessibilityIdentifier("settings_subtitle_row")
                                LgGroupedRow(
                                    title: "长按倍速",
                                    leadingSystemImage: "forward.fill",
                                    leadingIconTint: .orange,
                                    trailing: .chevron(value: longPressSpeedText),
                                    onClick: onClickLongPressSpeed
                                )
                                .accessibilityIdentifier("settings_speed_row")
                                LgGroupedRow(
                                    title: "双击快进 / 快退",
                                    leadingSystemImage: "goforward.10",
                                    leadingIconTint: .pink,
                                    trailing: .chevron(value: doubleTapSeekText),
                                    onClick: onClickDoubleTapSeek
                                )
                                .accessibilityIdentifier("settings_double_tap_row")
                                LgGroupedRow(
                                    title: "播放缓存上限",
                                    leadingSystemImage: "internaldrive",
                                    leadingIconTint: .blue,
                                    trailing: .chevron(value: playerMaxCacheText),
                                    onClick: onClickPlayerMaxCache
                                )
                                .accessibilityIdentifier("settings_max_cache_row")
                                LgGroupedRow(title: "显示播放网速", leadingSystemImage: "speedometer",
                                             leadingIconTint: .teal, trailing: .toggle(isOn: showSpeed),
                                             showDivider: false)
                                    .accessibilityIdentifier("settings_show_playback_speed")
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

                            LgGroupedSection(header: "外观与存储") {
                                AppIconSettingsSection(activeIndex: appIconIndex, onOpenPicker: onClickAppIcon)
                                LgGroupedRow(title: "缓存管理", leadingSystemImage: "internaldrive",
                                             leadingIconTint: .gray, trailing: .chevron(value: nil),
                                             showDivider: false, onClick: onClickCache)
                            }

                            LgGroupedSection(header: "支持与关于") {
                                LgGroupedRow(title: "运行诊断", leadingSystemImage: "waveform.path.ecg",
                                             leadingIconTint: .teal, trailing: .chevron(value: nil),
                                             onClick: onClickDiagnostics)
                                    .accessibilityIdentifier("settings_diagnostics_row")
                                LgGroupedRow(
                                    title: "应用版本",
                                    leadingSystemImage: "info.circle",
                                    trailing: .value(text: "v\(versionName)", color: LgColors.label2)
                                )
                                LgGroupedRow(
                                    title: "退出登录",
                                    leadingSystemImage: "rectangle.portrait.and.arrow.right",
                                    showDivider: false,
                                    onClick: onLogout
                                )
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
        }
    }
}

struct SettingsPlaceholderScreen: View {
    @ObservedObject var env: AppEnvironment
    var onModalStateChange: ((Bool) -> Void)? = nil

    init(env: AppEnvironment, onModalStateChange: ((Bool) -> Void)? = nil) {
        self.env = env
        self.onModalStateChange = onModalStateChange
    }

    @State private var snapshot: RequestCounterSnapshot = RequestCounterSnapshot(
        apiCounts: [:], imageNetworkCount: 0, otherTopPaths: [], playbackInfoByReason: [:]
    )
    @State private var worstPerMinute: (path: String, count: Int) = ("", 0)
    @AppStorage("lg_show_playback_speed") private var showPlaybackSpeed = true
    @ObservedObject private var activity = ServerActivityStore.shared
    @State private var activityNow: Date = Date()
    @State private var routeServer: ServerProfile?
    @State private var showDecodeSheet: Bool = false
    @State private var showSubtitleSheet: Bool = false
    @State private var showSpeedSheet: Bool = false
    @State private var showDoubleTapSheet: Bool = false
    @State private var showMaxCacheSheet: Bool = false
    @State private var showDiagnosticsSheet: Bool = false
    @State private var showCacheSheet: Bool = false
    @State private var showAppIconSheet: Bool = false
    @State private var activeAppIcon: Int = 0
    @State private var applyingAppIcon: Bool = false
    @State private var appIconFailure: String? = nil

    private var hasAnyModalPresented: Bool {
        routeServer != nil || showDecodeSheet || showSubtitleSheet || showSpeedSheet
            || showDoubleTapSheet || showMaxCacheSheet || showDiagnosticsSheet
            || showCacheSheet || showAppIconSheet
    }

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
        let activeParts = active.flatMap { activity.parts(for: $0, now: activityNow) }
        let routes = active.map(SettingsRoutePolicy.choices) ?? []

        ZStack {
            SettingsScreenContent(
                serverName: active?.displayName ?? "未连接",
                activeUrl: active?.activeUrl ?? "点击管理或切换服务器",
                username: active?.username,
                isConnected: active?.hasValidSession == true,
                routes: routes,
                diskCacheMB: Double(LgImageCache.shared.currentDiskUsageBytes()) / (1024 * 1024),
                decodeModeText: decodeMode.label,
                subtitlePrefText: subtitlePref.label,
                longPressSpeedText: MpvPipPolicy.formatSpeedValue(longPressSpeed),
                doubleTapSeekText: "\(doubleTapSeekSec) 秒",
                playerMaxCacheText: playerMaxCacheSummary,
                localProxyEnabled: localProxyEnabled,
                showDiagnostics: isE2EMode,
                totalApiCount: snapshot.totalApiCount,
                imageNetworkCount: snapshot.imageNetworkCount,
                worstPerMinutePath: worstPerMinute.path,
                worstPerMinuteCount: worstPerMinute.count,
                versionName: env.sessionStore.appVersion,
                scrollToTopToken: env.scrollToTopToken[.settings, default: 0],
                serverCount: env.sessionStore.servers.count,
                serverSummary: activeParts?.counts ?? (active != nil ? "未登录" : "添加服务器"),
                serverTimeText: activeParts?.time,
                serverIcon: active?.iconUrl,
                isGallery: active?.isGallery == true,
                appIconIndex: activeAppIcon,
                showSpeed: $showPlaybackSpeed,
                onSwitchServer: { env.showServerSwitchSheet = true },
                onManageServers: { env.navPath.append(.manageServers) },
                onOpenRoutes: {
                    guard let active, !active.urls.isEmpty else {
                        env.bannerState.show("请先添加服务器", tone: .info)
                        return
                    }
                    routeServer = active
                },
                onClickAppIcon: {
                    activeAppIcon = DesktopIcon.current
                    showAppIconSheet = true
                },
                onClickCache: {
                    showCacheSheet = true
                },
                onClickDecodeMode: {
                    reloadPlaybackPrefs()
                    showDecodeSheet = true
                },
                onClickSubtitlePref: {
                    reloadPlaybackPrefs()
                    showSubtitleSheet = true
                },
                onClickLongPressSpeed: {
                    reloadPlaybackPrefs()
                    showSpeedSheet = true
                },
                onClickDoubleTapSeek: {
                    reloadPlaybackPrefs()
                    showDoubleTapSheet = true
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
                onToggleLocalProxy: {
                    let next = !env.sessionStore.isLocalProxyEnabled
                    env.sessionStore.isLocalProxyEnabled = next
                    localProxyEnabled = next
                    env.bannerState.show(next ? "已开启本地播放代理" : "已切为直连模式（下次播放生效）", tone: .success)
                },
                onClearDiskCache: {
                    LgImageCache.shared.clearAll()
                    ShortTermRangeCache.shared.clearAll()
                    PlaybackPrewarmer.shared.redirectCache.clearAll()
                    env.bannerState.show("已清空全部缓存", tone: .success)
                },
                onLogout: { env.logoutActiveServer() }
            )

            LgBottomSheet(
                isPresented: $showDecodeSheet,
                showHeader: false,
                fitContent: true,
                maxHeightRatio: 0.68
            ) {
                VStack(spacing: 0) {
                    ForEach(Array(DecodeModeOption.allCases.enumerated()), id: \.element.rawValue) { idx, mode in
                        let selected = mode == decodeMode
                        LgGroupedRow(
                            title: mode.label,
                            leadingSystemImage: selected ? "checkmark.circle.fill" : "circle",
                            leadingIconTint: selected ? LgColors.tint : LgColors.label3,
                            showDivider: idx < DecodeModeOption.allCases.count - 1,
                            onClick: {
                                decodeMode = mode
                                env.sessionStore.decodeMode = mode
                                showDecodeSheet = false
                            }
                        )
                    }
                }
                .padding(.vertical, 6)
            }

            LgBottomSheet(
                isPresented: $showSubtitleSheet,
                showHeader: false,
                fitContent: true,
                maxHeightRatio: 0.68
            ) {
                VStack(spacing: 0) {
                    ForEach(Array(SubtitlePreference.allCases.enumerated()), id: \.element.rawValue) { idx, pref in
                        let selected = pref == subtitlePref
                        LgGroupedRow(
                            title: pref.label,
                            leadingSystemImage: selected ? "checkmark.circle.fill" : "circle",
                            leadingIconTint: selected ? LgColors.tint : LgColors.label3,
                            showDivider: idx < SubtitlePreference.allCases.count - 1,
                            onClick: {
                                subtitlePref = pref
                                env.sessionStore.subtitlePreference = pref
                                showSubtitleSheet = false
                            }
                        )
                    }
                }
                .padding(.vertical, 6)
            }

            LgBottomSheet(
                isPresented: $showSpeedSheet,
                showHeader: false,
                fitContent: true,
                maxHeightRatio: 0.68
            ) {
                VStack(spacing: 0) {
                    ForEach(Array(SessionStore.allowedLongPressSpeeds.enumerated()), id: \.element) { idx, spd in
                        let selected = abs(spd - longPressSpeed) < 0.01
                        LgGroupedRow(
                            title: MpvPipPolicy.formatSpeedValue(spd),
                            leadingSystemImage: selected ? "checkmark.circle.fill" : "circle",
                            leadingIconTint: selected ? LgColors.tint : LgColors.label3,
                            showDivider: idx < SessionStore.allowedLongPressSpeeds.count - 1,
                            onClick: {
                                longPressSpeed = spd
                                env.sessionStore.longPressSpeed = spd
                                showSpeedSheet = false
                            }
                        )
                    }
                }
                .padding(.vertical, 6)
            }

            LgBottomSheet(
                isPresented: $showDoubleTapSheet,
                showHeader: false,
                fitContent: true,
                maxHeightRatio: 0.68
            ) {
                VStack(spacing: 0) {
                    ForEach(Array(SessionStore.allowedDoubleTapSeekSeconds.enumerated()), id: \.element) { idx, sec in
                        let selected = sec == doubleTapSeekSec
                        LgGroupedRow(
                            title: "\(sec) 秒",
                            leadingSystemImage: selected ? "checkmark.circle.fill" : "circle",
                            leadingIconTint: selected ? LgColors.tint : LgColors.label3,
                            showDivider: idx < SessionStore.allowedDoubleTapSeekSeconds.count - 1,
                            onClick: {
                                doubleTapSeekSec = sec
                                env.sessionStore.doubleTapSeekSeconds = sec
                                showDoubleTapSheet = false
                            }
                        )
                    }
                }
                .padding(.vertical, 6)
            }

            LgBottomSheet(
                isPresented: $showDiagnosticsSheet,
                title: "运行诊断",
                initialDetent: .full,
                maxHeightRatio: 0.78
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
                .padding(.horizontal, 18)
                .padding(.bottom, 8)
            }

            LgBottomSheet(
                isPresented: $showMaxCacheSheet,
                title: "播放缓存上限",
                initialDetent: .full,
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

            LgBottomSheet(
                isPresented: $showCacheSheet,
                showHeader: false,
                fitContent: true,
                maxHeightRatio: 0.56
            ) {
                let cacheMB = Double(LgImageCache.shared.currentDiskUsageBytes()) / (1024 * 1024)
                VStack(alignment: .leading, spacing: 0) {
                    LgGroupedRow(
                        title: "清空全部缓存",
                        subtitle: String(format: "图片缓存 %.1f MB，将同时清除播放缓存", cacheMB),
                        leadingSystemImage: "trash",
                        leadingIconTint: LgColors.danger,
                        titleColor: LgColors.danger,
                        showDivider: true,
                        onClick: {
                            showCacheSheet = false
                            LgImageCache.shared.clearAll()
                            ShortTermRangeCache.shared.clearAll()
                            PlaybackPrewarmer.shared.redirectCache.clearAll()
                            env.bannerState.show("已清空全部缓存", tone: .success)
                        }
                    )
                    LgGroupedRow(
                        title: "取消",
                        leadingSystemImage: "xmark.circle",
                        leadingIconTint: LgColors.label2,
                        showDivider: false,
                        onClick: { showCacheSheet = false }
                    )
                }
                .padding(.vertical, 6)
            }

            LgBottomSheet(
                isPresented: $showAppIconSheet,
                title: "应用图标",
                trailingTitle: "恢复默认",
                trailingDisabled: activeAppIcon == 0 || applyingAppIcon,
                onTrailingTap: { applyDesktopIcon(0) },
                initialDetent: .full,
                maxHeightRatio: 0.86
            ) {
                DesktopIconPickerSheetContent(
                    active: $activeAppIcon,
                    applying: $applyingAppIcon,
                    onApply: { idx in applyDesktopIcon(idx) }
                )
            }

            LgBottomSheet(
                isPresented: Binding(
                    get: { routeServer != nil },
                    set: { if !$0 { routeServer = nil } }
                ),
                showHeader: false,
                fitContent: true,
                maxHeightRatio: 0.72
            ) {
                if let server = routeServer {
                    PlaybackRouteSheetContent(
                        server: server,
                        apiClient: env.apiClient,
                        apply: { index, measured in
                            guard routeServer?.id == server.id,
                                  let current = env.activeServer, current.id == server.id,
                                  current.urls == server.urls, current.userId == server.userId,
                                  let selected = SettingsRoutePolicy.select(index, profile: current, measured: measured) else {
                                env.bannerState.show("服务器已变更，请重新选择线路", tone: .warning)
                                return
                            }
                            env.sessionStore.updateServer(id: current.id) { _ in selected }
                            env.activeServerVersion += 1
                            env.bannerState.show(index == -1 ? "已开启自动选线" : "已切换播放线路", tone: .success)
                        },
                        onDismiss: { routeServer = nil }
                    )
                }
            }
        }
        .serverActivityMinuteRefresh(isActive: env.selectedTab == .settings, now: $activityNow)
        .onChange(of: hasAnyModalPresented) { presented in
            if presented {
                onModalStateChange?(true)
            } else {
                // 等待底部弹窗 0.18s 退场动画完全结束后再恢复层级，避免关闭瞬间底栏穿透覆盖弹窗
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                    if !hasAnyModalPresented {
                        onModalStateChange?(false)
                    }
                }
            }
        }
        .onDisappear {
            onModalStateChange?(false)
        }
        .alert("无法更换图标", isPresented: Binding(
            get: { appIconFailure != nil },
            set: { if !$0 { appIconFailure = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(appIconFailure ?? "")
        }
        .task(id: env.selectedTab == .settings ? env.activeServer?.id : nil) {
            if env.selectedTab == .settings, let server = env.activeServer {
                await activity.refresh([server], client: env.apiClient)
            }
        }
        .onAppear {
            reloadDiagnostics()
            reloadPlaybackPrefs()
            activeAppIcon = DesktopIcon.current
        }
        .onChange(of: env.selectedTab) { tab in
            if tab == .settings {
                reloadDiagnostics()
                reloadPlaybackPrefs()
                activeAppIcon = DesktopIcon.current
            }
        }
    }

    @MainActor
    private func applyDesktopIcon(_ index: Int) {
        guard !applyingAppIcon, activeAppIcon != index else { return }
        guard UIApplication.shared.supportsAlternateIcons else {
            appIconFailure = "当前设备或安装包不支持切换应用图标。"
            return
        }
        applyingAppIcon = true
        UIApplication.shared.setAlternateIconName(DesktopIcon.key(index)) { error in
            DispatchQueue.main.async {
                activeAppIcon = DesktopIcon.current
                applyingAppIcon = false
                appIconFailure = error?.localizedDescription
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
                    title: "启用播放缓存上限",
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
                .foregroundColor(selected ? LgColors.tint : LgColors.label)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(selected ? LgColors.tint.opacity(0.22) : Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(selected ? LgColors.tint.opacity(0.65) : Color.white.opacity(0.14), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}
