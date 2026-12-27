import SwiftUI

private extension AppEnvironment {
    func prewarmVisibleHero(for item: EmbyItem) async {
        switch ItemNavigator.route(item) {
        case .detail(item.id), .series(item.id, _):
            await prewarmVisibleHero(id: item.id, url: detailHeroURL(for: item))
        default: break
        }
    }
}

// MARK: - 首页 Live 容器

/// 独立氛围背景状态：轮播翻页只更新此对象，不触发 LiveHomeScreen 或首页列表重绘。
private final class HomeBackdropModel: ObservableObject {
    @Published var activeImageURL: URL? = nil
}

private struct HomeAmbientBackdropLayer: View {
    @ObservedObject var model: HomeBackdropModel

    var body: some View {
        LgAmbientBackdrop(preset: .home, imageURL: model.activeImageURL)
    }
}

/// 首页行模型增量缓存与 O(1) 条目查找索引（按服务器、用户、线路、图片版本、布局偏好和播放进度失效）。
@MainActor
private final class HomeProjectionCache: ObservableObject {
    struct ResumeKey: Equatable {
        let contextKey: String
        let items: [ItemSig]
        struct ItemSig: Equatable {
            let id: String
            let name: String
            let seriesName: String?
            let year: Int?
            let pos: Int64
            let total: Int64
            let imageSig: String
        }
    }

    struct LibrariesKey: Equatable {
        let contextKey: String
        let entries: [LibSig]
        struct LibSig: Equatable {
            let id: String
            let name: String
            let type: String?
            let imageSig: String
            let firstItemId: String?
            let firstItemImageSig: String
        }
    }

    struct RowKey: Equatable {
        let contextKey: String
        let viewId: String
        let viewName: String
        let isLandscape: Bool
        let items: [PosterSig]
        struct PosterSig: Equatable {
            let id: String
            let name: String
            let year: Int?
            let rating: Double?
            let imageSig: String
        }
    }

    struct ShowcaseKey: Equatable {
        let contextKey: String
        let isGallery: Bool
        let items: [ShowSig]
        struct ShowSig: Equatable {
            let id: String
            let name: String
            let year: Int?
            let badge: String?
            let imageSig: String
        }
    }

    private(set) var resumeCards: [HomeResumeCardUi] = []
    private(set) var libraryCards: [HomeLibraryCardUi] = []
    private(set) var categoryRows: [HomeCategoryRowUi] = []
    private(set) var showcaseItems: [HomeShowcaseItemUi] = []

    private(set) var itemById: [String: EmbyItem] = [:]
    private(set) var viewById: [String: EmbyItem] = [:]

    private var lastResumeKey: ResumeKey?
    private var lastLibrariesKey: LibrariesKey?
    private var lastRowOrder: [String] = []
    private var rowKeyByViewId: [String: RowKey] = [:]
    private var rowModelByViewId: [String: HomeCategoryRowUi] = [:]
    private var lastShowcaseKey: ShowcaseKey?
    private var lookupDirty = true

    private static func imageSignature(_ item: EmbyItem) -> String {
        let primary = item.imageTags["Primary"] ?? ""
        let thumb = item.imageTags["Thumb"] ?? ""
        let seriesPrimary = item.seriesPrimaryImageTag ?? ""
        let backdrop = item.backdropImageTags.first ?? ""
        return "\(primary)|\(thumb)|\(seriesPrimary)|\(backdrop)"
    }

