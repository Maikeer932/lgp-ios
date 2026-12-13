import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

/// 流光播放器语义色表（1:1 照抄安卓 ui/theme/LgColors.kt 的 LgDarkColors，仅深色模式）。
enum LgColors {
    static let bg = Color(hex: 0x0B0B0D)
    static let bgElevated = Color(hex: 0x161618)
    static let bgElevated2 = Color(hex: 0x26262B)
    static let fill = Color.white.opacity(0.08)
    static let separator = Color.white.opacity(0.09)

    static let label = Color(hex: 0xF4F4F5)
    static let label2 = Color(hex: 0xA1A1AA)
    static let label3 = Color(hex: 0x8B8B94)
    static let warmLabel = Color(hex: 0xF7F4F0)

    static let tint = Color.white.opacity(0.88)
    static let primaryBlue = Color.white.opacity(0.22)
    static let accentBlue = Color.white.opacity(0.88)
    static let progressBlue = Color.white.opacity(0.85)
    static let tintSoft = Color.white.opacity(0.16)

    static let success = Color(hex: 0x30D158)
    static let onlineDot = Color(hex: 0x3DD6A8)
    static let warning = Color(hex: 0xFFD60A)
    static let danger = Color(hex: 0xFF453A)

    static let chromeSurface = Color.white.opacity(0.10)
    static let playerScrim = Color.black.opacity(0.55)
    static let modalScrim = Color.black.opacity(0.55)

    static let glassFill = Color.white.opacity(0.08)
    static let glassFillLight = Color.white.opacity(0.10)
    static let glassFillGroup = Color.white.opacity(0.07)
    static let glassFillActive = Color.white.opacity(0.16)
    static let glassFillButton = Color.white.opacity(0.12)

    static let glassBorder = Color.white.opacity(0.14)
    static let glassBorderLight = Color.white.opacity(0.18)
    static let glassBorderSubtle = Color.white.opacity(0.12)
    static let glassHighlight = Color.white.opacity(0.18)
    static let glassHighlightStrong = Color.white.opacity(0.25)
    static let glassSeparator = Color.white.opacity(0.09)
    static let glassSheetBg = Color(hex: 0x262C3C, alpha: 0.62)

    static let glassFallbackBase = Color(hex: 0x1E2230)
    static let glassFallbackPrimaryBase = Color(hex: 0x2C3244)
    static let glassFallbackPrimaryPressedBase = Color(hex: 0x3A4258)
    static let glassBorderTopBright = Color.white.opacity(0.34)
    static let glassBorderMid = Color.white.opacity(0.14)
    static let glassBorderBottomDark = Color.black.opacity(0.24)

    static let detailPlayPillBg = Color(hex: 0xEDEDEF)
    static let detailPlayPillProgressBg = Color(hex: 0xD3D5DA)
    static let detailPlayPillPressedBg = Color(hex: 0xE0E0E5)
    static let detailPlayPillContent = Color(hex: 0x18181B)

    static let ratingStarCoral = Color(hex: 0xFF5A52)
    static let ratingBadgeBg = Color(hex: 0xF5C518)
    static let ratingBadgeContent = Color(hex: 0x050508)
    static let detailDarkMatteBg = Color(hex: 0x111215)

    static let glassPrismCyan = Color(hex: 0x78B9FF)
    static let glassPrismPink = Color(hex: 0xFF8CD2)

    static let bluRayFoilStart = Color(hex: 0xFDE68A)
    static let bluRayFoilMid = Color(hex: 0xFEF9C3)
    static let bluRayFoilEnd = Color(hex: 0xFCD34D)
    static let bluRayBackTop = Color(hex: 0x13151D)
    static let bluRayBackBottom = Color(hex: 0x090A0F)

    static let favoritePink = Color(hex: 0xFF5C8A)
    static let otherServerAvatar = Color(hex: 0x3A5A40)
    static let galleryAvatar = Color(hex: 0x2C3244)

    static let detailHeroBg = Color(hex: 0x26303E)
    static let detailHeroScrimEnd = Color(hex: 0x141A24)
    static let detailPosterPlaceholder = Color(hex: 0x343F50)
    static let detailOverviewText = Color(hex: 0xC7C7CC)
    static let detailMetaValueText = Color(hex: 0xE4E4E7)
    static let detailDivider = Color(hex: 0x26262B)

    static let navScrimCool = Color(hex: 0x0A0D15)
    static let navScrimWarm = Color(hex: 0x0F0B07)

