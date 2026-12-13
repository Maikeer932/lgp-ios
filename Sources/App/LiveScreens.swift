import SwiftUI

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

        let categoryRows: [HomeCategoryRowUi] = vm.views.map { view in
            let rawItems = vm.rowsByViewId[view.id] ?? []
            let isLandscape = CardLayoutPolicy.shouldUseLandscape(rawItems)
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
                    onShowcaseIndexChanged: { idx in
                        currentShowcaseIndex = idx
                    },
                    onAllLibrariesClick: { env.navPath.append(.allLibraries) },
                    onLibraryClick: { lib in
                        let mode = CategoryListMode.fromCollectionType(lib.collectionType)
                        let sample = vm.rowsByViewId[lib.id] ?? []
                        let isLand = CardLayoutPolicy.shouldUseLandscape(sample)
                        env.navPath.append(.category(viewId: lib.id, title: lib.name, listMode: mode, initialLandscape: isLand))
                    },
                    onResumeClick: { card in
                        if let item = vm.resumeItems.first(where: { $0.id == card.id }) {
                            env.navigateToItem(item)
                        } else {
                            env.navPath.append(.detail(itemId: card.id, preview: nil))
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
                    }
                )
            }
        }
        .task(id: env.activeServerVersion) {
            await vm.ensureLoaded()
        }
    }
}

// MARK: - 全部媒体库 Live 容器

struct LiveAllLibrariesScreen: View {
    @ObservedObject var env: AppEnvironment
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
                let isLand = CardLayoutPolicy.shouldUseLandscape(sample)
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
        .lgHideNavBarWithSwipeBack()
    }
}

// MARK: - 分类列表 Live 容器

struct LiveCategoryScreen: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject var vm: CategoryViewModel
    let title: String
    @State private var isLandscape: Bool

    init(env: AppEnvironment, vm: CategoryViewModel, title: String, initialLandscape: Bool) {
        self.env = env
        self.vm = vm
        self.title = title
        _isLandscape = State(initialValue: initialLandscape)
    }

    var body: some View {
        let cards = vm.items.map { item in
            CategoryPosterCardUi(
                id: item.id,
                title: item.name,
                subtitle: item.productionYear.map(String.init) ?? "",
                imageURL: env.apiClient.primaryImageURL(for: item, maxWidth: isLandscape ? 720 : 360, preferThumb: isLandscape),
                placeholderColor: LgColors.placeholderTone(forKey: item.id)
            )
        }
        let countText: String? = vm.totalCount > 0 ? "共 \(vm.totalCount) 项" : nil

        CategoryScreen(
            title: title,
            totalCountText: countText,
            items: cards,
            isLandscape: isLandscape,
            showSortAndLayoutControls: true,
            currentSort: vm.sortOption,
            sortDescending: vm.sortDescending,
            isLoading: vm.isInitialLoading,
            onBack: { env.pop() },
            onToggleLandscape: { isLandscape.toggle() },
            onSelectSort: { opt, desc in
                Task { await vm.applySort(option: opt, descending: desc) }
            },
            onItemClick: { card in
                if let item = vm.items.first(where: { $0.id == card.id }) {
                    env.navigateToItem(item)
                }
            },
            onItemAppear: { card in
                Task { await vm.loadMoreIfNeeded(currentItemId: card.id) }
            },
            onPullRefresh: { await vm.refresh() }
        )
        .task {
            await vm.ensureLoaded()
        }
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
        .lgHideNavBarWithSwipeBack()
    }
}

// MARK: - 详情页 Live 容器（预览先行 + 异步补全 + 全屏剧照查看器）

