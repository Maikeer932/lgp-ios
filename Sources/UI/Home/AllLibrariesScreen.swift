import SwiftUI

/// 全部媒体库页（1:1 照抄安卓 AllLibrariesScreen.kt，对应截图 07_all_libraries）。
struct AllLibrariesScreen: View {
    let libraries: [HomeLibraryCardUi]
    var onBack: () -> Void = {}
    var onLibraryClick: (HomeLibraryCardUi) -> Void = { _ in }

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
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
                        Text("全部媒体库")
                            .lgTextStyle(LgType.pageTitle)
                            .foregroundColor(LgColors.label)
                        Spacer()
                    }

                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(libraries) { lib in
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
                                    .padding(.horizontal, 12)
                                    .padding(.bottom, 10)
                            }
                            .frame(height: 112)
                            .clipShape(LgShapes.m)
                            .overlay {
                                LgShapes.m
                                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                            }
                            .lgPressScale { onLibraryClick(lib) }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
        }
        .preferredColorScheme(.dark)
    }
}
