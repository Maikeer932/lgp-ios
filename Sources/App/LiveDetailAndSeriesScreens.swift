import SwiftUI

// MARK: - 详情页 Live 容器（预览先行 + 异步补全 + 全屏剧照查看器）

struct LiveDetailScreen: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject var vm: DetailViewModel
    var containerWidth: CGFloat = 393
    @Environment(\.dismiss) private var dismiss

    @State private var photoViewerIndex: Int? = nil
    @State private var pushTransitionSettled: Bool = false
    @State private var didLogBodyBuild: Bool = false
    @State private var suppressPrewarmAfterDismiss: Bool = false

    var body: some View {
        let bodyBuildStart = ProcessInfo.processInfo.systemUptime
        let item = vm.item
        let preview = vm.preview

        let rawTitle = item?.name ?? preview?.name ?? "加载中..."
        let code = DetailPolicies.extractCode(from: rawTitle)
        let displayTitle = DetailPolicies.stripLeadingCode(rawTitle, code: code)

        // S2：始终与轮播及预热使用完全一致的 Primary 1080/q90 高清海报 URL（同 URL 同 cacheKey），进入详情页第一帧直接命中缓存画出来
        let posterURL: URL? = {
            if let item {
                return env.detailHeroURL(for: item)
            }
            if let preview {
                return env.detailHeroURL(for: preview)
            }
            return nil
        }()
        let cardThumbURL: URL? = {
            if let item {
                return env.apiClient.primaryImageURL(for: item, maxWidth: 360, preferThumb: false)
            }
            if let preview, let tag = preview.primaryImageTag {
                return env.apiClient.imageURL(itemId: preview.id, maxWidth: 360, imageType: "Primary", tag: tag)
            }
            return nil
        }()
        let heroFallbackColor = env.heroFallbackColor(itemId: vm.itemId, thumbURL: cardThumbURL)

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
                officialRating: item?.officialRating,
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
                heroFallbackColor: heroFallbackColor,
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
                    if env.sessionStore.activeServer?.isGallery != true {
                        env.bannerState.show("仅流光画廊服务器支持一起看", tone: .info)
                        return
                    }
                    env.openPlayer(
                        itemId: vm.itemId,
                        title: displayTitle,
                        resumeTicks: posTicks,
                        seriesId: item?.seriesId ?? preview?.seriesId,
                        createWatchRoom: true
                    )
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
            LgOrientationManager.ensurePortraitIfNeeded(source: "detail_appear")
            if suppressPrewarmAfterDismiss {
                suppressPrewarmAfterDismiss = false
            } else if env.presentedPlayback == nil {
                // 0ms 兜底抢跑预热（若 navigateToItem 已启动则内部直接幂等跳过，不等 320ms 动画与详情接口）
                let rTicks = vm.localResumeTicksOverride ?? vm.item?.userData?.playbackPositionTicks ?? vm.preview?.playbackPositionTicks ?? 0
                let totalTicks = vm.item?.runTimeTicks ?? vm.preview?.runTimeTicks ?? 0
                PlaybackPrewarmer.shared.prewarmDetail(
                    itemId: vm.itemId,
                    apiClient: env.apiClient,
                    sessionStore: env.sessionStore,
                    resumeTicks: rTicks,
                    runTimeTicks: totalTicks
                )
            }
            if !didLogBodyBuild {
                didLogBodyBuild = true
                let bodyBuildMs = max(0, Int(((ProcessInfo.processInfo.systemUptime - bodyBuildStart) * 1000.0).rounded()))
                let detailKey = LgImageCache.shared.cacheKeyPrefix(for: posterURL)
                let line = "[E2E] DETAILPUSH id=\(vm.itemId) bodyBuildMs=\(bodyBuildMs) detailKey=\(detailKey)"
                E2ETraceBuffer.recordPlayerDiag(line)
                NSLog("%@", line)
                env.completeDetailPushTimingReport(itemId: vm.itemId, bodyBuildMs: bodyBuildMs, detailHeroKey: detailKey)
            }
            E2ETraceBuffer.record("detail.appear(\(vm.itemId))")
        }
        .onChange(of: env.presentedPlayback == nil) { isDismissed in
            if !isDismissed {
                // 即将进入播放器：标记返回详情页后跳过一次 onAppear 重复预热
                suppressPrewarmAfterDismiss = true
            } else {
                LgOrientationManager.ensurePortraitIfNeeded(source: "detail_after_dismiss")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    LgOrientationManager.ensurePortraitIfNeeded(source: "detail_after_dismiss_150ms")
                }
            }
        }
        .onDisappear {
            E2ETraceBuffer.record("detail.disappear(\(vm.itemId))")
            // 仅真正离开详情页时取消预热；如果是弹出全屏播放器（presentedPlayback != nil），严禁误杀正在途中的预热
            if env.presentedPlayback == nil {
                PlaybackPrewarmer.shared.cancelDetailPrewarm(itemId: vm.itemId)
            }
        }
        .task(id: vm.itemId) {
            pushTransitionSettled = false
            async let loadTask: Void = vm.ensureLoaded()
            try? await Task.sleep(nanoseconds: 320_000_000)
            await Task.yield()
            if !Task.isCancelled {
                pushTransitionSettled = true
            }
            await loadTask
        }
        .id(vm.itemId)
        .defersSystemGestures(on: .bottom)
        .lgHideNavBarWithSwipeBack()
    }
}

