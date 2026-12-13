import QuartzCore
import SwiftUI

/// 真实应用根视图（替代 BlankRootView：NavigationStack + 三 tab 保活 + 底部胶囊导航栏 + 服务器切换弹层 + 全局顶部横幅）。
struct AppRootView: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject private var crashMonitor = LgCrashAndSessionMonitor.shared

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

                SettingsPlaceholderScreen(env: env)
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
                .frame(width: w)
                .frame(maxHeight: .infinity)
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

/// 仅在 -e2e-reset 下启用的线程安全事件环形缓冲区（只记时间戳与安全标签，绝不记片名/URL/令牌），供 UITest 探针读取。
enum E2ETraceBuffer {
    enum PlayerStage {
        case presentDone
        case mpvCreated
        case loadfileSent
        case firstByte
        case fileLoaded
        case firstFrame
        case backTap
        case quitSent
        case destroyed
        case dismissDone
    }

    private struct StageSession {
        let itemId: String
        let seq: Int
        let tapTime: TimeInterval
        var presentDone: Int = -1
        var mpvCreated: Int = -1
        var loadfileSent: Int = -1
        var firstByte: Int = -1
        var fileLoaded: Int = -1
        var firstFrame: Int = -1
        var backTap: Int = -1
        var quitSent: Int = -1
        var destroyed: Int = -1
        var dismissDone: Int = -1
        var openTraceCount: Int = 0
        var emitted: Bool = false

        func formatLine() -> String {
            "[E2E] PSTAGE id=\(itemId) seq=\(seq) tap=0 presentDone=\(presentDone) mpvCreated=\(mpvCreated) loadfileSent=\(loadfileSent) firstByte=\(firstByte) fileLoaded=\(fileLoaded) firstFrame=\(firstFrame) backTap=\(backTap) quitSent=\(quitSent) destroyed=\(destroyed) dismissDone=\(dismissDone)"
        }
    }

    private struct SeekTraceSession {
        let itemId: String
        let cmd: String
        let sentTime: TimeInterval
        var seekEvt: Int = -1
        var restartEvt: Int = -1
        var firstAdvance: Int = -1
        var firstAdvancePos: Double? = nil
        var firstAdvanceTime: TimeInterval? = nil
        var latestPostAdvancePos: Double? = nil
        var advancedAfter: Double = -1
        var newReqMs: Int = -1
        var speedKBs: Int64 = 0
        var hrSeek: String = "?"
        var postRestartPos: Double? = nil
        var emitted: Bool = false

        func formatLine() -> String {
            let advStr = advancedAfter >= 0 ? String(format: "%.2f", advancedAfter) : "-1"
            return "[E2E] SEEKTRACE sent=0 seekEvt=\(seekEvt) restartEvt=\(restartEvt) firstAdvance=\(firstAdvance) newReqMs=\(newReqMs) speedKBs=\(speedKBs) advancedAfter=\(advStr) hrSeek=\(hrSeek) cmd=\(cmd)"
        }
    }

    private static let lock = NSLock()
    static let isEnabled: Bool = CommandLine.arguments.contains("-e2e-reset")
    private static let t0: TimeInterval = ProcessInfo.processInfo.systemUptime
    private static var entries: [String] = []
    private static var hitchEntries: [String] = []
    private static var playerDiagLines: [String] = []
    private static var nextPlaySeq: Int = 0
    private static var stageSessions: [Int: StageSession] = [:]
    private static var activeSeekTrace: SeekTraceSession? = nil
    private static var currentRouteLabel: String = "launch"

    static func setRoute(_ label: String) {
        guard isEnabled else { return }
        lock.lock()
        currentRouteLabel = label
        lock.unlock()
    }

    static func beginPlayerSession(itemId: String) -> Int {
        guard isEnabled else { return 0 }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        // 若上一个 session 尚未输出 PSTAGE，先落盘兜底
        for (oldSeq, var old) in stageSessions where !old.emitted {
            old.emitted = true
            stageSessions[oldSeq] = old
            appendPlayerDiagLocked(old.formatLine())
        }
        nextPlaySeq += 1
        let seq = nextPlaySeq
        stageSessions[seq] = StageSession(itemId: itemId, seq: seq, tapTime: now)
        lock.unlock()
        return seq
    }

