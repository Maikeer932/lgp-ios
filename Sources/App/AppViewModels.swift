import Foundation
import SwiftUI
import UIKit

/// 全局应用环境（SessionStore + EmbyApiClient + HomeCacheStore + 全局 Banner + 导航状态）。
@MainActor
final class AppEnvironment: ObservableObject {
    let sessionStore: SessionStore
    let requestCounter: RequestCounter
    let certTrustStore: ServerCertTrustStore
    let apiClient: EmbyApiClient
    let homeCacheStore: HomeCacheStore
    let homeLoader: HomeLoader

    @Published var bannerState = LgBannerState()
    @Published var enteredMainShell: Bool
    @Published var selectedTab: LgBottomTab = .home
    @Published var navPath: [AppRoute] = [] {
        didSet {
            E2ETraceBuffer.record("nav(\(oldValue.count)->\(navPath.count))")
        }
    }
    @Published var presentedPlayback: PlaybackLaunchRequest? = nil
    @Published var recentlyDismissedPlayer: Bool = false
    private var dismissDeferTask: Task<Void, Never>? = nil
    @Published var showServerSwitchSheet: Bool = false
    @Published var scrollToTopToken: [LgBottomTab: Int] = [.home: 0, .rooms: 0, .settings: 0]
    @Published var activeServerVersion: Int = 0

    private var e2ePendingDetailQueue: [String] = []

    // 根 tab ViewModels（常驻保活）
    let homeViewModel: HomeViewModel
    let favoritesViewModel: FavoritesViewModel

    // 二级页 ViewModel 注册表（跟着导航栈存活，返回上一级 0 请求）
    private var categoryVMs: [String: CategoryViewModel] = [:]
    private var detailVMs: [String: DetailViewModel] = [:]
    private var seriesVMs: [String: SeriesViewModel] = [:]
    private var personVMs: [String: PersonDetailViewModel] = [:]
    private var searchVM: SearchViewModel?

