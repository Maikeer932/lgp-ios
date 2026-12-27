import QuartzCore
import SwiftUI

/// 真实应用根视图（替代 BlankRootView：NavigationStack + 三 tab 保活 + 底部胶囊导航栏 + 服务器切换弹层 + 全局顶部横幅）。
struct AppRootView: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject private var crashMonitor = LgCrashAndSessionMonitor.shared
    @State private var settingsModalPresented = false

    private var currentPageName: String {
        if env.presentedPlayback != nil { return "player" }
        if let last = env.navPath.last {
            switch last {
            case .login: return "login"
            case .addServer: return "addServer"
            case .manageServers: return "manageServers"
            case .search: return "search"
            case .allLibraries: return "allLibraries"
            case .favorites: return "favorites"
            case .category: return "category"
            case .series: return "series"
            case .detail: return "detail"
            case .person: return "person"
            }
        }
        return env.enteredMainShell ? "tab_\(env.selectedTab.rawValue)" : "welcome"
    }

    var body: some View {
        GeometryReader { rootGeo in
            let rootWidth = rootGeo.size.width > 0 ? rootGeo.size.width : 393
            ZStack(alignment: .top) {
                NavigationStack(path: $env.navPath) {
                    rootContent
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(for: AppRoute.self) { route in
                            destinationView(for: route, containerWidth: rootWidth)
                        }
                }

                // 全局顶部提示横幅
                LgTopBannerHost(state: env.bannerState)

                // 仅在 E2E 模式下暴露只读请求计数探针（不干扰 UI 渲染与截图）
                if CommandLine.arguments.contains("-e2e-reset") {
                    E2EDiagnosticsProbeView(env: env)
                        .zIndex(9999)
                }
            }
        }
        .background(PlayerFullScreenPresenter(env: env))
        .defersSystemGestures(on: env.recentlyDismissedPlayer ? .bottom : [])
        .preferredColorScheme(.dark)
        .onAppear {
            crashMonitor.setPageProvider { [weak env] in
                guard let env else { return "deinit" }
                if env.presentedPlayback != nil { return "player" }
                if let last = env.navPath.last {
                    switch last {
                    case .login: return "login"
                    case .addServer: return "addServer"
                    case .manageServers: return "manageServers"
                    case .search: return "search"
                    case .allLibraries: return "allLibraries"
                    case .favorites: return "favorites"
                    case .category: return "category"
                    case .series: return "series"
                    case .detail: return "detail"
                    case .person: return "person"
                    }
                }
                return env.enteredMainShell ? "tab_\(env.selectedTab.rawValue)" : "welcome"
            }
            crashMonitor.uploadPendingReportIfNeeded(sessionStore: env.sessionStore)
        }
        .alert(
            "上次闪退信息",
            isPresented: Binding(
                get: { crashMonitor.pendingReportText != nil },
                set: { if !$0 { crashMonitor.dismissPendingReport() } }
            )
        ) {
            Button("复制并关闭") {
                crashMonitor.copyAndDismissPendingReport()
            }
            Button("忽略", role: .cancel) {
                crashMonitor.dismissPendingReport()
            }
        } message: {
            Text(crashMonitor.pendingReportText ?? "")
        }
    }

    @ViewBuilder
    private var rootContent: some View {
        if env.enteredMainShell {
            mainTabShell
        } else {
            WelcomeScreen(
                onGalleryLogin: {
                    env.navPath.append(.login(serverId: ServerProfile.galleryServerId))
                },
                onAddOtherServer: {
                    env.navPath.append(.addServer)
                },
                onEnterHome: {
                    env.enteredMainShell = true
                }
            )
        }
    }

    private var mainTabShell: some View {
        GeometryReader { windowProxy in
            let w = windowProxy.size.width
            ZStack(alignment: .bottom) {
                // 三个顶层 tab 同时保活，切 tab 150ms 淡入淡出、不横滑、各自保留滚动位置，宽度严格跟随当前窗口（不裁剪安全区）
                LiveHomeScreen(env: env, vm: env.homeViewModel)
                    .frame(width: w)
                    .frame(maxHeight: .infinity)
                    .opacity(env.selectedTab == .home ? 1 : 0)
                    .allowsHitTesting(env.selectedTab == .home)

                RoomsPlaceholderScreen(env: env)
                    .frame(width: w)
                    .frame(maxHeight: .infinity)
                    .opacity(env.selectedTab == .rooms ? 1 : 0)
                    .allowsHitTesting(env.selectedTab == .rooms)

                SettingsPlaceholderScreen(env: env, onModalStateChange: { presented in
                    settingsModalPresented = presented
                })
                    .frame(width: w)
                    .frame(maxHeight: .infinity)
                    .opacity(env.selectedTab == .settings ? 1 : 0)
                    .allowsHitTesting(env.selectedTab == .settings)

                LgBottomBar(
                    items: LgBottomTab.allCases.map(\.barItem),
                    selectedId: env.selectedTab.rawValue,
                    onSelect: { item in
                        if let tab = LgBottomTab(rawValue: item.id) {
                            env.switchTab(tab)
                        }
                    },
                    onSearchClick: {
                        env.navPath.append(.search)
                    }
                )
                .frame(width: w)
                .opacity(settingsModalPresented ? 0.35 : 1)
                .allowsHitTesting(!settingsModalPresented)
                .animation(.easeOut(duration: 0.16), value: settingsModalPresented)
                .zIndex(10)

                // 切换服务器底部弹层：将 ServerActivityStore 观察与列表映射局部化到弹层内部，未显示时不映射全部服务器
                LiveServerSwitchSheetOverlay(env: env)
                    .frame(width: w)
                    .frame(maxHeight: .infinity)
                    .zIndex(60)
            }
            .frame(width: w)
            .frame(maxHeight: .infinity)
            .background {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityIdentifier("main_tab_shell_root")
            }
        }
        .ignoresSafeArea(edges: .bottom)
    }

    @ViewBuilder
    private func destinationView(for route: AppRoute, containerWidth: CGFloat) -> some View {
        switch route {
        case .login:
            LoginScreen(
                apiClient: env.apiClient,
                sessionStore: env.sessionStore,
                onLoginSuccess: {
                    env.enterMainAfterAuth()
                },
                onBack: { env.pop() }
            )
            .lgHideNavBarWithSwipeBack()

        case .addServer:
            AddServerScreen(
                apiClient: env.apiClient,
                sessionStore: env.sessionStore,
                onSuccess: {
                    env.enterMainAfterAuth()
                },
                onBack: { env.pop() }
            )
            .lgHideNavBarWithSwipeBack()

        case .manageServers:
            ServerManageScreen(
                sessionStore: env.sessionStore,
                apiClient: env.apiClient,
                onSwitchServer: { serverId in
                    env.switchServer(to: serverId)
                },
                onBanner: { msg, tone in
                    env.bannerState.show(msg, tone: tone)
                },
                onAddServer: {
                    env.navPath.append(.addServer)
                },
                onBack: {
                    env.activeServerVersion += 1
                    env.pop()
                }
            )
            .lgHideNavBarWithSwipeBack()

        case .search:
            LiveSearchScreen(env: env, vm: env.searchViewModel())

        case .allLibraries:
            LiveAllLibrariesScreen(env: env, homeVM: env.homeViewModel)

        case .favorites:
            LiveFavoritesScreen(env: env, vm: env.favoritesViewModel)

        case let .category(viewId, title, listMode, initialLandscape):
            LiveCategoryScreen(
                env: env,
                vm: env.categoryViewModel(viewId: viewId, listMode: listMode),
                title: title,
                initialLandscape: initialLandscape
            )

        case let .series(seriesId, preview):
            LiveSeriesScreen(
                env: env,
                vm: env.seriesViewModel(seriesId: seriesId, preview: preview),
                containerWidth: containerWidth
            )

        case let .detail(itemId, preview):
            LiveDetailScreen(
                env: env,
                vm: env.detailViewModel(itemId: itemId, preview: preview),
                containerWidth: containerWidth
            )

        case let .person(personId, name):
            LivePersonDetailScreen(
                env: env,
                vm: env.personViewModel(personId: personId, name: name)
            )
        }
    }
}

