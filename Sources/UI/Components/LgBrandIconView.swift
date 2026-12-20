import SwiftUI

/// LGplayer 品牌图标（使用新版官方品牌 Logo，统一覆盖桌面图标、欢迎页与登录页）。
struct LgBrandIconView: View {
    var size: CGFloat = 64
    var cornerRadius: CGFloat? = nil

    var body: some View {
        let radius = cornerRadius ?? (size * 15.0 / 64.0)
        Image("BrandIcon")
            .resizable()
            .scaledToFill()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            }
            .shadow(color: Color.black.opacity(0.35), radius: 12, x: 0, y: 5)
    }
}
