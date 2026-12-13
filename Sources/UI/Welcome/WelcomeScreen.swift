import SwiftUI
import UIKit

/// -9° 斜铺竖版海报墙（1:1 照抄安卓 WelcomeScreen.kt 的 AnimatedTmdbPosterWall）。
struct AnimatedPosterWall: View {
    var posterUrls: [URL] = []
    var wallOpacity: Double = 1.0

    @Environment(\.lgDecorativeMotionEnabled) private var motionEnabled
    @State private var driftForward = false

    private let tileTones: [Color] = [
        Color(hex: 0x2B3441), Color(hex: 0x3A2F2C), Color(hex: 0x2D3A33), Color(hex: 0x3A3042),
        Color(hex: 0x2F3A48), Color(hex: 0x41382B), Color(hex: 0x33323B), Color(hex: 0x2A3B3D),
        Color(hex: 0x3D2C33), Color(hex: 0x2E3340),
    ]

    var body: some View {
        GeometryReader { geo in
            let wallWidth = max(geo.size.width, 320)
            let tileWidth = (wallWidth - 5 * 12) / 6
            let tileHeight = tileWidth * 1.5

            Color.clear
                .overlay(alignment: .topLeading) {
                VStack(spacing: 12) {
                    ForEach(0..<5, id: \.self) { rowIdx in
                        let direction: CGFloat = (rowIdx % 2 == 0) ? 1 : -1
                        let speedFactor: CGFloat = 0.85 + CGFloat(rowIdx % 3) * 0.15
                        let shift: CGFloat = motionEnabled ? (driftForward ? 90 : -90) * direction * speedFactor : 0

                        HStack(spacing: 12) {
                            ForEach(0..<6, id: \.self) { colIdx in
                                let idx = rowIdx * 6 + colIdx
                                let tone = tileTones[(idx * 7) % tileTones.count]
                                let url = posterUrls.isEmpty ? nil : posterUrls[idx % posterUrls.count]
                                ZStack {
                                    tone
                                    if let url {
                                        LgCachedImage(url: url, contentMode: .fill)
                                    }
                                }
                                .frame(width: tileWidth, height: tileHeight)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                        .frame(width: wallWidth, alignment: .leading)
                        .offset(x: shift)
                    }
                }
                .frame(width: wallWidth, alignment: .topLeading)
                .offset(x: -proxy.size.width * 0.36, y: -proxy.size.height * 0.08)
                .rotationEffect(.degrees(-9))
                .opacity(wallOpacity)
            }
            .clipped()
            .onAppear {
                guard motionEnabled else { return }
                withAnimation(.linear(duration: 26).repeatForever(autoreverses: true)) {
                    driftForward = true
                }
            }
        }
    }
}

/// 欢迎页（1:1 照抄安卓 WelcomeScreen.kt，对应截图 01_welcome）。
struct WelcomeScreen: View {
    var posterUrls: [URL] = []
    var onGalleryLogin: () -> Void
    var onAddOtherServer: () -> Void
    var onEnterHome: () -> Void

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

                    Text("先不登录，进入首页")
                        .lgTextStyle(LgType.subhead)
                        .foregroundColor(LgColors.label2)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .lgLiquidGlassButton(
                            shape: Capsule(style: .continuous),
                            fill: LgLiquidGlassDefaults.clearFill,
                            useMaterial: false,
                            action: onEnterHome
                        )
                        .accessibilityIdentifier("welcome_enter_home_button")
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
        }
        .preferredColorScheme(.dark)
    }
}
