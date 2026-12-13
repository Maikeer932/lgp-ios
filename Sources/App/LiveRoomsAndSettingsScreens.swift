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
    var showDiagnostics: Bool = false
    var totalApiCount: Int = 0
    var imageNetworkCount: Int = 0
    var worstPerMinutePath: String = ""
    var worstPerMinuteCount: Int = 0
    var scrollToTopToken: Int = 0

    var onManageServers: () -> Void = {}
    var onSelectRoute: (Int) -> Void = { _ in }
    var onRefreshDiagnostics: () -> Void = {}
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

    private var isE2EMode: Bool {
        CommandLine.arguments.contains("-e2e-reset")
            || ProcessInfo.processInfo.environment["LG_E2E_RESET"] == "1"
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

        SettingsScreenContent(
            serverName: active?.displayName ?? "未连接",
            activeUrl: active?.activeUrl ?? "点击管理或切换服务器",
            username: active?.username,
            isConnected: active?.hasValidSession == true,
            routes: routes,
            diskCacheMB: Double(LgImageCache.shared.currentDiskUsageBytes()) / (1024 * 1024),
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
            onClearDiskCache: {
                LgImageCache.shared.clearAll()
                ShortTermRangeCache.shared.clearAll()
                ResumeByteCache.shared.clearAll()
                PlaybackPrewarmer.shared.redirectCache.clearAll()
                env.bannerState.show("已清空全部缓存", tone: .success)
            },
            onLogout: { env.logoutActiveServer() }
        )
        .onAppear { reloadDiagnostics() }
        .onChange(of: env.selectedTab) { tab in
            if tab == .settings { reloadDiagnostics() }
        }
    }
}
