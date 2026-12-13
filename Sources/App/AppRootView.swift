import QuartzCore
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
                    .zIndex(9999)
            }
        }
        .background(PlayerFullScreenPresenter(env: env))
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
        GeometryReader { windowProxy in
            let w = windowProxy.size.width
            let h = windowProxy.size.height
            ZStack(alignment: .bottom) {
                // 三个顶层 tab 同时保活，切 tab 150ms 淡入淡出、不横滑、各自保留滚动位置，宽度严格跟随当前窗口
                LiveHomeScreen(env: env, vm: env.homeViewModel)
                    .frame(width: w, height: h)
                    .opacity(env.selectedTab == .home ? 1 : 0)
                    .allowsHitTesting(env.selectedTab == .home)

                RoomsPlaceholderScreen(env: env)
                    .frame(width: w, height: h)
                    .opacity(env.selectedTab == .rooms ? 1 : 0)
                    .allowsHitTesting(env.selectedTab == .rooms)

                SettingsPlaceholderScreen(env: env)
                    .frame(width: w, height: h)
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

                // 切换服务器底部弹层（单层 LgBottomSheet 外壳 + ServerSwitchSheetContent）
                ServerSwitchSheetOverlay(
                    isPresented: $env.showServerSwitchSheet,
                    servers: env.sessionStore.servers.map { s in
                        ServerSheetItemUi(
                            id: s.id,
                            name: s.displayName,
                            subtitle: s.hasValidSession ? "\(s.username) · \(s.activeUrl)" : s.activeUrl,
                            avatarLetter: String(s.displayName.prefix(1)).uppercased(),
                            isGallery: s.isGallery,
                            isSelected: s.id == env.activeServer?.id,
                            iconUrl: s.iconUrl
                        )
                    },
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
                .frame(width: w, height: h)
            }
            .frame(width: w, height: h)
            .clipped()
            .accessibilityIdentifier("main_tab_shell_root")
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
        }
    }
}

/// 仅在 E2E 模式下记录最近一次分类页请求的路径模板与返回条数（不含任何片名）。
enum E2ECategoryDiagTracker {
    private static let lock = NSLock()
    private static var lastPathTemplate: String = "none"
    private static var lastItemCount: Int = -1

    static func record(pathTemplate: String, count: Int) {
        lock.lock()
        lastPathTemplate = pathTemplate
        lastItemCount = count
        lock.unlock()
    }

    static func snapshot() -> (path: String, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (lastPathTemplate, lastItemCount)
    }
}

/// 仅在 -e2e-reset 下启用的 CADisplayLink 掉帧统计器（相邻两帧间隔 > 1.5x 标称帧时长计为 1 次卡顿）。
final class E2EFrameHitchMonitor: ObservableObject {
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var totalFrames: Int = 0
    private var hitchCount: Int = 0
    private var worstFrameMs: Double = 0

    func start() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func snapshot() -> (hitches: Int, worstMs: Int, frames: Int) {
        (hitchCount, Int(worstFrameMs.rounded()), totalFrames)
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        if lastTimestamp > 0 {
            let dt = now - lastTimestamp
            let nominal = link.targetTimestamp > now ? (link.targetTimestamp - now) : (1.0 / 60.0)
            let safeNominal = max(nominal, 1.0 / 120.0)
            let dtMs = dt * 1000.0
            totalFrames += 1
            if dtMs > worstFrameMs {
                worstFrameMs = dtMs
            }
            if dt > safeNominal * 1.5 {
                hitchCount += 1
                if dtMs > 250 {
                    NSLog("[E2E] HITCH dtMs=%d totalFrames=%d", Int(dtMs.rounded()), totalFrames)
                }
            }
        }
        lastTimestamp = now
    }

    deinit {
        displayLink?.invalidate()
    }
}

/// 仅在 -e2e-reset 下挂载的只读请求计数探针，供 E2ESmokeTests 在任意页面读取实时请求数与掉帧统计。
private struct E2EDiagnosticsProbeView: View {
    @ObservedObject var env: AppEnvironment
    @StateObject private var hitchMonitor = E2EFrameHitchMonitor()
    @State private var probeValue: String = "total=0;max1m=0;latestDistinct=0;latestMaxPerParent=0;activeMpv=0;hitches=0;worstMs=0;frames=0;catCount=-1;catPath=none;path="

    private func refreshProbe() {
        let sid = env.apiClient.activeServerId()
        let total = env.requestCounter.totalApiCount(serverId: sid)
        let worst = env.requestCounter.maxRequestsInOneMinute(serverId: sid)
        let latest = env.requestCounter.latestParentIdStats(serverId: sid)
        let activeMpv = MpvLifecycleTracker.activeCount
        let frameStats = hitchMonitor.snapshot()
        let cat = E2ECategoryDiagTracker.snapshot()
        probeValue = "total=\(total);max1m=\(worst.count);latestDistinct=\(latest.distinctCount);latestMaxPerParent=\(latest.maxPerParent);activeMpv=\(activeMpv);hitches=\(frameStats.hitches);worstMs=\(frameStats.worstMs);frames=\(frameStats.frames);catCount=\(cat.count);catPath=\(cat.path);path=\(worst.path)"
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(probeValue)
                .font(.system(size: 1))
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("lg_e2e_diag_probe")
                .accessibilityValue(probeValue)
            Spacer()
            Button(action: {
                env.advanceE2EDetailQueue()
            }) {
                Color.white.opacity(0.01)
                    .frame(width: 44, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("lg_e2e_next_detail_button")
        }
        .padding(.top, 56)
        .padding(.trailing, 8)
        .onAppear {
            hitchMonitor.start()
            refreshProbe()
        }
        .onDisappear {
            hitchMonitor.stop()
        }
        .task {
            while !Task.isCancelled {
                refreshProbe()
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }
}