    static func markPlayerStage(seq: Int, stage: PlayerStage) {
        guard isEnabled, seq > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        guard var session = stageSessions[seq] else {
            lock.unlock()
            return
        }
        let ms = max(0, Int(((now - session.tapTime) * 1000.0).rounded()))
        switch stage {
        case .presentDone:
            if session.presentDone < 0 { session.presentDone = ms }
        case .mpvCreated:
            if session.mpvCreated < 0 { session.mpvCreated = ms }
        case .loadfileSent:
            if session.loadfileSent < 0 { session.loadfileSent = ms }
        case .firstByte:
            if session.firstByte < 0 { session.firstByte = ms }
        case .fileLoaded:
            if session.fileLoaded < 0 { session.fileLoaded = ms }
        case .firstFrame:
            if session.firstFrame < 0 { session.firstFrame = ms }
        case .backTap:
            if session.backTap < 0 { session.backTap = ms }
        case .quitSent:
            if session.quitSent < 0 { session.quitSent = ms }
        case .destroyed:
            if session.destroyed < 0 { session.destroyed = ms }
        case .dismissDone:
            if session.dismissDone < 0 { session.dismissDone = ms }
        }
        if !session.emitted && session.destroyed >= 0 && session.dismissDone >= 0 {
            session.emitted = true
            appendPlayerDiagLocked(session.formatLine())
        }
        stageSessions[seq] = session
        lock.unlock()
    }

    static func beginSeekTrace(itemId: String, cmd: String) {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if let old = activeSeekTrace, !old.emitted {
            appendPlayerDiagLocked(old.formatLine())
        }
        activeSeekTrace = SeekTraceSession(itemId: itemId, cmd: cmd, sentTime: now)
        lock.unlock()
    }

    static func markSeekEvent(hrSeek: String) {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if var s = activeSeekTrace, !s.emitted {
            if s.seekEvt < 0 {
                s.seekEvt = max(0, Int(((now - s.sentTime) * 1000.0).rounded()))
            }
            if !hrSeek.isEmpty { s.hrSeek = hrSeek }
            activeSeekTrace = s
        }
        lock.unlock()
    }

    static func markSeekRestart() {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if var s = activeSeekTrace, !s.emitted, s.restartEvt < 0 {
            s.restartEvt = max(0, Int(((now - s.sentTime) * 1000.0).rounded()))
            s.postRestartPos = nil
            activeSeekTrace = s
        }
        lock.unlock()
    }

    static func markSeekNetActivity(speedBytes: Int64?, cacheDur: Double?) {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if var s = activeSeekTrace, !s.emitted, s.seekEvt >= 0 {
            if let sb = speedBytes, sb > 0 {
                let kbs = sb / 1024
                if s.newReqMs < 0 {
                    s.newReqMs = max(0, Int(((now - s.sentTime) * 1000.0).rounded()))
                }
                s.speedKBs = kbs
            } else if let cd = cacheDur, cd > 0.05, s.newReqMs < 0 {
                s.newReqMs = max(0, Int(((now - s.sentTime) * 1000.0).rounded()))
            }
            activeSeekTrace = s
        }
        lock.unlock()
    }