    func sync(env: AppEnvironment, vm: HomeViewModel) {
        let server = env.activeServer
        let isGallery = server?.isGallery ?? true
        let contextKey = "\(server?.id ?? "")|\(server?.userId ?? "")|\(server?.activeUrl ?? "")|\(env.activeServerVersion)"
        var changed = false

        // 1. 继续观看增量映射
        let resumeKey = ResumeKey(
            contextKey: contextKey,
            items: vm.resumeItems.map { item in
                ResumeKey.ItemSig(
                    id: item.id,
                    name: item.name,
                    seriesName: item.seriesName,
                    year: item.productionYear,
                    pos: item.userData?.playbackPositionTicks ?? 0,
                    total: item.runTimeTicks ?? 0,
                    imageSig: Self.imageSignature(item)
                )
            }
        )
        if lastResumeKey != resumeKey {
            lastResumeKey = resumeKey
            resumeCards = vm.resumeItems.map { item in
                let ticks = item.userData?.playbackPositionTicks ?? 0
                let total = max(item.runTimeTicks ?? 0, 1)
                let fraction = CGFloat(min(max(Double(ticks) / Double(total), 0), 1))
                let remMin = max(1, Int((max(total - ticks, 0)) / (TimeTicks.ticksPerSecond * 60)))
                let sub = item.seriesName?.isEmpty == false ? (item.seriesName ?? "") : (item.productionYear.map(String.init) ?? "")
                return HomeResumeCardUi(
                    id: item.id,
                    title: item.name,
                    subtitle: sub,
                    remainingLabel: "剩余 \(remMin) 分钟",
                    progressFraction: fraction,
                    imageURL: env.apiClient.primaryImageURL(for: item, maxWidth: 720, preferThumb: true)
                )
            }
            changed = true
        }

        // 2. 媒体库增量映射
        let librariesKey = LibrariesKey(
            contextKey: contextKey,
            entries: vm.views.map { view in
                let firstItem = vm.rowsByViewId[view.id]?.first
                return LibrariesKey.LibSig(
                    id: view.id,
                    name: view.name,
                    type: view.collectionType,
                    imageSig: Self.imageSignature(view),
                    firstItemId: firstItem?.id,
                    firstItemImageSig: firstItem.map(Self.imageSignature) ?? ""
                )
            }
        )
        if lastLibrariesKey != librariesKey {
            lastLibrariesKey = librariesKey
            libraryCards = vm.views.map { view in
                var coverURL = env.apiClient.primaryImageURL(for: view, maxWidth: 360, preferThumb: true)
                if coverURL == nil, let firstItem = vm.rowsByViewId[view.id]?.first {
                    coverURL = env.apiClient.primaryImageURL(for: firstItem, maxWidth: 360, preferThumb: true)
                }
                return HomeLibraryCardUi(
                    id: view.id,
                    name: view.name,
                    collectionType: view.collectionType ?? "",
                    imageURL: coverURL,
                    placeholderColor: LgColors.placeholderTone(forKey: view.id)
                )
            }
            changed = true
        }

        // 3. 分类行按单行增量计算，未变化的行直接复用原模型
        let _ = env.sessionStore.categoryPrefsVersion
        let currentOrder = vm.views.map(\.id)
        var rowsChanged = (currentOrder != lastRowOrder)
        let activeViewIds = Set(currentOrder)
        if rowKeyByViewId.count > activeViewIds.count {
            rowKeyByViewId = rowKeyByViewId.filter { activeViewIds.contains($0.key) }
            rowModelByViewId = rowModelByViewId.filter { activeViewIds.contains($0.key) }
            rowsChanged = true
        }
        for view in vm.views {
            let rawItems = vm.rowsByViewId[view.id] ?? []
            let isLandscape = env.sessionStore.categoryLandscapeOverride(for: view.id) ?? CardLayoutPolicy.shouldUseLandscape(rawItems)
            let key = RowKey(
                contextKey: contextKey,
                viewId: view.id,
                viewName: view.name,
                isLandscape: isLandscape,
                items: rawItems.map { item in
                    RowKey.PosterSig(
                        id: item.id,
                        name: item.name,
                        year: item.productionYear,
                        rating: item.communityRating,
                        imageSig: Self.imageSignature(item)
                    )
                }
            )
            if rowKeyByViewId[view.id] != key {
                rowKeyByViewId[view.id] = key
                let cards: [HomePosterCardUi] = rawItems.map { item in
                    let yearStr = item.productionYear.map(String.init) ?? ""
                    let ratingStr: String? = (item.communityRating ?? 0) > 0 ? String(format: "%.1f", item.communityRating!) : nil
                    return HomePosterCardUi(
                        id: item.id,
                        title: item.name,
                        year: yearStr,
                        badge: ratingStr,
                        imageURL: env.apiClient.primaryImageURL(for: item, maxWidth: isLandscape ? 720 : 360, preferThumb: isLandscape),
                        placeholderColor: LgColors.placeholderTone(forKey: item.id)
                    )
                }
                rowModelByViewId[view.id] = HomeCategoryRowUi(
                    viewId: view.id,
                    viewName: view.name,
                    items: cards,
                    isLandscape: isLandscape
                )
                rowsChanged = true
            }
        }
        if rowsChanged {
            lastRowOrder = currentOrder
            categoryRows = currentOrder.compactMap { rowModelByViewId[$0] }
            changed = true
        }

        // 4. 精选展台增量映射（保持 1080/q90 原画规格）
        let showcaseKey = ShowcaseKey(
            contextKey: contextKey,
            isGallery: isGallery,
            items: vm.showcaseItems.map { item in
                ShowcaseKey.ShowSig(
                    id: item.id,
                    name: item.name,
                    year: item.productionYear,
                    badge: vm.showcaseBadges[item.id],
                    imageSig: Self.imageSignature(item)
                )
            }
        )
        if lastShowcaseKey != showcaseKey {
            lastShowcaseKey = showcaseKey
            let defaultBadge = isGallery ? "女优精选" : "精选推荐"
            showcaseItems = vm.showcaseItems.compactMap { item in
                guard let url = env.apiClient.primaryHdImageURL(for: item) else { return nil }
                return HomeShowcaseItemUi(
                    id: item.id,
                    title: item.name,
                    subtitle: item.productionYear.map(String.init) ?? "",
                    badge: vm.showcaseBadges[item.id] ?? defaultBadge,
                    imageURL: url
                )
            }
            changed = true
        }

        // 5. 仅在数据变化时重建 O(1) 查找索引，滚动与可见预热零扫描
        if changed || lookupDirty {
            var nextViews: [String: EmbyItem] = Dictionary(minimumCapacity: vm.views.count)
            for view in vm.views { nextViews[view.id] = view }
            viewById = nextViews

            var nextItems: [String: EmbyItem] = [:]
            for items in vm.rowsByViewId.values {
                for item in items { nextItems[item.id] = item }
            }
            for item in vm.showcaseItems { nextItems[item.id] = item }
            for item in vm.resumeItems { nextItems[item.id] = item }
            itemById = nextItems
            lookupDirty = false
        }
    }
}

