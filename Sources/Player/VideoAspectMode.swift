import Foundation

/// S5：播放画面比例档位（1:1 对齐安卓 player/VideoAspectMode.kt）。
enum VideoAspectMode: String, CaseIterable, Equatable, Sendable {
    case fit = "fit"
    case fill = "fill"
    case stretch = "stretch"
    case ratio16_9 = "16_9"
    case ratio4_3 = "4_3"
    case original = "original"

    var label: String {
        switch self {
        case .fit: return "适应屏幕"
        case .fill: return "填满屏幕"
        case .stretch: return "拉伸铺满"
        case .ratio16_9: return "16:9"
        case .ratio4_3: return "4:3"
        case .original: return "原始大小"
        }
    }

    func next() -> VideoAspectMode {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .fit }
        return all[(idx + 1) % all.count]
    }

    static func fromId(_ id: String?) -> VideoAspectMode {
        guard let id, let mode = VideoAspectMode(rawValue: id) else { return .fit }
        return mode
    }

    /// 对应 libmpv 属性组（keepaspect / panscan / video-aspect-override / video-unscaled）。
    var mpvProperties: (keepaspect: String, panscan: String, aspectOverride: String, unscaled: String) {
        switch self {
        case .fit:
            return ("yes", "0.0", "-1", "no")
        case .fill:
            return ("yes", "1.0", "-1", "no")
        case .stretch:
            return ("no", "0.0", "-1", "no")
        case .ratio16_9:
            return ("yes", "0.0", "16:9", "no")
        case .ratio4_3:
            return ("yes", "0.0", "4:3", "no")
        case .original:
            return ("yes", "0.0", "-1", "yes")
        }
    }
}
