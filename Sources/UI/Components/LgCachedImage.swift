import SwiftUI
import UIKit

/// 带内存 + 100MB 磁盘缓存的图片视图（替代 AsyncImage，滚动不重复下载）。
struct LgCachedImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var alignment: Alignment = .center
    var onLoaded: ((UIImage) -> Void)? = nil

    @State private var loadedImage: UIImage?
    @State private var loadedURL: URL?

    init(
        url: URL?,
        contentMode: ContentMode = .fill,
        alignment: Alignment = .center,
        onLoaded: ((UIImage) -> Void)? = nil
    ) {
        self.url = url
        self.contentMode = contentMode
        self.alignment = alignment
        self.onLoaded = onLoaded
        if let url, let cached = LgImageCache.shared.cachedImage(for: url) {
            _loadedImage = State(initialValue: cached)
            _loadedURL = State(initialValue: url)
        }
    }

    var body: some View {
        Group {
            if let image = displayedImage {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            } else {
                Color.clear
            }
        }
        .task(id: url) {
            guard let url else {
                loadedImage = nil
                loadedURL = nil
                return
            }
            if let cached = LgImageCache.shared.cachedImage(for: url) {
                loadedImage = cached
                loadedURL = url
                onLoaded?(cached)
                return
            }
            if loadedURL != url {
                loadedImage = nil
            }
            let fetched = await LgImageCache.shared.loadImage(from: url)
            guard !Task.isCancelled else { return }
            loadedImage = fetched
            loadedURL = url
            if let fetched {
                onLoaded?(fetched)
            }
        }
    }

    private var displayedImage: UIImage? {
        guard let url else { return nil }
        if loadedURL == url, let loadedImage {
            return loadedImage
        }
        return LgImageCache.shared.cachedImage(for: url)
    }
}