    init(resetForE2E: Bool = false) {
        let store = SessionStore()
        if resetForE2E {
            store.clearAllForTesting()
            let args = CommandLine.arguments
            let rawTarget: String?
            if let idx = args.firstIndex(of: "-e2e-open-detail"), idx + 1 < args.count {
                rawTarget = args[idx + 1]
            } else {
                rawTarget = ProcessInfo.processInfo.environment["LG_E2E_OPEN_DETAIL"]
            }
            if let rawTarget {
                self.e2ePendingDetailQueue = rawTarget
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
        }
        let counter = RequestCounter()
        let certStore = ServerCertTrustStore()
        let client = EmbyApiClient(sessionStore: store, requestCounter: counter, certTrustStore: certStore)
        LgImageCache.shared.configure(session: client.urlSession)
        let cache = HomeCacheStore()
        let loader = HomeLoader(dataSource: client, serverIdProvider: { client.activeServerId() })

        self.sessionStore = store
        self.requestCounter = counter
        self.certTrustStore = certStore
        self.apiClient = client
        self.homeCacheStore = cache
        self.homeLoader = loader
        self.enteredMainShell = (store.activeServer?.hasValidSession == true)

        self.homeViewModel = HomeViewModel(apiClient: client, sessionStore: store, homeLoader: loader, cacheStore: cache)
        self.favoritesViewModel = FavoritesViewModel(apiClient: client, sessionStore: store)

        client.onLine2FallbackToMain = { [weak self] in
            Task { @MainActor in
                self?.bannerState.show("备用线路不可用，已自动切回主线路", tone: .info)
            }
        }
    }

    var activeServer: ServerProfile? {
        sessionStore.activeServer
    }

    func switchTab(_ tab: LgBottomTab) {
        if selectedTab == tab {
            scrollToTopToken[tab, default: 0] += 1
        } else {
            withAnimation(LgMotion.fadeFast) {
                selectedTab = tab
            }
        }
    }

    func enterMainAfterAuth() {
        clearSecondaryViewModels()
        homeViewModel.resetForServerSwitch()
        favoritesViewModel.reset()
        selectedTab = .home
        enteredMainShell = true
        activeServerVersion += 1

        if !e2ePendingDetailQueue.isEmpty {
            let targetItemId = e2ePendingDetailQueue.removeFirst()
            navPath = [.detail(itemId: targetItemId, preview: nil)]
            return
        }

        navPath = []
        Task {
            await homeViewModel.ensureLoaded()
        }
    }

    func switchServer(to serverId: String) {
        LgCrashAndSessionMonitor.recordBreadcrumb("switchServer:\(serverId)")
        guard sessionStore.activeServerId != serverId else {
            showServerSwitchSheet = false
            return
        }
        sessionStore.setActiveServer(id: serverId)
        if showServerSwitchSheet {
            showServerSwitchSheet = false
        }
        clearSecondaryViewModels()
        homeViewModel.resetForServerSwitch()
        favoritesViewModel.reset()
        if !navPath.isEmpty {
            navPath = []
        }
        if selectedTab != .home {
            selectedTab = .home
        }
        activeServerVersion += 1
        if let active = sessionStore.activeServer, active.hasValidSession {
            if !enteredMainShell {
                enteredMainShell = true
            }
        } else {
            enteredMainShell = false
        }
    }

    func logoutActiveServer() {
        if let active = sessionStore.activeServer {
            let baseUrl = active.activeUrl
            let token = active.accessToken
            if !baseUrl.isEmpty && !token.isEmpty {
                Task { [apiClient] in
                    await apiClient.logoutSession(baseUrl: baseUrl, token: token)
                }
            }
            sessionStore.clearSession(serverId: active.id)
        }
        clearSecondaryViewModels()
        homeViewModel.resetForServerSwitch()
        favoritesViewModel.reset()
        navPath = []
        enteredMainShell = false
        activeServerVersion += 1
    }

    private struct PendingDetailPushTiming {
        let itemId: String
        let heroReady: Bool
        let waitMs: Int
        let heroDecodeMs: Int
        let heroSrc: String
        let prewarmHeroKey: String
        let navHeroKey: String
        let card360Mem: Bool
        let card360Disk: Bool
        let tapUptime: TimeInterval
        let pushUptime: TimeInterval
    }

    private var pendingNavTask: Task<Void, Never>? = nil
    private var pendingNavItemId: String? = nil
    private var pendingDetailPushTiming: PendingDetailPushTiming? = nil
    private var prewarmedHeroKeyByItem: [String: String] = [:]
    private var heroWarmLanes = [Task<Void, Never>?](repeating: nil, count: 2)
    private var nextHeroWarmLane = 0
    private var queuedHeroURLs = Set<URL>()
    private var heroWarmStarts: [TimeInterval] = []

    /// R3/S2：详情页/剧集页 onAppear 后汇总并上报一次真机 DETAILPUSH 全链路耗时与 heroKey 对比（仅测试期开关开启时发送）。
    func completeDetailPushTimingReport(itemId: String, bodyBuildMs: Int, detailHeroKey: String = "none") {
        guard LgDiagnosticsSwitches.enableTestTimingReports && sessionStore.isDiagnosticsEnabled else { return }
        guard let pending = pendingDetailPushTiming, pending.itemId == itemId else { return }
        pendingDetailPushTiming = nil
        let now = ProcessInfo.processInfo.systemUptime
        let pushToAppearMs = max(0, Int(((now - pending.pushUptime) * 1000.0).rounded()))
        let tapToAppearMs = max(0, Int(((now - pending.tapUptime) * 1000.0).rounded()))
        let deviceStr = "\(SessionStore.resolveHardwareModelIdentifier()) (iOS \(UIDevice.current.systemVersion))"
        let msg = "item=\(itemId) heroReady=\(pending.heroReady ? 1 : 0) waitMs=\(pending.waitMs) heroDecodeMs=\(pending.heroDecodeMs) heroSrc=\(pending.heroSrc) bodyBuildMs=\(bodyBuildMs) pushToAppearMs=\(pushToAppearMs) tapToAppearMs=\(tapToAppearMs) prewarmKey=\(pending.prewarmHeroKey) detailKey=\(detailHeroKey)"
        let sameKey = (pending.prewarmHeroKey != "none" && pending.prewarmHeroKey == detailHeroKey) ? 1 : 0
        let stackLines = [
            "DETAILPUSH id=\(itemId) heroReady=\(pending.heroReady ? 1 : 0) waitMs=\(pending.waitMs) heroDecodeMs=\(pending.heroDecodeMs) heroSrc=\(pending.heroSrc)",
            "DETAILAPPEAR id=\(itemId) bodyBuildMs=\(bodyBuildMs) pushToAppearMs=\(pushToAppearMs) tapToAppearMs=\(tapToAppearMs)",
            "HEROKEY prewarm=\(pending.prewarmHeroKey) nav=\(pending.navHeroKey) detail=\(detailHeroKey) same=\(sameKey)",
            "URLCHECK detailHeroMaxW=1080 q=90 cardThumbMaxW=360 card360Mem=\(pending.card360Mem ? 1 : 0) card360Disk=\(pending.card360Disk ? 1 : 0)",
        ]
        PlaybackErrorReporter.shared.uploadTestTimingAsync(
            exceptionClass: "IOSDetailPushTiming",
            activity: "detail",
            appVersion: sessionStore.appVersion,
            versionCode: Int(sessionStore.appBuildCode) ?? 0,
            deviceModel: deviceStr,
            message: msg,
            stackLines: stackLines,
            galleryToken: sessionStore.getGallerySession()?.accessToken,
            appBuildCode: sessionStore.appBuildCode
        )
    }

    /// S2：详情页固定使用与轮播完全一致的 Primary 高清海报 URL（maxWidth=1080, quality=90），无 Primary tag 时回落。
    func detailHeroURL(for item: EmbyItem) -> URL? {
        if let hd = apiClient.primaryHdImageURL(for: item) {
            return hd
        }
        return apiClient.primaryImageURL(for: item, maxWidth: 720, preferThumb: false)
    }

    /// S2：详情页/剧集页 preview 阶段使用的同款 Primary 高清海报 URL（与 detailHeroURL(for: EmbyItem) 100% 同 key）。
    func detailHeroURL(for preview: EmbyItemPreview) -> URL? {
        if let hd = apiClient.primaryHdImageURL(itemId: preview.id, tag: preview.primaryImageTag) {
            return hd
        }
        return apiClient.imageURL(itemId: preview.id, maxWidth: 720, imageType: "Primary", tag: preview.primaryImageTag)
    }

    /// 记录轮播/预热已覆盖的 heroKey 前 8 位，供 S2 上报对比。
    func recordPrewarmedHeroKey(for item: EmbyItem) {
        guard let url = detailHeroURL(for: item) else { return }
        prewarmedHeroKeyByItem[item.id] = LgImageCache.shared.cacheKeyPrefix(for: url)
    }

    /// 手指按下卡片时立即预下载并解码详情页高清海报进内存（只下载按下的那一张）。
    func prewarmDetailHero(for item: EmbyItem) {
        guard let url = detailHeroURL(for: item) else { return }
        prewarmedHeroKeyByItem[item.id] = LgImageCache.shared.cacheKeyPrefix(for: url)
        if LgImageCache.shared.cachedImage(for: url) != nil { return }
        Task.detached(priority: .userInitiated) {
            _ = await LgImageCache.shared.loadImage(from: url)
        }
    }

    /// 可见卡片共用两条串行队列；离屏取消排队，不取消可能已被详情页复用的请求。
    func prewarmVisibleHero(id: String, url: URL?) async {
        guard !Task.isCancelled, let url, queuedHeroURLs.count < 8,
              LgImageCache.shared.cachedImage(for: url) == nil,
              queuedHeroURLs.insert(url).inserted else { return }
        defer { queuedHeroURLs.remove(url) }
        let lane = nextHeroWarmLane
        nextHeroWarmLane = (lane + 1) % heroWarmLanes.count
        let previous = heroWarmLanes[lane]
        let work = Task { @MainActor in
            await previous?.value
            guard !Task.isCancelled, LgImageCache.shared.cachedImage(for: url) == nil else { return }
            let now = ProcessInfo.processInfo.systemUptime
            heroWarmStarts.removeAll { now - $0 >= 10 }
            guard heroWarmStarts.count < 8 else { return }
            heroWarmStarts.append(now)
            prewarmedHeroKeyByItem[id] = LgImageCache.shared.cacheKeyPrefix(for: url)
            _ = await LgImageCache.shared.loadImage(from: url)
        }
        heroWarmLanes[lane] = work
        await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
    }

    /// 同步从内存中的卡片缩略图提取柔和深色主色（超时未拿到高清海报时的底色，绝不用纯黑）。
    func heroFallbackColor(itemId: String, thumbURL: URL?) -> Color {
        if let thumbURL, let img = LgImageCache.shared.cachedImage(for: thumbURL),
           let extracted = Self.extractCardDominantColor(from: img) {
            return extracted
        }
        return LgColors.placeholderTone(forKey: itemId)
    }

    private static func extractCardDominantColor(from image: UIImage) -> Color? {
        guard let cg = image.cgImage else { return nil }
        let width = 8
        let height = 8
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var rSum: Double = 0
        var gSum: Double = 0
        var bSum: Double = 0
        let count = Double(width * height)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            rSum += Double(pixels[i]) / 255.0
            gSum += Double(pixels[i + 1]) / 255.0
            bSum += Double(pixels[i + 2]) / 255.0
        }
        // 压暗但保留色相，确保不是纯黑且白字清晰可读
        let r = min(max((rSum / count) * 0.42, 0.08), 0.36)
        let g = min(max((gSum / count) * 0.42, 0.08), 0.36)
        let b = min(max((bSum / count) * 0.42, 0.10), 0.40)
        return Color(red: r, green: g, blue: b)
    }