    // 流光三色渐变（仅用于图标/彩蛋/流光下拉刷新，不当按钮色）
    static let liuguangStart = Color(hex: 0x5B8CFF)
    static let liuguangMid = Color(hex: 0xA86BFF)
    static let liuguangEnd = Color(hex: 0xFF8FB1)
    static let liuguangColors: [Color] = [liuguangStart, liuguangMid, liuguangEnd]

    static var liuguangGradient: LinearGradient {
        LinearGradient(colors: liuguangColors, startPoint: .leading, endPoint: .trailing)
    }

    // 卡片 / 演员 / 海报墙柔和暗色占位调色板（10 个）
    static let placeholderTones: [Color] = [
        Color(hex: 0x2B3441),
        Color(hex: 0x3A2F2C),
        Color(hex: 0x3D2C33),
        Color(hex: 0x2D3A33),
        Color(hex: 0x3A3042),
        Color(hex: 0x2A3B3D),
        Color(hex: 0x2F3A48),
        Color(hex: 0x41382B),
        Color(hex: 0x33323B),
        Color(hex: 0x2E3340),
    ]

    static func placeholderTone(forKey key: String) -> Color {
        guard !key.isEmpty else { return defaultCardPlaceholder }
        var hash: UInt64 = 5381
        for byte in key.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return placeholderTones[Int(hash % UInt64(placeholderTones.count))]
    }

    static let defaultCardPlaceholder = Color(hex: 0x33323B)
    static let defaultHeroPlaceholder = Color(hex: 0x2F3A48)
    static let defaultStillPlaceholder = Color(hex: 0x2B3441)
    static let defaultArtPlaceholder = Color(hex: 0x283240)
    static let sheetHandleColor = Color(hex: 0x48484F)
    static let seriesHeroScrimEnd = Color(hex: 0x221A2C)
    static let serverBadgeNeutral = Color(hex: 0x333338)

    static let ambientDarkBase = Color(hex: 0x0B0B0D)
    static let ambientPhotoTintTop = Color(hex: 0x090B10)
    static let ambientPhotoTintMid = Color(hex: 0x0B0D12)
    static let ambientPhotoTintBottom = Color(hex: 0x0A0B0F)

    // 玻璃回退色（照抄 LgGlass.kt）
    static let glassFallbackSheetFill = glassFallbackBase.opacity(0.98)
    static let glassFallbackCardFill = glassFallbackBase.opacity(0.94)
    static let glassFallbackNavFill = glassFallbackBase.opacity(0.90)
    static let glassFallbackPrimaryButtonFill = glassFallbackPrimaryBase.opacity(0.92)
    static let sheetMatteFill = Color(hex: 0x1A1C22, alpha: 0.96)
}

/// 预模糊氛围底预设色表（1:1 照抄安卓 ui/theme/LgAmbientColors.kt）。
enum LgAmbientColors {
    static let overlayTop = Color(hex: 0x0A0B0E)
    static let overlayMid = Color(hex: 0x0C0D11)
    static let overlayBottom = Color(hex: 0x08090B)
    static let welcomeBase = Color(hex: 0x090A0D)

    static let homeV0 = Color(hex: 0x121318)
    static let homeV1 = Color(hex: 0x0B0C10)
    static let homeV2 = Color(hex: 0x08090B)
    static let homeR0 = Color(hex: 0x1A1C22)
    static let homeR1 = Color(hex: 0x14151A)
    static let homeR2 = Color(hex: 0x101116)

    static let detailV0 = Color(hex: 0x131419)
    static let detailV1 = Color(hex: 0x0D0E12)
    static let detailV2 = Color(hex: 0x0A0B0E)
    static let detailV3 = Color(hex: 0x08090B)
    static let detailR0 = Color(hex: 0x1B1D24)
    static let detailR1 = Color(hex: 0x13151B)

    static let seriesV0 = Color(hex: 0x14141A)
    static let seriesV1 = Color(hex: 0x0E0F14)
    static let seriesV2 = Color(hex: 0x0A0B0E)
    static let seriesV3 = Color(hex: 0x08090B)
    static let seriesR0 = Color(hex: 0x1C1D24)
    static let seriesR1 = Color(hex: 0x14151B)

    static let settingsV0 = Color(hex: 0x131418)
    static let settingsV1 = Color(hex: 0x0C0D11)
    static let settingsV2 = Color(hex: 0x08090B)
    static let settingsR0 = Color(hex: 0x1B1C22)
    static let settingsR1 = Color(hex: 0x131419)
    static let settingsR2 = Color(hex: 0x0F1014)
}