    static func markSeekTimePos(_ pos: Double) {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if var s = activeSeekTrace, !s.emitted, s.restartEvt >= 0 {
            if s.firstAdvance < 0 {
                if let p0 = s.postRestartPos {
                    if pos > p0 + 0.05 {
                        s.firstAdvance = max(0, Int(((now - s.sentTime) * 1000.0).rounded()))
                        s.firstAdvancePos = pos
                        s.firstAdvanceTime = now
                        s.latestPostAdvancePos = pos
                        activeSeekTrace = s
                    }
                } else {
                    s.postRestartPos = pos
                    activeSeekTrace = s
                }
            } else if let advPos = s.firstAdvancePos, let advTime = s.firstAdvanceTime {
                s.latestPostAdvancePos = pos
                if now - advTime >= 5.0 {
                    s.advancedAfter = max(0.0, pos - advPos)
                    s.emitted = true
                    let line = s.formatLine()
                    activeSeekTrace = s
                    appendPlayerDiagLocked(line)
                    lock.unlock()
                    NSLog("%@", line)
                    return
                }
                activeSeekTrace = s
            }
        }
        lock.unlock()
    }

    static func flushSeekTraceIfNeeded() {
        guard isEnabled else { return }
        lock.lock()
        if var s = activeSeekTrace, !s.emitted {
            if s.advancedAfter < 0, let advPos = s.firstAdvancePos, let lastPos = s.latestPostAdvancePos {
                s.advancedAfter = max(0.0, lastPos - advPos)
            }
            s.emitted = true
            let line = s.formatLine()
            activeSeekTrace = s
            appendPlayerDiagLocked(line)
            lock.unlock()
            NSLog("%@", line)
            return
        }
        lock.unlock()
    }

    static func recordOpenTrace(seq: Int, prefix: String, text: String) {
        guard isEnabled, seq > 0 else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let lower = trimmed.lowercased()
        // 安全与噪音过滤：绝不记录含认证头/令牌/本机路径的行
        if lower.contains("http-header-fields")
            || lower.contains("authorization")
            || lower.contains("token")
            || lower.contains("api_key")
            || prefix == "bdmv/bluray"
            || prefix == "file"
            || trimmed.contains("/Users/")
            || trimmed.contains("/var/mobile/") {
            return
        }
        guard lower.contains("http")
            || lower.contains("range")
            || lower.contains("seek")
            || lower.contains("moov")
            || lower.contains("mdat")
            || lower.contains("opening")
            || lower.contains("stream ends") else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        guard var session = stageSessions[seq] else {
            lock.unlock()
            return
        }
        let ms = max(0, Int(((now - session.tapTime) * 1000.0).rounded()))
        guard ms <= 15_000, session.openTraceCount < 40 else {
            lock.unlock()
            return
        }
        session.openTraceCount += 1
        stageSessions[seq] = session

        var clean = trimmed
            .replacingOccurrences(of: #"\?[^\s'"\])]*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"https?://[^/\s'"]+(/Videos/[^/\s'"]+/)[^\s'"]*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"https?://[^\s'"]+"#, with: "<url>", options: .regularExpression)
            .replacingOccurrences(of: "\n", with: " ")
        if clean.count > 160 {
            clean = String(clean.prefix(160))
        }
        let line = "[E2E] OPENTRACE seq=\(seq) t=\(ms) msg=\(prefix): \(clean)"
        appendPlayerDiagLocked(line)
        lock.unlock()
        NSLog("%@", line)
    }

    static func recordPlayerDiag(_ line: String) {
        guard isEnabled else { return }
        NSLog("%@", line)
        lock.lock()
        appendPlayerDiagLocked(line)
        lock.unlock()
    }

    private static func appendPlayerDiagLocked(_ line: String) {
        playerDiagLines.append(line)
        if playerDiagLines.count > 400 {
            playerDiagLines.removeFirst(playerDiagLines.count - 400)
        }
    }

    static func dumpPlayerDiag() -> String {
        lock.lock()
        defer { lock.unlock() }
        var out = playerDiagLines
        let pending = stageSessions.values.filter { !$0.emitted }.sorted { $0.seq < $1.seq }
        for s in pending {
            out.append(s.formatLine())
        }
        return out.joined(separator: "\n")
    }

    static func record(_ event: String) {
        guard isEnabled else { return }
        let rel = ProcessInfo.processInfo.systemUptime - t0
        let line = String(format: "%.2fs:%@", rel, event)
        NSLog("[E2E] TRACE %@", line)
        lock.lock()
        entries.append(line)
        if entries.count > 60 {
            entries.removeFirst(entries.count - 60)
        }
        lock.unlock()
    }

    static func recordHitch(dtMs: Int) {
        guard isEnabled else { return }
        let rel = ProcessInfo.processInfo.systemUptime - t0
        lock.lock()
        let route = currentRouteLabel
        let line = String(format: "%dms@%@(%.1fs)", dtMs, route, rel)
        hitchEntries.append(line)
        if hitchEntries.count > 12 {
            hitchEntries.removeFirst(hitchEntries.count - 12)
        }
        lock.unlock()
    }

    static func dumpTraces() -> String {
        lock.lock()
        defer { lock.unlock() }
        return entries.joined(separator: " | ")
    }

    static func dumpHitches() -> String {
        lock.lock()
        defer { lock.unlock() }
        return hitchEntries.joined(separator: ",")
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
                    let ms = Int(dtMs.rounded())
                    E2ETraceBuffer.recordHitch(dtMs: ms)
                    NSLog("[E2E] HITCH dtMs=%d totalFrames=%d", ms, totalFrames)
                }
            }
        }
        lastTimestamp = now
    }

    deinit {
        displayLink?.invalidate()
    }
}