struct LiveHomeScreen: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject var vm: HomeViewModel
    @StateObject private var backdropModel = HomeBackdropModel()
    @StateObject private var projection = HomeProjectionCache()

    var body: some View {
        let _ = projection.sync(env: env, vm: vm)
        let server = env.activeServer
        let serverName = server?.displayName ?? "流光画廊"
        let serverInitial = String(serverName.prefix(1)).uppercased()
        let isGallery = server?.isGallery ?? true

        let resumeCards = projection.resumeCards
        let libraryCards = projection.libraryCards
        let categoryRows = projection.categoryRows
        let showcaseItems = projection.showcaseItems

        let countsText = HomeLibraryCountFormatter.format(
            movieCount: vm.movieCount,
            seriesCount: vm.seriesCount
        )

        ZStack {
            HomeAmbientBackdropLayer(model: backdropModel)

            if vm.isInitialLoading && vm.views.isEmpty && vm.resumeItems.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text("正在加载首页...")
                        .lgTextStyle(LgType.footnote)
                        .foregroundColor(LgColors.label2)
                }
            } else if let err = vm.errorMessage, vm.views.isEmpty && vm.resumeItems.isEmpty {
                LgEmptyState(title: err, systemImage: "wifi.exclamationmark", actionLabel: "重试") {
                    Task { await vm.refresh() }
                }
            } else {
                HomeScreenContent(
                    serverName: serverName,
                    serverInitial: serverInitial.isEmpty ? "L" : serverInitial,
                    serverAvatarColor: isGallery ? LgColors.galleryAvatar : LgColors.otherServerAvatar,
                    serverIconUrl: server?.iconUrl,
                    showcaseItems: showcaseItems,
                    isShowcaseActive: env.selectedTab == .home && env.navPath.isEmpty && env.presentedPlayback == nil,
                    countsText: countsText,
                    resumeItems: resumeCards,
                    libraries: libraryCards,
                    categoryRows: categoryRows,
                    isRefreshing: vm.isRefreshing,
                    scrollToTopToken: env.scrollToTopToken[.home, default: 0],
                    onServerClick: { env.showServerSwitchSheet = true },
                    onFavoritesClick: { env.navPath.append(.favorites) },
                    onRefreshClick: { Task { await vm.refresh() } },
                    onPullRefresh: { await vm.refresh() },
                    onShowcaseClick: { entry in
                        if entry.isPerson {
                            env.navPath.append(.person(personId: entry.id, name: entry.title))
                        } else if let item = projection.itemById[entry.id] {
                            env.navigateToItem(item)
                        } else {
                            env.navPath.append(.detail(itemId: entry.id, preview: nil))
                        }
                    },
                    onShowcasePressDown: { entry in
                        guard !entry.isPerson else { return }
                        if let item = projection.itemById[entry.id] {
                            env.prewarmDetailHero(for: item)
                        }
                    },
                    onShowcaseImageLoaded: { id, w, h in
                        vm.evaluateShowcaseImage(id: id, width: w, height: h)
                    },
                    onShowcaseIndexChanged: { idx in
                        if idx >= 0 && idx < projection.showcaseItems.count {
                            let nextURL = projection.showcaseItems[idx].imageURL
                            if backdropModel.activeImageURL != nextURL {
                                backdropModel.activeImageURL = nextURL
                            }
                        } else if backdropModel.activeImageURL != nil {
                            backdropModel.activeImageURL = nil
                        }
                        if idx >= 0 && idx < vm.showcaseItems.count {
                            env.recordPrewarmedHeroKey(for: vm.showcaseItems[idx])
                        }
                    },
                    onAllLibrariesClick: { env.navPath.append(.allLibraries) },
                    onLibraryClick: { lib in
                        let mode = CategoryListMode.fromCollectionType(lib.collectionType)
                        let sample = vm.rowsByViewId[lib.id] ?? []
                        let isLand = env.sessionStore.categoryLandscapeOverride(for: lib.id) ?? CardLayoutPolicy.shouldUseLandscape(sample)
                        env.navPath.append(.category(viewId: lib.id, title: lib.name, listMode: mode, initialLandscape: isLand))
                    },
                    onResumeClick: { card in
                        if let item = projection.itemById[card.id] {
                            env.navigateToItem(item)
                        } else {
                            env.navPath.append(.detail(itemId: card.id, preview: nil))
                        }
                    },
                    onResumePressDown: { card in
                        if let item = projection.itemById[card.id] {
                            env.prewarmDetailHero(for: item)
                        }
                    },
                    onResumeDelete: { card in
                        Task {
                            let ok = await vm.removeFromResume(itemId: card.id)
                            env.bannerState.show(ok ? "已从继续观看移除" : "移除失败", tone: ok ? .success : .danger)
                        }
                    },
                    onCategoryAllClick: { row in
                        let view = projection.viewById[row.viewId]
                        let mode = CategoryListMode.fromCollectionType(view?.collectionType)
                        env.navPath.append(.category(viewId: row.viewId, title: row.viewName, listMode: mode, initialLandscape: row.isLandscape))
                    },
                    onCategoryRowAppear: { viewId in
                        if let view = projection.viewById[viewId] {
                            Task { await vm.loadCategoryRowIfNeeded(view: view) }
                        }
                    },
                    onPosterClick: { card in
                        if let item = projection.itemById[card.id] {
                            env.navigateToItem(item)
                        } else {
                            env.navPath.append(.detail(itemId: card.id, preview: nil))
                        }
                    },
                    onPosterPressDown: { card in
                        if let item = projection.itemById[card.id] {
                            env.prewarmDetailHero(for: item)
                        }
                    }
                )
                .id(server?.id ?? "none")
            }
        }
        .onChange(of: env.activeServerVersion) { _ in
            backdropModel.activeImageURL = nil
        }
        .task(id: env.activeServerVersion) {
            await vm.ensureLoaded()
        }
        .environment(\.visibleHeroWarmup, { id in
            if let item = projection.itemById[id] {
                await env.prewarmVisibleHero(for: item)
            }
        })
    }
}

