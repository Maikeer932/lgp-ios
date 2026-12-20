import SwiftUI

struct DetailCastUi: Identifiable, Equatable {
    let id: String
    let name: String
    let role: String
    var isDirector: Bool = false
    var imageURL: URL? = nil
    var placeholderColor: Color = LgColors.defaultCardPlaceholder
}

struct DetailStillUi: Identifiable, Equatable {
    var id: Int { index }
    let index: Int
    var thumbURL: URL? = nil
    var fullURL: URL? = nil
    var placeholderColor: Color = LgColors.defaultArtPlaceholder
}

struct DetailSimilarUi: Identifiable, Equatable {
    let id: String
    let title: String
    var year: String = ""
    var rating: String? = nil
    var imageURL: URL? = nil
    var placeholderColor: Color = LgColors.defaultCardPlaceholder
}

struct DetailInfoPairUi: Identifiable, Equatable {
    var id: String { "\(leftLabel)-\(rightLabel ?? "")" }
    let leftLabel: String
    let leftValue: String
    let rightLabel: String?
    let rightValue: String?
}

struct DetailInfoRowUi: Identifiable, Equatable {
    var id: String { label }
    let label: String
    let value: String
}

struct DetailInfoTableUi: Equatable {
    var pairs: [DetailInfoPairUi] = []
    var fullRows: [DetailInfoRowUi] = []
    var isEmpty: Bool { pairs.isEmpty && fullRows.isEmpty }
}

/// 详情页头图区域类型标签策略（照抄安卓 DetailScreen.kt 1053-1060 行：最多显示前 4 个）。
enum DetailHeroGenrePolicy {
    static let maxVisibleCount = 4

    static func visibleGenres(_ genres: [String]) -> [String] {
        Array(genres.prefix(maxVisibleCount))
    }
}

