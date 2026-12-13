import Foundation

enum QualityLimitOption: Int, CaseIterable, Codable {
    case original = 0
    case mbps20 = 20
    case mbps10 = 10
    case mbps6 = 6
    case mbps3 = 3

    var label: String {
        switch self {
        case .original: return "原画"
        case .mbps20: return "20M"
        case .mbps10: return "10M"
        case .mbps6: return "6M"
        case .mbps3: return "3M"
        }
    }

    var bitrateBps: Int64 {
        rawValue <= 0 ? 0 : Int64(rawValue) * 1_000_000
    }

    static func fromMbps(_ mbps: Int) -> QualityLimitOption {
        QualityLimitOption(rawValue: mbps) ?? .original
    }
}

struct ServerProfile: Codable, Equatable, Identifiable {
    static let galleryServerId = "gallery"
    static let galleryHost = "jf.dqx99999.shop"
    static let galleryBaseUrl = "https://jf.dqx99999.shop"
    static let galleryLine2Host = "line2.dqx99999.shop"
    static let galleryLine2Url = "https://line2.dqx99999.shop"
    static let defaultPreferLine2 = false

    var id: String
    var name: String
    var serverName: String = ""
    var serverType: String = "emby"
    var serverVersion: String = ""
    var urls: [String]
    var activeUrlIndex: Int = 0
    var lockedUrlIndex: Int? = nil
    var accessToken: String = ""
    var userId: String = ""
    var username: String = ""
    var maxBitrateMbps: Int = 0
    var decodeModeId: String = "hw"
    var decodeModeUserSelected: Bool = false
    var lastLatencyCheckMs: Int64 = 0
    var lastMeasuredLatencyMs: [String: Int64] = [:]
    var iconUrl: String? = nil

    var activeUrl: String {
        guard !urls.isEmpty else { return "" }
        let idx = min(max(lockedUrlIndex ?? activeUrlIndex, 0), urls.count - 1)
        return urls[idx].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    var displayName: String {
        let remark = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let srvName = serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let validRemark: String? = (!remark.isEmpty && (cleanUser.isEmpty || remark.caseInsensitiveCompare(cleanUser) != .orderedSame)) ? remark : nil
        if let validRemark { return validRemark }
        if !srvName.isEmpty { return srvName }
        if isGallery { return "流光画廊" }
        let host = Self.extractHost(activeUrl)
        if !host.isEmpty { return host }
        return remark.isEmpty ? "Emby 服务器" : remark
    }

    var isGallery: Bool {
        Self.isGalleryUrl(activeUrl) || urls.contains { Self.isGalleryUrl($0) }
    }

    var hasValidSession: Bool {
        !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !userId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !activeUrl.isEmpty
    }

    var activeUrlLatencyMs: Int64? {
        lastMeasuredLatencyMs[activeUrl]
    }

    var qualityLimit: QualityLimitOption {
        isGallery ? .original : .fromMbps(maxBitrateMbps)
    }

    static func isGalleryUrl(_ rawUrl: String) -> Bool {
        let host = extractHost(rawUrl)
        return host.caseInsensitiveCompare(galleryHost) == .orderedSame ||
            host.caseInsensitiveCompare(galleryLine2Host) == .orderedSame
    }

    static func isGalleryLine2Url(_ rawUrl: String) -> Bool {
        extractHost(rawUrl).caseInsensitiveCompare(galleryLine2Host) == .orderedSame
    }

    static func galleryRouteDisplayName(_ rawUrl: String) -> String {
        let host = extractHost(rawUrl)
        if host.caseInsensitiveCompare(galleryHost) == .orderedSame { return "主线路" }
        if host.caseInsensitiveCompare(galleryLine2Host) == .orderedSame { return "白线" }
        return rawUrl
    }

    static func extractHost(_ rawUrl: String) -> String {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        return URLComponents(string: withScheme)?.host?.lowercased() ?? ""
    }

    static func extractHostPortKey(_ rawUrl: String) -> String {
        let trimmed = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let comps = URLComponents(string: withScheme),
              let host = comps.host?.lowercased(), !host.isEmpty else {
            return ""
        }
        let port: Int
        if let p = comps.port, p > 0 {
            port = p
        } else if comps.scheme?.lowercased() == "http" {
            port = 80
        } else {
            port = 443
        }
        return "\(host):\(port)"
    }
}

enum GalleryFeatureGate {
    static func enableWatchParty(_ profile: ServerProfile?) -> Bool { profile?.isGallery == true }
    static func enableLgHeaders(_ profile: ServerProfile?) -> Bool { profile?.isGallery == true }
    static func enableDetailPlaybackPrefetch(_ profile: ServerProfile?) -> Bool { profile?.isGallery == true }
    static func enablePublicInfoPrewarm(_ profile: ServerProfile?) -> Bool { profile?.isGallery == true }
    static func enableResumePrefetchTrigger(_ profile: ServerProfile?) -> Bool { profile?.isGallery == true }
    static func enableTelegramProfile(_ profile: ServerProfile?) -> Bool { profile?.isGallery == true }
}

enum GalleryRoutePolicy {
    static let meCacheTtlMs: Int64 = 24 * 60 * 60 * 1000

    static func applyLine2Entitlement(_ profile: ServerProfile, hasLine2: Bool) -> ServerProfile {
        guard profile.isGallery else { return profile }
        var copy = profile
        if hasLine2 {
            let newUrls = [ServerProfile.galleryBaseUrl, ServerProfile.galleryLine2Url]
            let defaultIdx = ServerProfile.defaultPreferLine2 ? 1 : 0
            let keptLocked = profile.lockedUrlIndex.map { min(max($0, 0), newUrls.count - 1) }
            let nextActive: Int
            if let keptLocked {
                nextActive = keptLocked
            } else if profile.urls.count >= 2 {
                nextActive = min(max(profile.activeUrlIndex, 0), newUrls.count - 1)
            } else {
                nextActive = defaultIdx
            }
            copy.urls = newUrls
            copy.activeUrlIndex = nextActive
            copy.lockedUrlIndex = keptLocked
        } else {
            copy.urls = [ServerProfile.galleryBaseUrl]
            copy.activeUrlIndex = 0
            copy.lockedUrlIndex = nil
        }
        return copy
    }

    static func isLine2NotWhitelistedError(statusCode: Int, responseBody: String) -> Bool {
        statusCode == 403 && responseBody.range(of: "line2_not_whitelisted", options: .caseInsensitive) != nil
    }

    static func fallbackToMainLine(_ profile: ServerProfile) -> ServerProfile {
        guard profile.isGallery else { return profile }
        var copy = profile
        copy.urls = [ServerProfile.galleryBaseUrl]
        copy.activeUrlIndex = 0
        copy.lockedUrlIndex = nil
        return copy
    }
}