// MARK: - 全部媒体库 Live 容器

struct LiveAllLibrariesScreen: View {
    let env: AppEnvironment
    @ObservedObject var homeVM: HomeViewModel

    var body: some View {
        let libs: [HomeLibraryCardUi] = homeVM.views.map { view in
            var coverURL = env.apiClient.primaryImageURL(for: view, maxWidth: 360, preferThumb: true)
            if coverURL == nil, let first = homeVM.rowsByViewId[view.id]?.first {
                coverURL = env.apiClient.primaryImageURL(for: first, maxWidth: 360, preferThumb: true)
            }
            return HomeLibraryCardUi(
                id: view.id,
                name: view.name,
                collectionType: view.collectionType ?? "",
                imageURL: coverURL,
                placeholderColor: LgColors.placeholderTone(forKey: view.id)
            )
        }
        AllLibrariesScreen(
            libraries: libs,
            onBack: { env.pop() },
            onLibraryClick: { lib in
                let mode = CategoryListMode.fromCollectionType(lib.collectionType)
                let sample = homeVM.rowsByViewId[lib.id] ?? []
                let isLand = env.sessionStore.categoryLandscapeOverride(for: lib.id) ?? CardLayoutPolicy.shouldUseLandscape(sample)
                env.navPath.append(.category(viewId: lib.id, title: lib.name, listMode: mode, initialLandscape: isLand))
            }
        )
        .lgHideNavBarWithSwipeBack()
    }
}

