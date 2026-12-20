import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

enum LgAmbientPreset {
    case home
    case detail
    case series
    case settings
    case welcome
}

struct LgCinemaAmbientPalette: Equatable {
    let top: Color
    let mid: Color
    let bottom: Color
    let glow: Color
}

/// 封面取色与氛围色收敛算法（1:1 照抄安卓 LgDetailExtendedPosterBackdrop.kt 153-208 行）。
enum LgCinemaAmbientExtractor {
    static func palette(fromAverageRGB r: Double, g: Double, b: Double) -> LgCinemaAmbientPalette {
        var hue: CGFloat = 0
        var sat: CGFloat = 0
        var val: CGFloat = 0
        UIColor(red: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: 1.0)
            .getHue(&hue, saturation: &sat, brightness: &val, alpha: nil)

        // 更鲜活有生机的动态封面取色：日间柔亮粉彩，夜间饱满通透
        let darkBaseSat = min(max(sat * 1.15, 0.34), 0.64)
        let darkGlowSat = min(max(sat * 1.25, 0.42), 0.74)
        let lightBaseSat = min(max(sat * 0.45, 0.10), 0.24)
        let lightGlowSat = min(max(sat * 0.70, 0.20), 0.42)

        let top = Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(hue: hue, saturation: darkBaseSat, brightness: 0.27, alpha: 1.0)
            } else {
                return UIColor(hue: hue, saturation: lightBaseSat, brightness: 0.94, alpha: 1.0)
            }
        })
        let mid = Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(hue: hue, saturation: darkBaseSat * 0.88, brightness: 0.19, alpha: 1.0)
            } else {
                return UIColor(hue: hue, saturation: lightBaseSat * 0.70, brightness: 0.96, alpha: 1.0)
            }
        })
        let bottom = Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(hue: hue, saturation: darkBaseSat * 0.72, brightness: 0.13, alpha: 1.0)
            } else {
                return UIColor(hue: hue, saturation: lightBaseSat * 0.40, brightness: 0.98, alpha: 1.0)
            }
        })
        let glow = Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(hue: hue, saturation: darkGlowSat, brightness: 0.70, alpha: 1.0)
            } else {
                return UIColor(hue: hue, saturation: lightGlowSat, brightness: 0.92, alpha: 1.0)
            }
        })

        return LgCinemaAmbientPalette(top: top, mid: mid, bottom: bottom, glow: glow)
    }

    static func extract(from image: UIImage) -> LgCinemaAmbientPalette {
        let fallback = LgColors.detailDarkMatteBg
        guard let cgImage = image.cgImage else {
            return LgCinemaAmbientPalette(top: fallback, mid: fallback, bottom: fallback, glow: .clear)
        }
        let w = 32
        let h = 32
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return LgCinemaAmbientPalette(top: fallback, mid: fallback, bottom: fallback, glow: .clear)
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        var rSum = 0.0
        var gSum = 0.0
        var bSum = 0.0
        var weightSum = 0.0
        let yStart = max(0, Int(Double(h) * 0.15))

        for y in yStart..<h {
            for x in 0..<w {
                let offset = (y * w + x) * 4
                let r = Double(pixels[offset])
                let g = Double(pixels[offset + 1])
                let b = Double(pixels[offset + 2])
                let maxC = max(r, g, b) / 255.0
                let minC = min(r, g, b) / 255.0
                let v = maxC
                let sat = maxC > 0 ? (maxC - minC) / maxC : 0
                if v < 0.08 || (v > 0.96 && sat < 0.08) { continue }
                let weight = 0.25 + sat * 1.6 + (y > h / 2 ? 0.35 : 0.0)
                rSum += r * weight
                gSum += g * weight
                bSum += b * weight
                weightSum += weight
            }
        }

        guard weightSum > 0 else {
            return LgCinemaAmbientPalette(top: fallback, mid: fallback, bottom: fallback, glow: .clear)
        }

        return palette(
            fromAverageRGB: min(max(rSum / weightSum, 0), 255),
            g: min(max(gSum / weightSum, 0), 255),
            b: min(max(bSum / weightSum, 0), 255)
        )
    }

    static func blurredThumbnail(from image: UIImage, radius: Double = 8) -> UIImage? {
        guard let ciInput = CIImage(image: image) else { return nil }
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = ciInput.clampedToExtent()
        filter.radius = Float(radius)
        guard let output = filter.outputImage?.cropped(to: ciInput.extent) else { return nil }
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cg = context.createCGImage(output, from: ciInput.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// 预模糊氛围底（1:1 照抄安卓 LgAmbientBackdrop.kt：先绘预设渐变不闪黑，支持双光池随滚动柔和过渡）。
struct LgAmbientBackdrop: View {
    let preset: LgAmbientPreset
    var imageURL: URL? = nil
    var accentColor: Color? = nil
    var scrollFraction: CGFloat = 0

    @Environment(\.colorScheme) private var colorScheme
    @State private var blurredImage: UIImage?
    @State private var sampledTopColor: Color?
    @State private var sampledAccentColor: Color?

    private var safeScroll: CGFloat {
        min(max(scrollFraction, 0), 1)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                presetCanvas

                if let blurredImage {
                    Image(uiImage: blurredImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(0.28)
                        .transition(.opacity)
                        .animation(.easeInOut(duration: 0.3), value: blurredImage)
                }

                ambientOverlayCanvas

                if preset == .settings || (preset == .home && imageURL == nil) {
                    LgCinemaArtwork(warm: preset == .settings)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .task(id: imageURL) {
            await loadAmbientImageIfNeeded()
        }
    }

    private var presetCanvas: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let rect = CGRect(origin: .zero, size: size)
            let maxDim = max(w, h)

            switch preset {
            case .home:
                context.fill(
                    Path(rect),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: LgAmbientColors.homeV0, location: 0.0),
                            .init(color: LgAmbientColors.homeV1, location: 0.55),
                            .init(color: LgAmbientColors.homeV2, location: 1.0),
                        ]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: h)
                    )
                )
                drawRadial(context, rect, LgAmbientColors.homeR0, center: CGPoint(x: w * 0.20, y: 0), radius: maxDim * 0.65, fadeStop: 0.62)
                drawRadial(context, rect, LgAmbientColors.homeR1, center: CGPoint(x: w, y: h * 0.28), radius: maxDim * 0.50, fadeStop: 0.70)
                drawRadial(context, rect, LgAmbientColors.homeR2, center: CGPoint(x: w * 0.20, y: h * 0.80), radius: maxDim * 0.45, fadeStop: 0.70)

            case .detail:
                context.fill(
                    Path(rect),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: LgAmbientColors.detailV0, location: 0.0),
                            .init(color: LgAmbientColors.detailV1, location: 0.35),
                            .init(color: LgAmbientColors.detailV2, location: 0.70),
                            .init(color: LgAmbientColors.detailV3, location: 1.0),
                        ]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: h)
                    )
                )
                drawRadial(context, rect, LgAmbientColors.detailR0, center: CGPoint(x: w, y: h * 0.45), radius: maxDim * 0.48, fadeStop: 0.70)
                drawRadial(context, rect, LgAmbientColors.detailR1, center: CGPoint(x: 0, y: h * 0.75), radius: maxDim * 0.42, fadeStop: 0.70)

            case .series:
                context.fill(
                    Path(rect),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: LgAmbientColors.seriesV0, location: 0.0),
                            .init(color: LgAmbientColors.seriesV1, location: 0.30),
                            .init(color: LgAmbientColors.seriesV2, location: 0.70),
                            .init(color: LgAmbientColors.seriesV3, location: 1.0),
                        ]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: h)
                    )
                )
                drawRadial(context, rect, LgAmbientColors.seriesR0, center: CGPoint(x: w, y: h * 0.40), radius: maxDim * 0.48, fadeStop: 0.70)
                drawRadial(context, rect, LgAmbientColors.seriesR1, center: CGPoint(x: 0, y: h * 0.78), radius: maxDim * 0.42, fadeStop: 0.70)

            case .settings:
                context.fill(
                    Path(rect),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: LgAmbientColors.settingsV0, location: 0.0),
                            .init(color: LgAmbientColors.settingsV1, location: 0.55),
                            .init(color: LgAmbientColors.settingsV2, location: 1.0),
                        ]),
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: h)
                    )
                )
                drawRadial(context, rect, LgAmbientColors.settingsR0, center: CGPoint(x: w * 0.15, y: 0), radius: maxDim * 0.65, fadeStop: 0.62)
                drawRadial(context, rect, LgAmbientColors.settingsR1, center: CGPoint(x: w, y: h * 0.22), radius: maxDim * 0.48, fadeStop: 0.70)
                drawRadial(context, rect, LgAmbientColors.settingsR2, center: CGPoint(x: w * 0.30, y: h * 0.75), radius: maxDim * 0.45, fadeStop: 0.70)

            case .welcome:
                context.fill(Path(rect), with: .color(LgAmbientColors.welcomeBase))
            }
        }
    }

    private var ambientOverlayCanvas: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let rect = CGRect(origin: .zero, size: size)
            let maxDim = max(w, h)
            let hasCoverColors = (sampledTopColor != nil || sampledAccentColor != nil || accentColor != nil)
            let isDark = colorScheme == .dark
            let topCol = sampledTopColor ?? accentColor ?? (isDark ? Color(hex: 0x234A8C) : Color(hex: 0xB8D8FF))
            let accCol = sampledAccentColor ?? accentColor ?? (isDark ? Color(hex: 0x452A78) : Color(hex: 0xE2D0FF))
            let scrollAttenuation = Double(min(max(1.0 - safeScroll * 0.78, 0.18), 1.0))

            context.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: topCol.opacity((hasCoverColors ? 0.48 : (isDark ? 0.26 : 0.30)) * scrollAttenuation), location: 0.0),
                        .init(color: accCol.opacity((hasCoverColors ? 0.28 : (isDark ? 0.16 : 0.20)) * scrollAttenuation), location: 0.38),
                        .init(color: LgAmbientColors.overlayBottom.opacity(0.84), location: 0.72),
                        .init(color: LgAmbientColors.overlayBottom, location: 1.0),
                    ]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: h)
                )
            )

            let x1 = w * (0.52 - safeScroll * 0.34)
            let y1 = h * (0.16 + safeScroll * 0.38)
            context.fill(
                Path(rect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: topCol.opacity(Double(min(max(0.62 - safeScroll * 0.16, 0.28), 0.62))), location: 0.0),
                        .init(color: topCol.opacity(0.22), location: 0.55),
                        .init(color: .clear, location: 1.0),
                    ]),
                    center: CGPoint(x: x1, y: y1),
                    startRadius: 0,
                    endRadius: maxDim * 0.78
                )
            )

            let x2 = w * (0.82 - safeScroll * 0.24)
            let y2 = h * (0.86 - safeScroll * 0.44)
            context.fill(
                Path(rect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: accCol.opacity(Double(min(max(0.20 + safeScroll * 0.42, 0.20), 0.62))), location: 0.0),
                        .init(color: accCol.opacity(0.18), location: 0.58),
                        .init(color: .clear, location: 1.0),
                    ]),
                    center: CGPoint(x: x2, y: y2),
                    startRadius: 0,
                    endRadius: maxDim * 0.72
                )
            )
        }
    }

    private func drawRadial(
        _ context: GraphicsContext,
        _ rect: CGRect,
        _ color: Color,
        center: CGPoint,
        radius: CGFloat,
        fadeStop: Double
    ) {
        context.fill(
            Path(rect),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: color, location: 0.0),
                    .init(color: color.opacity(0), location: fadeStop),
                ]),
                center: center,
                startRadius: 0,
                endRadius: max(radius, 1)
            )
        )
    }

    private func loadAmbientImageIfNeeded() async {
        guard let imageURL else {
            blurredImage = nil
            sampledTopColor = nil
            sampledAccentColor = nil
            return
        }
        guard let raw = await LgImageCache.shared.loadImage(from: imageURL), !Task.isCancelled else { return }
        let result: (UIImage?, LgCinemaAmbientPalette) = await Task.detached(priority: .utility) {
            let palette = LgCinemaAmbientExtractor.extract(from: raw)
            let blurred = LgCinemaAmbientExtractor.blurredThumbnail(from: raw, radius: 8)
            return (blurred, palette)
        }.value
        guard !Task.isCancelled else { return }
        blurredImage = result.0
        sampledTopColor = result.1.top
        sampledAccentColor = result.1.glow
    }
}

