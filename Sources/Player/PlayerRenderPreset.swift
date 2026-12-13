import Foundation

/// 真机渲染试验预设（M1-P5/P7/P9：存进 UserDefaults，下次打开播放器生效；默认与 E2E 均使用预设 8）。
enum PlayerRenderPreset: Int, CaseIterable {
    case preset1 = 1
    case preset2 = 2
    case preset3 = 3
    case preset4 = 4
    case preset5 = 5
    case preset6 = 6
    case preset7 = 7
    case preset8 = 8
    case preset10 = 10
    case preset11 = 11

    private static let storageKey = "lg_player_render_preset"
    private static let migratedP11Key = "lg_player_render_preset_migrated_p11"

    var label: String {
        switch self {
        case .preset1: return "预设 1：现状"
        case .preset2: return "预设 2：display-fps-override=60"
        case .preset3: return "预设 3：display-fps-override=120"
        case .preset4: return "预设 4：vulkan-swap-mode=mailbox"
        case .preset5: return "预设 5：hwdec=videotoolbox-copy"
        case .preset6: return "预设 6：video-sync=display-resample"
        case .preset7: return "预设 7：不手设 drawableSize"
        case .preset8: return "预设 8：整数防抖+首帧锁定+VP9硬解（默认）"
        case .preset10: return "预设 10：预设 8 + vd-lavc-dr=no"
        case .preset11: return "预设 11：预设 8 + VP9 硬解试验"
        }
    }

    static var stored: PlayerRenderPreset {
        let ud = UserDefaults.standard
        if !ud.bool(forKey: migratedP11Key) {
            ud.set(PlayerRenderPreset.preset8.rawValue, forKey: storageKey)
            ud.set(true, forKey: migratedP11Key)
        }
        let raw = ud.integer(forKey: storageKey)
        if raw == 9 {
            ud.set(PlayerRenderPreset.preset8.rawValue, forKey: storageKey)
            return .preset8
        }
        return PlayerRenderPreset(rawValue: raw) ?? .preset8
    }

    static var effectiveForNewSession: PlayerRenderPreset {
        if E2ETraceBuffer.isEnabled { return .preset8 }
        return stored
    }

    @discardableResult
    static func cycleNext() -> PlayerRenderPreset {
        let all = allCases
        let current = stored
        let idx = all.firstIndex(of: current) ?? 0
        let next = all[(idx + 1) % all.count]
        UserDefaults.standard.set(next.rawValue, forKey: storageKey)
        return next
    }
}

