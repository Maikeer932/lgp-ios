import SwiftUI

/// 真实应用根视图（替代 BlankRootView：NavigationStack + 三 tab 保活 + 底部胶囊导航栏 + 服务器切换弹层 + 全局顶部横幅）。
struct AppRootView: View {
    @ObservedObject var env: AppEnvironment

    var body: some View {
        ZStack(alignment: .top) {
            NavigationStack(path: $env.navPath) {
                rootContent
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: AppRoute.self) { route in
                        destinationView(for: route)
                    }
            }

            // 全局顶部提示横幅
            LgTopBannerHost(state: env.bannerState)

            // 仅在 E2E 模式下暴露只读请求计数探针（不干扰 UI 渲染与截图）
            if CommandLine.arguments.contains("-e2e-reset") {
                E2EDiagnosticsProbeView(env: env)
            }
        }
        .preferredColorScheme(.dark)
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
        ZStack(alignment: .bottom) {
            // 三个顶层 tab 同时保活，切 tab 150ms 淡入淡出、不横滑、各自保留滚动位置
            LiveHomeScreen(env: env, vm: env.homeViewModel)
                .opacity(env.selectedTab == .home ? 1 : 0)
                .allowsHitTesting(env.selectedTab == .home)

            RoomsPlaceholderScreen(env: env)
                .opacity(env.selectedTab == .rooms ? 1 : 0)
                .allowsHitTesting(env.selectedTab == .rooms)

            SettingsPlaceholderScreen(env: env)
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

            // 切换服务器底部弹层
            LgBottomSheet(
                isPresented: $env.showServerSwitchSheet,
                title: "切换服务器",
                initialDetent: .half
            ) {
                let sheetItems: [ServerSheetItemUi] = env.sessionStore.servers.map { s in
                    ServerSheetItemUi(
                        id: s.id,
                        name: s.displayName,
                        subtitle: s.hasValidSession ? "\(s.username) · \(s.activeUrl)" : s.activeUrl,
                        avatarLetter: String(s.displayName.prefix(1)).uppercased(),
                        isGallery: s.isGallery,
                        isSelected: s.id == env.activeServer?.id
                    )
                }
                ServerSwitchSheetContent(
                    servers: sheetItems,
                    onSelect: { picked in
                        env.switchServer(to: picked.id)
                    },
                    onManage: {
                        env.showServerSwitchSheet = false
                        env.navPath.append(.manageServers)
                    },
                    onAddServer: {
                        env.showServerSwitchSheet = false
                        env.navPath.append(.addServer)
                    }
                )
            }
        }
    }

    @ViewBuilder
    private func destinationView(for route: AppRoute) -> some View {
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
                vm: env.seriesViewModel(seriesId: seriesId, preview: preview)
            )

        case let .detail(itemId, preview):
            LiveDetailScreen(
                env: env,
                vm: env.detailViewModel(itemId: itemId, preview: preview)
            )

        case let .person(personId, name):
            LivePersonDetailScreen(
                env: env,
                vm: env.personViewModel(personId: personId, name: name)
            )

        case let .playerPlaceholder(itemId, title, resumeTicks, _):
            PlayerCoreScreen(
                apiClient: env.apiClient,
                sessionStore: env.sessionStore,
                itemId: itemId,
                title: title,
                resumeTicks: resumeTicks,
                onBack: { env.pop() }
            )
        }
    }
}

/// 仅在 -e2e-reset 下挂载的只读请求计数探针，供 E2ESmokeTests 在任意页面读取实时请求数。
private struct E2EDiagnosticsProbeView: View {
    @ObservedObject var env: AppEnvironment
    @State private var probeValue: String = "total=0;max1m=0;latestDistinct=0;latestMaxPerParent=0;activeMpv=0;path="

    private func refreshProbe() {
        let sid = env.apiClient.activeServerId()
        let total = env.requestCounter.totalApiCount(serverId: sid)
        let worst = env.requestCounter.maxRequestsInOneMinute(serverId: sid)
        let latest = env.requestCounter.latestParentIdStats(serverId: sid)
        let activeMpv = MpvLifecycleTracker.activeCount
        probeValue = "total=\(total);max1m=\(worst.count);latestDistinct=\(latest.distinctCount);latestMaxPerParent=\(latest.maxPerParent);activeMpv=\(activeMpv);path=\(worst.path)"
    }

    var body: some View {
        Text(probeValue)
            .font(.system(size: 1))
            .opacity(0.01)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("lg_e2e_diag_probe")
            .accessibilityValue(probeValue)
            .onAppear { refreshProbe() }
            .task {
                while !Task.isCancelled {
                    refreshProbe()
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
    }
}
