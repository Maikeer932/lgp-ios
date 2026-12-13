import Foundation

enum RequestCategory: String, CaseIterable {
    case views = "Views"
    case resume = "Resume"
    case latest = "Latest"
    case items = "Items"
    case itemDetail = "Item 详情"
    case playbackInfo = "PlaybackInfo"
    case playing = "Playing"
    case progress = "Progress"
    case stopped = "Stopped"
    case other = "其它"
}

enum PlaybackInfoReason: String, CaseIterable {
    case prefetch = "预取"
    case startPlayback = "起播"
    case retry403 = "403 重试"
    case qualitySwitch = "切画质重载"
    case other = "其它"
}

struct RequestCounterSnapshot: Equatable {
    let apiCounts: [RequestCategory: Int]
    let imageNetworkCount: Int
    let otherTopPaths: [(String, Int)]
    let playbackInfoByReason: [PlaybackInfoReason: Int]

    var totalApiCount: Int {
        apiCounts.values.reduce(0, +)
    }

    static func == (lhs: RequestCounterSnapshot, rhs: RequestCounterSnapshot) -> Bool {
        lhs.apiCounts == rhs.apiCounts &&
        lhs.imageNetworkCount == rhs.imageNetworkCount &&
        lhs.playbackInfoByReason == rhs.playbackInfoByReason &&
        lhs.otherTopPaths.count == rhs.otherTopPaths.count &&
        zip(lhs.otherTopPaths, rhs.otherTopPaths).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
    }
}

/// 按服务器分桶的本地请求统计器（1:1 照抄安卓 RequestCounter.kt）。
final class RequestCounter: @unchecked Sendable {
    static let defaultServerId = "default"

    private final class Bucket {
        var apiCounts: [RequestCategory: Int] = [:]
        var imageNetworkCount: Int = 0
        var otherPathCounts: [String: Int] = [:]
        var playbackInfoByReason: [PlaybackInfoReason: Int] = [:]
        var pathTimestampsMs: [String: [Int64]] = [:]
        var latestParentCounts: [String: Int] = [:]
        var orderedApiPaths: [String] = []

        init() {
            reset()
        }

        func reset() {
            for cat in RequestCategory.allCases { apiCounts[cat] = 0 }
            imageNetworkCount = 0
            otherPathCounts.removeAll()
            for r in PlaybackInfoReason.allCases { playbackInfoByReason[r] = 0 }
            pathTimestampsMs.removeAll()
            latestParentCounts.removeAll()
            orderedApiPaths.removeAll()
        }
    }

    private let lock = NSLock()
    private var buckets: [String: Bucket] = [:]

    private func bucketLocked(for serverId: String) -> Bucket {
        let key = serverId.isEmpty ? Self.defaultServerId : serverId
        if let existing = buckets[key] { return existing }
        let created = Bucket()
        buckets[key] = created
        return created
    }

    static func extractParentId(from url: String) -> String? {
        guard let comps = URLComponents(string: url), let items = comps.queryItems else {
            return nil
        }
        guard let matched = items.first(where: { $0.name.caseInsensitiveCompare("ParentId") == .orderedSame }),
              let val = matched.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !val.isEmpty else {
            return nil
        }
        return val
    }

    /// 1 分钟限频统计键：路径模板 + ParentId（有 ParentId 时带上，其他查询参数忽略）。
    static func rateLimitKey(for url: String) -> String {
        let normalized = normalizePathTemplate(url)
        if let parentId = extractParentId(from: url) {
            return "\(normalized)?ParentId=\(parentId)"
        }
        return normalized
    }

    func recordUrl(_ url: String, method: String = "GET", serverId: String = RequestCounter.defaultServerId) {
        lock.lock()
        defer { lock.unlock() }
        let b = bucketLocked(for: serverId)
        if Self.isImageUrl(url) {
            b.imageNetworkCount += 1
            return
        }
        let category = Self.classifyApiUrl(url, method: method)
        b.apiCounts[category, default: 0] += 1
        let normalizedPath = Self.normalizePathTemplate(url)
        b.orderedApiPaths.append(normalizedPath)
        let rateKey = Self.rateLimitKey(for: url)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        b.pathTimestampsMs[rateKey, default: []].append(nowMs)
        if category == .latest {
            let pid = Self.extractParentId(from: url) ?? "__none__"
            b.latestParentCounts[pid, default: 0] += 1
        }
        if category == .other {
            b.otherPathCounts[normalizedPath, default: 0] += 1
        }
    }

