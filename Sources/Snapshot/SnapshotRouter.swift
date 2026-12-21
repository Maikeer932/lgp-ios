import SwiftUI

enum SnapshotScene: String, CaseIterable {
    case welcome = "01_welcome"
    case login = "01b_login"
    case homeGallery = "02_home_gallery"
    case tabRoomsSelected = "02b_tab_rooms_selected"
    case tabSettingsSelected = "02c_tab_settings_selected"
    case bottomBarLightBg = "02d_bottom_bar_light_bg"
    case detailHero = "03_detail_hero"
    case detailHeroNoLogo = "03_detail_hero_nologo"
    case detailInfo = "03_detail_info"
    case detailMid = "03_detail_mid"
    case detailScrolled = "03_detail_scrolled"
    case detailMinimal = "03b_detail_minimal"
    case series = "04_series"
    case seriesBottom = "04b_series_bottom"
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
    case serverEdit = "22_server_edit"
    case serverIconPicker = "23_server_icon_picker"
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

    private static func fixtureURL(_ name: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "SnapshotFixtures") {
            return url
        }
        return Bundle.main.url(forResource: name, withExtension: "png")
    }

    private static var portraitFixture: URL? { fixtureURL("fixture_portrait_1000x1500") }
    private static var landscapeFixture: URL? { fixtureURL("fixture_landscape_1920x1080") }
    private static var ultrawideFixture: URL? { fixtureURL("fixture_ultrawide_2560x1080") }
    private static var avatarFixture: URL? { fixtureURL("fixture_avatar_400x400") }
    private static var iconAFixture: URL? { fixtureURL("fixture_icon_a") }
    private static var iconBFixture: URL? { fixtureURL("fixture_icon_b") }

    private static let extremeTitle80Chars = "海边来信：在夏末潮汐声与老车站灯塔之间跨越十年的长信物语以及无数个静谧夜晚的回忆记录与重逢时刻的完整典藏版导演剪辑特别篇第四章终曲序章特别纪念版"
    private static let extremeGenres11: [String] = [
        "剧情", "恋爱", "单体作品", "高清画质", "经典收藏",
        "夏末物语", "海边小镇", "长篇叙事", "导演剪辑", "双语字幕", "年度精选"
    ]
    private static let extremeOverview400Chars = String(
        repeating: "海边小镇的一封旧信牵出跨越十年的约定，夏末潮汐声里重逢的两人重新翻开尘封日记，在老车站、海堤与灯塔之间逐步找回失落的记忆与温度。",
        count: 6
    )

    private static var sampleShowcase: [HomeShowcaseItemUi] {
        [
            HomeShowcaseItemUi(id: "sc1", title: "海边来信", subtitle: "2024 · 4K HDR", badge: "流光剧情", imageURL: portraitFixture, placeholderColor: Color(hex: 0x2F3A48)),
            HomeShowcaseItemUi(id: "sc2", title: "午后的车站", subtitle: "2023 · 剧情精选", badge: "流光剧情", imageURL: landscapeFixture, placeholderColor: Color(hex: 0x2A3B3D)),
            HomeShowcaseItemUi(id: "sc3", title: "雨季来信", subtitle: "2024 · 导演剪辑", badge: "流光剧情 4K", imageURL: portraitFixture, placeholderColor: Color(hex: 0x3D2C33)),
        ]
    }

    private static var sampleResume: [HomeResumeCardUi] {
        [
            HomeResumeCardUi(id: "r1", title: "海边来信", subtitle: "流光剧情", remainingLabel: "剩余 38 分钟", progressFraction: 0.62, imageURL: landscapeFixture, placeholderColor: Color(hex: 0x2F3A48)),
            HomeResumeCardUi(id: "r2", title: "示例番剧 第 5 集", subtitle: "流光动画", remainingLabel: "剩余 18 分钟", progressFraction: 0.35, imageURL: ultrawideFixture, placeholderColor: Color(hex: 0x3A3042)),
        ]
    }

    private static var sampleLibraries: [HomeLibraryCardUi] {
        [
            HomeLibraryCardUi(id: "l1", name: "流光剧情", collectionType: "movies", imageURL: landscapeFixture, placeholderColor: Color(hex: 0x2B3441)),
            HomeLibraryCardUi(id: "l2", name: "流光剧情 4K", collectionType: "movies", imageURL: ultrawideFixture, placeholderColor: Color(hex: 0x3A2F2C)),
            HomeLibraryCardUi(id: "l3", name: "演员合集", collectionType: "boxsets", imageURL: landscapeFixture, placeholderColor: Color(hex: 0x3D2C33)),
            HomeLibraryCardUi(id: "l4", name: "流光动画", collectionType: "tvshows", imageURL: landscapeFixture, placeholderColor: Color(hex: 0x2D3A33)),
        ]
    }

    private static var sampleHomeRows: [HomeCategoryRowUi] {
        [
            HomeCategoryRowUi(
                viewId: "l1",
                viewName: "流光剧情",
                items: [
                    HomePosterCardUi(id: "p1", title: "城市夜色", year: "2024", badge: "4K", imageURL: portraitFixture, placeholderColor: Color(hex: 0x33323B)),
                    HomePosterCardUi(id: "p2", title: "午后的车站", year: "2023", badge: nil, imageURL: portraitFixture, placeholderColor: Color(hex: 0x2A3B3D)),
                    HomePosterCardUi(id: "p3", title: "雨季", year: "2024", badge: "中字", imageURL: portraitFixture, placeholderColor: Color(hex: 0x41382B)),
                    HomePosterCardUi(id: "p4", title: "旧照片", year: "2022", badge: nil, imageURL: portraitFixture, placeholderColor: Color(hex: 0x2E3340)),
                ]
            ),
        ]
    }

    private static var sampleDetailCast: [DetailCastUi] {
        let names = ["キョウセイ", "星野遥", "森下凛", "白石枫", "秋山葵", "月见汐", "早川音", "松井芽", "高桥凛", "藤原咲", "神谷铃", "朝仓晴"]
        return names.enumerated().map { idx, name in
            DetailCastUi(
                id: idx == 0 ? "dir1" : "a\(idx)",
                name: name,
                role: idx == 0 ? "导演" : "演员",
                isDirector: idx == 0,
                imageURL: avatarFixture,
                placeholderColor: LgColors.placeholderTones[idx % LgColors.placeholderTones.count]
            )
        }
    }

    private static var sampleDetailStills: [DetailStillUi] {
        (1...7).map { idx in
            let url = (idx % 2 == 0) ? ultrawideFixture : landscapeFixture
            return DetailStillUi(
                index: idx,
                thumbURL: url,
                fullURL: url,
                placeholderColor: LgColors.placeholderTones[(idx - 1) % LgColors.placeholderTones.count]
            )
        }
    }

    private static var sampleDetailSimilar: [DetailSimilarUi] {
        [
            DetailSimilarUi(id: "s1", title: "午后的车站", year: "2023", rating: "8.4", imageURL: portraitFixture, placeholderColor: Color(hex: 0x2A3B3D)),
            DetailSimilarUi(id: "s2", title: "旧照片", year: "2022", rating: "8.1", imageURL: portraitFixture, placeholderColor: Color(hex: 0x2E3340)),
            DetailSimilarUi(id: "s3", title: "雨季来信", year: "2024", rating: "8.6", imageURL: portraitFixture, placeholderColor: Color(hex: 0x3D2C33)),
        ]
    }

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
                    showcaseItems: sampleShowcase,
                    isShowcaseActive: false,
                    countsText: HomeLibraryCountFormatter.format(movieCount: 9967, seriesCount: 1234),
                    resumeItems: sampleResume,
                    libraries: sampleLibraries,
                    categoryRows: sampleHomeRows
                )
                LgBottomBar(
                    items: galleryTabs,
                    selectedId: "home",
                    onSelect: { _ in },
                    onSearchClick: {}
                )
            }
            .environment(\.lgDecorativeMotionOverride, false)
        case .tabRoomsSelected:
            ZStack(alignment: .bottom) {
                LgAmbientBackdrop(preset: .home)
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 40))
                        .foregroundColor(Color.white.opacity(0.6))
                    Text("一起看房间")
                        .lgTextStyle(LgType.headline)
                        .foregroundColor(.white)
                    Spacer()
                }
                LgBottomBar(
                    items: galleryTabs,
                    selectedId: "rooms",
                    onSelect: { _ in },
                    onSearchClick: {}
                )
            }
            .environment(\.lgDecorativeMotionOverride, false)
        case .tabSettingsSelected:
            ZStack(alignment: .bottom) {
                LgAmbientBackdrop(preset: .home)
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 40))
                        .foregroundColor(Color.white.opacity(0.6))
                    Text("设置")
                        .lgTextStyle(LgType.headline)
                        .foregroundColor(.white)
                    Spacer()
                }
                LgBottomBar(
                    items: galleryTabs,
                    selectedId: "settings",
                    onSelect: { _ in },
                    onSearchClick: {}
                )
            }
            .environment(\.lgDecorativeMotionOverride, false)
        case .bottomBarLightBg:
            ZStack(alignment: .bottom) {
                LinearGradient(
                    colors: [Color(hex: 0xE8EEF5), Color(hex: 0xF7D9C4), Color(hex: 0xD4E4F7)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
                VStack(spacing: 16) {
                    Spacer()
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color.white.opacity(0.75))
                        .frame(height: 180)
                        .overlay {
                            Text("浅色背景 · 原生液态玻璃折射对比")
                                .lgTextStyle(LgType.headline)
                                .foregroundColor(Color(hex: 0x1F2937))
                        }
                        .padding(.horizontal, 24)
                    Spacer()
                }
                LgBottomBar(
                    items: galleryTabs,
                    selectedId: "rooms",
                    onSelect: { _ in },
                    onSearchClick: {}
                )
            }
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
                                HomePosterCardUi(id: "h1", title: "横版作品 A", year: "", badge: "4K", imageURL: landscapeFixture, placeholderColor: Color(hex: 0x2F3A48)),
                                HomePosterCardUi(id: "h2", title: "横版作品 B", year: "", badge: nil, imageURL: ultrawideFixture, placeholderColor: Color(hex: 0x2F3A48)),
                            ],
                            isLandscape: true
                        ),
                        HomeCategoryRowUi(
                            viewId: "port",
                            viewName: "流光竖版",
                            items: [
                                HomePosterCardUi(id: "v1", title: "竖版作品 A", year: "2024", badge: nil, imageURL: portraitFixture, placeholderColor: Color(hex: 0x3A3042)),
                                HomePosterCardUi(id: "v2", title: "竖版作品 B", year: "2024", badge: nil, imageURL: portraitFixture, placeholderColor: Color(hex: 0x3A3042)),
                                HomePosterCardUi(id: "v3", title: "竖版作品 C", year: "2024", badge: nil, imageURL: portraitFixture, placeholderColor: Color(hex: 0x3A3042)),
                            ],
                            isLandscape: false
                        ),
                    ]
                )
            }
            .environment(\.lgDecorativeMotionOverride, false)
        case .detailHero:
            DetailScreenContent(
                title: extremeTitle80Chars,
                code: "SSIS-888",
                date: "2024-06-15",
                duration: "1 小时 52 分钟",
                techSummary: "4K  HEVC  23.4 Mbps",
                communityRating: 8.8,
                criticRating: 89,
                officialRating: "R-18",
                genres: extremeGenres11,
                playButtonText: "播放  00:24:59",
                progressFraction: 0.36,
                showWatchTogether: true,
                isFavorite: true,
                overview: extremeOverview400Chars,
                cast: sampleDetailCast,
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoTable: sampleDetailInfoTable,
                posterURL: ultrawideFixture,
                ambientSampleURL: ultrawideFixture,
                posterAspectRatio: 2560.0 / 1080.0
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .detailHeroNoLogo:
            DetailScreenContent(
                title: extremeTitle80Chars,
                code: "SSIS-888",
                date: "2024-06-15",
                duration: "1 小时 52 分钟",
                techSummary: "4K  HEVC  23.4 Mbps",
                communityRating: 8.8,
                criticRating: 89,
                officialRating: "R-18",
                genres: extremeGenres11,
                playButtonText: "播放  00:24:59",
                progressFraction: 0.36,
                showWatchTogether: true,
                isFavorite: true,
                overview: extremeOverview400Chars,
                cast: sampleDetailCast,
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoTable: sampleDetailInfoTable,
                posterURL: portraitFixture,
                ambientSampleURL: portraitFixture,
                posterAspectRatio: 1000.0 / 1500.0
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
                criticRating: 89,
                officialRating: "R-18",
                genres: extremeGenres11,
                playButtonText: "播放  00:24:59",
                progressFraction: 0.36,
                showWatchTogether: true,
                isFavorite: true,
                overview: extremeOverview400Chars,
                cast: sampleDetailCast,
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoTable: sampleDetailInfoTable,
                posterURL: portraitFixture,
                ambientSampleURL: portraitFixture,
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
                criticRating: 89,
                genres: ["剧情", "恋爱"],
                playButtonText: "播放  00:24:59",
                progressFraction: 0.36,
                showWatchTogether: true,
                isFavorite: true,
                overview: extremeOverview400Chars,
                cast: sampleDetailCast,
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoTable: sampleDetailInfoTable,
                posterURL: portraitFixture,
                ambientSampleURL: portraitFixture,
                initialScrollAnchor: "similar"
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .detailScrolled:
            DetailScreenContent(
                title: extremeTitle80Chars,
                code: "SSIS-888",
                date: "2024-06-15",
                duration: "1 小时 52 分钟",
                techSummary: "4K  HEVC  23.4 Mbps",
                communityRating: 8.8,
                criticRating: 89,
                officialRating: "R-18",
                genres: extremeGenres11,
                playButtonText: "播放  00:24:59",
                progressFraction: 0.36,
                showWatchTogether: true,
                isFavorite: true,
                overview: extremeOverview400Chars,
                cast: sampleDetailCast,
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoTable: sampleDetailInfoTable,
                posterURL: ultrawideFixture,
                ambientSampleURL: ultrawideFixture,
                posterAspectRatio: 2560.0 / 1080.0,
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
                metaLine: "2024 · 剧情 / 动画 · 24分钟 · 2 季 · 共 12 集",
                communityRating: 8.7,
                criticRating: 94,
                officialRating: "TV-MA",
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
                        progressFraction: idx == 5 ? 0.45 : 0,
                        imageURL: landscapeFixture
                    )
                },
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoPairs: [
                    ("首播日期", "2024-04-06"),
                    ("季数", "2 季"),
                    ("总集数", "共 12 集"),
                    ("单集时长", "24分钟"),
                    ("评分", "★ 8.7"),
                    ("分级", "TV-MA"),
                    ("发行商", "流光动画社"),
                ],
                showWatchTogether: true,
                isFavorite: true,
                posterURL: portraitFixture,
                ambientSampleURL: portraitFixture
            )
            .environment(\.lgDecorativeMotionOverride, false)
        case .seriesBottom:
            SeriesScreenContent(
                title: "示例番剧",
                metaLine: "2024 · 剧情 / 动画 · 24分钟 · 2 季 · 共 12 集",
                communityRating: 8.7,
                criticRating: 94,
                officialRating: "TV-MA",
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
                        progressFraction: idx == 5 ? 0.45 : 0,
                        imageURL: landscapeFixture
                    )
                },
                stills: sampleDetailStills,
                similarItems: sampleDetailSimilar,
                infoPairs: [
                    ("首播日期", "2024-04-06"),
                    ("季数", "2 季"),
                    ("总集数", "共 12 集"),
                    ("单集时长", "24分钟"),
                    ("评分", "★ 8.7"),
                    ("分级", "TV-MA"),
                    ("发行商", "流光动画社"),
                ],
                showWatchTogether: true,
                isFavorite: true,
                posterURL: portraitFixture,
                ambientSampleURL: portraitFixture,
                initialScrollAnchor: "series_info"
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
                ServerSwitchSheetOverlay(
                    isPresented: .constant(true),
                    servers: [
                        ServerSheetItemUi(
                            id: "gallery",
                            name: "流光画廊",
                            subtitle: "电影 12,846 部 · 剧集 2,391 部",
                            timeText: "8分钟前",
                            avatarLetter: "流",
                            isGallery: true,
                            isSelected: true,
                            iconUrl: iconAFixture?.absoluteString
                        ),
                        ServerSheetItemUi(
                            id: "home",
                            name: "家庭影音服",
                            subtitle: "电影 3,420 部 · 剧集 518 部",
                            timeText: "2小时前",
                            avatarLetter: "E",
                            isGallery: false,
                            isSelected: false,
                            iconUrl: iconBFixture?.absoluteString
                        ),
                    ]
                )
            }
            .environment(\.lgDecorativeMotionOverride, false)
        case .serverEdit:
            ZStack {
                LgAmbientBackdrop(preset: .settings)
                LgBottomSheet(
                    isPresented: .constant(true),
                    title: "编辑服务器",
                    initialDetent: .full
                ) {
                    ServerEditSheetContent(
                        serverName: "家庭影音服",
                        initialRemark: "客厅 NAS",
                        initialUrls: ["https://nas.example.local:8096", "https://backup.example.local:8096"],
                        initialLockedIndex: 0,
                        initialUsername: "viewer01",
                        isGallery: false,
                        isActiveServer: false,
                        initialIconUrl: iconAFixture?.absoluteString
                    )
                }
            }
            .environment(\.lgDecorativeMotionOverride, false)
        case .serverIconPicker:
            let iconA = iconAFixture?.absoluteString ?? ""
            let iconB = iconBFixture?.absoluteString ?? ""
            let demoPacks = [
                ServerIconPackSource(
                    url: "https://example.invalid/demo-pack.json",
                    name: "示例图标库",
                    icons: [
                        ServerIconItem(name: "影院 A", url: iconA),
                        ServerIconItem(name: "画廊 B", url: iconB),
                        ServerIconItem(name: "客厅 NAS", url: iconA + "#1"),
                        ServerIconItem(name: "书房服", url: iconB + "#2"),
                        ServerIconItem(name: "4K 专线", url: iconA + "#3"),
                        ServerIconItem(name: "剧集库", url: iconB + "#4"),
                        ServerIconItem(name: "备用服", url: iconA + "#5"),
                        ServerIconItem(name: "离线库", url: iconB + "#6"),
                    ]
                )
            ]
            ZStack {
                LgAmbientBackdrop(preset: .settings)
                LgBottomSheet(
                    isPresented: .constant(true),
                    title: "选择服务器图标",
                    initialDetent: .full
                ) {
                    ServerIconPickerSheetContent(
                        currentIconUrl: iconA,
                        previewPacks: demoPacks
                    )
                }
            }
            .environment(\.lgDecorativeMotionOverride, false)
        case .settings:
            ZStack(alignment: .bottom) {
                SettingsScreenContent(
                    serverName: "客厅超长名字 Emby 媒体中心",
                    activeUrl: "https://very-long-emby-media-server-subdomain.example-streaming-network.internal:8096/emby/v2/gateway",
                    username: "viewer01",
                    isConnected: true,
                    routes: [
                        SettingsRouteRowUi(
                            id: 0,
                            title: "主线路 1",
                            url: "https://very-long-emby-media-server-subdomain.example-streaming-network.internal:8096/emby/v2/gateway",
                            isSelected: true
                        ),
                        SettingsRouteRowUi(
                            id: 1,
                            title: "流光白线",
                            url: "https://line2-accelerated-cdn-edge-node-01.example-streaming-network.internal:443/media",
                            isSelected: false
                        ),
                        SettingsRouteRowUi(
                            id: 2,
                            title: "主线路 3",
                            url: "https://backup-fallback-cluster-asia-east.example-streaming-network.internal:8443",
                            isSelected: false
                        ),
                    ],
                    diskCacheMB: 42.6,
                    showDiagnostics: false,
                    serverSummary: "电影 12,846 部 · 剧集 2,391 部",
                    serverTimeText: "8分钟前"
                )
                LgBottomBar(
                    items: galleryTabs,
                    selectedId: "settings",
                    onSelect: { _ in },
                    onSearchClick: {}
                )
            }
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

            // 置顶透明切换控件（zIndex 9999 确保不被 LgBottomSheet 遮罩挡住，一次启动零重启拍完全部 29 张）
            HStack(spacing: 0) {
                Text(scene.rawValue)
                    .font(.system(size: 1))
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("lg_shot_current_scene")
                    .accessibilityValue(scene.rawValue)

                Spacer()

                Button(action: {
                    if currentIndex + 1 < scenes.count {
                        currentIndex += 1
                    }
                }) {
                    Color.white.opacity(0.005)
                        .frame(width: 44, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lg_shot_next_button")
            }
            .zIndex(9999)
        }
        .preferredColorScheme(.dark)
    }
}