/// 详情页 / 番剧页头图高度计算（1:1 照抄安卓 DetailScreen.kt 840-848 行）。
enum DetailLayoutPolicy {
    static func isLandscapeHero(posterAspectRatio: Double?) -> Bool {
        (posterAspectRatio ?? 0.0) >= 1.15
    }

    static func heroHeight(screenWidth: CGFloat, screenHeight: CGFloat, posterAspectRatio: Double?) -> CGFloat {
        if isLandscapeHero(posterAspectRatio: posterAspectRatio) {
            let ar = min(max(posterAspectRatio ?? 1.5, 1.25), 1.90)
            return min(max(screenWidth / CGFloat(ar) + 14.0, 210.0), 300.0)
        } else {
            return min(max(screenHeight * 0.44, 320.0), 390.0)
        }
    }

    static func extendedPosterHeight(heroHeight: CGFloat, isLandscapeCover: Bool) -> CGFloat {
        isLandscapeCover ? heroHeight + 40.0 : heroHeight + 300.0
    }
}

/// 详情页动态取色氛围底（底色 #111215 + 从 48px 封面小图取色的径向光晕）。
struct LgDetailDynamicAmbientBackground: View {
    var sampleURL: URL? = nil
    var fallbackPalette: LgCinemaAmbientPalette? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var palette: LgCinemaAmbientPalette?