    func navigateToItem(_ item: EmbyItem) {
        let preview = EmbyItemPreview(item: item)
        let route = ItemNavigator.route(item)
        let targetRoute: AppRoute
        switch route {
        case let .detail(itemId):
            targetRoute = .detail(itemId: itemId, preview: preview)
            // 0ms 抢跑预热：点击卡片瞬间立即启动 PlaybackInfo + 头尾预读，不等 push 动画和详情页接口
            PlaybackPrewarmer.shared.prewarmDetail(
                itemId: itemId,
                apiClient: apiClient,
                sessionStore: sessionStore,
                resumeTicks: item.userData?.playbackPositionTicks ?? 0,
                runTimeTicks: item.runTimeTicks ?? 0
            )
        case let .series(seriesId, _):
            targetRoute = .series(seriesId: seriesId, preview: preview)
        case let .listView(parentId, title, listMode):
            navPath.append(.category(viewId: parentId, title: title, listMode: listMode, initialLandscape: false))
            return
        }

        let tapUptime = ProcessInfo.processInfo.systemUptime
        let card360URL = apiClient.primaryImageURL(for: item, maxWidth: 360, preferThumb: false)
        let card360Mem = card360URL.map { LgImageCache.shared.cachedImage(for: $0) != nil } ?? false
        let card360Disk = card360URL.map { LgImageCache.shared.hasDiskCache(for: $0) } ?? false
        let prewarmKey = prewarmedHeroKeyByItem[item.id] ?? "none"

        guard let heroURL = detailHeroURL(for: item) else {
            let line = "[E2E] DETAILPUSH id=\(item.id) heroReady=0 waitMs=0 heroDecodeMs=0 heroSrc=net prewarmKey=\(prewarmKey) detailKey=none"
            E2ETraceBuffer.recordPlayerDiag(line)
            NSLog("%@", line)
            pendingDetailPushTiming = PendingDetailPushTiming(
                itemId: item.id, heroReady: false, waitMs: 0, heroDecodeMs: 0, heroSrc: "net",
                prewarmHeroKey: prewarmKey, navHeroKey: "none",
                card360Mem: card360Mem, card360Disk: card360Disk, tapUptime: tapUptime, pushUptime: tapUptime
            )
            navPath.append(targetRoute)
            return
        }

        let navHeroKey = LgImageCache.shared.cacheKeyPrefix(for: heroURL)

        // 海报已在内存：立刻 push（0ms 等待）
        if LgImageCache.shared.cachedImage(for: heroURL) != nil {
            let line = "[E2E] DETAILPUSH id=\(item.id) heroReady=1 waitMs=0 heroDecodeMs=0 heroSrc=mem prewarmKey=\(prewarmKey) detailKey=\(navHeroKey)"
            E2ETraceBuffer.recordPlayerDiag(line)
            NSLog("%@", line)
            pendingDetailPushTiming = PendingDetailPushTiming(
                itemId: item.id, heroReady: true, waitMs: 0, heroDecodeMs: 0, heroSrc: "mem",
                prewarmHeroKey: prewarmKey, navHeroKey: navHeroKey,
                card360Mem: card360Mem, card360Disk: card360Disk, tapUptime: tapUptime, pushUptime: tapUptime
            )
            navPath.append(targetRoute)
            return
        }

        // S2：不在内存也不在磁盘时，不再白等网络超时阻塞点击；立刻后台拉取并 0ms 推入详情页
        let hadDiskAtTap = LgImageCache.shared.hasDiskCache(for: heroURL)
        if !hadDiskAtTap {
            Task.detached(priority: .userInitiated) {
                _ = await LgImageCache.shared.loadImage(from: heroURL)
            }
            let line = "[E2E] DETAILPUSH id=\(item.id) heroReady=0 waitMs=0 heroDecodeMs=-1 heroSrc=net prewarmKey=\(prewarmKey) detailKey=\(navHeroKey)"
            E2ETraceBuffer.recordPlayerDiag(line)
            NSLog("%@", line)
            pendingDetailPushTiming = PendingDetailPushTiming(
                itemId: item.id, heroReady: false, waitMs: 0, heroDecodeMs: -1, heroSrc: "net",
                prewarmHeroKey: prewarmKey, navHeroKey: navHeroKey,
                card360Mem: card360Mem, card360Disk: card360Disk, tapUptime: tapUptime, pushUptime: tapUptime
            )
            navPath.append(targetRoute)
            return
        }

        // Q2/R3/S2：命中磁盘缓存时在后台并发解码，最多等 120ms，解码完成或超时均立即 push
        if pendingNavItemId == item.id { return }
        pendingNavTask?.cancel()
        pendingNavItemId = item.id
        let startUptime = tapUptime
        let itemId = item.id
        pendingNavTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let decodeStart = ProcessInfo.processInfo.systemUptime
            let raceResult: (ready: Bool, src: LgImageSource) = await withTaskGroup(of: (Bool, LgImageSource).self) { group in
                group.addTask {
                    let res = await LgImageCache.shared.loadImageWithSource(from: heroURL)
                    return (res.image != nil, res.source)
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    return (false, .disk)
                }
                let first = await group.next() ?? (false, .disk)
                group.cancelAll()
                if first.0 {
                    return first
                }
                if LgImageCache.shared.cachedImage(for: heroURL) != nil {
                    return (true, .disk)
                }
                return first
            }
            guard !Task.isCancelled else { return }
            let nowUptime = ProcessInfo.processInfo.systemUptime
            let waitMs = max(0, Int(((nowUptime - startUptime) * 1000.0).rounded()))
            let ready = raceResult.ready
            let heroDecodeMs = ready ? max(0, Int(((nowUptime - decodeStart) * 1000.0).rounded())) : -1
            let srcLabel = (raceResult.src == .none ? "disk" : raceResult.src.rawValue)
            let line = "[E2E] DETAILPUSH id=\(itemId) heroReady=\(ready ? 1 : 0) waitMs=\(waitMs) heroDecodeMs=\(heroDecodeMs) heroSrc=\(srcLabel) prewarmKey=\(prewarmKey) detailKey=\(navHeroKey)"
            E2ETraceBuffer.recordPlayerDiag(line)
            NSLog("%@", line)
            self.pendingDetailPushTiming = PendingDetailPushTiming(
                itemId: itemId, heroReady: ready, waitMs: waitMs, heroDecodeMs: heroDecodeMs, heroSrc: srcLabel,
                prewarmHeroKey: prewarmKey, navHeroKey: navHeroKey,
                card360Mem: card360Mem, card360Disk: card360Disk, tapUptime: startUptime, pushUptime: nowUptime
            )
            self.pendingNavItemId = nil
            self.pendingNavTask = nil
            self.navPath.append(targetRoute)
        }
    }

    func navigateToSearchHint(_ hint: SearchHint) {
        switch ItemNavigator.route(hint) {
        case let .detail(itemId):
            navPath.append(.detail(itemId: itemId, preview: nil))
        case let .series(seriesId, _):
            navPath.append(.series(seriesId: seriesId, preview: nil))
        case let .listView(parentId, title, listMode):
            navPath.append(.category(viewId: parentId, title: title, listMode: listMode, initialLandscape: false))
        }
    }

    func openPlayer(
        itemId: String,
        title: String,
        resumeTicks: Int64 = 0,
        seriesId: String? = nil,
        createWatchRoom: Bool = false,
        joinWatchRoomCode: String? = nil,
        initialPaused: Bool = false,
        initialSpeed: Double = 1.0
    ) {
        let playSeq = E2ETraceBuffer.beginPlayerSession(itemId: itemId)
        let effectiveResumeTicks: Int64 = (E2ETraceBuffer.isEnabled && itemId == "91616") ? 0 : resumeTicks
        E2ETraceBuffer.record("openPlayer(\(itemId),seq=\(playSeq))")
        presentedPlayback = PlaybackLaunchRequest(
            itemId: itemId,
            title: title,
            resumeTicks: effectiveResumeTicks,
            seriesId: seriesId,
            e2ePlaySeq: playSeq,
            createWatchRoom: createWatchRoom,
            joinWatchRoomCode: joinWatchRoomCode,
            initialPaused: initialPaused,
            initialSpeed: initialSpeed
        )
    }

    func dismissPlayer(itemId: String? = nil, lastPositionSeconds: Double? = nil) {
        if let seq = presentedPlayback?.e2ePlaySeq, seq > 0 {
            E2ETraceBuffer.markPlayerStage(seq: seq, stage: .backTap)
        }
        E2ETraceBuffer.record("dismissPlayer(\(itemId ?? "nil"))")
        if let itemId, let secs = lastPositionSeconds, secs > 0 {
            let key = "\(apiClient.activeServerId())::\(itemId)"
            detailVMs[key]?.updateLocalPlaybackPosition(seconds: secs)
        }
        presentedPlayback = nil
        // P6：播放器关闭后 1 秒内保持底部边缘手势延迟，防止快速返回误触回桌面
        recentlyDismissedPlayer = true
        dismissDeferTask?.cancel()
        dismissDeferTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.recentlyDismissedPlayer = false
        }
    }

    /// 仅在 -e2e-reset 下供连播 3 部用例在同一会话内切到下一部详情页。
    func advanceE2EDetailQueue() {
        guard !e2ePendingDetailQueue.isEmpty else {
            E2ETraceBuffer.record("advanceQueue(empty)")
            return
        }
        let nextId = e2ePendingDetailQueue.removeFirst()
        E2ETraceBuffer.record("advanceQueue(\(nextId))")
        let key = "\(apiClient.activeServerId())::\(nextId)"
        detailVMs.removeValue(forKey: key)
        navPath = []
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self else { return }
            self.navPath.append(.detail(itemId: nextId, preview: nil))
            E2ETraceBuffer.record("advanceQueue.pushed(\(nextId))")
        }
    }

    func pop() {
        if !navPath.isEmpty {
            navPath.removeLast()
        }
    }

    // --- 按路由键保活 ViewModel（从详情返回分类/人物/搜索 0 请求） ---

    func categoryViewModel(viewId: String, listMode: String) -> CategoryViewModel {
        let key = "\(apiClient.activeServerId())::\(viewId)::\(listMode)"
        if let existing = categoryVMs[key] { return existing }
        let vm = CategoryViewModel(apiClient: apiClient, sessionStore: sessionStore, viewId: viewId, listMode: listMode)
        categoryVMs[key] = vm
        return vm
    }

    func detailViewModel(itemId: String, preview: EmbyItemPreview?) -> DetailViewModel {
        let key = "\(apiClient.activeServerId())::\(itemId)"
        if let existing = detailVMs[key] { return existing }
        let vm = DetailViewModel(apiClient: apiClient, sessionStore: sessionStore, itemId: itemId, preview: preview)
        detailVMs[key] = vm
        return vm
    }

    func seriesViewModel(seriesId: String, preview: EmbyItemPreview?) -> SeriesViewModel {
        let key = "\(apiClient.activeServerId())::\(seriesId)"
        if let existing = seriesVMs[key] { return existing }
        let vm = SeriesViewModel(apiClient: apiClient, sessionStore: sessionStore, seriesId: seriesId, preview: preview)
        seriesVMs[key] = vm
        return vm
    }

    func personViewModel(personId: String, name: String) -> PersonDetailViewModel {
        let key = "\(apiClient.activeServerId())::\(personId)"
        if let existing = personVMs[key] { return existing }
        let vm = PersonDetailViewModel(apiClient: apiClient, sessionStore: sessionStore, personId: personId, personName: name)
        personVMs[key] = vm
        return vm
    }

    func searchViewModel() -> SearchViewModel {
        if let existing = searchVM { return existing }
        let vm = SearchViewModel(apiClient: apiClient)
        searchVM = vm
        return vm
    }

    func clearSecondaryViewModels() {
        categoryVMs.removeAll()
        detailVMs.removeAll()
        seriesVMs.removeAll()
        personVMs.removeAll()
        searchVM = nil
    }
}