// MARK: - 番剧页 Live 容器

struct LiveSeriesScreen: View {
    @ObservedObject var env: AppEnvironment
    @ObservedObject var vm: SeriesViewModel
    var containerWidth: CGFloat = 393
    @Environment(\.dismiss) private var dismiss
    @State private var photoViewerIndex: Int? = nil
    @State private var pushTransitionSettled: Bool = false

    var body: some View {
        let series = vm.series
        let preview = vm.preview
        let title = series?.name ?? preview?.name ?? "加载中..."

        let sortedAll = EpisodeNavigation.sortEpisodes(vm.allEpisodes)
        let seasonNumbers = Array(Set(sortedAll.compactMap { $0.parentIndexNumber ?? 1 })).sorted()
        let seasons: [(Int, String)] = seasonNumbers.map { ($0, "第 \($0) 季") }

        let currentSeasonEpisodes = sortedAll.filter { ($0.parentIndexNumber ?? 1) == vm.selectedSeason }
        let primaryAction = SeriesEpisodePickerPolicy.resolvePrimaryAction(sortedAll)

        let datePart: String? = {
            if let pd = series?.premiereDate, pd.count >= 10 {
                return String(pd.prefix(10))
            }
            if let y = series?.productionYear ?? preview?.productionYear {
                return String(y)
            }
            return nil
        }()
        let epRuntimeMin: String? = {
            guard let ticks = series?.runTimeTicks, ticks > 0 else { return nil }
            let mins = max(1, Int((ticks / TimeTicks.ticksPerSecond) / 60))
            return "\(mins)分钟"
        }()

        let metaParts: [String] = [
            datePart,
            (series?.genres.prefix(2).joined(separator: " / ")).flatMap { $0.isEmpty ? nil : $0 },
            epRuntimeMin,
            seasonNumbers.count > 1 ? "\(seasonNumbers.count) 季" : nil,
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

        // 问题 G：艺术图（含单张 Backdrop 时仍展示的兼容逻辑）
        let stillsList: [DetailStillUi] = {
            guard let series else { return [] }
            return series.backdropImageTags.enumerated().compactMap { idx, rawTag in
                let tag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tag.isEmpty else { return nil }
                return DetailStillUi(
                    index: idx,
                    thumbURL: env.apiClient.backdropImageURL(itemId: series.id, index: idx, tag: tag, maxWidth: 640),
                    fullURL: env.apiClient.backdropImageURL(itemId: series.id, index: idx, tag: tag, maxWidth: 1440),
                    placeholderColor: LgColors.placeholderTone(forKey: "\(series.id)_still_\(idx)")
                )
            }
        }()

        // 问题 G：类似作品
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

        // 问题 G：影片信息（1:1 照抄安卓 SeriesScreen.kt 406-416 行）
        let infoPairs: [(String, String)] = {
            var pairs: [(String, String)] = []
            if let datePart { pairs.append(("首播日期", datePart)) }
            if !seasonNumbers.isEmpty { pairs.append(("季数", "\(seasonNumbers.count) 季")) }
            if !sortedAll.isEmpty { pairs.append(("总集数", "共 \(sortedAll.count) 集")) }
            if let epRuntimeMin { pairs.append(("单集时长", epRuntimeMin)) }
            if let rating = series?.communityRating ?? preview?.communityRating, rating > 0 {
                pairs.append(("评分", String(format: "★ %.1f", rating)))
            }
            if let official = series?.officialRating?.trimmingCharacters(in: .whitespacesAndNewlines), !official.isEmpty {
                pairs.append(("分级", official))
            }
            let studios = (series?.studios ?? []).map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !studios.isEmpty {
                pairs.append(("发行商", Array(Set(studios)).sorted().joined(separator: "、")))
            }
            return pairs
        }()

        let posterURL: URL? = series.flatMap { env.detailHeroURL(for: $0) }
            ?? preview.flatMap { env.detailHeroURL(for: $0) }
        let cardThumbURL: URL? = series.flatMap { env.apiClient.primaryImageURL(for: $0, maxWidth: 360) }
            ?? preview.flatMap { p in p.primaryImageTag.flatMap { env.apiClient.imageURL(itemId: p.id, maxWidth: 360, imageType: "Primary", tag: $0) } }
        let heroFallbackColor = env.heroFallbackColor(itemId: vm.seriesId, thumbURL: cardThumbURL)
        let ambientURL: URL? = series.flatMap { env.apiClient.primaryImageURL(for: $0, maxWidth: 180) }
            ?? preview.flatMap { p in p.primaryImageTag.flatMap { env.apiClient.imageURL(itemId: p.id, maxWidth: 180, imageType: "Primary", tag: $0) } }

        let showWatchTogether = GalleryFeatureGate.enableWatchParty(env.activeServer)

        ZStack {
            SeriesScreenContent(
                title: title,
                metaLine: metaParts.joined(separator: " · "),
                communityRating: series?.communityRating ?? preview?.communityRating,
                criticRating: series?.criticRating,
                officialRating: series?.officialRating,
                primaryButtonText: primaryAction?.label ?? "播放第 1 集",
                overview: DetailPolicies.cleanOverview(series?.overview),
                seasons: pushTransitionSettled ? seasons : [],
                selectedSeason: vm.selectedSeason,
                episodes: pushTransitionSettled ? episodeCells : [],
                stills: pushTransitionSettled ? stillsList : [],
                similarItems: pushTransitionSettled ? similarList : [],
                infoPairs: pushTransitionSettled ? infoPairs : [],
                showWatchTogether: showWatchTogether,
                isFavorite: vm.isFavorite,
                isPlayed: vm.isPlayed,
                posterURL: posterURL,
                ambientSampleURL: pushTransitionSettled ? ambientURL : nil,
                heroFallbackColor: heroFallbackColor,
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
                onWatchTogether: {
                    if env.sessionStore.activeServer?.isGallery != true {
                        env.bannerState.show("仅流光画廊服务器支持一起看", tone: .info)
                        return
                    }
                    if let ep = primaryAction?.episode ?? sortedAll.first {
                        env.openPlayer(
                            itemId: ep.id,
                            title: "\(title) · \(ep.name)",
                            resumeTicks: ep.userData?.playbackPositionTicks ?? 0,
                            seriesId: vm.seriesId,
                            createWatchRoom: true
                        )
                    } else {
                        env.bannerState.show("暂无可播放剧集", tone: .info)
                    }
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
                },
                onStillClick: { idx in
                    photoViewerIndex = idx
                },
                onSimilarClick: { sim in
                    if let matched = vm.similarItems.first(where: { $0.id == sim.id }) {
                        env.navigateToItem(matched)
                    } else {
                        env.navPath.append(.detail(itemId: sim.id, preview: nil))
                    }
                },
                onSimilarPressDown: { sim in
                    if let matched = vm.similarItems.first(where: { $0.id == sim.id }) {
                        env.prewarmDetailHero(for: matched)
                    }
                }
            )

            if let idx = photoViewerIndex, !stillsList.isEmpty {
                DetailPhotoViewer(stills: stillsList, initialIndex: idx) {
                    photoViewerIndex = nil
                }
                .transition(.opacity)
                .zIndex(50)
            }
        }
        .onAppear {
            LgOrientationManager.ensurePortraitIfNeeded(source: "series_appear")
            let detailKey = LgImageCache.shared.cacheKeyPrefix(for: posterURL)
            env.completeDetailPushTimingReport(itemId: vm.seriesId, bodyBuildMs: 0, detailHeroKey: detailKey)
        }
        .onChange(of: env.presentedPlayback == nil) { isDismissed in
            if isDismissed {
                LgOrientationManager.ensurePortraitIfNeeded(source: "series_after_dismiss")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    LgOrientationManager.ensurePortraitIfNeeded(source: "series_after_dismiss_150ms")
                }
            }
        }
        .task(id: vm.seriesId) {
            pushTransitionSettled = false
            async let loadTask: Void = vm.ensureLoaded()
            try? await Task.sleep(nanoseconds: 320_000_000)
            await Task.yield()
            if !Task.isCancelled {
                pushTransitionSettled = true
            }
            await loadTask
            if !Task.isCancelled {
                let sorted = EpisodeNavigation.sortEpisodes(vm.allEpisodes)
                let action = SeriesEpisodePickerPolicy.resolvePrimaryAction(sorted)
                if let ep = action?.episode {
                    PlaybackPrewarmer.shared.prewarmDetail(
                        itemId: ep.id,
                        apiClient: env.apiClient,
                        sessionStore: env.sessionStore,
                        resumeTicks: ep.userData?.playbackPositionTicks ?? 0,
                        runTimeTicks: ep.runTimeTicks ?? 0
                    )
                }
            }
        }
        .defersSystemGestures(on: .bottom)
        .lgHideNavBarWithSwipeBack()
    }
}