// MARK: - 收藏 Live 容器

struct LiveFavoritesScreen: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject var vm: FavoritesViewModel

    var body: some View {
        let mediaCards = vm.movieItems.map { item in
            FavoriteCardUi(
                id: item.id,
                title: item.name,
                year: item.productionYear.map(String.init) ?? "",
                imageURL: env.apiClient.primaryImageURL(for: item, maxWidth: 360),
                placeholderColor: LgColors.placeholderTone(forKey: item.id)
            )
        }
        let personCards = vm.personItems.map { person in
            FavoriteCardUi(
                id: person.id,
                title: person.name,
                year: "",
                imageURL: env.apiClient.primaryImageURL(for: person, maxWidth: 360),
                placeholderColor: LgColors.placeholderTone(forKey: person.id)
            )
        }
        FavoritesScreen(
            mediaItems: mediaCards,
            personItems: personCards,
            onBack: { env.pop() },
            onItemClick: { card in
                if let m = vm.movieItems.first(where: { $0.id == card.id }) {
                    env.navigateToItem(m)
                } else if let p = vm.personItems.first(where: { $0.id == card.id }) {
                    env.navPath.append(.person(personId: p.id, name: p.name))
                }
            }
        )
        .task {
            await vm.ensureLoaded()
        }
        .environment(\.visibleHeroWarmup, { id in
            if let item = vm.movieItems.first(where: { $0.id == id }) {
                await env.prewarmVisibleHero(for: item)
            }
        })
        .lgHideNavBarWithSwipeBack()
    }
}

// MARK: - 搜索 Live 容器

struct LiveSearchScreen: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject var vm: SearchViewModel

    var body: some View {
        let resultCards = vm.results.map { hint in
            let tag = hint.primaryImageTag
            let imgURL = env.apiClient.imageURL(itemId: hint.resolvedId, maxWidth: 360, imageType: "Primary", tag: tag)
            return SearchResultCardUi(
                id: hint.resolvedId,
                title: hint.name,
                year: hint.productionYear.map(String.init) ?? hint.type,
                imageURL: imgURL,
                placeholderColor: LgColors.placeholderTone(forKey: hint.resolvedId)
            )
        }
        SearchScreen(
            initialQuery: vm.query,
            recentSearches: vm.recentQueries,
            results: resultCards,
            onQueryChange: { newText in vm.onQueryChanged(newText) },
            onClearRecent: { vm.clearHistory() },
            onRetry: { vm.submitSearch(vm.query) },
            onBack: { env.pop() },
            onResultClick: { card in
                if let hint = vm.results.first(where: { $0.resolvedId == card.id }) {
                    vm.submitSearch(vm.query)
                    env.navigateToSearchHint(hint)
                }
            }
        )
        .environment(\.visibleHeroWarmup, { id in
            guard let hint = vm.results.first(where: { $0.resolvedId == id }) else { return }
            switch ItemNavigator.route(hint) {
            case .detail(id), .series(id, _):
                await env.prewarmVisibleHero(id: id, url: env.apiClient.primaryHdImageURL(itemId: id, tag: hint.primaryImageTag))
            default: break
            }
        })
        .lgHideNavBarWithSwipeBack()
    }
}

// MARK: - 分类列表 Live 容器

struct LiveCategoryScreen: View {
    let env: AppEnvironment
    @ObservedObject var vm: CategoryViewModel
    let title: String
    @State private var isLandscape: Bool
    @State private var cachedCards: [CategoryPosterCardUi]

