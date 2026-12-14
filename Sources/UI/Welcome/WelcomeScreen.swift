import SwiftUI
import UIKit

/// 欢迎页/登录页海报墙缓存（1:1 对齐安卓 PosterWallCache.kt：无鉴权拉取 `/lgroom/wall` 并缓存最多 24 张 TMDB 竖版海报）。
@MainActor
final class PosterWallStore: ObservableObject {
    static let shared = PosterWallStore()

    @Published private(set) var urls: [URL] = []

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
    }

    func ensureLoaded() {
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

/// -9° 斜铺竖版海报墙（对齐安卓 WelcomeScreen.kt 的 AnimatedTmdbPosterWall，放大海报尺寸以增强视觉质感）。
struct AnimatedPosterWall: View {
    var posterUrls: [URL] = []
    var wallOpacity: Double = 1.0

    @ObservedObject private var wallStore = PosterWallStore.shared
    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var driftForward = false

    private let tileTones: [Color] = [
        Color(hex: 0x2B3441), Color(hex: 0x3A2F2C), Color(hex: 0x2D3A33), Color(hex: 0x3A3042),
        Color(hex: 0x2F3A48), Color(hex: 0x41382B), Color(hex: 0x33323B), Color(hex: 0x2A3B3D),
        Color(hex: 0x3D2C33), Color(hex: 0x2E3340),
    ]

    var body: some View {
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
                    ForEach(0..<4, id: \.self) { rowIdx in
                        let direction: CGFloat = (rowIdx % 2 == 0) ? 1 : -1
                        let speedFactor: CGFloat = 0.85 + CGFloat(rowIdx % 3) * 0.15
                        let shift: CGFloat = motionEnabled ? (driftForward ? 72 : -72) * direction * speedFactor : 0

                        HStack(spacing: spacing) {
                            ForEach(0..<columns, id: \.self) { colIdx in
                                let idx = rowIdx * columns + colIdx
                                let tone = tileTones[(idx * 7) % tileTones.count]
                                let url = effectiveUrls.isEmpty ? nil : effectiveUrls[idx % effectiveUrls.count]
                                ZStack {
                                    tone
                                    if let url {
                                        LgCachedImage(url: url, contentMode: .fill)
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
                guard motionEnabled else { return }
                withAnimation(.linear(duration: 26).repeatForever(autoreverses: true)) {
                    driftForward = true
                }
            }
        }
    }
}

/// 欢迎页（对齐安卓 WelcomeScreen.kt，去掉「先不登录」入口，使用真实动态影片海报墙）。
struct WelcomeScreen: View {
    var posterUrls: [URL] = []
    var onGalleryLogin: () -> Void
    var onAddOtherServer: () -> Void
    var onEnterHome: () -> Void = {}

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LgColors.detailDarkMatteBg.ignoresSafeArea()

            AnimatedPosterWall(posterUrls: posterUrls)
                .ignoresSafeArea()

            LinearGradient(
                stops: [
                    .init(color: LgColors.detailDarkMatteBg.opacity(0.28), location: 0.0),
                    .init(color: LgColors.detailDarkMatteBg.opacity(0.72), location: 0.38),
                    .init(color: LgColors.detailDarkMatteBg, location: 0.64),
                    .init(color: LgColors.detailDarkMatteBg, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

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
        }
        .preferredColorScheme(.dark)
    }
}
