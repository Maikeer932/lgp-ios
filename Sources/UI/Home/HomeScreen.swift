import SwiftUI

struct HomeResumeCardUi: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let remainingLabel: String
    let progressFraction: CGFloat
    var imageURL: URL? = nil
    var placeholderColor: Color = LgColors.defaultCardPlaceholder
}

struct HomeLibraryCardUi: Identifiable, Equatable {
    let id: String
    let name: String
    let collectionType: String
    var imageURL: URL? = nil
    var placeholderColor: Color = LgColors.defaultCardPlaceholder
}

struct HomePosterCardUi: Identifiable, Equatable {
    let id: String
    let title: String
    var year: String = ""
    var badge: String? = nil
    var imageURL: URL? = nil
    var placeholderColor: Color = LgColors.defaultCardPlaceholder
}

struct HomeCategoryRowUi: Identifiable, Equatable {
    var id: String { viewId }
    let viewId: String
    let viewName: String
    let items: [HomePosterCardUi]
    var isLandscape: Bool = false
    var errorMessage: String? = nil
}

struct HomeShowcaseItemUi: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let badge: String
    var imageURL: URL? = nil
    var placeholderColor: Color = LgColors.defaultHeroPlaceholder
    var isPerson: Bool = false
}

/// 首页片库数量胶囊格式化器（1:1 照抄安卓 HomeScreen.kt 848-860 行）。
enum HomeLibraryCountFormatter {
    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.groupingSize = 3
        return f
    }()

    static func format(movieCount: Int, seriesCount: Int) -> String? {
        var parts: [String] = []
        if movieCount > 0 {
            let num = formatter.string(from: NSNumber(value: movieCount)) ?? "\(movieCount)"
            parts.append("电影 \(num)")
        }
        if seriesCount > 0 {
            let num = formatter.string(from: NSNumber(value: seriesCount)) ?? "\(seriesCount)"
            parts.append("剧集 \(num)")
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "  ·  ")
    }
}

/// 首页主内容视图（1:1 照抄安卓 HomeScreen.kt，对应截图 02_home_gallery & 17_home_landscape_row）。
struct HomeScreenContent: View {
    let serverName: String
    let serverInitial: String
    var serverAvatarColor: Color = LgColors.galleryAvatar
    var serverIconUrl: String? = nil
    var showcaseItems: [HomeShowcaseItemUi] = []
    var isShowcaseActive: Bool = true
    var countsText: String? = nil
    var resumeItems: [HomeResumeCardUi] = []
    var libraries: [HomeLibraryCardUi] = []
    var categoryRows: [HomeCategoryRowUi] = []
    var isRefreshing: Bool = false
    var scrollToTopToken: Int = 0

    var onServerClick: () -> Void = {}
    var onFavoritesClick: () -> Void = {}
    var onRefreshClick: () -> Void = {}
    var onPullRefresh: (() async -> Void)? = nil
    var onShowcaseClick: (HomeShowcaseItemUi) -> Void = { _ in }
    var onShowcasePressDown: ((HomeShowcaseItemUi) -> Void)? = nil
    var onShowcaseImageLoaded: ((String, Int, Int) -> Void)? = nil
    var onShowcaseIndexChanged: ((Int) -> Void)? = nil
    var onAllLibrariesClick: () -> Void = {}
    var onLibraryClick: (HomeLibraryCardUi) -> Void = { _ in }
    var onResumeClick: (HomeResumeCardUi) -> Void = { _ in }
    var onResumePressDown: ((HomeResumeCardUi) -> Void)? = nil
    var onResumeDelete: ((HomeResumeCardUi) -> Void)? = nil
    var onCategoryAllClick: (HomeCategoryRowUi) -> Void = { _ in }
    var onCategoryRowAppear: ((String) -> Void)? = nil
    var onPosterClick: (HomePosterCardUi) -> Void = { _ in }
    var onPosterPressDown: ((HomePosterCardUi) -> Void)? = nil