/// iOS 16 原生居中流式布局（用于详情页类型标签自动换行，避免单行挤成竖条）。
struct LgCenteredFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 6

    struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        let limit = maxWidth.isFinite && maxWidth > 0 ? maxWidth : 0
        var rows: [Row] = []
        var current = Row()
        for (idx, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: limit > 0 ? limit : nil, height: nil))
            let addedWidth = current.indices.isEmpty ? size.width : (horizontalSpacing + size.width)
            if limit > 0 && !current.indices.isEmpty && current.width + addedWidth > limit {
                rows.append(current)
                current = Row(indices: [idx], width: size.width, height: size.height)
            } else {
                current.indices.append(idx)
                current.width += addedWidth
                current.height = max(current.height, size.height)
            }
        }
        if !current.indices.isEmpty {
            rows.append(current)
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 0
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let totalHeight = rows.enumerated().reduce(CGFloat(0)) { acc, pair in
            acc + pair.element.height + (pair.offset > 0 ? verticalSpacing : 0)
        }
        let maxRowWidth = rows.map(\.width).max() ?? 0
        return CGSize(width: maxWidth > 0 ? min(maxWidth, maxRowWidth) : maxRowWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX + max(0, (bounds.width - row.width) / 2)
            for idx in row.indices {
                let subview = subviews[idx]
                let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                let itemY = y + (row.height - size.height) / 2
                subview.place(at: CGPoint(x: x, y: itemY), proposal: ProposedViewSize(size))
                x += size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }
}

/// 详情页主内容（1:1 照抄安卓 DetailScreen.kt & §4.7，对应 03_detail_* 与 03b_detail_minimal）。
struct DetailScreenContent: View {
    let title: String
    var logoSpacedTitle: String? = nil
    var code: String? = nil
    var date: String? = nil
    var duration: String? = nil
    var techSummary: String? = nil
    var communityRating: Double? = nil
    var criticRating: Double? = nil
    var officialRating: String? = nil
    var genres: [String] = []
    var playButtonText: String = "播放"
    var progressFraction: CGFloat = 0
    var canPlay: Bool = true
    var showWatchTogether: Bool = false
    var isFavorite: Bool = false
    var isPlayed: Bool = false
    var overview: String = ""
    var cast: [DetailCastUi] = []
    var stills: [DetailStillUi] = []
    var similarItems: [DetailSimilarUi] = []
    var infoTable: DetailInfoTableUi = DetailInfoTableUi()
    var posterURL: URL? = nil
    var ambientSampleURL: URL? = nil
    var heroFallbackColor: Color = LgColors.defaultHeroPlaceholder
    var posterAspectRatio: Double? = nil
    var containerWidth: CGFloat = 393
    var initialScrollAnchor: String? = nil

    var onBack: () -> Void = {}
    var onPlay: () -> Void = {}
    var onWatchTogether: () -> Void = {}
    var onToggleFavorite: () -> Void = {}
    var onTogglePlayed: () -> Void = {}
    var onRefreshMetadata: (() -> Void)? = nil
    var onGenreClick: (String) -> Void = { _ in }
    var onStudioClick: (String) -> Void = { _ in }
    var onCastClick: (DetailCastUi) -> Void = { _ in }
    var onStillClick: (Int) -> Void = { _ in }
    var onSimilarClick: (DetailSimilarUi) -> Void = { _ in }
    var onCopyCode: ((String) -> Void)? = nil

    @State private var overviewExpanded = false
    @State private var showMoreSheet = false
    @State private var scrollOffsetY: CGFloat = 0
    @State private var lastRawScrollMinY: CGFloat = 0
    @State private var scrollPrefCallbackCount: Int = 0

    private var metaLine2: String {
        var parts: [String] = []
        if let duration, !duration.isEmpty { parts.append(duration) }
        if let date, !date.isEmpty { parts.append(date) }
        if let techSummary, !techSummary.isEmpty { parts.append(techSummary) }
        return parts.joined(separator: "  ")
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

        ZStack(alignment: .top) {
            LgDetailDynamicAmbientBackground(sampleURL: ambientSampleURL ?? posterURL)

            LgDetailExtendedPosterBackdrop(
                posterURL: posterURL,
                heroHeight: heroHeight,
                isLandscapeCover: isLandscapeHero,
                width: pageWidth,
                scrollOffsetY: scrollOffsetY,
                rawScrollMinY: lastRawScrollMinY,
                scrollCallbackCount: scrollPrefCallbackCount,
                fallbackColor: heroFallbackColor
            )

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 0) {
                        // 通过 UIScrollView KVO 监听真实滚动偏移（替代 PreferenceKey）
                        LgScrollViewOffsetObserver { rawY in
                            lastRawScrollMinY = rawY
                            scrollPrefCallbackCount += 1
                            let scrolled = max(0, rawY)
                            if abs(scrolled - scrollOffsetY) >= 0.5 {
                                scrollOffsetY = scrolled
                            }
                        }
                        .frame(width: 0, height: 0)

                        // 头图占位 + 标题 + 信息行 + 播放胶囊 + 操作行
                        heroAndHeaderSection(heroHeight: heroHeight, pageWidth: pageWidth)
                            .id("hero")

                        // 简介
                        if !overview.isEmpty {
                            Text(overview)
                                .lgTextStyle(LgType.detailMeta)
                                .foregroundColor(Color.white.opacity(0.84))
                                .lineLimit(overviewExpanded ? nil : 3)
                                .padding(.horizontal, 16)
                                .padding(.top, 14)
                                .onTapGesture { overviewExpanded.toggle() }
                                .id("overview")
                        }

                        // 演职人员
                        if !cast.isEmpty {
                            castSection
                                .padding(.top, 24)
                                .id("cast")
                        }

                        // 艺术图
                        if !stills.isEmpty {
                            stillsSection
                                .padding(.top, 24)
                                .id("stills")
                        }

                        // 类似作品
                        if !similarItems.isEmpty {
                            similarSection
                                .padding(.top, 24)
                                .id("similar")
                        }

                        // 影片信息
                        if !infoTable.isEmpty {
                            infoTableSection
                                .padding(.top, 24)
                                .id("info")
                        }
                    }
                    .frame(width: pageWidth, alignment: .leading)
                    .padding(.bottom, 48)
                }
                .onAppear {
                    if let anchor = initialScrollAnchor {
                        DispatchQueue.main.async {
                            proxy.scrollTo(anchor, anchor: .top)
                        }
                    }
                }
            }

            // 顶部悬浮返回与更多圆钮
            HStack {
                LgLiquidGlassIconButton(
                    systemName: "chevron.left",
                    size: 44,
                    iconSize: 20,
                    iconTint: .white,
                    darkScrim: true,
                    useMaterial: false,
                    action: onBack
                )
                .accessibilityIdentifier("detail_back_button")
                Spacer()
                LgLiquidGlassIconButton(
                    systemName: "ellipsis",
                    size: 44,
                    iconSize: 20,
                    iconTint: .white,
                    darkScrim: true,
                    useMaterial: false,
                    action: { showMoreSheet = true }
                )
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            LgBottomSheet(isPresented: $showMoreSheet, title: "更多操作", initialDetent: .half) {
                LgGroupedSection {
                    LgGroupedRow(
                        title: isFavorite ? "取消收藏" : "加入收藏",
                        leadingSystemImage: isFavorite ? "heart.fill" : "heart",
                        onClick: {
                            showMoreSheet = false
                            onToggleFavorite()
                        }
                    )
                    LgGroupedRow(
                        title: isPlayed ? "标记为未看" : "标记为已看",
                        leadingSystemImage: isPlayed ? "checkmark.circle.fill" : "checkmark.circle",
                        onClick: {
                            showMoreSheet = false
                            onTogglePlayed()
                        }
                    )
                    if let code, !code.isEmpty {
                        LgGroupedRow(title: "复制番号（\(code)）", leadingSystemImage: "doc.on.doc", onClick: {
                            UIPasteboard.general.string = code
                            showMoreSheet = false
                        })
                    }
                    LgGroupedRow(
                        title: "复制片名",
                        leadingSystemImage: "text.quote",
                        showDivider: onRefreshMetadata != nil,
                        onClick: {
                            UIPasteboard.general.string = title
                            showMoreSheet = false
                        }
                    )
                    if let onRefreshMetadata {
                        LgGroupedRow(
                            title: "刷新详情信息",
                            leadingSystemImage: "arrow.clockwise",
                            showDivider: false,
                            onClick: {
                                showMoreSheet = false
                                onRefreshMetadata()
                            }
                        )
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .coordinateSpace(name: "detailScrollSpace")
    }

    private func heroAndHeaderSection(heroHeight: CGFloat, pageWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: heroHeight)

                // 片名
                Text(logoSpacedTitle ?? title)
                    .lgTextStyle(logoSpacedTitle != nil ? LgType.displayMedium : LgType.detailTitle)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .shadow(color: Color.black.opacity(0.55), radius: 6, x: 0, y: 2)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 10)
            }

            // 第 1 行：星级评分 + 番茄影评率 + 分级细框 + 番号小框（均无时不显示）
            let hasStar = (communityRating ?? 0) > 0
            let hasCritic = (criticRating ?? 0) > 0
            let trimmedOfficial = officialRating?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let hasOfficial = !trimmedOfficial.isEmpty
            let hasCode = !(code?.isEmpty ?? true)
            if hasStar || hasCritic || hasOfficial || hasCode {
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
                    if let code, !code.isEmpty {
                        Text(code)
                            .lgTextStyle(LgType.caption1.withWeight(.medium), tabularNums: true)
                            .foregroundColor(Color.white.opacity(0.90))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .overlay {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.45), lineWidth: 0.8)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                copyCodeToClipboard(code)
                            }
                            .simultaneousGesture(
                                LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                                    copyCodeToClipboard(code)
                                }
                            )
                    }
                }
                .padding(.bottom, 8)
            }

            // 第 2 行：时长 / 日期 / 技术规格
            if !metaLine2.isEmpty {
                Text(metaLine2)
                    .lgTextStyle(LgType.footnote, tabularNums: true)
                    .foregroundColor(Color.white.opacity(0.84))
                    .lineLimit(1)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 10)
            }

            // 第 3 行：类型胶囊（最多前 4 个 + 自动居中换行）
            let visibleGenres = DetailHeroGenrePolicy.visibleGenres(genres)
            if !visibleGenres.isEmpty {
                LgCenteredFlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
                    ForEach(visibleGenres, id: \.self) { g in
                        Text(g)
                            .lgTextStyle(LgType.caption1.withWeight(.medium))
                            .foregroundColor(Color.white.opacity(0.94))
                            .lineLimit(1)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.11))
                            .clipShape(Capsule(style: .continuous))
                            .overlay {
                                Capsule(style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                            }
                            .onTapGesture { onGenreClick(g) }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 14)
            }

            // 主播放胶囊（S7：进度线内嵌胶囊底部并由 Capsule 裁剪，主按钮采用同套液态玻璃材质 + 亮膜提亮，绝不发灰）
            if canPlay {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                    Text(playButtonText)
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
                .overlay(alignment: .bottomLeading) {
                    if progressFraction > 0.01 {
                        GeometryReader { geo in
                            Rectangle()
                                .fill(Color.white.opacity(0.55))
                                .frame(
                                    width: max(0, geo.size.width * min(max(progressFraction, 0), 1)),
                                    height: 2.5
                                )
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        }
                        .allowsHitTesting(false)
                    }
                }
                .clipShape(Capsule(style: .continuous))
                .lgLiquidGlassButton(
                    shape: Capsule(style: .continuous),
                    fill: LgLiquidGlassDefaults.clearFill,
                    rim: 1.15,
                    useMaterial: true,
                    action: onPlay
                )
                .accessibilityIdentifier("detail_play_button")
                .padding(.horizontal, 22)
            }

            // 操作行：一起看 → 收藏 → 已看
            LgGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if showWatchTogether {
                        actionPill(title: "一起看", systemImage: "person.2", activeColor: nil, action: onWatchTogether)
                    }
                    actionPill(
                        title: isFavorite ? "已收藏" : "收藏",
                        systemImage: isFavorite ? "heart.fill" : "heart",
                        activeColor: isFavorite ? LgColors.favoritePink : nil,
                        action: onToggleFavorite
                    )
                    actionPill(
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
    }

    private func copyCodeToClipboard(_ code: String) {
        UIPasteboard.general.string = code
        LgHaptics.perform(.tick)
        onCopyCode?(code)
    }

    private func actionPill(title: String, systemImage: String, activeColor: Color?, action: @escaping () -> Void) -> some View {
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
            rim: activeColor != nil ? 0.6 : 1.0,
            useMaterial: false,
            action: action
        )
        .overlay {
            if let activeColor {
                Capsule(style: .continuous)
                    .strokeBorder(activeColor.opacity(0.56), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    private var castSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("演职人员")
                .lgTextStyle(LgType.detailSectionTitle)
                .foregroundColor(LgColors.label)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(cast) { person in
                        VStack(alignment: .leading, spacing: 0) {
                            ZStack {
                                Rectangle().fill(person.placeholderColor)
                                if let url = person.imageURL {
                                    LgCachedImage(url: url, contentMode: .fill)
                                } else {
                                    Text(String(person.name.prefix(1)))
                                        .font(.system(size: 24, weight: .semibold))
                                        .foregroundColor(Color.white.opacity(0.85))
                                }
                            }
                            .frame(width: 78, height: 78)
                            .clipShape(LgShapes.m)

                            Spacer().frame(height: 6)
                            Text(person.name)
                                .lgTextStyle(LgType.footnote.withWeight(.medium))
                                .foregroundColor(Color.white.opacity(0.92))
                                .lineLimit(1)
                            Text(person.role)
                                .lgTextStyle(LgType.caption1)
                                .foregroundColor(Color.white.opacity(0.48))
                                .lineLimit(1)
                        }
                        .frame(width: 78)
                        .lgPressScale { onCastClick(person) }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var stillsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("艺术图")
                .lgTextStyle(LgType.detailSectionTitle)
                .foregroundColor(LgColors.label)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(Array(stills.enumerated()), id: \.element.id) { idx, still in
                        ZStack {
                            Rectangle().fill(still.placeholderColor)
                            if let url = still.thumbURL {
                                LgCachedImage(url: url, contentMode: .fill)
                            }
                        }
                        .frame(width: 186, height: 108)
                        .clipShape(LgShapes.m)
                        .lgPressScale { onStillClick(idx) }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var similarSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("类似作品")
                .lgTextStyle(LgType.detailSectionTitle)
                .foregroundColor(LgColors.label)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 10) {
                    ForEach(similarItems) { sim in
                        VStack(alignment: .leading, spacing: 0) {
                            ZStack(alignment: .bottomTrailing) {
                                Rectangle()
                                    .fill(sim.placeholderColor)
                                    .overlay {
                                        if let url = sim.imageURL {
                                            LgCachedImage(url: url, contentMode: .fill)
                                        }
                                    }
                                    .frame(width: 106, height: 158)
                                    .clipped()

                                if let rating = sim.rating, !rating.isEmpty {
                                    Text(rating)
                                        .lgTextStyle(LgType.caption2.withWeight(.semibold), tabularNums: true)
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.black.opacity(0.62))
                                        .clipShape(LgShapes.xs)
                                        .padding(6)
                                }
                            }
                            .clipShape(LgShapes.s)

                            Spacer().frame(height: 6)
                            Text(sim.title)
                                .lgTextStyle(LgType.caption1.withWeight(.medium))
                                .foregroundColor(LgColors.label)
                                .lineLimit(1)
                            if !sim.year.isEmpty {
                                Spacer().frame(height: 2)
                                Text(sim.year)
                                    .lgTextStyle(LgType.caption2, tabularNums: true)
                                    .foregroundColor(Color.white.opacity(0.48))
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: 106)
                        .lgPressScale { onSimilarClick(sim) }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var infoTableSection: some View {
        let dividerColor = Color.white.opacity(0.08)
        return VStack(alignment: .leading, spacing: 12) {
            Text("影片信息")
                .lgTextStyle(LgType.detailSectionTitle)
                .foregroundColor(LgColors.label)

            VStack(spacing: 0) {
                ForEach(Array(infoTable.pairs.enumerated()), id: \.element.id) { idx, pair in
                    HStack(alignment: .top, spacing: 0) {
                        infoCell(label: pair.leftLabel, value: pair.leftValue)
                        if let rl = pair.rightLabel, let rv = pair.rightValue {
                            Rectangle()
                                .fill(dividerColor)
                                .frame(width: 0.5)
                            infoCell(label: rl, value: rv)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if idx < infoTable.pairs.count - 1 || !infoTable.fullRows.isEmpty {
                        Rectangle().fill(dividerColor).frame(height: 0.5)
                    }
                }

                ForEach(Array(infoTable.fullRows.enumerated()), id: \.element.id) { idx, row in
                    infoFullRow(row: row)
                    if idx < infoTable.fullRows.count - 1 {
                        Rectangle().fill(dividerColor).frame(height: 0.5)
                    }
                }
            }
            .background(Color.white.opacity(0.045))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(.horizontal, 16)
    }

    private func infoCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .lgTextStyle(LgType.caption2)
                .foregroundColor(Color.white.opacity(0.48))
                .lineLimit(1)
            Text(value)
                .lgTextStyle(LgType.footnote.withWeight(.medium), tabularNums: true)
                .foregroundColor(Color.white.opacity(0.90))
                .lineLimit(2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func infoFullRow(row: DetailInfoRowUi) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.label)
                .lgTextStyle(LgType.caption2)
                .foregroundColor(Color.white.opacity(0.48))
            if row.label == "类型" {
                let tags = row.value.split(separator: "·").map { $0.trimmingCharacters(in: .whitespaces) }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(tags, id: \.self) { tag in
                            Text(tag)
                                .lgTextStyle(LgType.footnote)
                                .foregroundColor(Color.white.opacity(0.90))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .frame(minHeight: 44)
                                .lgLiquidGlassButton(
                                    shape: Capsule(style: .continuous),
                                    fill: Color.white.opacity(0.10),
                                    rim: 0.85,
                                    useMaterial: false
                                ) {
                                    onGenreClick(tag)
                                }
                        }
                    }
                }
            } else if row.label == "片商" {
                let studios = row.value.split(separator: "·").map { $0.trimmingCharacters(in: .whitespaces) }
                HStack(spacing: 10) {
                    ForEach(studios, id: \.self) { studio in
                        Text(studio)
                            .lgTextStyle(LgType.subhead)
                            .foregroundColor(Color.white.opacity(0.92))
                            .padding(.vertical, 2)
                            .onTapGesture { onStudioClick(studio) }
                    }
                }
            } else if row.label == "导演" {
                let names = row.value.split(separator: "·").map { $0.trimmingCharacters(in: .whitespaces) }
                HStack(spacing: 10) {
                    ForEach(names, id: \.self) { dirName in
                        Text(dirName)
                            .lgTextStyle(LgType.subhead)
                            .foregroundColor(Color.white.opacity(0.92))
                            .padding(.vertical, 2)
                            .onTapGesture {
                                if let matched = cast.first(where: { $0.name == dirName }) {
                                    onCastClick(matched)
                                }
                            }
                    }
                }
            } else {
                Text(row.value)
                    .lgTextStyle(LgType.subhead)
                    .foregroundColor(Color.white.opacity(0.85))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
