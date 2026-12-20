import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }

    static func dynamic(
        light: UInt32,
        lightAlpha: Double = 1.0,
        dark: UInt32,
        darkAlpha: Double = 1.0
    ) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            let alpha = traits.userInterfaceStyle == .dark ? darkAlpha : lightAlpha
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: alpha)
        })
    }
}

/// 流光播放器动态日/夜间语义色表：
/// - 夜间模式：深海蓝黑底 + 流光极光蓝强调色，清澈通透不压抑；
/// - 日间模式：晨雾白底 + 纯白通透玻璃卡片 + 流光钴蓝强调色，明快有生机。
enum LgColors {
    static let bg = Color.dynamic(light: 0xF3F6FC, dark: 0x0C111E)
    static let bgElevated = Color.dynamic(light: 0xFFFFFF, dark: 0x151D30)
    static let bgElevated2 = Color.dynamic(light: 0xE8EEF8, dark: 0x202B44)
    static let fill = Color.dynamic(light: 0x0F172A, lightAlpha: 0.06, dark: 0xFFFFFF, darkAlpha: 0.09)
    static let separator = Color.dynamic(light: 0x0F172A, lightAlpha: 0.09, dark: 0xFFFFFF, darkAlpha: 0.10)

    static let label = Color.dynamic(light: 0x111827, dark: 0xF4F7FF)
    static let label2 = Color.dynamic(light: 0x475569, dark: 0xA6B3CC)
    static let label3 = Color.dynamic(light: 0x64748B, dark: 0x8290AB)
    static let warmLabel = Color.dynamic(light: 0x1E293B, dark: 0xF7F5F2)

    static let tint = Color.dynamic(light: 0x2563EB, dark: 0x60AEFF)
    static let primaryBlue = Color.dynamic(light: 0x2563EB, lightAlpha: 0.16, dark: 0x5CA8FF, darkAlpha: 0.24)
    static let accentBlue = Color.dynamic(light: 0x2563EB, dark: 0x60AEFF)
    static let progressBlue = Color.dynamic(light: 0x2563EB, dark: 0x60AEFF)
    static let tintSoft = Color.dynamic(light: 0x2563EB, lightAlpha: 0.12, dark: 0x60AEFF, darkAlpha: 0.18)

    static let success = Color.dynamic(light: 0x16A34A, dark: 0x34D399)
    static let onlineDot = Color.dynamic(light: 0x10B981, dark: 0x3DD6A8)
    static let warning = Color.dynamic(light: 0xD97706, dark: 0xFFD60A)
    static let danger = Color.dynamic(light: 0xDC2626, dark: 0xFF5A52)

    static let chromeSurface = Color.dynamic(light: 0xFFFFFF, lightAlpha: 0.72, dark: 0xFFFFFF, darkAlpha: 0.10)
    static let playerScrim = Color.black.opacity(0.55)
    static let modalScrim = Color.dynamic(light: 0x0F172A, lightAlpha: 0.32, dark: 0x000000, darkAlpha: 0.56)

    static let glassFill = Color.dynamic(light: 0xFFFFFF, lightAlpha: 0.78, dark: 0xFFFFFF, darkAlpha: 0.09)
    static let glassFillLight = Color.dynamic(light: 0xFFFFFF, lightAlpha: 0.86, dark: 0xFFFFFF, darkAlpha: 0.12)
    static let glassFillGroup = Color.dynamic(light: 0xFFFFFF, lightAlpha: 0.82, dark: 0x1E2942, darkAlpha: 0.58)
    static let glassFillActive = Color.dynamic(light: 0x2563EB, lightAlpha: 0.14, dark: 0x60AEFF, darkAlpha: 0.20)
    static let glassFillButton = Color.dynamic(light: 0xFFFFFF, lightAlpha: 0.84, dark: 0xFFFFFF, darkAlpha: 0.13)

