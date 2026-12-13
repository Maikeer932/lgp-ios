import SwiftUI

enum SnapshotScene: String, CaseIterable {
    case welcome = "01_welcome"
    case login = "01b_login"
    case homeGallery = "02_home_gallery"
    case detailHero = "03_detail_hero"
    case detailHeroNoLogo = "03_detail_hero_nologo"
    case detailInfo = "03_detail_info"
    case detailMid = "03_detail_mid"
    case detailScrolled = "03_detail_scrolled"
    case detailMinimal = "03b_detail_minimal"
    case series = "04_series"
    case serverSheet = "05_server_sheet"
    case settings = "06_settings"
    case allLibraries = "07_all_libraries"
    case icon = "08_icon"
    case search = "09_search"
    case favorites = "10_favorites"
    case linesLine2 = "14_lines_line2"
    case linesMainOnly = "14b_lines_main_only"
    case genreList = "15_genre_list"
    case photoViewer = "16_photo_viewer"
    case homeLandscapeRow = "17_home_landscape_row"
    case playerControls = "18_player_controls"
    case playerAspectToast = "18b_player_aspect_toast"
    case playerSubtitleSheet = "19_player_subtitle_sheet"
    case watchPartyOverlay = "20_watch_party_overlay"
    case updateDialogAndStates = "21_update_dialog_and_states"
    case components = "components"
}