// MARK: - M2-B 首页轮播选片规则（1:1 照搬安卓 HomeScreen.kt 546-640 & pickShowcaseTargetViews 1008）

enum HomeShowcasePolicy {
    /// 选库规则：画廊服只取名字含「剧情」或「LTX」且不以「115」开头的库；第三方服按 movies/tvshows/mixed/homevideos 顺序最多 4 个。
    static func pickShowcaseTargetViews(views: [EmbyItem], isGallery: Bool) -> [EmbyItem] {
        if isGallery {
            return views.filter { v in
                let name = v.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = name.lowercased()
                if lower.hasPrefix("115") { return false }
                return name.contains("剧情") || lower.contains("ltx")
            }
        }
        let priority = ["movies", "tvshows", "mixed", "homevideos"]
        var picked: [EmbyItem] = []
        var seen: Set<String> = []
        for col in priority {
            for v in views where (v.collectionType?.lowercased() ?? "") == col {
                if seen.insert(v.id).inserted {
                    picked.append(v)
                    if picked.count >= 4 { return picked }
                }
            }
        }
        return picked
    }

    /// 只要竖版高清封面：必须有 Primary 图且 PrimaryImageAspectRatio 在 0.45...0.88 之间。
    static func isPortraitHdCover(_ item: EmbyItem) -> Bool {
        guard let tag = item.imageTags["Primary"], !tag.isEmpty else { return false }
        guard let ar = item.primaryImageAspectRatio else { return false }
        return ar >= 0.45 && ar <= 0.88
    }
}

// MARK: - 首页 ViewModel（严格遵循 §5.3：冷启动前 2 行、滚到可见懒加载、30min 缓存、返回 0 请求、刷新不清空旧卡）

@MainActor
final class HomeViewModel: ObservableObject {
    let apiClient: EmbyApiClient
    let sessionStore: SessionStore
    let homeLoader: HomeLoader
    let cacheStore: HomeCacheStore

    @Published var views: [EmbyItem] = []
    @Published var resumeItems: [EmbyItem] = []
    @Published var rowsByViewId: [String: [EmbyItem]] = [:]
    @Published var showcaseItems: [EmbyItem] = []
    @Published var showcaseBadges: [String: String] = [:]
    @Published var loadingRowIds: Set<String> = []
    @Published var movieCount: Int = 0
    @Published var seriesCount: Int = 0
    @Published var totalLibraryCount: Int = 0
    @Published var isInitialLoading: Bool = false
    @Published var isRefreshing: Bool = false
    @Published var errorMessage: String? = nil
    @Published var hasLoadedOnce: Bool = false

    private var loadedServerId: String = ""
    private var inFlightEnsure: Bool = false
    private var inFlightProbe: Bool = false
    private var switchGeneration: Int = 0
    private var activeRowTasks: [String: Task<Void, Never>] = [:]
    private var lastLibraryFingerprint: String = ""
    private var showcaseReserveItems: [EmbyItem] = []
    private var showcaseReserveBadges: [String: String] = [:]
    private var rejectedShowcaseIds: Set<String> = []
    private var loggedShowcaseIds: Set<String> = []
    static let showcaseMinPixelWidth = 900