struct LiveDetailScreen: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject var vm: DetailViewModel
    var containerWidth: CGFloat = 393
    @Environment(\.dismiss) private var dismiss

    @State private var photoViewerIndex: Int? = nil
    @State private var pushTransitionSettled: Bool = false

    var body: some View {
        let item = vm.item
        let preview = vm.preview

        let rawTitle = item?.name ?? preview?.name ?? "加载中..."
        let code = DetailPolicies.extractCode(from: rawTitle)
        let displayTitle = DetailPolicies.stripLeadingCode(rawTitle, code: code)

        // M2-C：push 动画进行期间优先复用列表卡片 360px 内存缓存图，避免解码大图阻塞动画；动画落定后切 720px 高清图
        let posterMaxWidth = pushTransitionSettled ? 720 : 360
        let posterURL: URL? = {
            if let item {
                return env.apiClient.primaryImageURL(for: item, maxWidth: posterMaxWidth, preferThumb: false)
            }
            if let preview, let tag = preview.primaryImageTag {
                return env.apiClient.imageURL(itemId: preview.id, maxWidth: posterMaxWidth, imageType: "Primary", tag: tag)
            }
            return nil
        }()

        // M2-C：push 动画期间延迟动态取色，动画结束后再计算氛围光晕
        let ambientSampleURL: URL? = {
            guard pushTransitionSettled else { return nil }
            if let item {
                return env.apiClient.primaryImageURL(for: item, maxWidth: 180, preferThumb: false)
            }
            if let preview, let tag = preview.primaryImageTag {
                return env.apiClient.imageURL(itemId: preview.id, maxWidth: 180, imageType: "Primary", tag: tag)
            }
            return nil
        }()

        let aspectRatio = item?.primaryImageAspectRatio ?? preview?.primaryImageAspectRatio
        let runtimeTicks = item?.runTimeTicks ?? preview?.runTimeTicks ?? 0
        let posTicks = vm.localResumeTicksOverride ?? item?.userData?.playbackPositionTicks ?? preview?.playbackPositionTicks ?? 0
        let progressFraction: CGFloat = runtimeTicks > 0 ? CGFloat(min(max(Double(posTicks) / Double(runtimeTicks), 0), 1)) : 0
        let playButtonText: String = {
            if posTicks >= TimeTicks.ticksPerSecond && runtimeTicks > 0 {
                let remMin = max(1, Int((max(runtimeTicks - posTicks, 0)) / (TimeTicks.ticksPerSecond * 60)))
                return "继续播放 · 剩余 \(remMin) 分钟"
            }
            return "播放"
        }()

        let durationText: String? = runtimeTicks > 0 ? DetailPolicies.formatChineseDuration(runtimeTicks) : nil
        let dateText: String? = {
            if let pd = item?.premiereDate, pd.count >= 10 {
                return String(pd.prefix(10))
            }
            if let y = item?.productionYear ?? preview?.productionYear {
                return String(y)
            }
            return nil
        }()

        let techSummary: String? = item.flatMap { DetailPolicies.buildTechSummary(for: $0) }
        let overview = DetailPolicies.cleanOverview(item?.overview)

        // 导演排最前，其余演职员紧随
        let castList: [DetailCastUi] = {
            guard let people = item?.people else { return [] }
            let directors = people.filter { $0.type?.caseInsensitiveCompare("Director") == .orderedSame }
            let others = people.filter { $0.type?.caseInsensitiveCompare("Director") != .orderedSame }
            return (directors + others).prefix(20).map { p in
                let isDir = p.type?.caseInsensitiveCompare("Director") == .orderedSame
                let roleStr = p.role ?? ""
                return DetailCastUi(
                    id: p.id,
                    name: p.name,
                    role: isDir ? "导演" : (roleStr.isEmpty ? "演员" : roleStr),
                    isDirector: isDir,
                    imageURL: env.apiClient.imageURL(itemId: p.id, maxWidth: 180, imageType: "Primary", tag: p.primaryImageTag),
                    placeholderColor: LgColors.placeholderTone(forKey: p.id)
                )
            }
        }()

        let stillsList: [DetailStillUi] = {
            guard let item else { return [] }
            return item.backdropImageTags.enumerated().map { idx, tag in
                DetailStillUi(
                    index: idx,
                    thumbURL: env.apiClient.backdropImageURL(itemId: item.id, index: idx, tag: tag, maxWidth: 360),
                    fullURL: env.apiClient.backdropImageURL(itemId: item.id, index: idx, tag: tag, maxWidth: 1440),
                    placeholderColor: LgColors.placeholderTone(forKey: "\(item.id)_still_\(idx)")
                )
            }
        }()

        let similarList: [DetailSimilarUi] = vm.similarItems.map { sim in
            DetailSimilarUi(
                id: sim.id,
                title: sim.name,
                year: sim.productionYear.map(String.init) ?? "",
                rating: (sim.communityRating ?? 0) > 0 ? String(format: "%.1f", sim.communityRating!) : nil,
                imageURL: env.apiClient.primaryImageURL(for: sim, maxWidth: 360),
                placeholderColor: LgColors.placeholderTone(forKey: sim.id)
            )
        }

        let infoTable: DetailInfoTableUi = item.map { DetailPolicies.buildInfoTable(for: $0) } ?? DetailInfoTableUi()
        let showWatchTogether = GalleryFeatureGate.enableWatchParty(env.activeServer)

        ZStack {
            DetailScreenContent(
                title: displayTitle,
                code: code,
                date: dateText,
                duration: durationText,
                techSummary: techSummary,
                communityRating: item?.communityRating ?? preview?.communityRating,
                criticRating: item?.criticRating,
                genres: item?.genres ?? [],
                playButtonText: playButtonText,
                progressFraction: progressFraction,
                canPlay: true,
                showWatchTogether: showWatchTogether,
                isFavorite: vm.isFavorite,
                isPlayed: vm.isPlayed,
                overview: overview,
                cast: pushTransitionSettled ? castList : [],
                stills: pushTransitionSettled ? stillsList : [],
                similarItems: pushTransitionSettled ? similarList : [],
                infoTable: pushTransitionSettled ? infoTable : DetailInfoTableUi(),
                posterURL: posterURL,
                ambientSampleURL: ambientSampleURL,
                posterAspectRatio: aspectRatio,
                containerWidth: containerWidth,
                onBack: {
                    let beforeCount = env.navPath.count
                    E2ETraceBuffer.record("back.dismiss")
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        if env.navPath.count >= beforeCount && !env.navPath.isEmpty {
                            E2ETraceBuffer.record("back.fallbackPop")
                            env.pop()
                        }
                    }
                },
                onPlay: {
                    env.openPlayer(
                        itemId: vm.itemId,
                        title: displayTitle,
                        resumeTicks: posTicks,
                        seriesId: item?.seriesId ?? preview?.seriesId
                    )
                },
                onWatchTogether: {
                    env.bannerState.show("一起看将在 T10 接入", tone: .info)
                },
                onToggleFavorite: {
                    Task {
                        if let newState = await vm.toggleFavorite() {
                            env.bannerState.show(newState ? "已加入收藏" : "已取消收藏", tone: .success)
                        } else {
                            env.bannerState.show("操作失败，请稍后重试", tone: .danger)
                        }
                    }
                },
                onTogglePlayed: {
                    Task {
                        if let newState = await vm.togglePlayed() {
                            env.bannerState.show(newState ? "已标记为已看" : "已标记为未看", tone: .success)
                        } else {
                            env.bannerState.show("操作失败，请稍后重试", tone: .danger)
                        }
                    }
                },
                onRefreshMetadata: {
                    Task {
                        await vm.refresh()
                        env.bannerState.show("详情已刷新", tone: .info)
                    }
                },
                onGenreClick: { genre in
                    env.navPath.append(.category(viewId: genre, title: genre, listMode: CategoryListMode.genre, initialLandscape: false))
                },
                onStudioClick: { studio in
                    env.navPath.append(.category(viewId: studio, title: studio, listMode: CategoryListMode.studio, initialLandscape: false))
                },
                onCastClick: { person in
                    env.navPath.append(.person(personId: person.id, name: person.name))
                },
                onStillClick: { idx in
                    photoViewerIndex = idx
                },
                onSimilarClick: { sim in
                    if let raw = vm.similarItems.first(where: { $0.id == sim.id }) {
                        env.navigateToItem(raw)
                    } else {
                        env.navPath.append(.detail(itemId: sim.id, preview: nil))
                    }
                },
                onCopyCode: { code in
                    env.bannerState.show("已复制番号：\(code)", tone: .success)
                }
            )
        }
        .fullScreenCover(isPresented: Binding(
            get: { photoViewerIndex != nil },
            set: { if !$0 { photoViewerIndex = nil } }
        )) {
            if let idx = photoViewerIndex {
                DetailPhotoViewer(stills: stillsList, initialIndex: idx) {
                    photoViewerIndex = nil
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if CommandLine.arguments.contains("-e2e-reset") {
                VStack(spacing: 0) {
                    Text("d")
                        .font(.system(size: 1))
                        .opacity(0.01)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityIdentifier("lg_e2e_detail_item_probe")
                        .accessibilityValue(vm.itemId)
                    if vm.item != nil {
                        Text("r")
                            .font(.system(size: 1))
                            .opacity(0.01)
                            .allowsHitTesting(false)
                            .accessibilityElement(children: .ignore)
                            .accessibilityIdentifier("lg_e2e_detail_content_ready")
                    }
                }
            }
        }
        .onAppear {
            E2ETraceBuffer.record("detail.appear(\(vm.itemId))")
        }
        .onDisappear {
            E2ETraceBuffer.record("detail.disappear(\(vm.itemId))")
        }
        .task(id: vm.itemId) {
            pushTransitionSettled = false
            async let loadTask: Void = vm.ensureLoaded()
            try? await Task.sleep(nanoseconds: 320_000_000)
            if !Task.isCancelled {
                pushTransitionSettled = true
            }
            await loadTask
        }
        .id(vm.itemId)
        .lgHideNavBarWithSwipeBack()
    }
}

