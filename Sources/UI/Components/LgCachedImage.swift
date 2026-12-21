import SwiftUI
import UIKit

/// 带内存 + 100MB 磁盘缓存的图片视图（内部通过 GeometryReader 严格锁在外框尺寸内，永不对外上报原图尺寸撑宽父容器）。
struct LgCachedImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var alignment: Alignment = .center
    let allowsUpscaling: Bool
    let posterFade: LinearGradient?
    let placeholder: Color
    var onLoaded: ((UIImage) -> Void)? = nil

    @State private var loadedImage: UIImage?
    @State private var loadedURL: URL?

    init(
        url: URL?,
        contentMode: ContentMode = .fill,
        alignment: Alignment = .center,
        allowsUpscaling: Bool = true,
        posterFade: LinearGradient? = nil,
        placeholder: Color = .clear,
        onLoaded: ((UIImage) -> Void)? = nil
    ) {
        self.url = url
        self.contentMode = contentMode
        self.alignment = alignment
        self.allowsUpscaling = allowsUpscaling
        self.posterFade = posterFade
        self.placeholder = placeholder
        self.onLoaded = onLoaded
        if let url, let cached = LgImageCache.shared.cachedImage(for: url) {
            _loadedImage = State(initialValue: cached)
            _loadedURL = State(initialValue: url)
        }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: alignment) {
                if let image = displayedImage {
                    let scaled = Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                    // Apply the fade to the fitted image before adding any alignment space.
                    Group {
                        if let posterFade {
                            scaled.mask(posterFade)
                        } else {
                            scaled
                        }
                    }
                        .frame(
                            width: allowsUpscaling ? geo.size.width : min(geo.size.width, image.size.width),
                            height: allowsUpscaling ? geo.size.height : min(geo.size.height, image.size.height),
                            alignment: alignment
                        )
                        .clipped()
                } else if let posterFade {
                    placeholder.mask(posterFade)
                } else {
                    Color.clear
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: alignment)
            .clipped()
        }
        .task(id: url) {
            guard let url else {
                loadedImage = nil
                loadedURL = nil
                return
            }
            if loadedURL == url, let existing = loadedImage {
                onLoaded?(existing)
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