    static let glassBorder = Color.dynamic(light: 0x0F172A, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.15)
    static let glassBorderLight = Color.dynamic(light: 0x0F172A, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.20)
    static let glassBorderSubtle = Color.dynamic(light: 0x0F172A, lightAlpha: 0.06, dark: 0xFFFFFF, darkAlpha: 0.12)
    static let glassHighlight = Color.dynamic(light: 0xFFFFFF, lightAlpha: 0.85, dark: 0xFFFFFF, darkAlpha: 0.20)
    static let glassHighlightStrong = Color.dynamic(light: 0xFFFFFF, lightAlpha: 0.95, dark: 0xFFFFFF, darkAlpha: 0.28)
    static let glassSeparator = Color.dynamic(light: 0x0F172A, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.10)
    static let glassSheetBg = Color.dynamic(light: 0xFFFFFF, lightAlpha: 0.92, dark: 0x1B2438, darkAlpha: 0.88)

    static let glassFallbackBase = Color.dynamic(light: 0xFFFFFF, dark: 0x1A2236)
    static let glassFallbackPrimaryBase = Color.dynamic(light: 0x2563EB, dark: 0x29395C)
    static let glassFallbackPrimaryPressedBase = Color.dynamic(light: 0x1D4ED8, dark: 0x354B78)
    static let glassBorderTopBright = Color.dynamic(light: 0xFFFFFF, lightAlpha: 0.90, dark: 0xFFFFFF, darkAlpha: 0.34)
    static let glassBorderMid = Color.dynamic(light: 0x0F172A, lightAlpha: 0.08, dark: 0xFFFFFF, darkAlpha: 0.15)
    static let glassBorderBottomDark = Color.dynamic(light: 0x0F172A, lightAlpha: 0.06, dark: 0x000000, darkAlpha: 0.24)

    static let detailPlayPillBg = Color.dynamic(light: 0x2563EB, dark: 0xEEF2FF)
    static let detailPlayPillProgressBg = Color.dynamic(light: 0x1D4ED8, dark: 0xCBD5E1)
    static let detailPlayPillPressedBg = Color.dynamic(light: 0x1E40AF, dark: 0xDCE3F0)
    static let detailPlayPillContent = Color.dynamic(light: 0xFFFFFF, dark: 0x111827)

    static let ratingStarCoral = Color(hex: 0xFF5A52)
    static let ratingBadgeBg = Color(hex: 0xF5C518)
    static let ratingBadgeContent = Color(hex: 0x050508)
    static let detailDarkMatteBg = Color.dynamic(light: 0xF3F6FC, dark: 0x0E1424)

    static let glassPrismCyan = Color(hex: 0x5CB4FF)
    static let glassPrismPink = Color(hex: 0xFF8CD2)

    static let bluRayFoilStart = Color(hex: 0xFDE68A)
    static let bluRayFoilMid = Color(hex: 0xFEF9C3)
    static let bluRayFoilEnd = Color(hex: 0xFCD34D)
    static let bluRayBackTop = Color(hex: 0x172036)
    static let bluRayBackBottom = Color(hex: 0x0B101D)

    static let favoritePink = Color(hex: 0xFF5C8A)
    static let otherServerAvatar = Color(hex: 0x2E7D64)
    static let galleryAvatar = Color(hex: 0x334E88)

    static let detailHeroBg = Color.dynamic(light: 0xDCE6F5, dark: 0x1F2C45)
    static let detailHeroScrimEnd = Color.dynamic(light: 0xF3F6FC, dark: 0x0E1526)
    static let detailPosterPlaceholder = Color.dynamic(light: 0xDCE5F2, dark: 0x273552)
    static let detailOverviewText = Color.dynamic(light: 0x334155, dark: 0xCBD5E1)
    static let detailMetaValueText = Color.dynamic(light: 0x1E293B, dark: 0xE2E8F0)
    static let detailDivider = Color.dynamic(light: 0xCBD5E1, lightAlpha: 0.65, dark: 0x283552, darkAlpha: 1.0)

