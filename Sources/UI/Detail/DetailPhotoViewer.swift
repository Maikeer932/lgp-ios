import SwiftUI

/// 全屏剧照查看器（1:1 照抄安卓 DetailPhotoViewerContent，对应截图 16_photo_viewer）。
struct DetailPhotoViewer: View {
    let stills: [DetailStillUi]
    @State private var currentIndex: Int
    @State private var zoomScale: CGFloat = 1.0
    var onClose: () -> Void

    init(stills: [DetailStillUi], initialIndex: Int = 0, onClose: @escaping () -> Void = {}) {
        self.stills = stills
        _currentIndex = State(initialValue: min(max(initialIndex, 0), max(stills.count - 1, 0)))
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if !stills.isEmpty {
                TabView(selection: $currentIndex) {
                    ForEach(Array(stills.enumerated()), id: \.offset) { idx, still in
                        ZStack {
                            if let url = still.fullURL ?? still.thumbURL {
                                ZStack {
                                    placeholderStill(still)
                                    LgCachedImage(url: url, contentMode: .fit)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            } else {
                                placeholderStill(still)
                            }
                        }
                        .scaleEffect(zoomScale)
                        .onTapGesture(count: 2) {
                            withAnimation(LgMotion.springSnappy) {
                                zoomScale = zoomScale > 1.2 ? 1.0 : 2.5
                            }
                        }
                        .gesture(
                            MagnificationGesture()
                                .onChanged { val in
                                    zoomScale = min(max(val, 1.0), 4.0)
                                }
                                .onEnded { _ in
                                    if zoomScale < 1.1 {
                                        withAnimation(LgMotion.springSnappy) { zoomScale = 1.0 }
                                    }
                                }
                        )
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 24)
                                .onEnded { val in
                                    if zoomScale <= 1.05 && val.translation.height > 110 && abs(val.translation.width) < 80 {
                                        onClose()
                                    }
                                }
                        )
                        .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            }

            VStack {
                HStack {
                    Text("\(min(currentIndex + 1, max(stills.count, 1))) / \(max(stills.count, 1))")
                        .lgTextStyle(LgType.headline, tabularNums: true)
                        .foregroundColor(.white)
                    Spacer()
                    LgLiquidGlassIconButton(
                        systemName: "chevron.left",
                        size: 40,
                        iconSize: 18,
                        iconTint: .white,
                        darkScrim: true,
                        useMaterial: false,
                        action: onClose
                    )
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                Spacer()
            }
        }
        .preferredColorScheme(.dark)
    }

    private func placeholderStill(_ still: DetailStillUi) -> some View {
        RoundedRectangle(cornerRadius: LgShapes.mRadius, style: .continuous)
            .fill(still.placeholderColor)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .padding(.horizontal, 16)
    }
}
