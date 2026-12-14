import Foundation

/// T9 第 1 步：302 最终直链与元信息缓存条目（有效期 10 分钟）。
struct PrewarmedRedirectEntry {
    let finalURL: URL
    let totalLength: Int64?
    let etag: String?
    let lastModified: String?
    let cachedAt: Date

    var isExpired: Bool {
        Date().timeIntervalSince(cachedAt) > 600.0
    }
}

/// 线程安全的 302 最终地址缓存（TTL 10 分钟，401/403/404/410 或网络异常时立即作废）。
final class RedirectUrlCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: PrewarmedRedirectEntry] = [:]

    func get(key: String) -> PrewarmedRedirectEntry? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key] else { return nil }
        if entry.isExpired {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry
    }

    func put(key: String, entry: PrewarmedRedirectEntry) {
        lock.lock()
        entries[key] = entry
        if entries.count > 32 {
            let sorted = entries.sorted { $0.value.cachedAt < $1.value.cachedAt }
            for (k, _) in sorted.prefix(entries.count - 32) {
                entries.removeValue(forKey: k)
            }
        }
        lock.unlock()
    }

    func invalidate(key: String) {
        lock.lock()
        entries.removeValue(forKey: key)
        lock.unlock()
    }

    func clearAll() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}

/// 详情页 PlaybackInfo 预取 + 302 最终直链预热（照安卓 PlaybackPrewarmer.kt & §6.2）。
/// 仅对画廊服生效；同一时刻只保活当前详情页的 1 个预取任务；开始播放时复用并作废其余预取。
final class PlaybackPrewarmer: @unchecked Sendable {
    static let shared = PlaybackPrewarmer()

    let redirectCache = RedirectUrlCache()

    /// S3：PlaybackInfo 拿到后直接触发并行头/尾/续播区间预读（不再发 bytes=0-0 探测）。
    var onDirectStreamPrewarmed: ((_ itemId: String, _ streamURL: URL, _ redirectCacheKey: String, _ headers: [String: String], _ totalLength: Int64?, _ etag: String?, _ lastModified: String?, _ resumeTicks: Int64, _ runTimeTicks: Int64, _ container: String?) -> Void)?

    private struct CachedInfo {
        let itemId: String
        let serverId: String
        let info: PlaybackInfoResponse
        let cachedAt: Date
    }

    private let lock = NSLock()
    private var activeDetailTask: Task<PlaybackInfoResponse?, Never>?
    private var activeDetailItemId: String?
    private var cachedInfos: [String: CachedInfo] = [:]
    private var prewarmStartUptimeByItem: [String: TimeInterval] = [:]