    static let navScrimCool = Color.dynamic(light: 0xF3F6FC, dark: 0x0B101D)
    static let navScrimWarm = Color.dynamic(light: 0xF8F5F0, dark: 0x120E14)

    // 流光三色渐变
    static let liuguangStart = Color(hex: 0x4F8CFF)
    static let liuguangMid = Color(hex: 0xA86BFF)
    static let liuguangEnd = Color(hex: 0xFF7EB3)
    static let liuguangColors: [Color] = [liuguangStart, liuguangMid, liuguangEnd]

    static var liuguangGradient: LinearGradient {
        LinearGradient(colors: liuguangColors, startPoint: .leading, endPoint: .trailing)
    }

    // 卡片 / 演员 / 海报墙动态柔和占位调色板（10 个，日/夜间均有生机）
    static let placeholderTones: [Color] = [
        Color.dynamic(light: 0xDCE8F8, dark: 0x24364E),
        Color.dynamic(light: 0xF5E3DC, dark: 0x3F2F2E),
        Color.dynamic(light: 0xF5DCE7, dark: 0x432C3C),
        Color.dynamic(light: 0xD8F0E5, dark: 0x233E37),
        Color.dynamic(light: 0xE7DDF7, dark: 0x372D4F),
        Color.dynamic(light: 0xD6EFF2, dark: 0x223E45),
        Color.dynamic(light: 0xDCE4F7, dark: 0x283856),
        Color.dynamic(light: 0xF6ECD6, dark: 0x423828),
        Color.dynamic(light: 0xE4E2F5, dark: 0x31324B),
        Color.dynamic(light: 0xDCE7F4, dark: 0x27354A),
    ]

    static func placeholderTone(forKey key: String) -> Color {
        guard !key.isEmpty else { return defaultCardPlaceholder }
        var hash: UInt64 = 5381
        for byte in key.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return placeholderTones[Int(hash % UInt64(placeholderTones.count))]
    }

    static let defaultCardPlaceholder = Color.dynamic(light: 0xE2E8F4, dark: 0x28334A)
    static let defaultHeroPlaceholder = Color.dynamic(light: 0xDAE4F5, dark: 0x24344F)
    static let defaultStillPlaceholder = Color.dynamic(light: 0xDCE5F2, dark: 0x25344B)
    static let defaultArtPlaceholder = Color.dynamic(light: 0xD8E3F2, dark: 0x22324A)
    static let sheetHandleColor = Color.dynamic(light: 0x94A3B8, dark: 0x52617A)
    static let seriesHeroScrimEnd = Color.dynamic(light: 0xF3F6FC, dark: 0x1A1833)
    static let serverBadgeNeutral = Color.dynamic(light: 0xE2E8F0, dark: 0x2A3650)

    static let ambientDarkBase = Color.dynamic(light: 0xF3F6FC, dark: 0x0C111E)
    static let ambientPhotoTintTop = Color.dynamic(light: 0xEDF3FC, dark: 0x0E1526)
    static let ambientPhotoTintMid = Color.dynamic(light: 0xF3F6FC, dark: 0x0F172A)
    static let ambientPhotoTintBottom = Color.dynamic(light: 0xF7F9FD, dark: 0x0B101D)

    // 玻璃回退色
    static let glassFallbackSheetFill = glassFallbackBase.opacity(0.96)
    static let glassFallbackCardFill = glassFallbackBase.opacity(0.92)
    static let glassFallbackNavFill = glassFallbackBase.opacity(0.90)
    static let glassFallbackPrimaryButtonFill = glassFallbackPrimaryBase.opacity(0.94)
    static let sheetMatteFill = Color.dynamic(light: 0xFFFFFF, lightAlpha: 0.96, dark: 0x161E30, darkAlpha: 0.96)
}