/// 将 ServerActivityStore 的观察与服务器列表映射严格隔离在切服菜单内，未展示时不观察也不映射，避免触发首页整体重绘。
private struct LiveServerSwitchSheetOverlay: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject private var serverActivity = ServerActivityStore.shared
    @State private var activityNow = Date()

    var body: some View {
        let items: [ServerSheetItemUi] = env.showServerSwitchSheet
            ? env.sessionStore.servers.map { s in
                let parts = serverActivity.parts(for: s, now: activityNow)
                return ServerSheetItemUi(
                    id: s.id,
                    name: s.displayName,
                    subtitle: parts?.counts ?? "未登录",
                    timeText: parts?.time,
                    avatarLetter: String(s.displayName.prefix(1)).uppercased(),
                    isGallery: s.isGallery,
                    isSelected: s.id == env.activeServer?.id,
                    iconUrl: s.iconUrl
                )
            }
            : []

        LgBottomSheet(
            isPresented: $env.showServerSwitchSheet,
            title: "切换服务器",
            trailingTitle: "管理",
            onTrailingTap: {
                env.showServerSwitchSheet = false
                DispatchQueue.main.async {
                    env.navPath.append(.manageServers)
                }
            },
            fitContent: true,
            maxHeightRatio: 0.68,
            topCornerRadius: 28
        ) {
            ServerSwitchSheetContent(
                servers: items,
                onSelect: { picked in
                    let targetId = picked.id
                    env.showServerSwitchSheet = false
                    DispatchQueue.main.async {
                        env.switchServer(to: targetId)
                    }
                },
                onAddServer: {
                    env.showServerSwitchSheet = false
                    DispatchQueue.main.async {
                        env.navPath.append(.addServer)
                    }
                }
            )
        }
        .serverActivityMinuteRefresh(isActive: env.showServerSwitchSheet, now: $activityNow)
        .task(id: env.showServerSwitchSheet) {
            if env.showServerSwitchSheet {
                LgCrashAndSessionMonitor.recordBreadcrumb("open_server_sheet")
                await serverActivity.refresh(env.sessionStore.servers, client: env.apiClient)
            }
        }
    }
}

