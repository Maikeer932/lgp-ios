import SwiftUI
import UIKit

/// 欢迎页/登录页海报墙仓库：
/// 优先直接读取打包在 App Bundle（`Resources/WallPosters`）内的 24 张竖版电影海报，
/// 实现冷启动首帧 0ms 满屏显示、零逐张加载闪烁；若无内置资源则回退 `/lgroom/wall`。
@MainActor
final class PosterWallStore: ObservableObject {
    static let shared = PosterWallStore()

    @Published private(set) var urls: [URL] = []
    let bundledImages: [UIImage]

    private let defaultsKey = "lg_poster_wall_urls_v1"
    private let maxUrls = 24
    private var isFetching = false

    private struct WallItemDto: Decodable {
        let itemId: String?
        let imageTag: String?
        let posterUrl: String?
    }

    private struct WallResponseDto: Decodable {
        let items: [WallItemDto]?
    }

    private init() {
        let saved = UserDefaults.standard.stringArray(forKey: defaultsKey) ?? []
        urls = saved.compactMap { URL(string: $0) }
        bundledImages = Self.loadBundledPosters()
    }

    private static func loadBundledPosters() -> [UIImage] {
        let bundleURLs = (Bundle.main.urls(forResourcesWithExtension: "jpg", subdirectory: "WallPosters") ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !bundleURLs.isEmpty else { return [] }
        return bundleURLs.compactMap { url in
            UIImage(contentsOfFile: url.path)
        }
    }

    func ensureLoaded() {
        // 已有安装包内置海报时直接瞬时展示，不再发 24 路外网请求拖慢首屏
        guard bundledImages.isEmpty else { return }
        let needsRefresh = urls.isEmpty || !urls.contains(where: { $0.absoluteString.contains("image.tmdb.org") })
        guard needsRefresh, !isFetching else { return }
        isFetching = true

        let base = ServerProfile.galleryBaseUrl
        guard let endpoint = URL(string: "\(base)/lgroom/wall") else {
            isFetching = false
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            var req = URLRequest(url: endpoint)
            req.httpMethod = "GET"
            req.timeoutInterval = 8.0
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 8.0
            cfg.timeoutIntervalForResource = 10.0
            let session = URLSession(configuration: cfg)
            defer { session.finishTasksAndInvalidate() }

            var fetched: [URL] = []
            if let (data, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(WallResponseDto.self, from: data),
               let items = decoded.items {
                var seen = Set<String>()
                for item in items {
                    let raw: String?
                    let direct = (item.posterUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if direct.hasPrefix("https://") || direct.hasPrefix("http://") {
                        raw = direct
                    } else if let id = item.itemId, !id.isEmpty, let tag = item.imageTag, !tag.isEmpty {
                        raw = "\(base)/Items/\(id)/Images/Primary?maxWidth=342&tag=\(tag)"
                    } else {
                        raw = nil
                    }
                    if let raw, seen.insert(raw).inserted, let url = URL(string: raw) {
                        fetched.append(url)
                        if fetched.count >= 24 { break }
                    }
                }
            }

            let finalUrls = fetched
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isFetching = false
                if !finalUrls.isEmpty {
                    self.urls = finalUrls
                    UserDefaults.standard.set(finalUrls.map(\.absoluteString), forKey: self.defaultsKey)
                }
            }
        }
    }
}

/// 欢迎页与流光画廊登录页共用的背景特效（以流光画廊登录页视觉参数为唯一标准）。
struct AuthPosterWallBackground: View {
    var posterUrls: [URL] = []

    var body: some View {
        ZStack {
            LgColors.detailDarkMatteBg.ignoresSafeArea()

            AnimatedPosterWall(posterUrls: posterUrls, wallOpacity: 0.65)
                .ignoresSafeArea()

            LinearGradient(
                stops: [
                    .init(color: LgColors.detailDarkMatteBg.opacity(0.45), location: 0.0),
                    .init(color: LgColors.detailDarkMatteBg.opacity(0.78), location: 0.45),
                    .init(color: LgColors.detailDarkMatteBg.opacity(0.94), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
    }
}

/// -9° 斜铺竖版海报墙（6 行 × 5 列大海报错位缓慢流动，内置图片零延迟渲染）。
struct AnimatedPosterWall: View {
    var posterUrls: [URL] = []
    var wallOpacity: Double = 0.65

    @ObservedObject private var wallStore = PosterWallStore.shared
    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var driftForward = false

    private let tileTones: [Color] = [
        Color(hex: 0x2B3441), Color(hex: 0x3A2F2C), Color(hex: 0x2D3A33), Color(hex: 0x3A3042),
        Color(hex: 0x2F3A48), Color(hex: 0x41382B), Color(hex: 0x33323B), Color(hex: 0x2A3B3D),
        Color(hex: 0x3D2C33), Color(hex: 0x2E3340),
    ]

    var body: some View {
        let useBundled = posterUrls.isEmpty && !wallStore.bundledImages.isEmpty
        let bundled = wallStore.bundledImages
        let effectiveUrls = posterUrls.isEmpty ? wallStore.urls : posterUrls

        GeometryReader { geo in
            // 放大墙体宽度为屏幕 1.65 倍、每行 5 张大海报（单张约 120x180pt），斜铺 -9° 移动时四角完整不露边
            let wallWidth = max(geo.size.width, 320) * 1.65
            let columns = 5
            let spacing: CGFloat = 12
            let tileWidth = (wallWidth - CGFloat(columns - 1) * spacing) / CGFloat(columns)
            let tileHeight = tileWidth * 1.5

            Color.clear
                .overlay(alignment: .topLeading) {
                    VStack(spacing: spacing) {
                        ForEach(0..<6, id: \.self) { rowIdx in
                            let direction: CGFloat = (rowIdx % 2 == 0) ? 1 : -1
                            let speedFactor: CGFloat = 0.85 + CGFloat(rowIdx % 3) * 0.15
                            let shift: CGFloat = motionEnabled ? (driftForward ? 72 : -72) * direction * speedFactor : 0

                            HStack(spacing: spacing) {
                                ForEach(0..<columns, id: \.self) { colIdx in
                                    let idx = rowIdx * columns + colIdx
                                    let tone = tileTones[(idx * 7) % tileTones.count]
                                    ZStack {
                                        tone
                                        if useBundled {
                                            Image(uiImage: bundled[idx % bundled.count])
                                                .resizable()
                                                .aspectRatio(contentMode: .fill)
                                        } else if !effectiveUrls.isEmpty {
                                            LgCachedImage(url: effectiveUrls[idx % effectiveUrls.count], contentMode: .fill)
                                        }
                                    }
                                    .frame(width: tileWidth, height: tileHeight)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                            }
                            .frame(width: wallWidth, alignment: .leading)
                            .offset(x: shift)
                        }
                    }
                    .frame(width: wallWidth, alignment: .topLeading)
                    .offset(x: -geo.size.width * 0.32, y: -geo.size.height * 0.06)
                    .rotationEffect(.degrees(-9))
                    .opacity(wallOpacity)
                }
                .clipped()
                .onAppear {
                    if posterUrls.isEmpty {
                        wallStore.ensureLoaded()
                    }
                    guard motionEnabled, !driftForward else { return }
                    // 延迟到下一 RunLoop 启动，避免根视图冷启动首帧布局阶段吞掉 repeatForever 动画
                    DispatchQueue.main.async {
                        withAnimation(.linear(duration: 26).repeatForever(autoreverses: true)) {
                            driftForward = true
                        }
                    }
                }
        }
    }
}

/// 欢迎页（与流光画廊登录页共享完全一致的动态海报墙封面特效）。
struct WelcomeScreen: View {
    var posterUrls: [URL] = []
    var onGalleryLogin: () -> Void
    var onAddOtherServer: () -> Void
    var onEnterHome: () -> Void = {}

    var body: some View {
        ZStack {
            AuthPosterWallBackground(posterUrls: posterUrls)

            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 14) {
                    LgBrandIconView(size: 64)
                    Text("LGplayer")
                        .font(.system(size: 34, weight: .heavy))
                        .tracking(-0.6)
                        .foregroundColor(LgColors.label)
                }

                VStack(spacing: 12) {
                    LgPrimaryButton(
                        title: "登录流光画廊",
                        cornerRadius: 26,
                        action: onGalleryLogin
                    )
                    .accessibilityIdentifier("welcome_gallery_login_button")

                    LgSecondaryButton(
                        title: "添加其他 Emby 服务器",
                        cornerRadius: 26,
                        action: onAddOtherServer
                    )
                    .accessibilityIdentifier("welcome_add_server_button")
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 44)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .preferredColorScheme(.dark)
    }
}