    init(apiClient: EmbyApiClient, sessionStore: SessionStore, homeLoader: HomeLoader, cacheStore: HomeCacheStore) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
        self.homeLoader = homeLoader
        self.cacheStore = cacheStore
    }

    private func isCurrentGeneration(_ gen: Int, serverId: String) -> Bool {
        gen == switchGeneration && sessionStore.activeServerId == serverId && !Task.isCancelled
    }

    func resetForServerSwitch() {
        switchGeneration += 1
        for task in activeRowTasks.values {
            task.cancel()
        }
        activeRowTasks.removeAll()
        inFlightEnsure = false
        inFlightProbe = false
        views = []
        resumeItems = []
        rowsByViewId = [:]
        showcaseItems = []
        showcaseBadges = [:]
        showcaseReserveItems = []
        showcaseReserveBadges = [:]
        rejectedShowcaseIds = []
        loadingRowIds = []
        movieCount = 0
        seriesCount = 0
        totalLibraryCount = 0
        isInitialLoading = false
        isRefreshing = false
        errorMessage = nil
        hasLoadedOnce = false
        loadedServerId = ""
        lastLibraryFingerprint = ""
    }

    func ensureLoaded() async {
        guard let active = sessionStore.activeServer, active.hasValidSession else {
            return
        }
        if hasLoadedOnce && loadedServerId == active.id {
            return // 从详情/二级页返回：0 请求
        }
        guard !inFlightEnsure else { return }
        let gen = switchGeneration
        let serverId = active.id
        let userId = active.userId
        inFlightEnsure = true
        defer {
            if gen == switchGeneration {
                inFlightEnsure = false
            }
        }

        loadedServerId = serverId
        errorMessage = nil

        // 1. 优先命中 30 分钟本地缓存（有旧数据先直接上屏）
        if let cached = cacheStore.loadSync(userId: userId, serverId: serverId) {
            guard isCurrentGeneration(gen, serverId: serverId) else { return }
            self.views = cached.views
            self.resumeItems = cached.resumeItems
            for (k, v) in cached.latestByViewId {
                self.rowsByViewId[k] = v
            }
            self.showcaseItems = cached.showcaseItems
            self.showcaseBadges = cached.showcaseBadges
            self.movieCount = cached.movieCount
            self.seriesCount = cached.seriesCount
            self.totalLibraryCount = cached.movieCount + cached.seriesCount
            self.lastLibraryFingerprint = cached.libraryFingerprint
            let lastSuccess = cacheStore.lastRefreshSuccessMs(userId: userId, serverId: serverId)
            if !HomeRefreshPolicy.shouldAutoRefresh(hasInMemoryData: !cached.views.isEmpty, lastRefreshSuccessMs: lastSuccess) {
                hasLoadedOnce = true
                isInitialLoading = false
                // 命中 30 分钟本地缓存时，后台按 5 分钟节流轻量探测是否有新影片入库，有变化自动静默刷新
                Task { [weak self] in
                    await self?.probeForLibraryChangesIfNeeded()
                }
                return
            }
        }

        if views.isEmpty && resumeItems.isEmpty {
            isInitialLoading = true
        }

        do {
            async let countsTask = try? apiClient.getLibraryItemCounts(userId: userId)
            let visible = try await homeLoader.loadInitialVisible(
                userId: userId,
                initialVisibleCategoryCount: 2
            )
            let fetchedCounts = await countsTask
            guard isCurrentGeneration(gen, serverId: serverId) else { return }
            if let fetchedCounts { ServerActivityStore.shared.record(fetchedCounts, for: active) }
            let counts = fetchedCounts ?? LibraryItemCounts()
            let showcase = await loadShowcase(userId: userId, views: visible.views, isGallery: active.isGallery, generation: gen, serverId: serverId)
            guard isCurrentGeneration(gen, serverId: serverId) else { return }

            // 将展台与分类行一次性发布，避免 showcaseItems 为空时 LazyVStack 把屏外分类行提前压进首屏触发多余 Latest 请求
            self.showcaseItems = showcase.items
            self.showcaseBadges = showcase.badges
            self.showcaseReserveItems = showcase.reserveItems
            self.showcaseReserveBadges = showcase.reserveBadges
            self.rejectedShowcaseIds = []
            self.views = visible.views
            self.resumeItems = visible.resume
            for (k, v) in visible.rows {
                self.rowsByViewId[k] = v
            }
            await applyCustomSortPreferencesForLoadedRows(userId: userId, generation: gen, serverId: serverId)
            guard isCurrentGeneration(gen, serverId: serverId) else { return }
            self.movieCount = counts.movieCount
            self.seriesCount = counts.seriesCount
            self.totalLibraryCount = counts.movieCount + counts.seriesCount
            hasLoadedOnce = true
            isInitialLoading = false

            let snap = await apiClient.probeLibrarySnapshot(userId: userId)
            guard isCurrentGeneration(gen, serverId: serverId) else { return }
            let fp = Self.makeFingerprint(snap)
            self.lastLibraryFingerprint = fp
            cacheStore.markProbeNow(serverId: serverId)

            let cacheData = HomeCacheData(
                userId: userId,
                serverId: serverId,
                resumeItems: self.resumeItems,
                views: self.views,
                latestByViewId: self.rowsByViewId,
                showcaseItems: self.showcaseItems,
                showcaseBadges: self.showcaseBadges,
                movieCount: counts.movieCount,
                seriesCount: counts.seriesCount,
                libraryFingerprint: fp
            )
            cacheStore.save(cacheData, markRefreshSuccess: true)
        } catch {
            guard isCurrentGeneration(gen, serverId: serverId) else { return }
            isInitialLoading = false
            if views.isEmpty && resumeItems.isEmpty {
                errorMessage = "加载失败，请下拉刷新或重试"
            }
        }
    }

    func refresh() async {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        guard !isRefreshing else { return }
        let gen = switchGeneration
        let serverId = active.id
        let userId = active.userId
        isRefreshing = true
        errorMessage = nil
        defer {
            if gen == switchGeneration {
                isRefreshing = false
            }
        }

        do {
            // 刷新时不清空旧卡片
            async let countsTask = try? apiClient.getLibraryItemCounts(userId: userId)
            let visible = try await homeLoader.loadInitialVisible(
                userId: userId,
                initialVisibleCategoryCount: 2
            )
            let fetchedCounts = await countsTask
            guard isCurrentGeneration(gen, serverId: serverId) else { return }
            if let fetchedCounts { ServerActivityStore.shared.record(fetchedCounts, for: active) }
            let counts = fetchedCounts ?? LibraryItemCounts()
            let showcase = await loadShowcase(userId: userId, views: visible.views, isGallery: active.isGallery, generation: gen, serverId: serverId)
            guard isCurrentGeneration(gen, serverId: serverId) else { return }

            self.showcaseItems = showcase.items
            self.showcaseBadges = showcase.badges
            self.showcaseReserveItems = showcase.reserveItems
            self.showcaseReserveBadges = showcase.reserveBadges
            self.rejectedShowcaseIds = []
            self.views = visible.views
            self.resumeItems = visible.resume
            for (k, v) in visible.rows {
                self.rowsByViewId[k] = v
            }
            // 同步刷新其余已展开的栏目行（避免新入库或排序变动后下方已展开行仍是旧数据）
            let initialIds = Set(visible.rows.keys)
            for view in visible.views where !initialIds.contains(view.id) && self.rowsByViewId[view.id] != nil {
                guard isCurrentGeneration(gen, serverId: serverId) else { return }
                if let fresh = try? await fetchHomeRowRespectingSort(userId: userId, view: view) {
                    guard isCurrentGeneration(gen, serverId: serverId) else { return }
                    self.rowsByViewId[view.id] = fresh
                }
            }
            await applyCustomSortPreferencesForLoadedRows(userId: userId, generation: gen, serverId: serverId)
            guard isCurrentGeneration(gen, serverId: serverId) else { return }
            self.movieCount = counts.movieCount
            self.seriesCount = counts.seriesCount
            self.totalLibraryCount = counts.movieCount + counts.seriesCount
            hasLoadedOnce = true

            let snap = await apiClient.probeLibrarySnapshot(userId: userId)
            guard isCurrentGeneration(gen, serverId: serverId) else { return }
            let fp = Self.makeFingerprint(snap)
            self.lastLibraryFingerprint = fp
            cacheStore.markProbeNow(serverId: serverId)

            let cacheData = HomeCacheData(
                userId: userId,
                serverId: serverId,
                resumeItems: self.resumeItems,
                views: self.views,
                latestByViewId: self.rowsByViewId,
                showcaseItems: self.showcaseItems,
                showcaseBadges: self.showcaseBadges,
                movieCount: counts.movieCount,
                seriesCount: counts.seriesCount,
                libraryFingerprint: fp
            )
            cacheStore.save(cacheData, markRefreshSuccess: true)
        } catch {
            guard isCurrentGeneration(gen, serverId: serverId) else { return }
            if views.isEmpty && resumeItems.isEmpty {
                errorMessage = "刷新失败，请稍后再试"
            }
        }
    }

    private func loadShowcase(userId: String, views: [EmbyItem], isGallery: Bool, generation: Int, serverId: String) async -> (items: [EmbyItem], badges: [String: String], reserveItems: [EmbyItem], reserveBadges: [String: String]) {
        guard isCurrentGeneration(generation, serverId: serverId) else { return ([], [:], [], [:]) }
        let targetViews = HomeShowcasePolicy.pickShowcaseTargetViews(views: views, isGallery: isGallery)
        guard !targetViews.isEmpty else { return ([], [:], [], [:]) }

        var candidateItems: [EmbyItem] = []
        var badgeById: [String: String] = [:]
        var seenIds: Set<String> = []

        if isGallery {
            let wives = Array((await apiClient.getGalleryWives()).prefix(3))
            guard isCurrentGeneration(generation, serverId: serverId) else { return ([], [:], [], [:]) }
            if !wives.isEmpty {
                outerWives: for wife in wives {
                    for view in targetViews {
                        guard isCurrentGeneration(generation, serverId: serverId) else { return ([], [:], [], [:]) }
                        if let fetched = try? await apiClient.getShowcaseItems(userId: userId, parentId: view.id, personName: wife, limit: 12) {
                            guard isCurrentGeneration(generation, serverId: serverId) else { return ([], [:], [], [:]) }
                            for item in fetched where HomeShowcasePolicy.isPortraitHdCover(item) {
                                if seenIds.insert(item.id).inserted {
                                    candidateItems.append(item)
                                    badgeById[item.id] = "♥ \(wife)"
                                }
                            }
                        }
                        if candidateItems.count >= 18 { break outerWives }
                    }
                }
            }
        }

        // 若没有老婆作品，回退到每个目标库 Random limit=14 的通用结果（同样严格过滤竖版高清封面）
        if candidateItems.isEmpty {
            let fallbackBadge = isGallery ? "女优精选" : "精选推荐"
            for view in targetViews {
                guard isCurrentGeneration(generation, serverId: serverId) else { return ([], [:], [], [:]) }
                if let fetched = try? await apiClient.getShowcaseItems(userId: userId, parentId: view.id, personName: nil, limit: 14) {
                    guard isCurrentGeneration(generation, serverId: serverId) else { return ([], [:], [], [:]) }
                    for item in fetched where HomeShowcasePolicy.isPortraitHdCover(item) {
                        if seenIds.insert(item.id).inserted {
                            candidateItems.append(item)
                            badgeById[item.id] = fallbackBadge
                        }
                    }
                }
                if candidateItems.count >= 18 { break }
            }
        }

        guard isCurrentGeneration(generation, serverId: serverId) else { return ([], [:], [], [:]) }

        let shuffled = candidateItems.shuffled()
        let picked = Array(shuffled.prefix(12))
        let reserve = Array(shuffled.dropFirst(12))
        var finalBadges: [String: String] = [:]
        for item in picked {
            if let b = badgeById[item.id] {
                finalBadges[item.id] = b
            }
        }
        var reserveBadges: [String: String] = [:]
        for item in reserve {
            if let b = badgeById[item.id] {
                reserveBadges[item.id] = b
            }
        }

        // 提前预加载前 2 张高清轮播封面，解码后像素宽 < 900 则剔除并用候选补位（不新增请求）
        for item in picked.prefix(2) {
            if let url = apiClient.primaryHdImageURL(for: item) {
                let itemId = item.id
                Task.detached(priority: .utility) { [weak self] in
                    if let img = await LgImageCache.shared.loadImage(from: url) {
                        let pxW = img.cgImage?.width ?? Int(img.size.width * img.scale)
                        let pxH = img.cgImage?.height ?? Int(img.size.height * img.scale)
                        await self?.evaluateShowcaseImage(id: itemId, width: pxW, height: pxH, generation: generation)
                    }
                }
            }
        }

        return (picked, finalBadges, reserve, reserveBadges)
    }

    /// P3：记录每张轮播候选图的实际像素尺寸 [E2E] SHOWCASE id= w= h= kept=<0/1>，宽 < 900 剔除并由候选池补位。
    func evaluateShowcaseImage(id: String, width: Int, height: Int, generation: Int? = nil) {
        if let generation, generation != switchGeneration { return }
        let kept = (width >= Self.showcaseMinPixelWidth)
        if loggedShowcaseIds.insert(id).inserted {
            let line = "[E2E] SHOWCASE id=\(id) w=\(width) h=\(height) kept=\(kept ? 1 : 0)"
            E2ETraceBuffer.recordPlayerDiag(line)
            NSLog("%@", line)
        }
        if !kept && width > 0 {
            rejectLowResShowcaseItem(id: id)
        }
    }

    /// 问题 D/P3：轮播图解码后像素宽 < 900 时从轮播剔除，并用本地候选池下一条补上（零新增网络请求）。
    func rejectLowResShowcaseItem(id: String) {
        guard !rejectedShowcaseIds.contains(id) else { return }
        rejectedShowcaseIds.insert(id)
        guard let idx = showcaseItems.firstIndex(where: { $0.id == id }) else { return }
        showcaseItems.remove(at: idx)
        showcaseBadges.removeValue(forKey: id)

        let existingIds = Set(showcaseItems.map(\.id))
        let gen = switchGeneration
        while !showcaseReserveItems.isEmpty {
            let next = showcaseReserveItems.removeFirst()
            if rejectedShowcaseIds.contains(next.id) || existingIds.contains(next.id) {
                continue
            }
            showcaseItems.append(next)
            if let b = showcaseReserveBadges[next.id] {
                showcaseBadges[next.id] = b
            }
            if let url = apiClient.primaryHdImageURL(for: next) {
                let nextId = next.id
                Task.detached(priority: .utility) { [weak self] in
                    if let img = await LgImageCache.shared.loadImage(from: url) {
                        let pxW = img.cgImage?.width ?? Int(img.size.width * img.scale)
                        let pxH = img.cgImage?.height ?? Int(img.size.height * img.scale)
                        await self?.evaluateShowcaseImage(id: nextId, width: pxW, height: pxH, generation: gen)
                    }
                }
            }
            break
        }
    }

    private static func makeFingerprint(_ snap: LibraryProbeSnapshot) -> String {
        "\(snap.movieCount)|\(snap.seriesCount)|\(snap.episodeCount)|\(snap.latestItemId)"
    }

    private func fetchHomeRowRespectingSort(userId: String, view: EmbyItem) async throws -> [EmbyItem] {
        if let pref = sessionStore.categorySortPreference(for: view.id),
           !(pref.option == .dateCreated && pref.descending) {
            let mode = CategoryListMode.fromCollectionType(view.collectionType)
            let resp = try await apiClient.getCategoryItems(
                userId: userId,
                parentId: view.id,
                startIndex: 0,
                limit: 16,
                listMode: mode,
                sortBy: pref.option.sortBy,
                sortOrder: pref.descending ? "Descending" : "Ascending"
            )
            return resp.items
        }
        return try await homeLoader.loadCategoryRow(userId: userId, view: view, limit: 16)
    }

    private func applyCustomSortPreferencesForLoadedRows(userId: String, generation: Int, serverId: String) async {
        for view in views where rowsByViewId[view.id] != nil {
            guard isCurrentGeneration(generation, serverId: serverId) else { return }
            if let pref = sessionStore.categorySortPreference(for: view.id),
               !(pref.option == .dateCreated && pref.descending) {
                if let sorted = try? await fetchHomeRowRespectingSort(userId: userId, view: view) {
                    guard isCurrentGeneration(generation, serverId: serverId) else { return }
                    rowsByViewId[view.id] = sorted
                }
            }
        }
    }

    /// 列表页切换排序方式后，立即把新排序的前 16 项同步回首页对应栏目并写入缓存。
    func syncCategoryRowItems(viewId: String, items: [EmbyItem]) {
        guard !viewId.isEmpty else { return }
        rowsByViewId[viewId] = items
        if let active = sessionStore.activeServer,
           var cached = cacheStore.getMemoryCache(userId: active.userId, serverId: active.id) {
            cached.latestByViewId[viewId] = items
            cacheStore.save(cached, markRefreshSuccess: false)
        }
    }

    /// 轻量探测片库是否有新影片入库（按 5 分钟节流），有变化时自动静默刷新首页。
    func probeForLibraryChangesIfNeeded() async {
        guard hasLoadedOnce, !isRefreshing, !inFlightEnsure, !inFlightProbe else { return }
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        let lastProbe = cacheStore.lastProbeMs(serverId: active.id)
        guard HomeRefreshPolicy.shouldProbeForChanges(lastProbeMs: lastProbe) else { return }

        let gen = switchGeneration
        let serverId = active.id
        let userId = active.userId
        inFlightProbe = true
        defer {
            if gen == switchGeneration {
                inFlightProbe = false
            }
        }

        cacheStore.markProbeNow(serverId: serverId)
        let snap = await apiClient.probeLibrarySnapshot(userId: userId)
        guard isCurrentGeneration(gen, serverId: serverId) else { return }
        guard snap.movieCount > 0 || snap.seriesCount > 0 || !snap.latestItemId.isEmpty else { return }
        let nextFp = Self.makeFingerprint(snap)
        if !lastLibraryFingerprint.isEmpty && nextFp != lastLibraryFingerprint {
            await refresh()
        } else if lastLibraryFingerprint.isEmpty {
            lastLibraryFingerprint = nextFp
        }
    }

    func loadCategoryRowIfNeeded(view: EmbyItem) async {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        if rowsByViewId[view.id] != nil || loadingRowIds.contains(view.id) { return }
        let gen = switchGeneration
        let serverId = active.id
        let userId = active.userId
        loadingRowIds.insert(view.id)
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if gen == self.switchGeneration {
                    self.loadingRowIds.remove(view.id)
                    self.activeRowTasks.removeValue(forKey: view.id)
                }
            }
            do {
                let items = try await self.fetchHomeRowRespectingSort(userId: userId, view: view)
                guard self.isCurrentGeneration(gen, serverId: serverId) else { return }
                self.rowsByViewId[view.id] = items
                if var cached = self.cacheStore.getMemoryCache(userId: userId, serverId: serverId) {
                    cached.latestByViewId[view.id] = items
                    self.cacheStore.save(cached, markRefreshSuccess: false)
                }
            } catch {
                // 单行失败不影响其他行
            }
        }
        activeRowTasks[view.id] = task
        await task.value
    }

    func removeFromResume(itemId: String) async -> Bool {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return false }
        let gen = switchGeneration
        let serverId = active.id
        let backup = resumeItems
        resumeItems.removeAll { $0.id == itemId }
        do {
            try await apiClient.removeFromResume(userId: active.userId, itemId: itemId)
            return true
        } catch {
            if isCurrentGeneration(gen, serverId: serverId) {
                resumeItems = backup
            }
            return false
        }
    }
}