/// 仅在 -e2e-reset 下挂载的只读请求计数探针，供 E2ESmokeTests 在任意页面读取实时请求数、掉帧统计与轨迹日志。
private struct E2EDiagnosticsProbeView: View {
    @ObservedObject var env: AppEnvironment
    @StateObject private var hitchMonitor = E2EFrameHitchMonitor()
    @State private var probeValue: String = "total=0;max1m=0;latestDistinct=0;latestMaxPerParent=0;activeMpv=0;hitches=0;worstMs=0;frames=0;catCount=-1;catPath=none;path="
    @State private var traceValue: String = ""
    @State private var hitchValue: String = ""
    @State private var pdiagValue: String = ""

    private func currentRouteLabel() -> String {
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

    private func refreshProbe() {
        E2ETraceBuffer.setRoute(currentRouteLabel())
        let sid = env.apiClient.activeServerId()
        let total = env.requestCounter.totalApiCount(serverId: sid)
        let worst = env.requestCounter.maxRequestsInOneMinute(serverId: sid)
        let latest = env.requestCounter.latestParentIdStats(serverId: sid)
        let activeMpv = MpvLifecycleTracker.activeCount
        let frameStats = hitchMonitor.snapshot()
        let cat = E2ECategoryDiagTracker.snapshot()
        let navCount = env.navPath.count
        let memMB = LgMemoryMetrics.currentPhysFootprintMB()
        let memStr = String(format: "%.1f", memMB)
        probeValue = "total=\(total);max1m=\(worst.count);latestDistinct=\(latest.distinctCount);latestMaxPerParent=\(latest.maxPerParent);activeMpv=\(activeMpv);hitches=\(frameStats.hitches);worstMs=\(frameStats.worstMs);frames=\(frameStats.frames);catCount=\(cat.count);catPath=\(cat.path);navCount=\(navCount);memMB=\(memStr);path=\(worst.path)"
        traceValue = E2ETraceBuffer.dumpTraces()
        hitchValue = E2ETraceBuffer.dumpHitches()
        pdiagValue = E2ETraceBuffer.dumpPlayerDiag()
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: 0) {
                Text(probeValue)
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("lg_e2e_diag_probe")
                    .accessibilityValue(probeValue)
                Text("t")
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("lg_e2e_trace_probe")
                    .accessibilityValue(traceValue)
                Text("h")
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("lg_e2e_hitch_probe")
                    .accessibilityValue(hitchValue)
                Text("p")
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("lg_e2e_pdiag_probe")
                    .accessibilityValue(pdiagValue)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .allowsHitTesting(false)

            Button(action: {
                env.advanceE2EDetailQueue()
            }) {
                Color.white.opacity(0.01)
                    .frame(width: 44, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("lg_e2e_next_detail_button")
            .padding(.trailing, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
