import Foundation
import Network
import Security
import UIKit

struct UserSession: Equatable {
    let accessToken: String
    let userId: String
    let username: String
}

/// Keychain 令牌存储抽象（默认使用系统 Keychain，单测可注入内存实现）。
protocol TokenKeychainStoring: AnyObject {
    func saveToken(_ token: String, forServerId serverId: String)
    func loadToken(forServerId serverId: String) -> String?
    func deleteToken(forServerId serverId: String)
}

final class SystemKeychainTokenStore: TokenKeychainStoring {
    private let service = "com.liuguang.player.tokens"

    func saveToken(_ token: String, forServerId serverId: String) {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serverId,
        ]
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    func loadToken(forServerId serverId: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serverId,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func deleteToken(forServerId serverId: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serverId,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

final class InMemoryTokenStore: TokenKeychainStoring {
    private var storage: [String: String] = [:]
    func saveToken(_ token: String, forServerId serverId: String) { storage[serverId] = token }
    func loadToken(forServerId serverId: String) -> String? { storage[serverId] }
    func deleteToken(forServerId serverId: String) { storage.removeValue(forKey: serverId) }
}

enum SubtitlePreference: String, CaseIterable, Codable {
    case chinese = "chinese"
    case original = "original"
    case off = "off"

    var label: String {
        switch self {
        case .chinese: return "优先中文"
        case .original: return "原始"
        case .off: return "关闭"
        }
    }
}

enum DecodeModeOption: String, CaseIterable, Codable {
    case hardware = "hw"
    case software = "sw"

    var label: String {
        switch self {
        case .hardware: return "硬解"
        case .software: return "软解"
        }
    }
}

enum AppAppearanceMode: String, CaseIterable, Codable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "日间模式"
        case .dark: return "夜间模式"
        }
    }
}

/// 多服务器会话与偏好设置存储（1:1 照抄安卓 SessionStore.kt，令牌单独存 Keychain）。
final class SessionStore: ObservableObject, @unchecked Sendable {
    static let defaultDoubleTapSeekSeconds = 10
    static let allowedDoubleTapSeekSeconds = [3, 5, 10]
    static let defaultLongPressSpeed: Double = 2.0
    static let allowedLongPressSpeeds: [Double] = [1.5, 2.0, 3.0]
    static let defaultPlayerMaxCacheWifiMb = 500
    static let defaultPlayerMaxCacheMobileMb = 150
    static let allowedPlayerMaxCacheMb = [150, 300, 500, 1024, 2048, 4096]

    private enum Keys {
        static let deviceId = "lg_device_id"
        static let serversJson = "lg_servers_json_v1"
        static let activeServerId = "lg_active_server_id"
        static let localProxyEnabled = "lg_local_proxy_enabled"
        static let diagnosticsEnabled = "lg_diagnostics_enabled"
        static let videoAspectMode = "lg_video_aspect_mode"
        static let lastUpdateCheckMs = "lg_last_update_check_ms"
        static let doubleTapSeekSeconds = "lg_double_tap_seek_seconds"
        static let longPressSpeed = "lg_long_press_speed"
        static let subtitlePreference = "lg_subtitle_preference"
        static let playerMaxCacheEnabled = "lg_player_max_cache_enabled"
        static let playerMaxCacheWifiMb = "lg_player_max_cache_wifi_mb"
        static let playerMaxCacheMobileMb = "lg_player_max_cache_mobile_mb"
        static let appearanceMode = "lg_appearance_mode"
        static let categorySortOption = "lg_category_sort_option"
        static let categorySortDescending = "lg_category_sort_descending"
        static let recentSearches = "lg_recent_searches"
    }

    private let defaults: UserDefaults
    private let keychain: TokenKeychainStoring
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    @Published private(set) var servers: [ServerProfile] = []
    @Published private(set) var activeServer: ServerProfile? = nil
    @Published private(set) var categoryPrefsVersion: Int = 0

    init(
        userDefaults: UserDefaults = .standard,
        keychain: TokenKeychainStoring = SystemKeychainTokenStore()
    ) {
        self.defaults = userDefaults
        self.keychain = keychain
        reload()
    }

    var deviceId: String {
        if let existing = defaults.string(forKey: Keys.deviceId), !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString
        defaults.set(created, forKey: Keys.deviceId)
        return created
    }

    var deviceName: String {
        Self.resolveHardwareModelIdentifier()
    }

