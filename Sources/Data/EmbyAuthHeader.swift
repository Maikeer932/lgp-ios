import Foundation

enum EmbyAuthHeader {
    static let clientName = "LiuguangPlayer"

    static func build(
        device: String,
        deviceId: String,
        version: String,
        token: String? = nil
    ) -> String {
        let trimmedDevice = device.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeDevice = sanitize(trimmedDevice.isEmpty ? "iPhone" : trimmedDevice)
        let safeDeviceId = sanitize(deviceId)
        let trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeVersion = sanitize(trimmedVersion.isEmpty ? "0.5.0" : trimmedVersion)
        let base = "MediaBrowser Client=\"\(clientName)\", Device=\"\(safeDevice)\", DeviceId=\"\(safeDeviceId)\", Version=\"\(safeVersion)\""
        let trimmedToken = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedToken.isEmpty {
            return "\(base), Token=\"\(sanitize(trimmedToken))\""
        }
        return base
    }

    private static func sanitize(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum TimeTicks {
    static let ticksPerSecond: Int64 = 10_000_000

    static func secondsToTicks(_ seconds: Double) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int64((seconds * Double(ticksPerSecond)).rounded())
    }

    static func ticksToSeconds(_ ticks: Int64) -> Double {
        guard ticks > 0 else { return 0 }
        return Double(ticks) / Double(ticksPerSecond)
    }

    static func formatSeconds(_ totalSeconds: Int64) -> String {
        let sec = max(0, totalSeconds)
        let hours = sec / 3600
        let minutes = (sec % 3600) / 60
        let seconds = sec % 60
        if hours > 0 {
            return String(format: "%lld:%02lld:%02lld", hours, minutes, seconds)
        } else {
            return String(format: "%02lld:%02lld", minutes, seconds)
        }
    }

    static func formatTicks(_ ticks: Int64?) -> String {
        guard let ticks, ticks > 0 else { return "00:00" }
        return formatSeconds(ticks / ticksPerSecond)
    }
}

struct TrackOption: Equatable, Identifiable {
    let id: Int
    let title: String
    let language: String?
    var isExternal: Bool = false
    var isSelected: Bool = false
    var codec: String? = nil

    func displayLabel() -> String {
        var parts: [String] = []
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty { parts.append(cleanTitle) }
        if let lang = language?.trimmingCharacters(in: .whitespacesAndNewlines),
           !lang.isEmpty,
           cleanTitle.range(of: lang, options: .caseInsensitive) == nil {
            parts.append(lang.uppercased())
        }
        if isExternal {
            parts.append("外挂")
        }
        return parts.isEmpty ? "轨道 #\(id)" : parts.joined(separator: " · ")
    }
}

enum SubtitleSelector {
    private static let chineseLangCodes: Set<String> = [
        "chi", "zho", "chs", "cht", "zh", "zh-cn", "zh-tw", "zh-hk", "zh-sg",
        "zh-hans", "zh-hant", "cmn", "chinese",
    ]

    static func isChineseSubtitle(_ track: TrackOption) -> Bool {
        if let rawLang = track.language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "_", with: ""),
           !rawLang.isEmpty {
            let normLang = track.language!.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "_", with: "-")
            if chineseLangCodes.contains(normLang) { return true }
            if normLang.hasPrefix("zh-") || normLang.hasPrefix("chi-") || normLang.hasPrefix("zho-") {
                return true
            }
        }
        return track.title.contains("中")
    }

    static func selectDefaultChineseSubtitle(_ tracks: [TrackOption]) -> TrackOption? {
        tracks.first { isChineseSubtitle($0) }
    }
}