    private lazy var probeSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6.5
        cfg.timeoutIntervalForResource = 12.0
        cfg.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: cfg)
    }()

    private init() {
        onDirectStreamPrewarmed = { itemId, streamURL, redirectCacheKey, headers, totalLength, etag, lastModified, resumeTicks, runTimeTicks, container in
            LocalStreamProxy.shared.prewarmHeadAndTail(
                itemId: itemId,
                streamURL: streamURL,
                redirectCacheKey: redirectCacheKey,
                headers: headers,
                totalLength: totalLength,
                etag: etag,
                lastModified: lastModified,
                container: container,
                isResume: resumeTicks > 0
            )
            if let totalLength, totalLength > 0 {
                ResumeByteCache.shared.prewarmResumeRange(
                    itemId: itemId,
                    finalURL: streamURL,
                    headers: headers,
                    totalLength: totalLength,
                    etag: etag,
                    lastModified: lastModified,
                    resumeTicks: resumeTicks,
                    runTimeTicks: runTimeTicks
                )
            }
        }
    }

    /// S3：查询该影片详情页预热开始至今的毫秒数（无记录返回 -1）。
    func prewarmAgeMs(for itemId: String) -> Int {
        lock.lock()
        let started = prewarmStartUptimeByItem[itemId]
        lock.unlock()
        guard let started, started > 0 else { return -1 }
        return max(0, Int(((ProcessInfo.processInfo.systemUptime - started) * 1000.0).rounded()))
    }

    /// 进入详情页调用：仅画廊服预取 PlaybackInfo，拿到后立即并行预读头/尾（彻底去掉 bytes=0-0 探测）。
    func prewarmDetail(
        itemId: String,
        apiClient: EmbyApiClient,
        sessionStore: SessionStore,
        resumeTicks: Int64,
        runTimeTicks: Int64 = 0
    ) {
        guard !itemId.isEmpty else { return }
        guard let active = sessionStore.activeServer, active.isGallery, active.hasValidSession else { return }
        let serverId = active.id
        let userId = active.userId
        let activeUrl = active.activeUrl
        let token = active.accessToken
        let authHeader = sessionStore.currentAuthHeader()
        let cacheKey = "\(serverId)::\(itemId)"

        lock.lock()
        if activeDetailItemId == itemId && activeDetailTask != nil {
            lock.unlock()
            return
        }
        activeDetailTask?.cancel()
        activeDetailItemId = itemId
        prewarmStartUptimeByItem[itemId] = ProcessInfo.processInfo.systemUptime
        let task = Task<PlaybackInfoResponse?, Never> { [weak self] in
            guard let self else { return nil }
            do {
                let info = try await apiClient.getPlaybackInfo(
                    userId: userId,
                    itemId: itemId,
                    reason: .prefetch
                )
                guard !Task.isCancelled else { return nil }
                self.lock.lock()
                self.cachedInfos[cacheKey] = CachedInfo(
                    itemId: itemId,
                    serverId: serverId,
                    info: info,
                    cachedAt: Date()
                )
                self.lock.unlock()

                if let source = info.mediaSources.first {
                    let resolved = PlaybackStreamResolver.resolve(
                        baseUrl: activeUrl,
                        itemId: itemId,
                        mediaSource: source,
                        playSessionId: info.playSessionId,
                        token: token,
                        startTimeTicks: 0
                    )
                    if !resolved.isTranscoding, let streamURL = URL(string: resolved.url), !Task.isCancelled {
                        let headers = ["X-Emby-Authorization": authHeader]
                        let knownTotal = (source.size ?? 0) > 0 ? source.size : nil
                        let container = source.container ?? (source.path as NSString?)?.pathExtension
                        let hook = self.onDirectStreamPrewarmed
                        hook?(
                            itemId,
                            streamURL,
                            resolved.url,
                            headers,
                            knownTotal,
                            nil,
                            nil,
                            resumeTicks,
                            source.runTimeTicks ?? runTimeTicks,
                            container
                        )
                    }
                }
                return info
            } catch {
                return nil
            }
        }
        activeDetailTask = task
        lock.unlock()
    }

    /// 离开详情页时取消该条目的预取。
    func cancelDetailPrewarm(itemId: String) {
        ResumeByteCache.shared.cancelPrewarm(itemId: itemId)
        lock.lock()
        if activeDetailItemId == itemId {
            activeDetailTask?.cancel()
            activeDetailTask = nil
            activeDetailItemId = nil
        }
        lock.unlock()
    }

    /// 任何一次真正开始播放时，作废其他条目的旧预取缓存。
    func invalidateAllOnPlaybackStart(exceptItemId: String) {
        ResumeByteCache.shared.cancelPrewarm()
        LocalStreamProxy.shared.cancelPrewarms(exceptItemId: exceptItemId)
        lock.lock()
        if activeDetailItemId != exceptItemId {
            activeDetailTask?.cancel()
            activeDetailTask = nil
            activeDetailItemId = nil
        }
        cachedInfos = cachedInfos.filter { $0.value.itemId == exceptItemId }
        prewarmStartUptimeByItem = prewarmStartUptimeByItem.filter { $0.key == exceptItemId }
        lock.unlock()
    }

    /// 点播放时调用：如果当前影片的 PlaybackInfo 已预取完成或正在路上，直接复用（一次播放只发 1 次 PlaybackInfo）。
    func consumePrewarmedPlayback(itemId: String, serverId: String) async -> PlaybackInfoResponse? {
        let cacheKey = "\(serverId)::\(itemId)"
        lock.lock()
        if let hit = cachedInfos.removeValue(forKey: cacheKey),
           Date().timeIntervalSince(hit.cachedAt) < 90.0 {
            lock.unlock()
            return hit.info
        }
        let inFlight = (activeDetailItemId == itemId) ? activeDetailTask : nil
        lock.unlock()

        if let inFlight {
            let info = await inFlight.value
            lock.lock()
            cachedInfos.removeValue(forKey: cacheKey)
            lock.unlock()
            return info
        }
        return nil
    }

    /// 探测 302 最终直链与文件总长度（发 1 字节 Range 请求，兼容所有不支持 HEAD 的上游 CDN/代理）。
    func probeFinalRedirect(url: URL, headers: [String: String]) async -> PrewarmedRedirectEntry? {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (_, resp) = try await probeSession.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return nil }
            guard (200...299).contains(http.statusCode) else { return nil }
            let finalURL = http.url ?? url
            let totalLength = Self.parseTotalLength(from: http)
            let etag = http.value(forHTTPHeaderField: "ETag")
            let lastMod = http.value(forHTTPHeaderField: "Last-Modified")
            return PrewarmedRedirectEntry(
                finalURL: finalURL,
                totalLength: totalLength,
                etag: etag,
                lastModified: lastMod,
                cachedAt: Date()
            )
        } catch {
            return nil
        }
    }

    static func parseTotalLength(from response: HTTPURLResponse) -> Int64? {
        if let cr = response.value(forHTTPHeaderField: "Content-Range"),
           let slashIdx = cr.lastIndex(of: "/") {
            let totalStr = cr[cr.index(after: slashIdx)...].trimmingCharacters(in: .whitespaces)
            if let total = Int64(totalStr), total > 0 {
                return total
            }
        }
        if response.statusCode == 200,
           let cl = response.value(forHTTPHeaderField: "Content-Length"),
           let total = Int64(cl.trimmingCharacters(in: .whitespaces)), total > 0 {
            return total
        }
        return nil
    }
}
