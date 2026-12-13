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
    let primaryButtonText: String
    var overview: String = ""
    var seasons: [(Int, String)] = []
    @State var selectedSeason: Int
    let episodes: [SeriesEpisodeCellUi]
    var isPlayed: Bool = false
    var posterURL: URL? = nil
    var ambientSampleURL: URL? = nil
    var posterAspectRatio: Double? = nil

    var onBack: () -> Void = {}
    var onPrimaryPlay: () -> Void = {}
    var onTogglePlayed: () -> Void = {}
    var onSelectSeason: ((Int) -> Void)? = nil
    var onEpisodeClick: (SeriesEpisodeCellUi) -> Void = { _ in }

    @State private var descendingOrder = false
    @State private var inspectedEpisode: SeriesEpisodeCellUi? = nil
    @State private var scrollOffsetY: CGFloat = 0
    @State private var containerSize: CGSize = .zero

    init(
        title: String,
        metaLine: String,
        primaryButtonText: String,
        overview: String = "",
        seasons: [(Int, String)] = [],
        selectedSeason: Int = 1,
        episodes: [SeriesEpisodeCellUi] = [],
        isPlayed: Bool = false,
        posterURL: URL? = nil,
        ambientSampleURL: URL? = nil,
        posterAspectRatio: Double? = nil,
        onBack: @escaping () -> Void = {},
        onPrimaryPlay: @escaping () -> Void = {},
        onTogglePlayed: @escaping () -> Void = {},
        onSelectSeason: ((Int) -> Void)? = nil,
        onEpisodeClick: @escaping (SeriesEpisodeCellUi) -> Void = { _ in }
    ) {
        self.title = title
        self.metaLine = metaLine
        self.primaryButtonText = primaryButtonText
        self.overview = overview
        self.seasons = seasons
        _selectedSeason = State(initialValue: selectedSeason)
        self.episodes = episodes
        self.isPlayed = isPlayed
        self.posterURL = posterURL
        self.ambientSampleURL = ambientSampleURL
        self.posterAspectRatio = posterAspectRatio
        self.onBack = onBack
        self.onPrimaryPlay = onPrimaryPlay
        self.onTogglePlayed = onTogglePlayed
        self.onSelectSeason = onSelectSeason
        self.onEpisodeClick = onEpisodeClick
    }

    private var displayedEpisodes: [SeriesEpisodeCellUi] {
        descendingOrder ? episodes.reversed() : episodes
    }

    var body: some View {
        let containerW = containerSize.width
        let containerH = containerSize.height
        let isLandscapeHero = DetailLayoutPolicy.isLandscapeHero(posterAspectRatio: posterAspectRatio)
        let heroHeight = DetailLayoutPolicy.heroHeight(
            screenWidth: containerW,
            screenHeight: containerH,
            posterAspectRatio: posterAspectRatio
        )

        ZStack(alignment: .topLeading) {
            LgDetailDynamicAmbientBackground(sampleURL: ambientSampleURL ?? posterURL)

            if posterURL != nil {
                LgDetailExtendedPosterBackdrop(
                    posterURL: posterURL,
                    heroHeight: heroHeight,
                    isLandscapeCover: isLandscapeHero,
                    width: containerW,
                    scrollOffsetY: scrollOffsetY
                )
            }

            ZStack {
                ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    LgScrollViewOffsetObserver { rawY in
                        let scrolled = max(0, rawY)
                        if abs(scrolled - scrollOffsetY) >= 0.5 {
                            scrollOffsetY = scrolled
                        }
                    }
                    .frame(width: 0, height: 0)

                    // 头部信息 + 主播放胶囊 + 已看按钮
                    VStack(spacing: 0) {
                        Spacer().frame(height: heroHeight)

                        Text(title)
                            .lgTextStyle(LgType.detailTitle)
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                            .padding(.bottom, 8)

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
                        .frame(height: 48)
                        .lgLiquidGlassButton(
                            shape: RoundedRectangle(cornerRadius: 24, style: .continuous),
                            fill: LgLiquidGlassDefaults.prominentFill,
                            rim: 1.1,
                            useMaterial: false,
                            action: onPrimaryPlay
                        )
                        .accessibilityIdentifier("detail_play_button")
                        .padding(.horizontal, 36)

                        HStack(spacing: 6) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .medium))
                            Text("已看")
                                .lgTextStyle(LgType.footnote.withWeight(.medium))
                        }
                        .foregroundColor(isPlayed ? LgColors.success : Color.white.opacity(0.92))
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .lgLiquidGlassButton(
                            shape: Capsule(style: .continuous),
                            fill: isPlayed ? LgColors.success.opacity(0.18) : LgLiquidGlassDefaults.clearFill,
                            useMaterial: false,
                            action: onTogglePlayed
                        )
                        .padding(.horizontal, 36)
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
                            HStack(spacing: 10) {
                                ForEach(seasons, id: \.0) { seasonNum, label in
                                    let selected = seasonNum == selectedSeason
                                    Text(label)
                                        .lgTextStyle(LgType.footnote.withWeight(selected ? .semibold : .regular))
                                        .foregroundColor(selected ? .white : LgColors.label2)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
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
                }
                .frame(width: containerW > 0 ? containerW : nil, alignment: .leading)
                .padding(.bottom, 40)
            }
            }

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
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        if geo.size.width > 0 && geo.size.height > 0 { containerSize = geo.size }
                    }
                    .onChange(of: geo.size) { newSize in
                        if newSize.width > 0 && newSize.height > 0 && newSize != containerSize {
                            containerSize = newSize
                        }
                    }
            }
        }
        .coordinateSpace(name: "seriesScrollSpace")
        .preferredColorScheme(.dark)
    }
}