    /// 读取设备具体硬件型号（如 iPhone17,1）；模拟器回退 SIMULATOR_MODEL_IDENTIFIER，最终兜底 "iPhone"。
    static func resolveHardwareModelIdentifier(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        let machine = withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }.trimmingCharacters(in: .whitespacesAndNewlines)

        let simulatorArchs: Set<String> = ["arm64", "x86_64", "i386"]
        if !machine.isEmpty && !simulatorArchs.contains(machine) {
            return machine
        }
        if let simModel = environment["SIMULATOR_MODEL_IDENTIFIER"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !simModel.isEmpty {
            return simModel
        }
        return "iPhone"
    }

    var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.5.0"
    }

    var appBuildCode: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1"
    }

    var hasAnySavedServer: Bool {
        servers.contains { $0.hasValidSession }
    }

    func getGalleryServer() -> ServerProfile? {
        servers.first { $0.isGallery && $0.hasValidSession }
    }

    func getGallerySession() -> UserSession? {
        guard let g = getGalleryServer() else { return nil }
        return UserSession(accessToken: g.accessToken, userId: g.userId, username: g.username)
    }

    func getServer(byId id: String) -> ServerProfile? {
        servers.first { $0.id == id }
    }

    func upsertServer(_ profile: ServerProfile, setActive: Bool = true) {
        var current = servers
        if let idx = current.firstIndex(where: { $0.id == profile.id }) {
            current[idx] = profile
        } else {
            current.append(profile)
        }
        if !profile.accessToken.isEmpty {
            keychain.saveToken(profile.accessToken, forServerId: profile.id)
        }
        let activeId = setActive ? profile.id : (defaults.string(forKey: Keys.activeServerId) ?? profile.id)
        persistServers(current, activeId: activeId)
    }

    @discardableResult
    func setActiveServer(id: String) -> Bool {
        guard let target = servers.first(where: { $0.id == id }) else { return false }
        defaults.set(target.id, forKey: Keys.activeServerId)
        activeServer = target
        return true
    }

    func removeServer(id: String) {
        keychain.deleteToken(forServerId: id)
        let current = servers.filter { $0.id != id }
        let activeId = defaults.string(forKey: Keys.activeServerId)
        let nextActiveId = (activeId == id) ? current.first?.id : activeId
        persistServers(current, activeId: nextActiveId)
    }

    func updateServer(id: String, transform: (ServerProfile) -> ServerProfile) {
        var current = servers
        guard let idx = current.firstIndex(where: { $0.id == id }) else { return }
        let updated = transform(current[idx])
        current[idx] = updated
        if !updated.accessToken.isEmpty {
            keychain.saveToken(updated.accessToken, forServerId: updated.id)
        }
        let activeId = defaults.string(forKey: Keys.activeServerId)
        persistServers(current, activeId: activeId)
    }

    var activeServerId: String? {
        activeServer?.id
    }

    func clearSession(serverId: String) {
        keychain.deleteToken(forServerId: serverId)
        updateServer(id: serverId) { cur in
            var copy = cur
            copy.accessToken = ""
            copy.userId = ""
            return copy
        }
    }

    func clearAllForTesting() {
        for s in servers {
            keychain.deleteToken(forServerId: s.id)
        }
        defaults.removeObject(forKey: Keys.serversJson)
        defaults.removeObject(forKey: Keys.activeServerId)
        servers = []
        activeServer = nil
    }

    func getSession() -> UserSession? {
        guard let active = activeServer, active.hasValidSession else { return nil }
        return UserSession(accessToken: active.accessToken, userId: active.userId, username: active.username)
    }

    func saveGallerySession(_ session: UserSession) {
        var profile = getServer(byId: ServerProfile.galleryServerId) ?? ServerProfile(
            id: ServerProfile.galleryServerId,
            name: "流光画廊",
            serverName: "流光画廊",
            serverType: "emby",
            urls: [ServerProfile.galleryBaseUrl]
        )
        profile.accessToken = session.accessToken
        profile.userId = session.userId
        profile.username = session.username
        upsertServer(profile, setActive: true)
    }

    func currentAuthHeader(tokenOverride: String? = nil) -> String {
        EmbyAuthHeader.build(
            device: deviceName,
            deviceId: deviceId,
            version: appVersion,
            token: tokenOverride ?? getSession()?.accessToken
        )
    }

    // --- 偏好设置 ---

    var decodeMode: DecodeModeOption {
        get {
            let raw = activeServer?.decodeModeId ?? DecodeModeOption.hardware.rawValue
            return DecodeModeOption(rawValue: raw) ?? .hardware
        }
        set {
            guard let active = activeServer else { return }
            updateServer(id: active.id) { s in
                var copy = s
                copy.decodeModeId = newValue.rawValue
                copy.decodeModeUserSelected = true
                return copy
            }
        }
    }

    var subtitlePreference: SubtitlePreference {
        get {
            let raw = defaults.string(forKey: Keys.subtitlePreference) ?? SubtitlePreference.chinese.rawValue
            return SubtitlePreference(rawValue: raw) ?? .chinese
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.subtitlePreference) }
    }

    var longPressSpeed: Double {
        get {
            let v = defaults.double(forKey: Keys.longPressSpeed)
            return Self.allowedLongPressSpeeds.contains(v) ? v : Self.defaultLongPressSpeed
        }
        set {
            let clean = Self.allowedLongPressSpeeds.contains(newValue) ? newValue : Self.defaultLongPressSpeed
            defaults.set(clean, forKey: Keys.longPressSpeed)
        }
    }

    var doubleTapSeekSeconds: Int {
        get {
            let v = defaults.integer(forKey: Keys.doubleTapSeekSeconds)
            return Self.allowedDoubleTapSeekSeconds.contains(v) ? v : Self.defaultDoubleTapSeekSeconds
        }
        set {
            let clean = Self.allowedDoubleTapSeekSeconds.contains(newValue) ? newValue : Self.defaultDoubleTapSeekSeconds
            defaults.set(clean, forKey: Keys.doubleTapSeekSeconds)
        }
    }

    var isLocalProxyEnabled: Bool {
        get { defaults.object(forKey: "lg_local_proxy_enabled_v3") == nil ? true : defaults.bool(forKey: "lg_local_proxy_enabled_v3") }
        set { defaults.set(newValue, forKey: "lg_local_proxy_enabled_v3") }
    }

    var isDiagnosticsEnabled: Bool {
        get { defaults.bool(forKey: Keys.diagnosticsEnabled) }
        set { defaults.set(newValue, forKey: Keys.diagnosticsEnabled) }
    }

    var appearanceMode: AppAppearanceMode {
        get {
            let raw = defaults.string(forKey: Keys.appearanceMode) ?? AppAppearanceMode.dark.rawValue
            return AppAppearanceMode(rawValue: raw) ?? .dark
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.appearanceMode)
        }
    }

    var videoAspectModeId: String {
        get { defaults.string(forKey: Keys.videoAspectMode) ?? "fit" }
        set { defaults.set(newValue, forKey: Keys.videoAspectMode) }
    }

    var isPlayerMaxCacheEnabled: Bool {
        get { defaults.bool(forKey: Keys.playerMaxCacheEnabled) }
        set { defaults.set(newValue, forKey: Keys.playerMaxCacheEnabled) }
    }

    var playerMaxCacheWifiMb: Int {
        get {
            let v = defaults.integer(forKey: Keys.playerMaxCacheWifiMb)
            return Self.allowedPlayerMaxCacheMb.contains(v) ? v : Self.defaultPlayerMaxCacheWifiMb
        }
        set {
            let clean = Self.allowedPlayerMaxCacheMb.contains(newValue) ? newValue : Self.defaultPlayerMaxCacheWifiMb
            defaults.set(clean, forKey: Keys.playerMaxCacheWifiMb)
        }
    }

    var playerMaxCacheMobileMb: Int {
        get {
            let v = defaults.integer(forKey: Keys.playerMaxCacheMobileMb)
            return Self.allowedPlayerMaxCacheMb.contains(v) ? v : Self.defaultPlayerMaxCacheMobileMb
        }
        set {
            let clean = Self.allowedPlayerMaxCacheMb.contains(newValue) ? newValue : Self.defaultPlayerMaxCacheMobileMb
            defaults.set(clean, forKey: Keys.playerMaxCacheMobileMb)
        }
    }

    var recentSearches: [String] {
        get { defaults.stringArray(forKey: Keys.recentSearches) ?? [] }
        set { defaults.set(Array(newValue.prefix(12)), forKey: Keys.recentSearches) }
    }

    func addRecentSearch(_ term: String) {
        let clean = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var list = recentSearches.filter { $0.caseInsensitiveCompare(clean) != .orderedSame }
        list.insert(clean, at: 0)
        recentSearches = list
    }

    // MARK: - 分类横竖版与排序偏好（按 serverId + viewId 持久化，主页与列表页统一同步）

    private func categoryPrefScopeKey(prefix: String, viewId: String) -> String {
        let sid = activeServer?.id ?? ServerProfile.galleryServerId
        return "\(prefix)_\(sid)_\(viewId)"
    }

    func categoryLandscapeOverride(for viewId: String) -> Bool? {
        let key = categoryPrefScopeKey(prefix: "lg_cat_landscape", viewId: viewId)
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.bool(forKey: key)
    }

    func setCategoryLandscapeOverride(_ isLandscape: Bool, for viewId: String) {
        let key = categoryPrefScopeKey(prefix: "lg_cat_landscape", viewId: viewId)
        defaults.set(isLandscape, forKey: key)
        categoryPrefsVersion &+= 1
    }

    func categorySortPreference(for viewId: String) -> (option: CategorySortOption, descending: Bool)? {
        let optKey = categoryPrefScopeKey(prefix: "lg_cat_sort_opt", viewId: viewId)
        guard let raw = defaults.string(forKey: optKey),
              let option = CategorySortOption(rawValue: raw) else {
            return nil
        }
        let descKey = categoryPrefScopeKey(prefix: "lg_cat_sort_desc", viewId: viewId)
        let desc = defaults.object(forKey: descKey) != nil ? defaults.bool(forKey: descKey) : option.defaultDescending
        return (option, desc)
    }

    func setCategorySortPreference(option: CategorySortOption, descending: Bool, for viewId: String) {
        let optKey = categoryPrefScopeKey(prefix: "lg_cat_sort_opt", viewId: viewId)
        let descKey = categoryPrefScopeKey(prefix: "lg_cat_sort_desc", viewId: viewId)
        defaults.set(option.rawValue, forKey: optKey)
        defaults.set(descending, forKey: descKey)
        categoryPrefsVersion &+= 1
    }

    static func formatPlayerCacheMb(_ mb: Int) -> String {
        if mb >= 1024 && mb % 1024 == 0 {
            return "\(mb / 1024)G"
        }
        return "\(mb)M"
    }

    private func reload() {
        var parsed: [ServerProfile] = []
        if let data = defaults.data(forKey: Keys.serversJson),
           let decoded = try? decoder.decode([ServerProfile].self, from: data) {
            parsed = decoded.map { server in
                var copy = server
                if let token = keychain.loadToken(forServerId: server.id), !token.isEmpty {
                    copy.accessToken = token
                }
                return copy
            }
        }
        let activeId = defaults.string(forKey: Keys.activeServerId)
        servers = parsed
        activeServer = parsed.first { $0.id == activeId } ?? parsed.first
    }

    private func persistServers(_ list: [ServerProfile], activeId: String?) {
        // 磁盘 JSON 不明文存 accessToken，仅存 Keychain
        let stripped = list.map { s -> ServerProfile in
            var copy = s
            copy.accessToken = ""
            return copy
        }
        if let data = try? encoder.encode(stripped) {
            defaults.set(data, forKey: Keys.serversJson)
        }
        let resolvedActive = list.first { $0.id == activeId } ?? list.first
        if let resolvedActive {
            defaults.set(resolvedActive.id, forKey: Keys.activeServerId)
        } else {
            defaults.removeObject(forKey: Keys.activeServerId)
        }
        servers = list
        activeServer = resolvedActive
    }
}

/// 轻量网络类型监听器（基于 NWPathMonitor，实时区分 Wi-Fi/有线 与 移动蜂窝网络，供播放器最大缓存策略使用）。
final class LgNetworkMonitor: @unchecked Sendable {
    static let shared = LgNetworkMonitor()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.liuguang.player.netmonitor", qos: .utility)
    private let lock = NSLock()
    private var _isWiFiOrWired: Bool = true

    var isWiFiOrWired: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isWiFiOrWired
    }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let wifiOrWired = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) || !path.usesInterfaceType(.cellular)
            self.lock.lock()
            self._isWiFiOrWired = wifiOrWired
            self.lock.unlock()
        }
        monitor.start(queue: queue)
    }
}