// MARK: - 分类列表 ViewModel（分页 + 排序 + 返回 0 请求）

@MainActor
final class CategoryViewModel: ObservableObject {
    let apiClient: EmbyApiClient
    let sessionStore: SessionStore
    let viewId: String
    let listMode: String

    @Published var items: [EmbyItem] = []
    @Published var totalCount: Int = 0
    @Published var sortOption: CategorySortOption = .dateCreated
    @Published var sortDescending: Bool = true
    @Published var isInitialLoading: Bool = false
    @Published var isLoadingMore: Bool = false
    @Published var reachedEnd: Bool = false
    @Published var errorMessage: String? = nil
    @Published var hasLoadedOnce: Bool = false

    private let pageSize = 30

    init(apiClient: EmbyApiClient, sessionStore: SessionStore, viewId: String, listMode: String) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
        self.viewId = viewId
        self.listMode = listMode
        if let saved = sessionStore.categorySortPreference(for: viewId) {
            self.sortOption = saved.option
            self.sortDescending = saved.descending
        }
    }

    func ensureLoaded() async {
        if hasLoadedOnce { return }
        await loadPageZero(clearExisting: false)
    }

    func applySort(option: CategorySortOption, descending: Bool) async {
        sortOption = option
        sortDescending = descending
        await loadPageZero(clearExisting: true)
    }

    func refresh() async {
        await loadPageZero(clearExisting: false)
    }

    func loadMoreIfNeeded(currentItemId: String) async {
        guard !isLoadingMore && !isInitialLoading && !reachedEnd else { return }
        guard let idx = items.firstIndex(where: { $0.id == currentItemId }), idx >= items.count - 8 else { return }
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }

        isLoadingMore = true
        defer { isLoadingMore = false }

        do {
            let resp = try await apiClient.getCategoryItems(
                userId: active.userId,
                parentId: viewId,
                startIndex: items.count,
                limit: pageSize,
                listMode: listMode,
                sortBy: sortOption.sortBy,
                sortOrder: sortDescending ? "Descending" : "Ascending"
            )
            var existingIds = Set(items.map(\.id))
            let added = resp.items.filter { existingIds.insert($0.id).inserted }
            items.append(contentsOf: added)
            if resp.totalRecordCount > 0 { totalCount = resp.totalRecordCount }
            reachedEnd = resp.items.count < pageSize || added.isEmpty || (totalCount > 0 && items.count >= totalCount)
        } catch {
            // 保持已有列表，允许滚到底部再试
        }
    }

    private func loadPageZero(clearExisting: Bool) async {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        if clearExisting { items = [] }
        isInitialLoading = items.isEmpty
        errorMessage = nil
        reachedEnd = false

        do {
            let resp = try await apiClient.getCategoryItems(
                userId: active.userId,
                parentId: viewId,
                startIndex: 0,
                limit: pageSize,
                listMode: listMode,
                sortBy: sortOption.sortBy,
                sortOrder: sortDescending ? "Descending" : "Ascending"
            )
            items = resp.items
            totalCount = resp.totalRecordCount
            E2ECategoryDiagTracker.record(pathTemplate: "/Users/{id}/Items?listMode=\(listMode)", count: resp.items.count)
            reachedEnd = resp.items.count < pageSize || (totalCount > 0 && items.count >= totalCount)
            hasLoadedOnce = true
            isInitialLoading = false
        } catch {
            isInitialLoading = false
            if items.isEmpty { errorMessage = "加载失败，点击重试" }
        }
    }
}