enum SnapshotRouter {
    static func resolveLaunchScene(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SnapshotScene? {
        // E2E 模式下绝不进入截图场景
        if arguments.contains("-e2e-reset") || environment["LG_E2E_RESET"] == "1" {
            return nil
        }
        if let idx = arguments.firstIndex(of: "-ui-snapshot"),
           idx + 1 < arguments.count,
           let scene = SnapshotScene(rawValue: arguments[idx + 1]) {
            return scene
        }
        if let raw = environment["LG_UI_SNAPSHOT"],
           let scene = SnapshotScene(rawValue: raw) {
            return scene
        }
        return nil
    }

    private static let galleryTabs: [LgBottomBarItem] = [
        LgBottomBarItem(id: "home", label: "首页", outlineSystemName: "house", filledSystemName: "house.fill"),
        LgBottomBarItem(id: "rooms", label: "房间", outlineSystemName: "person.2", filledSystemName: "person.2.fill"),
        LgBottomBarItem(id: "settings", label: "设置", outlineSystemName: "gearshape", filledSystemName: "gearshape.fill"),
    ]

    private static let sampleResume: [HomeResumeCardUi] = [
        HomeResumeCardUi(id: "r1", title: "海边来信", subtitle: "流光剧情", remainingLabel: "剩余 38 分钟", progressFraction: 0.62, placeholderColor: Color(hex: 0x2F3A48)),
        HomeResumeCardUi(id: "r2", title: "示例番剧 第 5 集", subtitle: "流光动画", remainingLabel: "剩余 18 分钟", progressFraction: 0.35, placeholderColor: Color(hex: 0x3A3042)),
    ]

    private static let sampleLibraries: [HomeLibraryCardUi] = [
        HomeLibraryCardUi(id: "l1", name: "流光剧情", collectionType: "movies", placeholderColor: Color(hex: 0x2B3441)),
        HomeLibraryCardUi(id: "l2", name: "流光剧情 4K", collectionType: "movies", placeholderColor: Color(hex: 0x3A2F2C)),
        HomeLibraryCardUi(id: "l3", name: "演员合集", collectionType: "boxsets", placeholderColor: Color(hex: 0x3D2C33)),
        HomeLibraryCardUi(id: "l4", name: "流光动画", collectionType: "tvshows", placeholderColor: Color(hex: 0x2D3A33)),
    ]

    private static let sampleHomeRows: [HomeCategoryRowUi] = [
        HomeCategoryRowUi(
            viewId: "l1",
            viewName: "流光剧情",
            items: [
                HomePosterCardUi(id: "p1", title: "城市夜色", year: "2024", badge: "4K", placeholderColor: Color(hex: 0x33323B)),
                HomePosterCardUi(id: "p2", title: "午后的车站", year: "2023", badge: nil, placeholderColor: Color(hex: 0x2A3B3D)),
                HomePosterCardUi(id: "p3", title: "雨季", year: "2024", badge: "中字", placeholderColor: Color(hex: 0x41382B)),
                HomePosterCardUi(id: "p4", title: "旧照片", year: "2022", badge: nil, placeholderColor: Color(hex: 0x2E3340)),
            ]
        ),
    ]

    private static let sampleDetailCast: [DetailCastUi] = [
        DetailCastUi(id: "dir1", name: "キョウセイ", role: "导演", isDirector: true, placeholderColor: Color(hex: 0x2F3A48)),
        DetailCastUi(id: "a1", name: "星野遥", role: "演员", placeholderColor: Color(hex: 0x3A3042)),
        DetailCastUi(id: "a2", name: "森下凛", role: "演员", placeholderColor: Color(hex: 0x2D3A33)),
        DetailCastUi(id: "a3", name: "白石枫", role: "演员", placeholderColor: Color(hex: 0x41382B)),
    ]

    private static let sampleDetailStills: [DetailStillUi] = (1...7).map { idx in
        DetailStillUi(index: idx, placeholderColor: LgColors.placeholderTones[(idx - 1) % LgColors.placeholderTones.count])
    }

    private static let sampleDetailSimilar: [DetailSimilarUi] = [
        DetailSimilarUi(id: "s1", title: "午后的车站", year: "2023", rating: "8.4", placeholderColor: Color(hex: 0x2A3B3D)),
        DetailSimilarUi(id: "s2", title: "旧照片", year: "2022", rating: "8.1", placeholderColor: Color(hex: 0x2E3340)),
        DetailSimilarUi(id: "s3", title: "雨季来信", year: "2024", rating: "8.6", placeholderColor: Color(hex: 0x3D2C33)),
    ]

    private static let sampleDetailInfoTable = DetailInfoTableUi(
        pairs: [
            DetailInfoPairUi(leftLabel: "发行日期", leftValue: "2024-06-15", rightLabel: "时长", rightValue: "1 小时 52 分钟"),
            DetailInfoPairUi(leftLabel: "番号", leftValue: "SSIS-888", rightLabel: "评分", rightValue: "8.8"),
            DetailInfoPairUi(leftLabel: "分辨率", leftValue: "4K", rightLabel: "编码", rightValue: "HEVC"),
            DetailInfoPairUi(leftLabel: "音频", leftValue: "日语 · AAC 5.1", rightLabel: "字幕", rightValue: "简体中文"),
            DetailInfoPairUi(leftLabel: "文件", leftValue: "MKV", rightLabel: "码率", rightValue: "23.4 Mbps"),
        ],
        fullRows: [
            DetailInfoRowUi(label: "片商", value: "流光影业"),
            DetailInfoRowUi(label: "导演", value: "キョウセイ"),
            DetailInfoRowUi(label: "原名", value: "海辺からの手紙"),
        ]
    )

    @ViewBuilder
    static func view(for scene: SnapshotScene) -> some View {
        switch scene {
        case .components:
            ComponentsShowcaseView()
        case .welcome:
            WelcomeScreen(
                onGalleryLogin: {},
                onAddOtherServer: {},
                onEnterHome: {}
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .login:
            LoginScreen(
                initialUsername: "member01",
                initialPassword: "",
                onLoginSuccess: {},
                onBack: {}
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .homeGallery:
            ZStack(alignment: .bottom) {
                LgAmbientBackdrop(preset: .home)
                HomeScreenContent(
                    serverName: "流光画廊",
                    serverInitial: "流",
                    serverAvatarColor: LgColors.galleryAvatar,
                    resumeItems: sampleResume,
                    libraries: sampleLibraries,
                    categoryRows: sampleHomeRows
                )
                LgBottomBar(
                    items: galleryTabs,
                    selectedId: "home",
                    onSelect: { _ in }
                )
            }
            .ignoresSafeArea(edges: .bottom)
            .environment(\.lgDecorativeMotionOverride, false)
        case .homeLandscapeRow:
            ZStack {
                LgAmbientBackdrop(preset: .home)
                HomeScreenContent(
                    serverName: "流光画廊",
                    serverInitial: "流",
                    serverAvatarColor: LgColors.galleryAvatar,
                    categoryRows: [
                        HomeCategoryRowUi(
                            viewId: "land",
                            viewName: "流光横版",
                            items: [
                                HomePosterCardUi(id: "h1", title: "横版作品 A", year: "", badge: "4K", placeholderColor: Color(hex: 0x2F3A48)),
                                HomePosterCardUi(id: "h2", title: "横版作品 B", year: "", badge: nil, placeholderColor: Color(hex: 0x2F3A48)),
                            ],
                            isLandscape: true
                        ),
                        HomeCategoryRowUi(
                            viewId: "port",
                            viewName: "流光竖版",
                            items: [
                                HomePosterCardUi(id: "v1", title: "竖版作品 A", year: "2024", badge: nil, placeholderColor: Color(hex: 0x3A3042)),
                                HomePosterCardUi(id: "v2", title: "竖版作品 B", year: "2024", badge: nil, placeholderColor: Color(hex: 0x3A3042)),
                                HomePosterCardUi(id: "v3", title: "竖版作品 C", year: "2024", badge: nil, placeholderColor: Color(hex: 0x3A3042)),
                            ],
                            isLandscape: false
                        ),
                    ]
                )
            }
            .environment(\.lgDecorativeMotionOverride, false)
        case .detailHero:
            DetailScreenContent(
                title: "海边来信",
                logoSpacedTitle: "海 边 来 信",
                code: "SSIS-888",
                date: "2024-06-15",
                duration: "1 小时 52 分钟",
                techSummary: "4K  HEVC  23.4 Mbps",
                communityRating: 8.8,
                genres: ["剧情", "恋爱", "单体作品"],
                playButtonText: "播放  00:24:59",
                progressFraction: 0.36,
                showWatchTogether: true,
                isFavorite: true,
                overview: "海边小镇的一封旧信牵出跨越十年的约定，夏末潮汐声里重逢的两人重新翻开尘封日记。",
                cast: sampleDetailCast,
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoTable: sampleDetailInfoTable
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .detailHeroNoLogo:
            DetailScreenContent(
                title: "海边来信",
                code: "SSIS-888",
                date: "2024-06-15",
                duration: "1 小时 52 分钟",
                techSummary: "4K  HEVC  23.4 Mbps",
                communityRating: 8.8,
                genres: ["剧情", "恋爱", "单体作品"],
                playButtonText: "播放  00:24:59",
                progressFraction: 0.36,
                showWatchTogether: true,
                isFavorite: true,
                overview: "海边小镇的一封旧信牵出跨越十年的约定，夏末潮汐声里重逢的两人重新翻开尘封日记。",
                cast: sampleDetailCast,
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoTable: sampleDetailInfoTable
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .detailMid:
            DetailScreenContent(
                title: "海边来信",
                code: "SSIS-888",
                date: "2024-06-15",
                duration: "1 小时 52 分钟",
                techSummary: "4K  HEVC  23.4 Mbps",
                communityRating: 8.8,
                genres: ["剧情", "恋爱"],
                playButtonText: "播放  00:24:59",
                progressFraction: 0.36,
                showWatchTogether: true,
                isFavorite: true,
                overview: "海边小镇的一封旧信牵出跨越十年的约定，夏末潮汐声里重逢的两人重新翻开尘封日记，在老车站与灯塔之间找回失落的记忆与温度。",
                cast: sampleDetailCast,
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoTable: sampleDetailInfoTable,
                initialScrollAnchor: "overview"
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .detailInfo:
            DetailScreenContent(
                title: "海边来信",
                code: "SSIS-888",
                date: "2024-06-15",
                duration: "1 小时 52 分钟",
                techSummary: "4K  HEVC  23.4 Mbps",
                communityRating: 8.8,
                genres: ["剧情", "恋爱"],
                playButtonText: "播放  00:24:59",
                progressFraction: 0.36,
                showWatchTogether: true,
                isFavorite: true,
                overview: "海边小镇的一封旧信牵出跨越十年的约定。",
                cast: sampleDetailCast,
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoTable: sampleDetailInfoTable,
                initialScrollAnchor: "similar"
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .detailScrolled:
            DetailScreenContent(
                title: "海边来信",
                logoSpacedTitle: "海 边 来 信",
                code: "SSIS-888",
                date: "2024-06-15",
                duration: "1 小时 52 分钟",
                techSummary: "4K  HEVC  23.4 Mbps",
                communityRating: 8.8,
                genres: ["剧情", "恋爱"],
                playButtonText: "播放  00:24:59",
                progressFraction: 0.36,
                showWatchTogether: true,
                isFavorite: true,
                overview: "海边小镇的一封旧信牵出跨越十年的约定。",
                cast: sampleDetailCast,
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoTable: sampleDetailInfoTable,
                initialScrollAnchor: "cast"
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .detailMinimal:
            DetailScreenContent(
                title: "极简影片示例",
                date: "2024",
                duration: "48 分钟",
                playButtonText: "播放",
                showWatchTogether: false
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .series:
            SeriesScreenContent(
                title: "示例番剧",
                metaLine: "2024 · 共 12 集",
                primaryButtonText: "继续播放 第 5 集 · 剩余 18 分钟",
                overview: "雨夜电车与跨越时空的夏末物语。",
                seasons: [(1, "第 1 季"), (2, "第 2 季")],
                selectedSeason: 1,
                episodes: (1...8).map { idx in
                    SeriesEpisodeCellUi(
                        id: "ep\(idx)",
                        numberText: "\(idx)",
                        isCurrent: idx == 5,
                        isWatched: idx < 5,
                        progressFraction: idx == 5 ? 0.45 : 0
                    )
                }
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .photoViewer:
            DetailPhotoViewer(stills: sampleDetailStills, initialIndex: 2)
                .environment(\.lgDecorativeMotionOverride, false)
        case .serverSheet:
            ZStack(alignment: .bottom) {
                LgAmbientBackdrop(preset: .home)
                HomeScreenContent(
                    serverName: "流光画廊",
                    serverInitial: "流",
                    serverAvatarColor: LgColors.galleryAvatar,
                    resumeItems: sampleResume,
                    libraries: sampleLibraries,
                    categoryRows: sampleHomeRows
                )
                LgColors.modalScrim.ignoresSafeArea()
                ServerSwitchSheetContent(
                    servers: [
                        ServerSheetItemUi(
                            id: "gallery",
                            name: "流光画廊",
                            subtitle: "主线路 · 已连接",
                            avatarLetter: "流",
                            isGallery: true,
                            isSelected: true
                        ),
                        ServerSheetItemUi(
                            id: "home",
                            name: "家庭影音服",
                            subtitle: "2 条线路 · 最快 86 ms",
                            avatarLetter: "E",
                            isGallery: false,
                            isSelected: false
                        ),
                    ]
                )
            }
            .ignoresSafeArea(edges: .bottom)
            .environment(\.lgDecorativeMotionOverride, false)
        case .allLibraries:
            AllLibrariesScreen(libraries: sampleLibraries)
                .environment(\.lgDecorativeMotionOverride, false)
        case .search:
            SearchScreen(
                initialQuery: "海边",
                recentSearches: ["海边", "剧情", "4K"],
                results: [
                    SearchResultCardUi(id: "s1", title: "海边来信", year: "2024"),
                    SearchResultCardUi(id: "s2", title: "午后的车站", year: "2023"),
                ]
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .favorites:
            FavoritesScreen(
                selectedTab: 0,
                mediaItems: [
                    FavoriteCardUi(id: "f1", title: "海边来信", year: "2024"),
                    FavoriteCardUi(id: "f2", title: "城市夜色", year: "2024"),
                ]
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .genreList:
            CategoryScreen(
                title: "剧情",
                items: [
                    CategoryPosterCardUi(id: "g1", title: "海边来信"),
                    CategoryPosterCardUi(id: "g2", title: "城市夜色"),
                    CategoryPosterCardUi(id: "g3", title: "午后的车站"),
                    CategoryPosterCardUi(id: "g4", title: "雨季"),
                    CategoryPosterCardUi(id: "g5", title: "旧照片"),
                    CategoryPosterCardUi(id: "g6", title: "夏末"),
                ]
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .icon:
            ZStack {
                LgColors.bg.ignoresSafeArea()
                LgBrandIconView(size: 160, cornerRadius: 36)
            }
        default:
            BlankRootView()
        }
    }
}

/// 1c 一次启动、连续切换截图巡游宿主视图（禁用装饰动画，支持由 SnapshotTourTests 逐场景推进，崩溃可从指定下标恢复）。
struct SnapshotTourRootView: View {
    private let scenes: [SnapshotScene] = SnapshotScene.allCases
    @State private var currentIndex: Int

    init() {
        let args = CommandLine.arguments
        var startIdx = 0
        if let idx = args.firstIndex(of: "-ui-snapshot-tour-start"),
           idx + 1 < args.count,
           let parsed = Int(args[idx + 1]) {
            startIdx = max(0, min(parsed, SnapshotScene.allCases.count - 1))
        }
        _currentIndex = State(initialValue: startIdx)
    }

    var body: some View {
        let scene = scenes[min(currentIndex, scenes.count - 1)]
        ZStack(alignment: .topLeading) {
            SnapshotRouter.view(for: scene)
                .id(scene.rawValue)
                .environment(\.lgDecorativeMotionOverride, false)
                .transaction { txn in
                    txn.animation = nil
                }

            // 极小透明切换控件，供 SnapshotTourTests 零重启切场景，不遮挡视觉内容
            HStack(spacing: 0) {
                Text(scene.rawValue)
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("lg_shot_current_scene")
                    .accessibilityValue(scene.rawValue)

                Button(action: {
                    if currentIndex + 1 < scenes.count {
                        currentIndex += 1
                    }
                }) {
                    Color.clear.frame(width: 2, height: 2)
                }
                .opacity(0.02)
                .accessibilityIdentifier("lg_shot_next_button")
            }
        }
        .preferredColorScheme(.dark)
    }
}
