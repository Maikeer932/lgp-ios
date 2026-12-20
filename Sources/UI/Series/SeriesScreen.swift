import SwiftUI

struct SeriesEpisodeCellUi: Identifiable, Equatable {
    let id: String
    let numberText: String
    var title: String = ""
    var durationText: String = ""
    var overview: String = ""
    var isCurrent: Bool = false
    var isWatched: Bool = false
    var progressFraction: CGFloat = 0
    var imageURL: URL? = nil
    var placeholderColor: Color = Color(hex: 0x1A1D26)
}

/// 番剧页（1:1 照抄安卓 SeriesScreen.kt & §4.8，对应截图 04_series）。
struct SeriesScreenContent: View {
    let title: String
    let metaLine: String
    var communityRating: Double? = nil
    var criticRating: Double? = nil
    var officialRating: String? = nil
    let primaryButtonText: String
    var overview: String = ""
    var seasons: [(Int, String)] = []
    @State var selectedSeason: Int
    let episodes: [SeriesEpisodeCellUi]
    var stills: [DetailStillUi] = []
    var similarItems: [DetailSimilarUi] = []
    var infoPairs: [(String, String)] = []
    var showWatchTogether: Bool = false
    var isFavorite: Bool = false
    var isPlayed: Bool = false
    var posterURL: URL? = nil
    var ambientSampleURL: URL? = nil
    var heroFallbackColor: Color = LgColors.defaultHeroPlaceholder
    var posterAspectRatio: Double? = nil
    var containerWidth: CGFloat = 393
    var initialScrollAnchor: String? = nil

    var onBack: () -> Void = {}
    var onPrimaryPlay: () -> Void = {}
    var onWatchTogether: () -> Void = {}
    var onToggleFavorite: () -> Void = {}
    var onTogglePlayed: () -> Void = {}
    var onSelectSeason: ((Int) -> Void)? = nil
    var onEpisodeClick: (SeriesEpisodeCellUi) -> Void = { _ in }
    var onStillClick: (Int) -> Void = { _ in }
    var onSimilarClick: (DetailSimilarUi) -> Void = { _ in }
    var onSimilarPressDown: ((DetailSimilarUi) -> Void)? = nil

    @State private var descendingOrder = false
    @State private var inspectedEpisode: SeriesEpisodeCellUi? = nil
    @State private var scrollOffsetY: CGFloat = 0

    init(
        title: String,
        metaLine: String,
        communityRating: Double? = nil,
        criticRating: Double? = nil,
        officialRating: String? = nil,
        primaryButtonText: String,
        overview: String = "",
        seasons: [(Int, String)] = [],
        selectedSeason: Int = 1,
        episodes: [SeriesEpisodeCellUi] = [],
        stills: [DetailStillUi] = [],
        similarItems: [DetailSimilarUi] = [],
        infoPairs: [(String, String)] = [],
        showWatchTogether: Bool = false,
        isFavorite: Bool = false,
        isPlayed: Bool = false,
        posterURL: URL? = nil,
        ambientSampleURL: URL? = nil,
        heroFallbackColor: Color = LgColors.defaultHeroPlaceholder,
        posterAspectRatio: Double? = nil,
        containerWidth: CGFloat = 393,
        initialScrollAnchor: String? = nil,
        onBack: @escaping () -> Void = {},
        onPrimaryPlay: @escaping () -> Void = {},
        onWatchTogether: @escaping () -> Void = {},
        onToggleFavorite: @escaping () -> Void = {},
        onTogglePlayed: @escaping () -> Void = {},
        onSelectSeason: ((Int) -> Void)? = nil,
        onEpisodeClick: @escaping (SeriesEpisodeCellUi) -> Void = { _ in },
        onStillClick: @escaping (Int) -> Void = { _ in },
        onSimilarClick: @escaping (DetailSimilarUi) -> Void = { _ in },
        onSimilarPressDown: ((DetailSimilarUi) -> Void)? = nil
    ) {
        self.title = title
        self.metaLine = metaLine
        self.communityRating = communityRating
        self.criticRating = criticRating
        self.officialRating = officialRating
        self.primaryButtonText = primaryButtonText
        self.overview = overview
        self.seasons = seasons
        _selectedSeason = State(initialValue: selectedSeason)
        self.episodes = episodes
        self.stills = stills
        self.similarItems = similarItems
        self.infoPairs = infoPairs
        self.showWatchTogether = showWatchTogether
        self.isFavorite = isFavorite
        self.isPlayed = isPlayed
        self.posterURL = posterURL
        self.ambientSampleURL = ambientSampleURL
        self.heroFallbackColor = heroFallbackColor
        self.posterAspectRatio = posterAspectRatio
        self.containerWidth = containerWidth
        self.initialScrollAnchor = initialScrollAnchor
        self.onBack = onBack
        self.onPrimaryPlay = onPrimaryPlay
        self.onWatchTogether = onWatchTogether
        self.onToggleFavorite = onToggleFavorite
        self.onTogglePlayed = onTogglePlayed
        self.onSelectSeason = onSelectSeason
        self.onEpisodeClick = onEpisodeClick
        self.onStillClick = onStillClick
        self.onSimilarClick = onSimilarClick
        self.onSimilarPressDown = onSimilarPressDown
    }

