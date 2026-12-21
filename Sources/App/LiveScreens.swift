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

struct LiveHomeScreen: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject var vm: HomeViewModel
    @State private var currentShowcaseIndex: Int = 0

    var body: some View {
        let server = env.activeServer
        let serverName = server?.displayName ?? "流光画廊"
        let serverInitial = String(serverName.prefix(1)).uppercased()
        let isGallery = server?.isGallery ?? true

        let resumeCards: [HomeResumeCardUi] = vm.resumeItems.map { item in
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

        let libraryCards: [HomeLibraryCardUi] = vm.views.map { view in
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

        let _ = env.sessionStore.categoryPrefsVersion
        let categoryRows: [HomeCategoryRowUi] = vm.views.map { view in
            let rawItems = vm.rowsByViewId[view.id] ?? []
            let isLandscape = env.sessionStore.categoryLandscapeOverride(for: view.id) ?? CardLayoutPolicy.shouldUseLandscape(rawItems)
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
            return HomeCategoryRowUi(
                viewId: view.id,
                viewName: view.name,
                items: cards,
                isLandscape: isLandscape
            )
        }

        // M2-B 精选展台：严格使用 HomeViewModel 按安卓规则选出的竖版高清 Primary 图（maxWidth=1080, quality=90）
        let showcaseItems: [HomeShowcaseItemUi] = vm.showcaseItems.compactMap { item in
            guard let url = env.apiClient.primaryHdImageURL(for: item) else { return nil }
            let defaultBadge = isGallery ? "女优精选" : "精选推荐"
            return HomeShowcaseItemUi(
                id: item.id,
                title: item.name,
                subtitle: item.productionYear.map(String.init) ?? "",
                badge: vm.showcaseBadges[item.id] ?? defaultBadge,
                imageURL: url
            )
        }

        let countsText = HomeLibraryCountFormatter.format(
            movieCount: vm.movieCount,
            seriesCount: vm.seriesCount
        )
        let activeShowcaseURL: URL? = {
            guard !showcaseItems.isEmpty else { return nil }
            let idx = min(max(currentShowcaseIndex, 0), showcaseItems.count - 1)
            return showcaseItems[idx].imageURL
        }()

        ZStack {
            LgAmbientBackdrop(preset: .home, imageURL: activeShowcaseURL)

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
                        } else if let item = vm.showcaseItems.first(where: { $0.id == entry.id })
                            ?? vm.rowsByViewId.values.flatMap({ $0 }).first(where: { $0.id == entry.id }) {
                            env.navigateToItem(item)
                        } else {
                            env.navPath.append(.detail(itemId: entry.id, preview: nil))
                        }
                    },
                    onShowcasePressDown: { entry in
                        guard !entry.isPerson else { return }
                        if let item = vm.showcaseItems.first(where: { $0.id == entry.id })
                            ?? vm.rowsByViewId.values.flatMap({ $0 }).first(where: { $0.id == entry.id }) {
                            env.prewarmDetailHero(for: item)
                        }
                    },
                    onShowcaseImageLoaded: { id, w, h in
                        vm.evaluateShowcaseImage(id: id, width: w, height: h)
                    },
                    onShowcaseIndexChanged: { idx in
                        currentShowcaseIndex = idx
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
                        if let item = vm.resumeItems.first(where: { $0.id == card.id }) {
                            env.navigateToItem(item)
                        } else {
                            env.navPath.append(.detail(itemId: card.id, preview: nil))
                        }
                    },
                    onResumePressDown: { card in
                        if let item = vm.resumeItems.first(where: { $0.id == card.id }) {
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
                        let view = vm.views.first(where: { $0.id == row.viewId })
                        let mode = CategoryListMode.fromCollectionType(view?.collectionType)
                        env.navPath.append(.category(viewId: row.viewId, title: row.viewName, listMode: mode, initialLandscape: row.isLandscape))
                    },
                    onCategoryRowAppear: { viewId in
                        if let view = vm.views.first(where: { $0.id == viewId }) {
                            Task { await vm.loadCategoryRowIfNeeded(view: view) }
                        }
                    },
                    onPosterClick: { card in
                        if let item = vm.rowsByViewId.values.flatMap({ $0 }).first(where: { $0.id == card.id }) {
                            env.navigateToItem(item)
                        } else {
                            env.navPath.append(.detail(itemId: card.id, preview: nil))
                        }
                    },
                    onPosterPressDown: { card in
                        if let item = vm.rowsByViewId.values.flatMap({ $0 }).first(where: { $0.id == card.id }) {
                            env.prewarmDetailHero(for: item)
                        }
                    }
                )
            }
        }
        .task(id: env.activeServerVersion) {
            await vm.ensureLoaded()
        }
        .environment(\.visibleHeroWarmup, { id in
            if let item = vm.resumeItems.first(where: { $0.id == id })
                ?? vm.rowsByViewId.values.lazy.compactMap({ row in row.first { $0.id == id } }).first {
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