// MARK: - 收藏 ViewModel

@MainActor
final class FavoritesViewModel: ObservableObject {
    let apiClient: EmbyApiClient
    let sessionStore: SessionStore

    @Published var movieItems: [EmbyItem] = []
    @Published var personItems: [EmbyItem] = []
    @Published var isLoading: Bool = false
    @Published var hasLoadedOnce: Bool = false

    init(apiClient: EmbyApiClient, sessionStore: SessionStore) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
    }

    func reset() {
        movieItems = []
        personItems = []
        hasLoadedOnce = false
    }

    func ensureLoaded() async {
        if hasLoadedOnce { return }
        await refresh()
    }

    func refresh() async {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        isLoading = movieItems.isEmpty && personItems.isEmpty
        defer { isLoading = false }

        async let moviesTask = try? apiClient.getFavoriteItems(userId: active.userId)
        async let personsTask = try? apiClient.getFavoritePersons(userId: active.userId)
        if let m = await moviesTask { movieItems = m }
        if let p = await personsTask { personItems = p }
        hasLoadedOnce = true
    }
}

// MARK: - 搜索 ViewModel（400ms 防抖 + 最近搜索持久化）

@MainActor
final class SearchViewModel: ObservableObject {
    let apiClient: EmbyApiClient
    private let historyKey = "lg_search_recent_queries"

