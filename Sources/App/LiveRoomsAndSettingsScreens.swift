import SwiftUI

// MARK: - 房间占位页（T10 替换）

struct RoomsPlaceholderScreen: View {
    @ObservedObject var env: AppEnvironment

    var body: some View {
        ZStack {
            LgAmbientBackdrop(preset: .home)
            VStack(spacing: 16) {
                LgEmptyState(
                    title: "一起看",
                    description: "",
                    systemImage: "person.2.fill"
                )
            }
            .padding(.bottom, 120)
        }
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
    var playerMaxCacheText: String = "已禁用"
    var localProxyEnabled: Bool = true
    var showDiagnostics: Bool = false
    var totalApiCount: Int = 0
    var imageNetworkCount: Int = 0
    var worstPerMinutePath: String = ""
    var worstPerMinuteCount: Int = 0
    var scrollToTopToken: Int = 0

    var onManageServers: () -> Void = {}
    var onSelectRoute: (Int) -> Void = { _ in }
    var onRefreshDiagnostics: () -> Void = {}
    var onClickPlayerMaxCache: () -> Void = {}
    var onToggleLocalProxy: () -> Void = {}
    var onClearDiskCache: () -> Void = {}
    var onLogout: () -> Void = {}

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

                            // 当前服务器与线路
                            LgGroupedSection(header: "当前服务器") {
                                LgGroupedRow(
                                    title: serverName,
                                    subtitle: activeUrl,
                                    leadingSystemImage: "server.rack",
                                    trailing: .chevron(value: username, showOnlineDot: isConnected),
                                    showDivider: routes.count > 1,
                                    onClick: onManageServers
                                )
                                if routes.count > 1 {
                                    ForEach(Array(routes.enumerated()), id: \.element.id) { idx, route in
                                        LgGroupedRow(
                                            title: route.title,
                                            subtitle: route.url,
                                            leadingSystemImage: route.isSelected ? "checkmark.circle.fill" : "circle",
                                            trailing: route.isSelected ? .value(text: "当前", color: LgColors.success) : .none,
                                            showDivider: idx < routes.count - 1,
                                            onClick: { onSelectRoute(route.id) }
                                        )
                                    }
                                }
                            }

                            // 诊断信息（仅在 E2E 模式下显示）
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

                            // 存储与账号
                            LgGroupedSection(header: "缓存与账号") {
                                LgGroupedRow(
                                    title: "本地流媒体中转",
                                    subtitle: localProxyEnabled ? "已开启（支持详情页预热与瞬时起播）" : "已关闭（mpv 直连源站，适合对比测速）",
                                    leadingSystemImage: "arrow.triangle.branch",
                                    trailing: .value(
                                        text: localProxyEnabled ? "开启" : "直连",
                                        color: localProxyEnabled ? LgColors.label : LgColors.label2
                                    ),
                                    onClick: onToggleLocalProxy
                                )
                                .accessibilityIdentifier("settings_local_proxy_row")
                                LgGroupedRow(
                                    title: "最大缓存",
                                    subtitle: "按 Wi-Fi / 移动网络预缓存，退出播放自动清除",
                                    leadingSystemImage: "internaldrive",
                                    trailing: .chevron(value: playerMaxCacheText),
                                    onClick: onClickPlayerMaxCache
                                )
                                .accessibilityIdentifier("settings_max_cache_row")
                                LgGroupedRow(
                                    title: "清空图片磁盘缓存",
                                    subtitle: String(format: "已用 %.1f MB", diskCacheMB),
                                    leadingSystemImage: "trash",
                                    onClick: onClearDiskCache
                                )
                                LgGroupedRow(
                                    title: "退出当前账号",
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
    @State private var maxCacheEnabled: Bool = false
    @State private var maxCacheWifiMb: Int = SessionStore.defaultPlayerMaxCacheWifiMb
    @State private var maxCacheMobileMb: Int = SessionStore.defaultPlayerMaxCacheMobileMb
    @State private var localProxyEnabled: Bool = true

    private var isE2EMode: Bool {
        CommandLine.arguments.contains("-e2e-reset")
            || ProcessInfo.processInfo.environment["LG_E2E_RESET"] == "1"
    }

    private func reloadMaxCacheState() {
        maxCacheEnabled = env.sessionStore.isPlayerMaxCacheEnabled
        maxCacheWifiMb = env.sessionStore.playerMaxCacheWifiMb
        maxCacheMobileMb = env.sessionStore.playerMaxCacheMobileMb
        localProxyEnabled = env.sessionStore.isLocalProxyEnabled
    }

    private var playerMaxCacheSummary: String {
        if maxCacheEnabled {
            return "Wi-Fi \(SessionStore.formatPlayerCacheMb(maxCacheWifiMb)) / 移动 \(SessionStore.formatPlayerCacheMb(maxCacheMobileMb))"
        }
        return "已禁用"
    }

    private func reloadDiagnostics() {
        guard isE2EMode else { return }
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
                playerMaxCacheText: playerMaxCacheSummary,
                localProxyEnabled: localProxyEnabled,
                showDiagnostics: isE2EMode,
                totalApiCount: snapshot.totalApiCount,
                imageNetworkCount: snapshot.imageNetworkCount,
                worstPerMinutePath: worstPerMinute.path,
                worstPerMinuteCount: worstPerMinute.count,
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
                onRefreshDiagnostics: { reloadDiagnostics() },
                onClickPlayerMaxCache: {
                    reloadMaxCacheState()
                    showMaxCacheSheet = true
                },
                onToggleLocalProxy: {
                    let next = !env.sessionStore.isLocalProxyEnabled
                    env.sessionStore.isLocalProxyEnabled = next
                    localProxyEnabled = next
                    env.bannerState.show(next ? "已开启本地中转（支持预热秒播）" : "已切为直连模式（下次播放生效）", tone: .success)
                },
                onClearDiskCache: {
                    LgImageCache.shared.clearAll()
                    ShortTermRangeCache.shared.clearAll()
                    ResumeByteCache.shared.clearAll()
                    PlaybackPrewarmer.shared.redirectCache.clearAll()
                    env.bannerState.show("已清空全部缓存", tone: .success)
                },
                onLogout: { env.logoutActiveServer() }
            )

            LgBottomSheet(
                isPresented: $showMaxCacheSheet,
                title: "播放器最大缓存",
                fitContent: true,
                maxHeightRatio: 0.78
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
            reloadMaxCacheState()
        }
        .onChange(of: env.selectedTab) { tab in
            if tab == .settings {
                reloadDiagnostics()
                reloadMaxCacheState()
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
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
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
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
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