    @State private var deleteTarget: HomeResumeCardUi? = nil

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 18) {
                            Color.clear.frame(height: 0).id("home_top")

                        if isRefreshing {
                            LgLiuguangRefreshIndicator(pullProgress: 1.0, isRefreshing: true)
                                .padding(.horizontal, LgSpacing.pageHorizontal)
                        }

                        // 1. 顶栏
                        topBar

                        // 2. 精选展台（独立子视图隔离轮播索引与计时器，翻页不重建下方列表）
                        if !showcaseItems.isEmpty {
                            HomeShowcaseCarouselView(
                                showcaseItems: showcaseItems,
                                isShowcaseActive: isShowcaseActive,
                                onShowcaseClick: onShowcaseClick,
                                onShowcasePressDown: onShowcasePressDown,
                                onShowcaseImageLoaded: onShowcaseImageLoaded,
                                onShowcaseIndexChanged: onShowcaseIndexChanged
                            )
                            .background {
                                Color.clear
                                    .allowsHitTesting(false)
                                    .accessibilityElement()
                                    .accessibilityIdentifier("home_box_showcase")
                            }
                        }

                        // 3. 片库数量胶囊
                        if let countsText, !countsText.isEmpty {
                            HStack {
                                Spacer()
                                Text(countsText)
                                    .lgTextStyle(LgType.caption1, tabularNums: true)
                                    .foregroundColor(LgColors.label2)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 5)
                                    .background(Color.white.opacity(0.06))
                                    .clipShape(Capsule(style: .continuous))
                                    .overlay {
                                        Capsule(style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                                    }
                                Spacer()
                            }
                            .padding(.horizontal, 20)
                        }

                        // 4. 继续观看
                        if !resumeItems.isEmpty {
                            resumeSection
                                .background {
                                    Color.clear
                                        .allowsHitTesting(false)
                                        .accessibilityElement()
                                        .accessibilityIdentifier("home_box_resume")
                                }
                        }

                        // 5. 媒体库
                        if !libraries.isEmpty {
                            librariesSection
                                .background {
                                    Color.clear
                                        .allowsHitTesting(false)
                                        .accessibilityElement()
                                        .accessibilityIdentifier("home_box_libraries")
                                }
                        }

                        // 6. 各分类行（滚到可见时触发懒加载）
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(Array(categoryRows.enumerated()), id: \.element.id) { idx, row in
                                categoryRowSection(row, isFirst: idx == 0)
                                    .background {
                                        if idx < 3 {
                                            Color.clear
                                                .allowsHitTesting(false)
                                                .accessibilityElement()
                                                .accessibilityIdentifier("home_box_category_\(idx)")
                                        }
                                    }
                                    .onAppear {
                                        onCategoryRowAppear?(row.viewId)
                                    }
                            }
                        }
                    }
                    .padding(.top, 12)
                    .padding(.bottom, LgBottomBarMetrics.homeContentBottomPadding)
                    .frame(width: w, alignment: .leading)
                }
                .refreshable {
                    if let onPullRefresh {
                        await onPullRefresh()
                    } else {
                        onRefreshClick()
                    }
                }
                .onChange(of: scrollToTopToken) { _ in
                    withAnimation(.easeInOut(duration: 0.25)) {
                        proxy.scrollTo("home_top", anchor: .top)
                    }
                }
            }

            if let target = deleteTarget {
                LgGlassDialog(
                    isPresented: Binding(
                        get: { deleteTarget != nil },
                        set: { if !$0 { deleteTarget = nil } }
                    ),
                    title: "删除观看记录",
                    confirmText: "删除",
                    onConfirm: {
                        onResumeDelete?(target)
                        deleteTarget = nil
                    },
                    dismissText: "取消",
                    onDismissButton: { deleteTarget = nil },
                    destructive: true
                ) {
                    Text("将从继续观看中移除")
                        .lgTextStyle(LgType.subhead)
                        .foregroundColor(LgColors.label2)
                }
            }
            }
            .frame(width: w, height: geo.size.height)
            .clipped()
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                ServerAvatarBadge(
                    iconUrl: serverIconUrl,
                    letter: serverInitial,
                    backgroundColor: serverAvatarColor,
                    size: 28,
                    fontSize: 13
                )

                Text(serverName)
                    .lgTextStyle(LgType.headline)
                    .foregroundColor(LgColors.label)
                    .lineLimit(1)

                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(LgColors.label2)
            }
            .padding(.leading, 6)
            .padding(.trailing, 12)
            .padding(.vertical, 5)
            .lgLiquidGlassButton(
                shape: RoundedRectangle(cornerRadius: 20, style: .continuous),
                fill: LgLiquidGlassDefaults.clearFill,
                useMaterial: false,
                action: onServerClick
            )

            Spacer()

            LgLiquidGlassIconButton(
                systemName: "heart",
                size: 38,
                iconSize: 18,
                iconTint: LgColors.label,
                useMaterial: false,
                action: onFavoritesClick
            )
            LgLiquidGlassIconButton(
                systemName: "arrow.clockwise",
                size: 38,
                iconSize: 18,
                iconTint: LgColors.label,
                useMaterial: false,
                action: onRefreshClick
            )
        }
        .padding(.horizontal, 16)
    }

    private var resumeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("继续观看")
                .lgTextStyle(LgType.title2)
                .foregroundColor(LgColors.label)
                .accessibilityIdentifier("home_resume_section")
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(resumeItems) { item in
                        VStack(alignment: .leading, spacing: 0) {
                            ZStack(alignment: .bottomLeading) {
                                Rectangle()
                                    .fill(item.placeholderColor)
                                    .overlay {
                                        if let url = item.imageURL {
                                            LgCachedImage(url: url, contentMode: .fill)
                                        }
                                    }
                                    .frame(width: 228, height: 128)
                                    .clipped()

                                Text(item.remainingLabel)
                                    .lgTextStyle(LgType.caption1, tabularNums: true)
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.black.opacity(0.60))
                                    .clipShape(LgShapes.xs)
                                    .padding(.leading, 10)
                                    .padding(.bottom, 12)

                                ZStack(alignment: .leading) {
                                    Rectangle().fill(Color.white.opacity(0.18))
                                    Rectangle()
                                        .fill(Color.white)
                                        .frame(width: 228 * min(max(item.progressFraction, 0), 1))
                                }
                                .frame(width: 228, height: 3)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                            Spacer().frame(height: 8)
                            Text(item.title)
                                .lgTextStyle(LgType.subhead.withWeight(.medium))
                                .foregroundColor(LgColors.label)
                                .lineLimit(1)
                            if !item.subtitle.isEmpty {
                                Spacer().frame(height: 2)
                                Text(item.subtitle)
                                    .lgTextStyle(LgType.footnote)
                                    .foregroundColor(LgColors.label2)
                                    .lineLimit(1)
                            }
                        }
                        .frame(width: 228)
                        .lgPressScale(onPressDown: { onResumePressDown?(item) }) { onResumeClick(item) }
                        .lgWarmVisiblePoster(id: item.id, imageURL: item.imageURL)
                        .simultaneousGesture(
                            LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                                if onResumeDelete != nil {
                                    LgHaptics.perform(.longPress)
                                    deleteTarget = item
                                }
                            }
                        )
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var librariesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("媒体库")
                    .lgTextStyle(LgType.title2)
                    .foregroundColor(LgColors.label)
                    .accessibilityIdentifier("home_libraries_section")
                Spacer()
                sectionPillButton(title: "全部 \(libraries.count) 个", action: onAllLibrariesClick)
                    .accessibilityIdentifier("home_all_libraries_button")
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(libraries) { lib in
                        libraryCard(lib, width: 200, height: 112)
                            .lgPressScale { onLibraryClick(lib) }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func libraryCard(_ lib: HomeLibraryCardUi, width: CGFloat?, height: CGFloat) -> some View {
        ZStack(alignment: .bottomLeading) {
            Rectangle()
                .fill(lib.placeholderColor)
                .overlay {
                    if let url = lib.imageURL {
                        LgCachedImage(url: url, contentMode: .fill)
                    }
                }

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.30),
                    .init(color: Color.black.opacity(0.65), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            Text(lib.name)
                .lgTextStyle(LgType.headline)
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .clipShape(LgShapes.m)
    }

    private func categoryRowSection(_ row: HomeCategoryRowUi, isFirst: Bool) -> some View {
        let displayTitle = row.viewName.hasPrefix("最新 · ")
            ? String(row.viewName.dropFirst("最新 · ".count))
            : row.viewName

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(displayTitle)
                    .lgTextStyle(LgType.title2)
                    .foregroundColor(LgColors.label)
                    .lineLimit(1)
                Spacer()
                sectionPillButton(title: "全部") { onCategoryAllClick(row) }
                    .accessibilityIdentifier(isFirst ? "home_category_all_button" : "home_section_all_\(row.viewId)")
            }
            .padding(.horizontal, 16)

            if let err = row.errorMessage {
                Text(err)
                    .lgTextStyle(LgType.footnote)
                    .foregroundColor(LgColors.label2)
                    .padding(.horizontal, 16)
            } else if row.items.isEmpty {
                Text("暂无内容")
                    .lgTextStyle(LgType.footnote)
                    .foregroundColor(LgColors.label3)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, minHeight: row.isLandscape ? 120 : 160, alignment: .topLeading)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 10) {
                        ForEach(row.items) { card in
                            let cardW: CGFloat = row.isLandscape ? 200 : 100
                            let cardH: CGFloat = row.isLandscape ? 112 : 150
                            VStack(alignment: .leading, spacing: 0) {
                                ZStack(alignment: .topTrailing) {
                                    Rectangle()
                                        .fill(card.placeholderColor)
                                        .overlay {
                                            if let url = card.imageURL {
                                                LgCachedImage(url: url, contentMode: .fill)
                                            }
                                        }
                                        .frame(width: cardW, height: cardH)
                                        .clipped()

                                    if let badge = card.badge, !badge.isEmpty {
                                        Text(badge)
                                            .lgTextStyle(LgType.caption2.withWeight(.semibold), tabularNums: true)
                                            .foregroundColor(.white)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.black.opacity(0.60))
                                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                            .padding(6)
                                    }
                                }
                                .clipShape(LgShapes.s)

                                Spacer().frame(height: 6)
                                Text(card.title)
                                    .lgTextStyle(LgType.cardTitle)
                                    .foregroundColor(LgColors.label)
                                    .lineLimit(1)

                                if !card.year.isEmpty {
                                    Spacer().frame(height: 2)
                                    Text(card.year)
                                        .lgTextStyle(LgType.caption1, tabularNums: true)
                                        .foregroundColor(LgColors.label2)
                                        .lineLimit(1)
                                }
                            }
                            .frame(width: cardW)
                            .lgPressScale(onPressDown: { onPosterPressDown?(card) }) { onPosterClick(card) }
                            .lgWarmVisiblePoster(id: card.id, imageURL: card.imageURL)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private func sectionPillButton(title: String, action: @escaping () -> Void) -> some View {
        Text(title)
            .lgTextStyle(LgType.footnote.withWeight(.medium), tabularNums: true)
            .foregroundColor(LgColors.label)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .lgLiquidGlassButton(
                shape: Capsule(style: .continuous),
                fill: LgLiquidGlassDefaults.clearFill,
                useMaterial: false,
                action: action
            )
    }
}

private struct VisibleHeroWarmupKey: EnvironmentKey {
    static let defaultValue: @MainActor (String) async -> Void = { _ in }
}

extension EnvironmentValues {
    var visibleHeroWarmup: @MainActor (String) async -> Void {
        get { self[VisibleHeroWarmupKey.self] }
        set { self[VisibleHeroWarmupKey.self] = newValue }
    }
}

private struct VisiblePosterWarmup: ViewModifier {
    let id: String
    let imageURL: URL?
    @Environment(\.visibleHeroWarmup) private var warm
    @State private var visible = false

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
                .task(id: visible ? imageURL : nil) {
                    if visible { await schedule() }
                }
        } else {
            content.task(id: imageURL) { await schedule() }
        }
    }

    private func schedule() async {
        guard imageURL != nil else { return }
        do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
        guard !Task.isCancelled else { return }
        await warm(id)
    }
}