    init(env: AppEnvironment, vm: CategoryViewModel, title: String, initialLandscape: Bool) {
        self.env = env
        self.vm = vm
        self.title = title
        _isLandscape = State(initialValue: initialLandscape)
        let client = env.apiClient
        _cachedCards = State(initialValue: vm.items.map { item in
            CategoryPosterCardUi(
                id: item.id,
                title: item.name,
                subtitle: item.productionYear.map(String.init) ?? "",
                imageURL: client.primaryImageURL(for: item, maxWidth: initialLandscape ? 720 : 360, preferThumb: initialLandscape),
                placeholderColor: LgColors.placeholderTone(forKey: item.id)
            )
        })
    }

    private func rebuildCards() {
        let landscape = isLandscape
        let client = env.apiClient
        cachedCards = vm.items.map { item in
            CategoryPosterCardUi(
                id: item.id,
                title: item.name,
                subtitle: item.productionYear.map(String.init) ?? "",
                imageURL: client.primaryImageURL(for: item, maxWidth: landscape ? 720 : 360, preferThumb: landscape),
                placeholderColor: LgColors.placeholderTone(forKey: item.id)
            )
        }
    }

    var body: some View {
        let countText: String? = vm.totalCount > 0 ? "共 \(vm.totalCount) 项" : nil

        CategoryScreen(
            title: title,
            totalCountText: countText,
            items: cachedCards,
            isLandscape: isLandscape,
            showSortAndLayoutControls: true,
            currentSort: vm.sortOption,
            sortDescending: vm.sortDescending,
            isLoading: vm.isInitialLoading,
            onBack: { env.pop() },
            onToggleLandscape: {
                isLandscape.toggle()
                env.sessionStore.setCategoryLandscapeOverride(isLandscape, for: vm.viewId)
            },
            onSelectSort: { opt, desc in
                env.sessionStore.setCategorySortPreference(option: opt, descending: desc, for: vm.viewId)
                Task {
                    await vm.applySort(option: opt, descending: desc)
                    if !vm.items.isEmpty {
                        env.homeViewModel.syncCategoryRowItems(viewId: vm.viewId, items: Array(vm.items.prefix(16)))
                    }
                }
            },
            onItemClick: { card in
                if let item = vm.items.first(where: { $0.id == card.id }) {
                    env.navigateToItem(item)
                }
            },
            onItemPressDown: { card in
                if let item = vm.items.first(where: { $0.id == card.id }) {
                    env.prewarmDetailHero(for: item)
                }
            },
            onItemAppear: { card in
                Task { await vm.loadMoreIfNeeded(currentItemId: card.id) }
            },
            onPullRefresh: { await vm.refresh() }
        )
        .onChange(of: vm.items) { _ in
            rebuildCards()
        }
        .onChange(of: isLandscape) { _ in
            rebuildCards()
        }
        .task {
            await vm.ensureLoaded()
            if cachedCards.count != vm.items.count {
                rebuildCards()
            }
        }
        .environment(\.visibleHeroWarmup, { id in
            if let item = vm.items.first(where: { $0.id == id }) {
                await env.prewarmVisibleHero(for: item)
            }
        })
        .lgHideNavBarWithSwipeBack()
    }
}

// MARK: - 人物作品 Live 容器

struct LivePersonDetailScreen: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject var vm: PersonDetailViewModel

    var body: some View {
        let cards = vm.items.map { item in
            CategoryPosterCardUi(
                id: item.id,
                title: item.name,
                subtitle: item.productionYear.map(String.init) ?? "",
                imageURL: env.apiClient.primaryImageURL(for: item, maxWidth: 360),
                placeholderColor: LgColors.placeholderTone(forKey: item.id)
            )
        }
        PersonDetailScreen(
            personName: vm.personName,
            works: cards,
            onBack: { env.pop() },
            onWorkClick: { card in
                if let item = vm.items.first(where: { $0.id == card.id }) {
                    env.navigateToItem(item)
                }
            }
        )
        .task {
            await vm.ensureLoaded()
        }
        .environment(\.visibleHeroWarmup, { id in
            if let item = vm.items.first(where: { $0.id == id }) {
                await env.prewarmVisibleHero(for: item)
            }
        })
        .lgHideNavBarWithSwipeBack()
    }
}