    private var activePalette: LgCinemaAmbientPalette? {
        palette ?? fallbackPalette
    }

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let w = size.width
            let h = size.height
            let maxDim = max(w, h)

            // 纯暗哑底色 #111215（无封面或取色失败时只画纯底色，不加默认光晕）
            context.fill(Path(rect), with: .color(LgColors.detailDarkMatteBg))

            guard let p = activePalette else { return }

            // 垂直氛围过渡
            context.fill(
                Path(rect),
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: p.top.opacity(0.92), location: 0.0),
                        .init(color: p.mid.opacity(0.75), location: 0.42),
                        .init(color: p.bottom.opacity(0.96), location: 0.78),
                        .init(color: LgColors.detailDarkMatteBg, location: 1.0),
                    ]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: h)
                )
            )

            // 左上封面主色径向光晕
            let glowAlpha = colorScheme == .dark ? 0.38 : 0.30
            context.fill(
                Path(rect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: p.glow.opacity(glowAlpha), location: 0.0),
                        .init(color: p.glow.opacity(glowAlpha * 0.40), location: 0.48),
                        .init(color: .clear, location: 0.85),
                    ]),
                    center: CGPoint(x: w * 0.28, y: h * 0.22),
                    startRadius: 0,
                    endRadius: maxDim * 0.72
                )
            )

            // 右下柔和补光
            context.fill(
                Path(rect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: p.glow.opacity(glowAlpha * 0.55), location: 0.0),
                        .init(color: .clear, location: 0.78),
                    ]),
                    center: CGPoint(x: w * 0.82, y: h * 0.56),
                    startRadius: 0,
                    endRadius: maxDim * 0.56
                )
            )
        }
        .ignoresSafeArea()
        .task(id: sampleURL) {
            guard let sampleURL else {
                palette = nil
                return
            }
            guard let raw = await LgImageCache.shared.loadImage(from: sampleURL), !Task.isCancelled else { return }
            let extracted = await Task.detached(priority: .utility) {
                LgCinemaAmbientExtractor.extract(from: raw)
            }.value
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                palette = extracted
            }
        }
    }
}