    @Published var query: String = ""
    @Published var results: [SearchHint] = []
    @Published var recentQueries: [String] = []
    @Published var isSearching: Bool = false

    private var debounceTask: Task<Void, Never>?

    init(apiClient: EmbyApiClient) {
        self.apiClient = apiClient
        self.recentQueries = UserDefaults.standard.stringArray(forKey: historyKey) ?? []
    }

    func onQueryChanged(_ newValue: String) {
        query = newValue
        debounceTask?.cancel()
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            isSearching = false
            return
        }
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await performSearch(term: trimmed, saveHistory: false)
        }
    }

    func submitSearch(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        query = trimmed
        debounceTask?.cancel()
        guard !trimmed.isEmpty else {
            results = []
            return
        }
        Task {
            await performSearch(term: trimmed, saveHistory: true)
        }
    }

    func clearHistory() {
        recentQueries = []
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

    private func performSearch(term: String, saveHistory: Bool) async {
        isSearching = true
        defer { isSearching = false }
        if saveHistory {
            var next = recentQueries.filter { $0 != term }
            next.insert(term, at: 0)
            recentQueries = Array(next.prefix(12))
            UserDefaults.standard.set(recentQueries, forKey: historyKey)
        }
        do {
            let hints = try await apiClient.searchHints(term: term)
            if !Task.isCancelled {
                results = hints
            }
        } catch {
            // 保持当前状态
        }
    }
}

// MARK: - 人物作品 ViewModel

@MainActor
final class PersonDetailViewModel: ObservableObject {
    let apiClient: EmbyApiClient
    let sessionStore: SessionStore
    let personId: String
    let personName: String

    @Published var items: [EmbyItem] = []
    @Published var isLoading: Bool = false
    @Published var hasLoadedOnce: Bool = false

    init(apiClient: EmbyApiClient, sessionStore: SessionStore, personId: String, personName: String) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
        self.personId = personId
        self.personName = personName
    }

    func ensureLoaded() async {
        if hasLoadedOnce { return }
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        isLoading = items.isEmpty
        defer { isLoading = false }
        if let fetched = try? await apiClient.getItemsByPerson(userId: active.userId, personId: personId) {
            items = fetched
            hasLoadedOnce = true
        }
    }
}

// MARK: - 详情页 ViewModel（预览先行 + 异步补全 + 收藏/已看即时切换）

@MainActor
final class DetailViewModel: ObservableObject {
    let apiClient: EmbyApiClient
    let sessionStore: SessionStore
    let itemId: String
    let preview: EmbyItemPreview?

    @Published var item: EmbyItem? = nil
    @Published var similarItems: [EmbyItem] = []
    @Published var isFavorite: Bool
    @Published var isPlayed: Bool
    @Published var isLoading: Bool = false
    @Published var hasLoadedOnce: Bool = false
    @Published var localResumeTicksOverride: Int64? = nil

    func updateLocalPlaybackPosition(seconds: Double) {
        let ticks = TimeTicks.secondsToTicks(seconds)
        if ticks > 0 {
            localResumeTicksOverride = ticks
        }
    }

    init(apiClient: EmbyApiClient, sessionStore: SessionStore, itemId: String, preview: EmbyItemPreview?) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
        self.itemId = itemId
        self.preview = preview
        self.isFavorite = preview?.isFavorite ?? false
        self.isPlayed = preview?.isPlayed ?? false
    }

    func ensureLoaded() async {
        if hasLoadedOnce { return }
        await load(force: false)
    }

    func refresh() async {
        await load(force: true)
    }

    private func load(force: Bool) async {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        if !force && hasLoadedOnce { return }
        isLoading = (item == nil)
        defer { isLoading = false }

        async let detailTask = try? apiClient.getItemDetail(userId: active.userId, itemId: itemId)
        async let similarTask = try? apiClient.getSimilarItems(userId: active.userId, itemId: itemId)
        if let fetched = await detailTask {
            item = fetched
            isFavorite = fetched.userData?.isFavorite ?? false
            isPlayed = fetched.userData?.played ?? false
            hasLoadedOnce = true
        }
        if let sims = await similarTask {
            similarItems = sims
        }
    }

    func toggleFavorite() async -> Bool? {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return nil }
        let target = !isFavorite
        isFavorite = target
        do {
            try await apiClient.setFavorite(userId: active.userId, itemId: itemId, favorite: target)
            return target
        } catch {
            isFavorite = !target
            return nil
        }
    }

    func togglePlayed() async -> Bool? {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return nil }
        let target = !isPlayed
        isPlayed = target
        do {
            try await apiClient.setPlayed(userId: active.userId, itemId: itemId, played: target)
            return target
        } catch {
            isPlayed = !target
            return nil
        }
    }
}

// MARK: - 番剧页 ViewModel

@MainActor
final class SeriesViewModel: ObservableObject {
    let apiClient: EmbyApiClient
    let sessionStore: SessionStore
    let seriesId: String
    let preview: EmbyItemPreview?

    @Published var series: EmbyItem? = nil
    @Published var allEpisodes: [EmbyItem] = []
    @Published var similarItems: [EmbyItem] = []
    @Published var selectedSeason: Int = 1
    @Published var isFavorite: Bool
    @Published var isPlayed: Bool
    @Published var isLoading: Bool = false
    @Published var hasLoadedOnce: Bool = false

    init(apiClient: EmbyApiClient, sessionStore: SessionStore, seriesId: String, preview: EmbyItemPreview?) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
        self.seriesId = seriesId
        self.preview = preview
        self.isFavorite = preview?.isFavorite ?? false
        self.isPlayed = preview?.isPlayed ?? false
    }

    func ensureLoaded() async {
        if hasLoadedOnce { return }
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        isLoading = series == nil
        defer { isLoading = false }

        async let detailTask = try? apiClient.getItemDetail(userId: active.userId, itemId: seriesId)
        async let episodesTask = try? apiClient.getSeriesEpisodes(userId: active.userId, seriesId: seriesId)
        async let similarTask = try? apiClient.getSimilarItems(userId: active.userId, itemId: seriesId, limit: 12)

        if let fetched = await detailTask {
            series = fetched
            isFavorite = fetched.userData?.isFavorite ?? false
            isPlayed = fetched.userData?.played ?? false
        }
        if let eps = await episodesTask {
            allEpisodes = eps
            if let target = SeriesEpisodePickerPolicy.resolvePrimaryAction(eps)?.episode, let sn = target.parentIndexNumber {
                selectedSeason = sn
            } else if let firstSeason = eps.compactMap(\.parentIndexNumber).sorted().first {
                selectedSeason = firstSeason
            }
        }
        if let sim = await similarTask {
            similarItems = sim
        }
        hasLoadedOnce = true
    }

    func toggleFavorite() async -> Bool? {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return nil }
        let target = !isFavorite
        isFavorite = target
        do {
            try await apiClient.setFavorite(userId: active.userId, itemId: seriesId, favorite: target)
            return target
        } catch {
            isFavorite = !target
            return nil
        }
    }

    func togglePlayed() async {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        let target = !isPlayed
        isPlayed = target
        do {
            try await apiClient.setPlayed(userId: active.userId, itemId: seriesId, played: target)
        } catch {
            isPlayed = !target
        }
    }
}
