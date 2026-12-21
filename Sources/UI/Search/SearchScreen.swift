import SwiftUI

struct SearchResultCardUi: Identifiable, Equatable {
    let id: String
    let title: String
    var year: String = ""
    var imageURL: URL? = nil
    var placeholderColor: Color = LgColors.defaultCardPlaceholder
}

/// 搜索页（1:1 照抄安卓 SearchScreen.kt，对应截图 09_search）。
struct SearchScreen: View {
    @State private var query: String
    var recentSearches: [String]
    var results: [SearchResultCardUi]
    var errorMessage: String?
    var onQueryChange: (String) -> Void
    var onClearRecent: () -> Void
    var onRetry: () -> Void
    var onBack: () -> Void
    var onResultClick: (SearchResultCardUi) -> Void

    init(
        initialQuery: String = "",
        recentSearches: [String] = [],
        results: [SearchResultCardUi] = [],
        errorMessage: String? = nil,
        onQueryChange: @escaping (String) -> Void = { _ in },
        onClearRecent: @escaping () -> Void = {},
        onRetry: @escaping () -> Void = {},
        onBack: @escaping () -> Void = {},
        onResultClick: @escaping (SearchResultCardUi) -> Void = { _ in }
    ) {
        _query = State(initialValue: initialQuery)
        self.recentSearches = recentSearches
        self.results = results
        self.errorMessage = errorMessage
        self.onQueryChange = onQueryChange
        self.onClearRecent = onClearRecent
        self.onRetry = onRetry
        self.onBack = onBack
        self.onResultClick = onResultClick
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
                        Text("搜索")
                            .lgTextStyle(LgType.pageTitle)
                            .foregroundColor(LgColors.label)
                        Spacer()
                    }

                    // 玻璃胶囊搜索框
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16, weight: .regular))
                            .foregroundColor(LgColors.label2)

                        ZStack(alignment: .leading) {
                            if query.isEmpty {
                                Text("搜索影片、演员、番号")
                                    .lgTextStyle(LgType.subhead)
                                    .foregroundColor(LgColors.label3)
                            }
                            TextField("", text: $query)
                                .font(LgType.subhead.font)
                                .foregroundColor(LgColors.label)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .onChange(of: query) { newValue in
                                    onQueryChange(newValue)
                                }
                        }

                        if !query.isEmpty {
                            Button {
                                query = ""
                                onQueryChange("")
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(LgColors.label2)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 46)
                    .lgGlassSurface(
                        shape: Capsule(style: .continuous),
                        fillColor: LgColors.glassFill,
                        borderColor: LgColors.glassBorder,
                        useMaterial: false
                    )

                    if let errorMessage, !errorMessage.isEmpty {
                        LgEmptyState(
                            title: "搜索失败，点击重试",
                            description: errorMessage,
                            systemImage: "exclamationmark.triangle",
                            actionLabel: "重试",
                            onAction: onRetry
                        )
                    } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if !recentSearches.isEmpty {
                            HStack {
                                Text("最近搜索")
                                    .lgTextStyle(LgType.headline)
                                    .foregroundColor(LgColors.label)
                                Spacer()
                                LgTextButton(title: "清空", useMaterial: false, action: onClearRecent)
                            }
                            HStack(spacing: 8) {
                                ForEach(recentSearches, id: \.self) { term in
                                    Text(term)
                                        .lgTextStyle(LgType.footnote)
                                        .foregroundColor(LgColors.label)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .lgLiquidGlassButton(
                                            shape: Capsule(style: .continuous),
                                            fill: LgLiquidGlassDefaults.clearFill,
                                            useMaterial: false
                                        ) {
                                            query = term
                                            onQueryChange(term)
                                        }
                                }
                            }
                        }
                    } else if results.isEmpty {
                        LgEmptyState(
                            title: "未找到相关内容",
                            description: "换个关键词或番号试试",
                            systemImage: "magnifyingglass"
                        )
                    } else {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(results) { item in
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
                                .lgPressScale { onResultClick(item) }
                                .lgWarmVisiblePoster(id: item.id, imageURL: item.imageURL)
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