/// 详情页单层满宽延伸封面背景（1:1 照抄安卓 LgDetailExtendedPosterBackdrop.kt 210-301 行）。
struct LgDetailExtendedPosterBackdrop: View {
    let posterURL: URL?
    let heroHeight: CGFloat
    var isLandscapeCover: Bool = false
    var width: CGFloat = 0
    var scrollOffsetY: CGFloat = 0
    var rawScrollMinY: CGFloat = 0
    var scrollCallbackCount: Int = 0
    var fallbackColor: Color = LgColors.defaultHeroPlaceholder

    private var extendedHeight: CGFloat {
        DetailLayoutPolicy.extendedPosterHeight(heroHeight: heroHeight, isLandscapeCover: isLandscapeCover)
    }

    var body: some View {
        let clampedTranslation = -min(max(scrollOffsetY, 0), extendedHeight)
        ZStack(alignment: .top) {
            // 问题 E：海报尚未就绪时显示卡片主色而非黑色；海报命中内存缓存则在第一帧直接渲染、无淡入
            fallbackColor
                .frame(width: width, height: extendedHeight)
                .overlay {
                    if let posterURL {
                        LgCachedImage(url: posterURL, contentMode: .fill, alignment: .top)
                    }
                }
                .clipped()
                .mask {
                    LinearGradient(
                        stops: isLandscapeCover ? [
                            .init(color: .black, location: 0.00),
                            .init(color: .black, location: 0.66),
                            .init(color: .black.opacity(0.42), location: 0.86),
                            .init(color: .clear, location: 1.00),
                        ] : [
                            .init(color: .black, location: 0.00),
                            .init(color: .black, location: 0.48),
                            .init(color: .black.opacity(0.50), location: 0.72),
                            .init(color: .black.opacity(0.14), location: 0.88),
                            .init(color: .clear, location: 1.00),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            // 顶部状态栏轻暗角保护
            LinearGradient(
                colors: [Color.black.opacity(0.30), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(width: width, height: 88)
        }
        .frame(width: width, height: extendedHeight, alignment: .top)
        .offset(y: clampedTranslation)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("detail_backdrop_layer")
        .accessibilityValue(String(format: "t=%.1f;raw=%.1f;n=%d", clampedTranslation, rawScrollMinY, scrollCallbackCount))
        .ignoresSafeArea(edges: .top)
    }
}

/// 通过 KVO 监听外层 UIScrollView.contentOffset.y，稳定上报真实滚动偏移（替代 SwiftUI PreferenceKey）。
struct LgScrollViewOffsetObserver: UIViewRepresentable {
    var onOffsetChange: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOffsetChange: onOffsetChange)
    }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onAttach = { [weak coordinator = context.coordinator] probe in
            coordinator?.attachIfNeeded(from: probe)
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        context.coordinator.onOffsetChange = onOffsetChange
        context.coordinator.attachIfNeeded(from: uiView)
    }

    final class ProbeView: UIView {
        var onAttach: ((UIView) -> Void)?
        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            onAttach?(self)
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            onAttach?(self)
        }
    }

    final class Coordinator: NSObject {
        var onOffsetChange: (CGFloat) -> Void
        private weak var observedScrollView: UIScrollView?
        private var observation: NSKeyValueObservation?
        private var lastReportedY: CGFloat? = nil

        init(onOffsetChange: @escaping (CGFloat) -> Void) {
            self.onOffsetChange = onOffsetChange
        }

        func attachIfNeeded(from view: UIView) {
            guard let sv = findEnclosingScrollView(from: view) else { return }
            if observedScrollView === sv, observation != nil { return }
            observation?.invalidate()
            observedScrollView = sv
            lastReportedY = nil
            observation = sv.observe(\.contentOffset, options: [.initial, .new]) { [weak self] scrollView, _ in
                let rawY = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
                let handle = { [weak self] in
                    guard let self else { return }
                    if let prev = self.lastReportedY, abs(rawY - prev) < 0.5 {
                        return
                    }
                    self.lastReportedY = rawY
                    self.onOffsetChange(rawY)
                }
                if Thread.isMainThread {
                    handle()
                } else {
                    DispatchQueue.main.async(execute: handle)
                }
            }
        }

        private func findEnclosingScrollView(from view: UIView) -> UIScrollView? {
            var current = view.superview
            while let v = current {
                if let sv = v as? UIScrollView {
                    return sv
                }
                current = v.superview
            }
            return nil
        }

        deinit {
            observation?.invalidate()
        }
    }
}
