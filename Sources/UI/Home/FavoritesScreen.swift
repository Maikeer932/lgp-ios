import SwiftUI

struct FavoriteCardUi: Identifiable, Equatable {
    let id: String
    let title: String
    var year: String = ""
    var imageURL: URL? = nil
    var placeholderColor: Color = LgColors.defaultCardPlaceholder
}

/// 我的收藏页（1:1 照抄安卓 FavoritesScreen.kt，对应截图 10_favorites）。
struct FavoritesScreen: View {
    @State var selectedTab: Int
    var mediaItems: [FavoriteCardUi]
    var personItems: [FavoriteCardUi] = []
    var onBack: () -> Void = {}
    var onItemClick: (FavoriteCardUi) -> Void = { _ in }

    init(
        selectedTab: Int = 0,
        mediaItems: [FavoriteCardUi] = [],
        personItems: [FavoriteCardUi] = [],
        onBack: @escaping () -> Void = {},
        onItemClick: @escaping (FavoriteCardUi) -> Void = { _ in }
    ) {
        _selectedTab = State(initialValue: selectedTab)
        self.mediaItems = mediaItems
        self.personItems = personItems
        self.onBack = onBack
        self.onItemClick = onItemClick
    }

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        ZStack {
            LgAmbientBackdrop(preset: .home)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        LgLiquidGlassIconButton(
                            systemName: "chevron.left",
                            size: 38,
                            iconSize: 18,
                            iconTint: LgColors.label,
                            useMaterial: false,
                            action: onBack
                        )
                        Text("我的收藏")
                            .lgTextStyle(LgType.pageTitle)
                            .foregroundColor(LgColors.label)
                        Spacer()
                    }

                    LgSegmentedControl(options: ["影片", "女优"], selectedIndex: $selectedTab)

                    let currentItems = selectedTab == 0 ? mediaItems : personItems
                    if currentItems.isEmpty {
                        LgEmptyState(
                            title: selectedTab == 0 ? "还没有收藏的影片" : "还没有收藏的演员",
                            description: "在详情页或人物页点一下心形即可加入收藏",
                            systemImage: "heart"
                        )
                    } else {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(currentItems) { item in
                                VStack(alignment: .leading, spacing: 0) {
                                    Rectangle()
                                        .fill(item.placeholderColor)
                                        .overlay {
                                            if let url = item.imageURL {
                                                LgCachedImage(url: url, contentMode: .fill)
                                            }
                                        }
                                        .aspectRatio(2.0 / 3.0, contentMode: .fit)
                                        .clipShape(LgShapes.s)

                                    Spacer().frame(height: 6)
                                    Text(item.title)
                                        .lgTextStyle(LgType.cardTitle)
                                        .foregroundColor(LgColors.label)
                                        .lineLimit(1)

                                    if !item.year.isEmpty {
                                        Spacer().frame(height: 2)
                                        Text(item.year)
                                            .lgTextStyle(LgType.caption1, tabularNums: true)
                                            .foregroundColor(LgColors.label2)
                                            .lineLimit(1)
                                    }
                                }
                                .lgPressScale { onItemClick(item) }
                                .lgWarmVisiblePoster(id: item.id, imageURL: selectedTab == 0 ? item.imageURL : nil)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
        }
    }
}