// MARK: - 番剧页 Live 容器

struct LiveSeriesScreen: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject var vm: SeriesViewModel
    var containerWidth: CGFloat = 393
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let series = vm.series
        let preview = vm.preview
        let title = series?.name ?? preview?.name ?? "加载中..."

        let sortedAll = EpisodeNavigation.sortEpisodes(vm.allEpisodes)
        let seasonNumbers = Array(Set(sortedAll.compactMap { $0.parentIndexNumber ?? 1 })).sorted()
        let seasons: [(Int, String)] = seasonNumbers.map { ($0, "第 \($0) 季") }

        let currentSeasonEpisodes = sortedAll.filter { ($0.parentIndexNumber ?? 1) == vm.selectedSeason }
        let primaryAction = SeriesEpisodePickerPolicy.resolvePrimaryAction(sortedAll)

        let metaParts: [String] = [
            (series?.productionYear ?? preview?.productionYear).map(String.init),
            sortedAll.isEmpty ? nil : "共 \(sortedAll.count) 集",
        ].compactMap { $0 }

        let episodeCells: [SeriesEpisodeCellUi] = currentSeasonEpisodes.enumerated().map { idx, ep in
            let ticks = ep.userData?.playbackPositionTicks ?? 0
            let total = max(ep.runTimeTicks ?? 0, 1)
            let frac = CGFloat(min(max(Double(ticks) / Double(total), 0), 1))
            let dur = (ep.runTimeTicks ?? 0) > 0 ? DetailPolicies.formatChineseDuration(ep.runTimeTicks!) : ""
            return SeriesEpisodeCellUi(
                id: ep.id,
                numberText: String(ep.indexNumber ?? (idx + 1)),
                title: ep.name,
                durationText: dur,
                overview: DetailPolicies.cleanOverview(ep.overview),
                isCurrent: ep.id == primaryAction?.episode.id,
                isWatched: ep.userData?.played == true,
                progressFraction: frac,
                imageURL: env.apiClient.primaryImageURL(for: ep, maxWidth: 360, preferThumb: true),
                placeholderColor: LgColors.placeholderTone(forKey: ep.id)
            )
        }

        let posterURL: URL? = series.flatMap { env.apiClient.primaryImageURL(for: $0, maxWidth: 720) }
            ?? preview.flatMap { p in p.primaryImageTag.flatMap { env.apiClient.imageURL(itemId: p.id, maxWidth: 720, imageType: "Primary", tag: $0) } }
        let ambientURL: URL? = series.flatMap { env.apiClient.primaryImageURL(for: $0, maxWidth: 180) }
            ?? preview.flatMap { p in p.primaryImageTag.flatMap { env.apiClient.imageURL(itemId: p.id, maxWidth: 180, imageType: "Primary", tag: $0) } }

        SeriesScreenContent(
            title: title,
            metaLine: metaParts.joined(separator: " · "),
            primaryButtonText: primaryAction?.label ?? "播放第 1 集",
            overview: DetailPolicies.cleanOverview(series?.overview),
            seasons: seasons,
            selectedSeason: vm.selectedSeason,
            episodes: episodeCells,
            isPlayed: vm.isPlayed,
            posterURL: posterURL,
            ambientSampleURL: ambientURL,
            posterAspectRatio: series?.primaryImageAspectRatio ?? preview?.primaryImageAspectRatio,
            containerWidth: containerWidth,
            onBack: {
                let beforeCount = env.navPath.count
                E2ETraceBuffer.record("back.dismiss")
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if env.navPath.count >= beforeCount && !env.navPath.isEmpty {
                        E2ETraceBuffer.record("back.fallbackPop")
                        env.pop()
                    }
                }
            },
            onPrimaryPlay: {
                if let ep = primaryAction?.episode ?? sortedAll.first {
                    env.openPlayer(
                        itemId: ep.id,
                        title: "\(title) · \(ep.name)",
                        resumeTicks: ep.userData?.playbackPositionTicks ?? 0,
                        seriesId: vm.seriesId
                    )
                }
            },
            onTogglePlayed: {
                Task { await vm.togglePlayed() }
            },
            onSelectSeason: { seasonNum in
                vm.selectedSeason = seasonNum
            },
            onEpisodeClick: { cell in
                let ep = currentSeasonEpisodes.first(where: { $0.id == cell.id })
                env.openPlayer(
                    itemId: cell.id,
                    title: "\(title) · \(cell.title.isEmpty ? "第 \(cell.numberText) 集" : cell.title)",
                    resumeTicks: ep?.userData?.playbackPositionTicks ?? 0,
                    seriesId: vm.seriesId
                )
            }
        )
        .task {
            await vm.ensureLoaded()
        }
        .lgHideNavBarWithSwipeBack()
    }
}

