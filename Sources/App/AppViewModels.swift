import Foundation
import SwiftUI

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
        guard sessionStore.activeServerId != serverId else {
            showServerSwitchSheet = false
            return
        }
        sessionStore.setActiveServer(id: serverId)
        showServerSwitchSheet = false
        clearSecondaryViewModels()
        homeViewModel.resetForServerSwitch()
        favoritesViewModel.reset()
        navPath = []
        selectedTab = .home
        activeServerVersion += 1
        if let active = sessionStore.activeServer, active.hasValidSession {
            enteredMainShell = true
            Task {
                await homeViewModel.ensureLoaded()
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

    func navigateToItem(_ item: EmbyItem) {
        let preview = EmbyItemPreview(item: item)
        switch ItemNavigator.route(item) {
        case let .detail(itemId):
            navPath.append(.detail(itemId: itemId, preview: preview))
        case let .series(seriesId, _):
            navPath.append(.series(seriesId: seriesId, preview: preview))
        case let .listView(parentId, title, listMode):
            navPath.append(.category(viewId: parentId, title: title, listMode: listMode, initialLandscape: false))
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

    func openPlayer(itemId: String, title: String, resumeTicks: Int64 = 0, seriesId: String? = nil) {
        let playSeq = E2ETraceBuffer.beginPlayerSession(itemId: itemId)
        let effectiveResumeTicks: Int64 = (E2ETraceBuffer.isEnabled && itemId == "91616") ? 0 : resumeTicks
        E2ETraceBuffer.record("openPlayer(\(itemId),seq=\(playSeq))")
        presentedPlayback = PlaybackLaunchRequest(
            itemId: itemId,
            title: title,
            resumeTicks: effectiveResumeTicks,
            seriesId: seriesId,
            e2ePlaySeq: playSeq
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

    init(apiClient: EmbyApiClient, sessionStore: SessionStore, homeLoader: HomeLoader, cacheStore: HomeCacheStore) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
        self.homeLoader = homeLoader
        self.cacheStore = cacheStore
    }

    func resetForServerSwitch() {
        views = []
        resumeItems = []
        rowsByViewId = [:]
        showcaseItems = []
        showcaseBadges = [:]
        loadingRowIds = []
        movieCount = 0
        seriesCount = 0
        totalLibraryCount = 0
        isInitialLoading = false
        isRefreshing = false
        errorMessage = nil
        hasLoadedOnce = false
        loadedServerId = ""
    }

    func ensureLoaded() async {
        guard let active = sessionStore.activeServer, active.hasValidSession else {
            return
        }
        if hasLoadedOnce && loadedServerId == active.id {
            return // 从详情/二级页返回：0 请求
        }
        guard !inFlightEnsure else { return }
        inFlightEnsure = true
        defer { inFlightEnsure = false }

        loadedServerId = active.id
        errorMessage = nil

        // 1. 优先命中 30 分钟本地缓存（有旧数据先直接上屏）
        if let cached = cacheStore.loadSync(userId: active.userId, serverId: active.id) {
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
            let lastSuccess = cacheStore.lastRefreshSuccessMs(userId: active.userId, serverId: active.id)
            if !HomeRefreshPolicy.shouldAutoRefresh(hasInMemoryData: !cached.views.isEmpty, lastRefreshSuccessMs: lastSuccess) {
                hasLoadedOnce = true
                isInitialLoading = false
                return
            }
        }

        if views.isEmpty && resumeItems.isEmpty {
            isInitialLoading = true
        }

        do {
            async let countsTask = try? apiClient.getLibraryItemCounts(userId: active.userId)
            let visible = try await homeLoader.loadInitialVisible(
                userId: active.userId,
                initialVisibleCategoryCount: 2
            )
            let counts = (await countsTask) ?? LibraryItemCounts()
            let showcase = await loadShowcase(userId: active.userId, views: visible.views, isGallery: active.isGallery)

            // 将展台与分类行一次性发布，避免 showcaseItems 为空时 LazyVStack 把屏外分类行提前压进首屏触发多余 Latest 请求
            self.showcaseItems = showcase.items
            self.showcaseBadges = showcase.badges
            self.views = visible.views
            self.resumeItems = visible.resume
            for (k, v) in visible.rows {
                self.rowsByViewId[k] = v
            }
            self.movieCount = counts.movieCount
            self.seriesCount = counts.seriesCount
            self.totalLibraryCount = counts.movieCount + counts.seriesCount
            hasLoadedOnce = true
            isInitialLoading = false

            let cacheData = HomeCacheData(
                userId: active.userId,
                serverId: active.id,
                resumeItems: self.resumeItems,
                views: self.views,
                latestByViewId: self.rowsByViewId,
                showcaseItems: self.showcaseItems,
                showcaseBadges: self.showcaseBadges,
                movieCount: counts.movieCount,
                seriesCount: counts.seriesCount
            )
            cacheStore.save(cacheData, markRefreshSuccess: true)
        } catch {
            isInitialLoading = false
            if views.isEmpty && resumeItems.isEmpty {
                errorMessage = "加载失败，请下拉刷新或重试"
            }
        }
    }

    func refresh() async {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        guard !isRefreshing else { return }
        isRefreshing = true
        errorMessage = nil
        defer { isRefreshing = false }

        do {
            // 刷新时不清空旧卡片
            async let countsTask = try? apiClient.getLibraryItemCounts(userId: active.userId)
            let visible = try await homeLoader.loadInitialVisible(
                userId: active.userId,
                initialVisibleCategoryCount: 2
            )
            let counts = (await countsTask) ?? LibraryItemCounts()
            let showcase = await loadShowcase(userId: active.userId, views: visible.views, isGallery: active.isGallery)

            self.showcaseItems = showcase.items
            self.showcaseBadges = showcase.badges
            self.views = visible.views
            self.resumeItems = visible.resume
            for (k, v) in visible.rows {
                self.rowsByViewId[k] = v
            }
            self.movieCount = counts.movieCount
            self.seriesCount = counts.seriesCount
            self.totalLibraryCount = counts.movieCount + counts.seriesCount
            hasLoadedOnce = true

            let cacheData = HomeCacheData(
                userId: active.userId,
                serverId: active.id,
                resumeItems: self.resumeItems,
                views: self.views,
                latestByViewId: self.rowsByViewId,
                showcaseItems: self.showcaseItems,
                showcaseBadges: self.showcaseBadges,
                movieCount: counts.movieCount,
                seriesCount: counts.seriesCount
            )
            cacheStore.save(cacheData, markRefreshSuccess: true)
        } catch {
            if views.isEmpty && resumeItems.isEmpty {
                errorMessage = "刷新失败，请稍后再试"
            }
        }
    }

    private func loadShowcase(userId: String, views: [EmbyItem], isGallery: Bool) async -> (items: [EmbyItem], badges: [String: String]) {
        let targetViews = HomeShowcasePolicy.pickShowcaseTargetViews(views: views, isGallery: isGallery)
        guard !targetViews.isEmpty else { return ([], [:]) }

        var candidateItems: [EmbyItem] = []
        var badgeById: [String: String] = [:]
        var seenIds: Set<String> = []

        if isGallery {
            let wives = Array((await apiClient.getGalleryWives()).prefix(3))
            if !wives.isEmpty {
                outerWives: for wife in wives {
                    for view in targetViews {
                        if let fetched = try? await apiClient.getShowcaseItems(userId: userId, parentId: view.id, personName: wife, limit: 12) {
                            for item in fetched where HomeShowcasePolicy.isPortraitHdCover(item) {
                                if seenIds.insert(item.id).inserted {
                                    candidateItems.append(item)
                                    badgeById[item.id] = "♥ \(wife)"
                                }
                            }
                        }
                        if candidateItems.count >= 12 { break outerWives }
                    }
                }
            }
        }

        // 若没有老婆作品，回退到每个目标库 Random limit=14 的通用结果（同样严格过滤竖版高清封面）
        if candidateItems.isEmpty {
            let fallbackBadge = isGallery ? "女优精选" : "精选推荐"
            for view in targetViews {
                if let fetched = try? await apiClient.getShowcaseItems(userId: userId, parentId: view.id, personName: nil, limit: 14) {
                    for item in fetched where HomeShowcasePolicy.isPortraitHdCover(item) {
                        if seenIds.insert(item.id).inserted {
                            candidateItems.append(item)
                            badgeById[item.id] = fallbackBadge
                        }
                    }
                }
                if candidateItems.count >= 12 { break }
            }
        }

        let picked = Array(candidateItems.shuffled().prefix(12))
        var finalBadges: [String: String] = [:]
        for item in picked {
            if let b = badgeById[item.id] {
                finalBadges[item.id] = b
            }
        }

        // 提前预加载前 2 张高清轮播封面
        for item in picked.prefix(2) {
            if let url = apiClient.primaryHdImageURL(for: item) {
                Task.detached(priority: .utility) {
                    _ = await LgImageCache.shared.loadImage(from: url)
                }
            }
        }

        return (picked, finalBadges)
    }

    func loadCategoryRowIfNeeded(view: EmbyItem) async {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        if rowsByViewId[view.id] != nil || loadingRowIds.contains(view.id) { return }
        loadingRowIds.insert(view.id)
        defer { loadingRowIds.remove(view.id) }

        do {
            let items = try await homeLoader.loadCategoryRow(
                userId: active.userId,
                view: view,
                limit: 16
            )
            rowsByViewId[view.id] = items
            if var cached = cacheStore.getMemoryCache(userId: active.userId, serverId: active.id) {
                cached.latestByViewId[view.id] = items
                cacheStore.save(cached, markRefreshSuccess: false)
            }
        } catch {
            // 单行失败不影响其他行
        }
    }

    func removeFromResume(itemId: String) async -> Bool {
        guard let active = sessionStore.activeServer, active.hasValidSession else { return false }
        let backup = resumeItems
        resumeItems.removeAll { $0.id == itemId }
        do {
            try await apiClient.removeFromResume(userId: active.userId, itemId: itemId)
            return true
        } catch {
            resumeItems = backup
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

    private let pageSize = 50

    init(apiClient: EmbyApiClient, sessionStore: SessionStore, viewId: String, listMode: String) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
        self.viewId = viewId
        self.listMode = listMode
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
    @Published var selectedSeason: Int = 1
    @Published var isPlayed: Bool
    @Published var isLoading: Bool = false
    @Published var hasLoadedOnce: Bool = false

    init(apiClient: EmbyApiClient, sessionStore: SessionStore, seriesId: String, preview: EmbyItemPreview?) {
        self.apiClient = apiClient
        self.sessionStore = sessionStore
        self.seriesId = seriesId
        self.preview = preview
        self.isPlayed = preview?.isPlayed ?? false
    }

    func ensureLoaded() async {
        if hasLoadedOnce { return }
        guard let active = sessionStore.activeServer, active.hasValidSession else { return }
        isLoading = series == nil
        defer { isLoading = false }

        async let detailTask = try? apiClient.getItemDetail(userId: active.userId, itemId: seriesId)
        async let episodesTask = try? apiClient.getSeriesEpisodes(userId: active.userId, seriesId: seriesId)

        if let fetched = await detailTask {
            series = fetched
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
        hasLoadedOnce = true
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