    private var displayedEpisodes: [SeriesEpisodeCellUi] {
        descendingOrder ? episodes.reversed() : episodes
    }

    var body: some View {
        let pageWidth = containerWidth > 0 ? containerWidth : 393
        let estimatedHeight = pageWidth * (852.0 / 393.0)
        let isLandscapeHero = DetailLayoutPolicy.isLandscapeHero(posterAspectRatio: posterAspectRatio)
        let heroHeight = DetailLayoutPolicy.heroHeight(
            screenWidth: pageWidth,
            screenHeight: estimatedHeight,
            posterAspectRatio: posterAspectRatio
        )

        ZStack(alignment: .topLeading) {
            LgDetailDynamicAmbientBackground(sampleURL: ambientSampleURL ?? posterURL)

            LgDetailExtendedPosterBackdrop(
                posterURL: posterURL,
                heroHeight: heroHeight,
                isLandscapeCover: isLandscapeHero,
                width: pageWidth,
                scrollOffsetY: scrollOffsetY,
                fallbackColor: heroFallbackColor
            )

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    LgScrollViewOffsetObserver { rawY in
                        let scrolled = max(0, rawY)
                        if abs(scrolled - scrollOffsetY) >= 0.5 {
                            scrollOffsetY = scrolled
                        }
                    }
                    .frame(width: 0, height: 0)

                    // 头部信息 + 评分行 + 主播放胶囊 + 已看按钮
                    VStack(spacing: 0) {
                        Spacer().frame(height: heroHeight)

                        Text(title)
                            .lgTextStyle(LgType.detailTitle)
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                            .padding(.bottom, 8)

                        // 问题 G：评分行（珊瑚红星评分 + 番茄影评率 + 细框分级标，1:1 照抄安卓 SeriesScreen.kt 749-802 行）
                        let hasStar = (communityRating ?? 0) > 0
                        let hasCritic = (criticRating ?? 0) > 0
                        let trimmedOfficial = officialRating?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let hasOfficial = !trimmedOfficial.isEmpty
                        if hasStar || hasCritic || hasOfficial {
                            HStack(spacing: 12) {
                                if let rating = communityRating, rating > 0 {
                                    HStack(spacing: 4) {
                                        Text("★")
                                            .lgTextStyle(LgType.footnote)
                                            .foregroundColor(LgColors.ratingStarCoral)
                                        Text(String(format: "%.1f", rating))
                                            .lgTextStyle(LgType.footnote.withWeight(.semibold), tabularNums: true)
                                            .foregroundColor(Color.white.opacity(0.92))
                                    }
                                }
                                if let critic = criticRating, critic > 0 {
                                    HStack(spacing: 4) {
                                        Text("🍅")
                                            .lgTextStyle(LgType.caption1)
                                        Text("\(Int(critic.rounded()))%")
                                            .lgTextStyle(LgType.footnote.withWeight(.semibold), tabularNums: true)
                                            .foregroundColor(Color.white.opacity(0.92))
                                    }
                                }
                                if hasOfficial {
                                    Text(trimmedOfficial)
                                        .lgTextStyle(LgType.caption1.withWeight(.medium), tabularNums: true)
                                        .foregroundColor(Color.white.opacity(0.90))
                                        .lineLimit(1)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                .strokeBorder(Color.white.opacity(0.45), lineWidth: 0.8)
                                        }
                                }
                            }
                            .padding(.bottom, 6)
                        }

                        Text(metaLine)
                            .lgTextStyle(LgType.footnote, tabularNums: true)
                            .foregroundColor(Color.white.opacity(0.84))
                            .padding(.bottom, 16)

                        HStack(spacing: 8) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Text(primaryButtonText)
                                .lgTextStyle(LgType.subhead.withWeight(.semibold), tabularNums: true)
                                .lineLimit(1)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 52)
                        .background(
                            Capsule(style: .continuous)
                                .fill(LgLiquidGlassDefaults.prominentFill)
                        )
                        .clipShape(Capsule(style: .continuous))
                        .lgLiquidGlassButton(
                            shape: Capsule(style: .continuous),
                            fill: LgLiquidGlassDefaults.clearFill,
                            rim: 1.15,
                            useMaterial: true,
                            action: onPrimaryPlay
                        )
                        .accessibilityIdentifier("detail_play_button")
                        .padding(.horizontal, 22)

                        // P5：与电影详情页 1:1 一致的操作行（一起看 → 收藏 → 已看，等宽均分、水平 36pt 对齐）
                        LgGlassContainer(spacing: 8) {
                            HStack(spacing: 8) {
                                if showWatchTogether {
                                    seriesActionPill(title: "一起看", systemImage: "person.2", activeColor: nil, action: onWatchTogether)
                                }
                                seriesActionPill(
                                    title: isFavorite ? "已收藏" : "收藏",
                                    systemImage: isFavorite ? "heart.fill" : "heart",
                                    activeColor: isFavorite ? LgColors.favoritePink : nil,
                                    action: onToggleFavorite
                                )
                                seriesActionPill(
                                    title: "已看",
                                    systemImage: "checkmark",
                                    activeColor: isPlayed ? LgColors.success : nil,
                                    action: onTogglePlayed
                                )
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, 10)
                    }

                    if !overview.isEmpty {
                        Text(overview)
                            .lgTextStyle(LgType.detailMeta)
                            .foregroundColor(Color.white.opacity(0.84))
                            .padding(.horizontal, 16)
                            .padding(.top, 16)
                    }

                    // 剧集区
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("剧集")
                                    .lgTextStyle(LgType.detailSectionTitle)
                                    .foregroundColor(LgColors.label)
                                Text("\(episodes.count) 集")
                                    .lgTextStyle(LgType.footnote, tabularNums: true)
                                    .foregroundColor(LgColors.label2)
                            }
                            Spacer()
                            Text(descendingOrder ? "↓ 倒序" : "↑ 正序")
                                .lgTextStyle(LgType.footnote.withWeight(.medium))
                                .foregroundColor(LgColors.label)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .frame(minHeight: 44)
                                .lgLiquidGlassButton(
                                    shape: Capsule(style: .continuous),
                                    fill: LgLiquidGlassDefaults.clearFill,
                                    useMaterial: false
                                ) {
                                    descendingOrder.toggle()
                                }
                        }
                        .padding(.horizontal, 16)

                        if seasons.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(seasons, id: \.0) { seasonNum, label in
                                        let selected = seasonNum == selectedSeason
                                        Text(label)
                                            .lgTextStyle(LgType.footnote.withWeight(selected ? .semibold : .regular))
                                            .foregroundColor(selected ? .white : LgColors.label2)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 7)
                                            .frame(minHeight: 44)
                                            .lgLiquidGlassButton(
                                                shape: Capsule(style: .continuous),
                                                fill: selected ? LgLiquidGlassDefaults.prominentFill : LgLiquidGlassDefaults.clearFill,
                                                useMaterial: false
                                            ) {
                                                selectedSeason = seasonNum
                                                onSelectSeason?(seasonNum)
                                            }
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(displayedEpisodes) { ep in
                                    VStack(alignment: .leading, spacing: 0) {
                                        ZStack(alignment: .bottomLeading) {
                                            Rectangle()
                                                .fill(ep.placeholderColor)
                                                .overlay {
                                                    if let url = ep.imageURL {
                                                        LgCachedImage(url: url, contentMode: .fill)
                                                    }
                                                }
                                                .frame(width: 240, height: 135)
                                                .clipped()

                                            LinearGradient(
                                                colors: [.clear, Color.black.opacity(0.75)],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                            .frame(height: 48)

                                            HStack {
                                                Text("第 \(ep.numberText) 集")
                                                    .lgTextStyle(LgType.caption1.withWeight(.semibold), tabularNums: true)
                                                    .foregroundColor(.white)
                                                Spacer()
                                                if ep.isWatched {
                                                    Text("✓ 已看")
                                                        .lgTextStyle(LgType.caption1)
                                                        .foregroundColor(Color.white.opacity(0.85))
                                                } else if !ep.durationText.isEmpty {
                                                    Text(ep.durationText)
                                                        .lgTextStyle(LgType.caption1, tabularNums: true)
                                                        .foregroundColor(Color.white.opacity(0.85))
                                                }
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.bottom, 8)

                                            if ep.progressFraction > 0 {
                                                ZStack(alignment: .leading) {
                                                    Rectangle().fill(Color.white.opacity(0.18))
                                                    Rectangle().fill(Color.white).frame(width: 240 * min(max(ep.progressFraction, 0), 1))
                                                }
                                                .frame(width: 240, height: 3)
                                            }
                                        }
                                        .clipShape(LgShapes.m)
                                        .overlay {
                                            LgShapes.m.strokeBorder(
                                                ep.isCurrent ? Color.white.opacity(0.72) : Color.white.opacity(0.10),
                                                lineWidth: ep.isCurrent ? 1.5 : 1.0
                                            )
                                        }

                                        Spacer().frame(height: 8)
                                        Text(ep.title.isEmpty ? "第 \(ep.numberText) 集" : ep.title)
                                            .lgTextStyle(LgType.body.withWeight(.semibold))
                                            .foregroundColor(LgColors.label.opacity(ep.isWatched ? 0.65 : 1.0))
                                            .lineLimit(1)

                                        if !ep.overview.isEmpty {
                                            Spacer().frame(height: 3)
                                            Text(ep.overview)
                                                .lgTextStyle(LgType.caption1)
                                                .foregroundColor(LgColors.label2)
                                                .lineLimit(2)
                                        }
                                    }
                                    .frame(width: 240)
                                    .lgPressScale { onEpisodeClick(ep) }
                                    .simultaneousGesture(
                                        LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                                            LgHaptics.perform(.longPress)
                                            inspectedEpisode = ep
                                        }
                                    )
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.top, 24)

                    // 问题 G：艺术图（剧照大图横向滚动，1:1 照抄安卓 SeriesScreen.kt 1227-1266 行）
                    if !stills.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("艺术图")
                                .lgTextStyle(LgType.detailSectionTitle)
                                .foregroundColor(LgColors.label)
                                .padding(.horizontal, 16)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(stills) { still in
                                        Rectangle()
                                            .fill(still.placeholderColor)
                                            .overlay {
                                                if let url = still.thumbURL {
                                                    LgCachedImage(url: url, contentMode: .fill)
                                                }
                                            }
                                            .frame(width: 248, height: 139.5)
                                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                            .lgPressScale { onStillClick(still.index) }
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                        .padding(.top, 24)
                        .id("series_stills")
                    }

                    // 问题 G：类似作品（横向竖版海报，1:1 照抄安卓 SeriesScreen.kt 1268-1329 行）
                    if !similarItems.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("类似作品")
                                .lgTextStyle(LgType.detailSectionTitle)
                                .foregroundColor(LgColors.label)
                                .padding(.horizontal, 16)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .top, spacing: 12) {
                                    ForEach(similarItems) { sim in
                                        VStack(alignment: .leading, spacing: 6) {
                                            Rectangle()
                                                .fill(sim.placeholderColor)
                                                .overlay {
                                                    if let url = sim.imageURL {
                                                        LgCachedImage(url: url, contentMode: .fill)
                                                    }
                                                }
                                                .frame(width: 114, height: 114 / 0.68)
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                            Text(sim.title)
                                                .lgTextStyle(LgType.caption1.withWeight(.medium))
                                                .foregroundColor(LgColors.label)
                                                .lineLimit(1)

                                            if !sim.year.isEmpty {
                                                Text(sim.year)
                                                    .lgTextStyle(LgType.caption2, tabularNums: true)
                                                    .foregroundColor(LgColors.label2)
                                                    .lineLimit(1)
                                            }
                                        }
                                        .frame(width: 114)
                                        .lgPressScale(onPressDown: { onSimilarPressDown?(sim) }) {
                                            onSimilarClick(sim)
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                        .padding(.top, 24)
                        .id("series_similar")
                    }

                    // 问题 G：影片信息（两列紧凑无毛玻璃哑光表，1:1 照抄安卓 SeriesScreen.kt 1331-1375 行）
                    if !infoPairs.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("影片信息")
                                .lgTextStyle(LgType.detailSectionTitle)
                                .foregroundColor(LgColors.label)

                            let rows: [[(String, String)]] = stride(from: 0, to: infoPairs.count, by: 2).map { i in
                                Array(infoPairs[i..<min(i + 2, infoPairs.count)])
                            }
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(Array(rows.enumerated()), id: \.offset) { _, rowPairs in
                                    HStack(alignment: .top, spacing: 12) {
                                        ForEach(Array(rowPairs.enumerated()), id: \.offset) { _, pair in
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(pair.0)
                                                    .lgTextStyle(LgType.caption2)
                                                    .foregroundColor(LgColors.label3)
                                                Text(pair.1)
                                                    .lgTextStyle(LgType.footnote, tabularNums: true)
                                                    .foregroundColor(LgColors.label)
                                                    .lineLimit(2)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        if rowPairs.count == 1 {
                                            Spacer().frame(maxWidth: .infinity)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.04))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 24)
                        .id("series_info")
                    }
                }
                .frame(width: pageWidth, alignment: .leading)
                .padding(.bottom, 40)
                }
                .onAppear {
                    if let anchor = initialScrollAnchor {
                        DispatchQueue.main.async {
                            proxy.scrollTo(anchor, anchor: .bottom)
                        }
                    }
                }
            }

            LgLiquidGlassIconButton(
                systemName: "chevron.left",
                size: 44,
                iconSize: 20,
                iconTint: .white,
                darkScrim: true,
                useMaterial: false,
                action: onBack
            )
            .padding(.leading, 16)
            .padding(.top, 10)

            LgBottomSheet(
                isPresented: Binding(
                    get: { inspectedEpisode != nil },
                    set: { if !$0 { inspectedEpisode = nil } }
                ),
                title: inspectedEpisode.map { ep in
                    ep.title.isEmpty ? "第 \(ep.numberText) 集" : "第 \(ep.numberText) 集 · \(ep.title)"
                } ?? "分集简介",
                initialDetent: .half
            ) {
                if let ep = inspectedEpisode {
                    VStack(alignment: .leading, spacing: 14) {
                        if !ep.durationText.isEmpty {
                            Text("时长 \(ep.durationText)")
                                .lgTextStyle(LgType.footnote, tabularNums: true)
                                .foregroundColor(LgColors.label2)
                        }
                        Text(ep.overview.isEmpty ? "暂无分集简介" : ep.overview)
                            .lgTextStyle(LgType.body)
                            .foregroundColor(Color.white.opacity(0.88))
                        LgPrimaryButton(title: "播放这一集") {
                            let target = ep
                            inspectedEpisode = nil
                            onEpisodeClick(target)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
        }
        .coordinateSpace(name: "seriesScrollSpace")
    }

    private func seriesActionPill(title: String, systemImage: String, activeColor: Color?, action: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .medium))
            Text(title)
                .lgTextStyle(LgType.footnote.withWeight(.medium))
                .lineLimit(1)
        }
        .foregroundColor(activeColor ?? Color.white.opacity(0.92))
        .frame(maxWidth: .infinity)
        .frame(minHeight: 44)
        .lgLiquidGlassButton(
            shape: Capsule(style: .continuous),
            fill: activeColor?.opacity(0.18) ?? LgLiquidGlassDefaults.clearFill,
            useMaterial: false,
            action: action
        )
    }
}