extension View {
    func lgWarmVisiblePoster(id: String, imageURL: URL?) -> some View {
        modifier(VisiblePosterWarmup(id: id, imageURL: imageURL))
    }
}

/// 独立的精选展台轮播子视图：将 showcaseIndex、自动翻页定时器与滑动手势局部化，避免翻页触发首页列表整体重建。
private struct HomeShowcaseCarouselView: View {
    let showcaseItems: [HomeShowcaseItemUi]
    let isShowcaseActive: Bool
    let onShowcaseClick: (HomeShowcaseItemUi) -> Void
    let onShowcasePressDown: ((HomeShowcaseItemUi) -> Void)?
    let onShowcaseImageLoaded: ((String, Int, Int) -> Void)?
    let onShowcaseIndexChanged: ((Int) -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var showcaseIndex: Int = 0
    @State private var autoAdvanceResetKey: Int = 0

    @ViewBuilder
    var body: some View {
        if showcaseItems.isEmpty {
            EmptyView()
        } else {
            carouselBody
        }
    }

    @ViewBuilder
    private var carouselBody: some View {
        let safeIdx = min(max(showcaseIndex, 0), max(showcaseItems.count - 1, 0))
        let current = showcaseItems[safeIdx]
        let taskKey = "\(showcaseItems.count)-\(safeIdx)-\(autoAdvanceResetKey)-\(isShowcaseActive)-\(scenePhase == .active)-\(motionEnabled)"
        Color.clear
            .frame(maxWidth: .infinity)
            .aspectRatio(0.75, contentMode: .fit)
            .overlay {
                ZStack(alignment: .bottomLeading) {
                    // 480ms 交叉淡入淡出背景图
                    ZStack {
                        current.placeholderColor
                        if let url = current.imageURL {
                            LgCachedImage(url: url, contentMode: .fill) { img in
                                let pxW = img.cgImage?.width ?? Int(img.size.width * img.scale)
                                let pxH = img.cgImage?.height ?? Int(img.size.height * img.scale)
                                onShowcaseImageLoaded?(current.id, pxW, pxH)
                            }
                        }
                    }
                    .id(current.id)
                    .transition(.opacity)
                    .animation(motionEnabled ? .easeInOut(duration: 0.48) : nil, value: safeIdx)

                    // 顶部暗角 72pt
                    VStack {
                        LinearGradient(colors: [Color.black.opacity(0.42), .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 72)
                        Spacer()
                    }
                    .allowsHitTesting(false)

                    // 左上角标胶囊
                    VStack {
                        HStack {
                            Text(current.badge)
                                .lgTextStyle(LgType.caption1.withWeight(.semibold))
                                .foregroundColor(Color.white.opacity(0.94))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.black.opacity(0.48))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            Spacer()
                        }
                        .padding(14)
                        Spacer()
                    }
                    .allowsHitTesting(false)

                    // 底部渐暗 + 片名/副标题/指示点
                    VStack(alignment: .leading, spacing: 6) {
                        Text(current.title)
                            .lgTextStyle(LgType.headline.withWeight(.bold))
                            .foregroundColor(.white)
                            .lineLimit(2)
                        Text(current.subtitle)
                            .lgTextStyle(LgType.caption1, tabularNums: true)
                            .foregroundColor(Color.white.opacity(0.78))
                            .lineLimit(1)
                        if showcaseItems.count > 1 {
                            HStack(spacing: 5) {
                                ForEach(0..<showcaseItems.count, id: \.self) { i in
                                    Capsule(style: .continuous)
                                        .fill(i == safeIdx ? Color.white : Color.white.opacity(0.36))
                                        .frame(width: i == safeIdx ? 16 : 5, height: 5)
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: Color.black.opacity(0.58), location: 0.55),
                                .init(color: Color.black.opacity(0.88), location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .allowsHitTesting(false)
                }
            }
            .clipShape(LgShapes.l)
            .contentShape(Rectangle())
            .onTapGesture {
                onShowcaseClick(current)
            }
            .onLongPressGesture(minimumDuration: 0, pressing: { pressing in
                if pressing {
                    onShowcasePressDown?(current)
                }
            }, perform: {})
            .simultaneousGesture(
                DragGesture(minimumDistance: 20)
                    .onEnded { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard showcaseItems.count > 1, abs(dx) > abs(dy) else { return }
                        if dx < -60 {
                            withAnimation(motionEnabled ? .easeInOut(duration: 0.48) : nil) {
                                showcaseIndex = (safeIdx + 1) % showcaseItems.count
                            }
                            autoAdvanceResetKey += 1
                        } else if dx > 60 {
                            withAnimation(motionEnabled ? .easeInOut(duration: 0.48) : nil) {
                                showcaseIndex = (safeIdx - 1 + showcaseItems.count) % showcaseItems.count
                            }
                            autoAdvanceResetKey += 1
                        }
                    }
            )
            .onChange(of: showcaseIndex) { newIdx in
                let clamped = min(max(newIdx, 0), max(showcaseItems.count - 1, 0))
                onShowcaseIndexChanged?(clamped)
            }
            .onChange(of: showcaseItems.map(\.id)) { _ in
                let clamped = min(max(showcaseIndex, 0), max(showcaseItems.count - 1, 0))
                if clamped != showcaseIndex {
                    showcaseIndex = clamped
                }
                onShowcaseIndexChanged?(clamped)
            }
            .onAppear {
                onShowcaseIndexChanged?(safeIdx)
            }
            .task(id: taskKey) {
                guard showcaseItems.count > 1, isShowcaseActive, scenePhase == .active, motionEnabled else {
                    return
                }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.48)) {
                    showcaseIndex = (safeIdx + 1) % showcaseItems.count
                }
            }
            .padding(.horizontal, 16)
    }
}
