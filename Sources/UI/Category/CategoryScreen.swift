import SwiftUI

struct CategoryPosterCardUi: Identifiable, Equatable {
    let id: String
    let title: String
    var subtitle: String = ""
    var imageURL: URL? = nil
    var placeholderColor: Color = Color(hex: 0x16171B)
}

/// 分类列表页（1:1 照抄安卓 CategoryScreen.kt，对应截图 15_genre_list；复用为库/类型/片商/人物作品）。
struct CategoryScreen: View {
    let title: String
    var totalCountText: String? = nil
    let items: [CategoryPosterCardUi]
    var isLandscape: Bool = false
    var showSortAndLayoutControls: Bool = false
    var showFavoriteHeart: Bool = false
    var isFavorite: Bool = false
    var currentSort: CategorySortOption = .dateCreated
    var sortDescending: Bool = true
    var isLoading: Bool = false
    var onBack: () -> Void = {}
    var onToggleLandscape: () -> Void = {}
    var onSelectSort: (CategorySortOption, Bool) -> Void = { _, _ in }
    var onToggleFavorite: () -> Void = {}
    var onItemClick: (CategoryPosterCardUi) -> Void = { _ in }
    var onItemPressDown: ((CategoryPosterCardUi) -> Void)? = nil
    var onItemAppear: ((CategoryPosterCardUi) -> Void)? = nil
    var onPullRefresh: (() async -> Void)? = nil

    @State private var showSortMenu = false

    private var columns: [GridItem] {
        if isLandscape {
            return [
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12),
            ]
        } else {
            return [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10),
            ]
        }
    }

    var body: some View {
        ZStack {
            LgColors.bg.ignoresSafeArea()

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    LgLiquidGlassIconButton(
                        systemName: "chevron.left",
                        size: 38,
                        iconSize: 18,
                        iconTint: LgColors.label,
                        useMaterial: false,
                        action: onBack
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .lgTextStyle(LgType.pageTitle)
                            .foregroundColor(LgColors.label)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if let totalCountText, !totalCountText.isEmpty {
                            Text(totalCountText)
                                .lgTextStyle(LgType.caption1, tabularNums: true)
                                .foregroundColor(LgColors.label2)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if showFavoriteHeart {
                        LgLiquidGlassIconButton(
                            systemName: isFavorite ? "heart.fill" : "heart",
                            size: 38,
                            iconSize: 18,
                            iconTint: isFavorite ? LgColors.favoritePink : LgColors.label,
                            useMaterial: false,
                            action: onToggleFavorite
                        )
                    }
                    if showSortAndLayoutControls {
                        HStack(spacing: 8) {
                            LgTextButton(
                                title: isLandscape ? "竖版" : "横版",
                                useMaterial: false,
                                action: onToggleLandscape
                            )
                            .fixedSize(horizontal: true, vertical: false)
                            LgTextButton(
                                title: currentSort.label,
                                useMaterial: false,
                                action: { showSortMenu = true }
                            )
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .layoutPriority(1)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 12)
                .background(LgColors.bg)
                .zIndex(10)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 16) {
                        if items.isEmpty {
                            if isLoading {
                                HStack {
                                    Spacer()
                                    ProgressView().tint(.white)
                                    Spacer()
                                }
                                .padding(.top, 80)
                            } else {
                                LgEmptyState(title: "暂无内容", systemImage: "film")
                            }
                        } else {
                            LazyVGrid(columns: columns, spacing: 16) {
                                ForEach(items) { item in
                                    VStack(alignment: .leading, spacing: 0) {
                                        ZStack {
                                            Rectangle().fill(item.placeholderColor)
                                            if let url = item.imageURL {
                                                LgCachedImage(url: url, contentMode: .fill)
                                            } else {
                                                VStack(spacing: 8) {
                                                    Image(systemName: "play.fill")
                                                        .font(.system(size: 18))
                                                        .foregroundColor(LgColors.label2)
                                                    Text(item.title)
                                                        .lgTextStyle(LgType.footnote)
                                                        .foregroundColor(LgColors.label2)
                                                        .lineLimit(2)
                                                        .multilineTextAlignment(.center)
                                                        .padding(.horizontal, 8)
                                                }
                                            }
                                        }
                                        .aspectRatio(isLandscape ? (16.0 / 9.0) : (2.0 / 3.0), contentMode: .fit)
                                        .clipped()
                                        .clipShape(LgShapes.s)

                                        Spacer().frame(height: 8)
                                        Text(item.title)
                                            .lgTextStyle(LgType.subhead)
                                            .foregroundColor(LgColors.label)
                                            .lineLimit(1)

                                        if !item.subtitle.isEmpty {
                                            Spacer().frame(height: 2)
                                            Text(item.subtitle)
                                                .lgTextStyle(LgType.caption1, tabularNums: true)
                                                .foregroundColor(LgColors.label2)
                                                .lineLimit(1)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .lgPressScale(onPressDown: { onItemPressDown?(item) }) { onItemClick(item) }
                                    .lgWarmVisiblePoster(id: item.id, imageURL: item.imageURL)
                                    .accessibilityIdentifier("category_item_\(item.id)")
                                    .onAppear {
                                        onItemAppear?(item)
                                    }
                                }
                            }
                            .id(isLandscape)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 32)
                }
                .clipped()
                .refreshable {
                    if let onPullRefresh {
                        await onPullRefresh()
                    }
                }
            }

            LgBottomSheet(isPresented: $showSortMenu, showHeader: false, initialDetent: .full, maxHeightRatio: 0.72) {
                VStack(spacing: 0) {
                    ForEach(Array(CategorySortOption.allCases.enumerated()), id: \.element.id) { idx, opt in
                        let selected = (opt == currentSort)
                        LgGroupedRow(
                            title: opt.label,
                            leadingSystemImage: selected ? "checkmark.circle.fill" : "circle",
                            leadingIconTint: selected ? LgColors.tint : LgColors.label3,
                            trailing: .value(
                                text: selected && opt.supportsOrderToggle ? (sortDescending ? "倒序" : "正序") : "",
                                color: LgColors.label2
                            ),
                            showDivider: idx < CategorySortOption.allCases.count - 1,
                            onClick: {
                                let nextDesc = selected && opt.supportsOrderToggle ? !sortDescending : opt.defaultDescending
                                onSelectSort(opt, nextDesc)
                                showSortMenu = false
                            }
                        )
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .accessibilityIdentifier("category_screen_root")
    }
}

/// 人物页（复用 CategoryScreen 网格 + 作品数量 + 收藏心）。
struct PersonDetailScreen: View {
    let personName: String
    let works: [CategoryPosterCardUi]
    var isFavorite: Bool = false
    var onToggleFavorite: () -> Void = {}
    var onBack: () -> Void = {}
    var onWorkClick: (CategoryPosterCardUi) -> Void = { _ in }

    var body: some View {
        CategoryScreen(
            title: personName,
            totalCountText: "\(works.count) 部作品",
            items: works,
            showFavoriteHeart: true,
            isFavorite: isFavorite,
            onBack: onBack,
            onToggleFavorite: onToggleFavorite,
            onItemClick: onWorkClick
        )
    }
}