    /// 按发送顺序返回已脱敏（ID 替换为 {id}、无 query）的 API 路径列表。
    func orderedApiPaths(serverId: String = RequestCounter.defaultServerId) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return bucketLocked(for: serverId).orderedApiPaths
    }

    /// 统计 Latest 接口按 ParentId 分组的去重个数及单个 ParentId 的最大请求次数。
    func latestParentIdStats(serverId: String = RequestCounter.defaultServerId) -> (distinctCount: Int, maxPerParent: Int) {
        lock.lock()
        defer { lock.unlock() }
        let counts = bucketLocked(for: serverId).latestParentCounts
        let distinct = counts.keys.filter { $0 != "__none__" }.count
        let maxPer = counts.values.max() ?? 0
        return (distinct, maxPer)
    }

    /// 统计单个接口模板在任意 60 秒窗口内的最大请求次数（用于防死循环和 E2E 断言）。
    func maxRequestsInOneMinute(serverId: String = RequestCounter.defaultServerId) -> (path: String, count: Int) {
        lock.lock()
        defer { lock.unlock() }
        let b = bucketLocked(for: serverId)
        var worstPath = ""
        var worstCount = 0
        for (path, times) in b.pathTimestampsMs {
            let sorted = times.sorted()
            var left = 0
            for right in 0..<sorted.count {
                while sorted[right] - sorted[left] > 60_000 {
                    left += 1
                }
                let windowCount = right - left + 1
                if windowCount > worstCount {
                    worstCount = windowCount
                    worstPath = path
                }
            }
        }
        return (worstPath, worstCount)
    }

    func recordPlaybackInfoReason(_ reason: PlaybackInfoReason, serverId: String = RequestCounter.defaultServerId) {
        lock.lock()
        defer { lock.unlock() }
        bucketLocked(for: serverId).playbackInfoByReason[reason, default: 0] += 1
    }

    func recordOtherCustomLabel(_ label: String, serverId: String = RequestCounter.defaultServerId) {
        guard !label.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        bucketLocked(for: serverId).otherPathCounts[label, default: 0] += 1
    }

    func totalApiCount(serverId: String = RequestCounter.defaultServerId) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return bucketLocked(for: serverId).apiCounts.values.reduce(0, +)
    }

    func countOf(_ category: RequestCategory, serverId: String = RequestCounter.defaultServerId) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return bucketLocked(for: serverId).apiCounts[category] ?? 0
    }

    func imageNetworkCount(serverId: String = RequestCounter.defaultServerId) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return bucketLocked(for: serverId).imageNetworkCount
    }

    func snapshot(serverId: String = RequestCounter.defaultServerId) -> RequestCounterSnapshot {
        lock.lock()
        defer { lock.unlock() }
        let b = bucketLocked(for: serverId)
        let topOthers = b.otherPathCounts
            .filter { $0.value > 0 }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(10)
            .map { ($0.key, $0.value) }
        return RequestCounterSnapshot(
            apiCounts: b.apiCounts,
            imageNetworkCount: b.imageNetworkCount,
            otherTopPaths: topOthers,
            playbackInfoByReason: b.playbackInfoByReason
        )
    }

    func reset(serverId: String = RequestCounter.defaultServerId) {
        lock.lock()
        defer { lock.unlock() }
        bucketLocked(for: serverId).reset()
    }

    func resetAll() {
        lock.lock()
        defer { lock.unlock() }
        buckets.values.forEach { $0.reset() }
    }

    private static let fixedItemSubsegments: Set<String> = ["resume", "latest", "counts", "filters", "filters2", "prefixes"]
    private static let fixedVideoSubsegments: Set<String> = ["activeencodings"]

    static func isImageUrl(_ url: String) -> Bool {
        let path = extractRawPath(url).lowercased()
        return path.contains("/images/") || path.contains("/lgroom/avatar/")
    }

    static func classifyApiUrl(_ url: String, method: String = "GET") -> RequestCategory {
        let path = extractRawPath(url).lowercased()
        if path.hasSuffix("/views") { return .views }
        if path.hasSuffix("/items/resume") || path.hasSuffix("/shows/nextup") { return .resume }
        if path.hasSuffix("/items/latest") { return .latest }
        if path.contains("/playbackinfo") { return .playbackInfo }
        if path.hasSuffix("/sessions/playing/progress") { return .progress }
        if path.hasSuffix("/sessions/playing/stopped") { return .stopped }
        if path.hasSuffix("/sessions/playing") { return .playing }
        if isItemDetailPath(path) { return .itemDetail }
        if path.hasSuffix("/items") || path.hasSuffix("/episodes") || path.hasSuffix("/search/hints") {
            return .items
        }
        return .other
    }

    static func normalizePathTemplate(_ url: String) -> String {
        let rawPath = extractRawPath(url)
        let segments = rawPath.split(separator: "/").map(String.init)
        guard !segments.isEmpty else { return "/" }
        var out: [String] = []
        for (i, seg) in segments.enumerated() {
            let segLower = seg.lowercased()
            let prevLower = i > 0 ? segments[i - 1].lowercased() : ""
            let isDigits = !seg.isEmpty && seg.allSatisfy(\.isNumber)
            let isHexUuid = seg.count >= 16 && seg.allSatisfy { $0.isHexDigit || $0 == "-" }
            let isId: Bool
            if prevLower == "users" && !["authenticatebyname", "public", "me"].contains(segLower) {
                isId = true
            } else if prevLower == "items" && !fixedItemSubsegments.contains(segLower) {
                isId = true
            } else if prevLower == "shows" && !["nextup", "upcoming"].contains(segLower) {
                isId = true
            } else if prevLower == "videos" && !fixedVideoSubsegments.contains(segLower) {
                isId = true
            } else if prevLower == "avatar" || isDigits || isHexUuid {
                isId = true
            } else {
                isId = false
            }
            out.append(isId ? "{id}" : seg)
        }
        return "/" + out.joined(separator: "/")
    }

    private static func isItemDetailPath(_ pathLower: String) -> Bool {
        guard let range = pathLower.range(of: "/users/") else { return false }
        let after = String(pathLower[range.upperBound...])
        let parts = after.split(separator: "/").map(String.init)
        guard parts.count == 3, parts[1] == "items" else { return false }
        return parts[2] != "resume" && parts[2] != "latest"
    }

    private static func extractRawPath(_ url: String) -> String {
        let noQuery = url.split(separator: "?", maxSplits: 1).first.map(String.init) ?? url
        let noHash = noQuery.split(separator: "#", maxSplits: 1).first.map(String.init) ?? noQuery
        let pathPart: String
        if let schemeRange = noHash.range(of: "://") {
            let afterScheme = noHash[schemeRange.upperBound...]
            if let slashIdx = afterScheme.firstIndex(of: "/") {
                pathPart = String(afterScheme[slashIdx...])
            } else {
                pathPart = ""
            }
        } else {
            pathPart = noHash
        }
        var trimmed = pathPart
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }
}

/// 并发请求合并器：同一 key 在途时后续调用复用同一个 Task，不重复发网络请求。
actor InFlightRequestCoalescer {
    private var inFlight: [String: Task<Any, Error>] = [:]

    func execute<T: Sendable>(key: String, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        if let existing = inFlight[key] {
            let value = try await existing.value
            if let typed = value as? T {
                return typed
            }
        }
        let task = Task<Any, Error> {
            try await operation()
        }
        inFlight[key] = task
        defer { inFlight.removeValue(forKey: key) }
        let value = try await task.value
        guard let typed = value as? T else {
            throw NSError(domain: "InFlightRequestCoalescer", code: -1)
        }
        return typed
    }
}