/// 更有生机的日/夜间预模糊氛围底预设色表：
/// - 夜间：深海蓝黑基底 + 柔和极光蓝 / 紫罗兰 / 珊瑚青微光池；
/// - 日间：晨雾白基底 + 轻盈天蓝 / 熏衣草紫 / 樱花粉晨光池。
enum LgAmbientColors {
    static let overlayTop = Color.dynamic(light: 0xF3F6FC, dark: 0x0E1526)
    static let overlayMid = Color.dynamic(light: 0xF5F8FD, dark: 0x10182B)
    static let overlayBottom = Color.dynamic(light: 0xF3F6FC, dark: 0x0B101D)
    static let welcomeBase = Color.dynamic(light: 0xEEF3FB, dark: 0x0B101E)

    static let homeV0 = Color.dynamic(light: 0xEDF4FF, dark: 0x13203A)
    static let homeV1 = Color.dynamic(light: 0xF4F7FC, dark: 0x0E1629)
    static let homeV2 = Color.dynamic(light: 0xF7F9FD, dark: 0x0A101E)
    static let homeR0 = Color.dynamic(light: 0xBBD8FF, lightAlpha: 0.55, dark: 0x25539E, darkAlpha: 0.42)
    static let homeR1 = Color.dynamic(light: 0xDCC7FF, lightAlpha: 0.45, dark: 0x4A2B7C, darkAlpha: 0.34)
    static let homeR2 = Color.dynamic(light: 0xBCECE7, lightAlpha: 0.42, dark: 0x165A6B, darkAlpha: 0.32)

    static let detailV0 = Color.dynamic(light: 0xEDF3FC, dark: 0x142038)
    static let detailV1 = Color.dynamic(light: 0xF2F6FC, dark: 0x10192D)
    static let detailV2 = Color.dynamic(light: 0xF5F8FD, dark: 0x0D1424)
    static let detailV3 = Color.dynamic(light: 0xF7F9FD, dark: 0x0A101D)
    static let detailR0 = Color.dynamic(light: 0xC6DFFF, lightAlpha: 0.48, dark: 0x254E8F, darkAlpha: 0.38)
    static let detailR1 = Color.dynamic(light: 0xE3D2FF, lightAlpha: 0.42, dark: 0x452A73, darkAlpha: 0.30)

    static let seriesV0 = Color.dynamic(light: 0xF2EEFF, dark: 0x1B1A38)
    static let seriesV1 = Color.dynamic(light: 0xF5F5FC, dark: 0x13162D)
    static let seriesV2 = Color.dynamic(light: 0xF6F8FD, dark: 0x0E1223)
    static let seriesV3 = Color.dynamic(light: 0xF7F9FD, dark: 0x0A0E1B)
    static let seriesR0 = Color.dynamic(light: 0xD9C6FF, lightAlpha: 0.50, dark: 0x4F2D8A, darkAlpha: 0.38)
    static let seriesR1 = Color.dynamic(light: 0xFFD0E4, lightAlpha: 0.40, dark: 0x6E2758, darkAlpha: 0.28)

    static let settingsV0 = Color.dynamic(light: 0xEEF5FF, dark: 0x131F38)
    static let settingsV1 = Color.dynamic(light: 0xF4F7FC, dark: 0x0E1628)
    static let settingsV2 = Color.dynamic(light: 0xF7F9FD, dark: 0x0A101D)
    static let settingsR0 = Color.dynamic(light: 0xC2DFFF, lightAlpha: 0.50, dark: 0x1E4B8E, darkAlpha: 0.38)
    static let settingsR1 = Color.dynamic(light: 0xD9F0EB, lightAlpha: 0.45, dark: 0x165662, darkAlpha: 0.32)
    static let settingsR2 = Color.dynamic(light: 0xE4D5FF, lightAlpha: 0.42, dark: 0x422B70, darkAlpha: 0.30)
}