// MARK: - 房间占位页（T10 替换）

struct RoomsPlaceholderScreen: View {
    @ObservedObject var env: AppEnvironment

    var body: some View {
        ZStack {
            LgAmbientBackdrop(preset: .home)
            VStack(spacing: 16) {
                LgEmptyState(
                    title: "一起看大厅",
                    description: "房间大厅与实时同步将在 T10 接入",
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
                env.bannerState.show("已清空图片缓存", tone: .success)
            },
            onLogout: { env.logoutActiveServer() }
        )
        .onAppear { reloadDiagnostics() }
        .onChange(of: env.selectedTab) { tab in
            if tab == .settings { reloadDiagnostics() }
        }
    }
}

// MARK: - 播放占位页（T6 替换为真 libmpv 播放器）

struct PlayerPlaceholderScreen: View {
    let itemId: String
    let title: String
    let resumeTicks: Int64
    let seriesId: String?
    var onBack: () -> Void

    private var resumeSeconds: Int {
        Int(max(0, resumeTicks) / TimeTicks.ticksPerSecond)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()

            VStack(spacing: 14) {
                Image(systemName: "play.rectangle.fill")
                    .font(.system(size: 48))
                    .foregroundColor(.white)
                Text(title)
                    .lgTextStyle(LgType.title3)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Text("itemId: \(itemId) · 续播位置: \(resumeSeconds) 秒")
                    .lgTextStyle(LgType.footnote, tabularNums: true)
                    .foregroundColor(LgColors.label2)
                if let seriesId, !seriesId.isEmpty {
                    Text("seriesId: \(seriesId)")
                        .lgTextStyle(LgType.caption1, tabularNums: true)
                        .foregroundColor(LgColors.label3)
                }
                Text("T6 将接入 libmpv 播放内核")
                    .lgTextStyle(LgType.caption1)
                    .foregroundColor(LgColors.label3)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            LgLiquidGlassIconButton(
                systemName: "chevron.left",
                size: 42,
                iconSize: 20,
                iconTint: .white,
                darkScrim: true,
                useMaterial: false,
                action: onBack
            )
            .padding(.leading, 16)
            .padding(.top, 10)
        }
        .lgHideNavBarWithSwipeBack()
    }
}
