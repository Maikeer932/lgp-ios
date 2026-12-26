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

    private struct Key: Equatable {
        let itemId: String
        let serverId: String
        let userId: String
        let baseURL: String
        let token: String

        init(_ itemId: String, _ server: ServerProfile) {
            self.itemId = itemId
            serverId = server.id
            userId = server.userId
            baseURL = server.activeUrl
            token = server.accessToken
        }
    }

    private struct Entry {
        let key: Key
        let started: TimeInterval
        let metadata: Task<PlaybackInfoResponse?, Never>
        let delayedHead: Task<Void, Never>

        func cancel() {
            delayedHead.cancel()
            metadata.cancel()
        }
    }

    private let lock = NSLock()
    private var entry: Entry?
    private let now: () -> TimeInterval
    private let lifetime: TimeInterval = 90

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    func prewarmAgeMs(for itemId: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let entry, entry.key.itemId == itemId else { return -1 }
        return max(0, Int(((now() - entry.started) * 1000).rounded()))
    }

    func prewarmDetail(
        itemId: String,
        apiClient: EmbyApiClient,
        sessionStore: SessionStore,
        resumeTicks: Int64,
        runTimeTicks: Int64 = 0
    ) {
        guard !itemId.isEmpty else { return }
        guard let active = sessionStore.activeServer, active.isGallery, active.hasValidSession else { return }
        let authHeader = sessionStore.currentAuthHeader()
        let useProxy = sessionStore.isLocalProxyEnabled
        begin(itemId: itemId, server: active, fetch: {
            try await apiClient.getPlaybackInfo(
                userId: active.userId,
                itemId: itemId,
                reason: .prefetch,
                startTimeTicks: resumeTicks
            )
        }, prewarmHead: { info in
            guard useProxy, let source = info.mediaSources.first else { return }
            let resolved = PlaybackStreamResolver.resolve(
                baseUrl: active.activeUrl,
                itemId: itemId,
                mediaSource: source,
                playSessionId: info.playSessionId,
                token: active.accessToken,
                startTimeTicks: 0
            )
            guard !resolved.isTranscoding, let url = URL(string: resolved.url), !Task.isCancelled else { return }
            LocalStreamProxy.shared.prewarmHead(
                itemId: itemId,
                streamURL: url,
                redirectCacheKey: resolved.url,
                headers: ["X-Emby-Authorization": authHeader],
                totalLength: (source.size ?? 0) > 0 ? source.size : nil,
                etag: nil,
                lastModified: nil,
                container: source.container ?? (source.path as NSString?)?.pathExtension,
                isResume: resumeTicks > 0,
                resumeRange: ResumeWarmRange.plan(total: source.size, ticks: resumeTicks,
                                                  duration: source.runTimeTicks ?? runTimeTicks)
            )
        })
    }

    // Only the speculative read is delayed. Playback takes ownership of metadata immediately.
    func begin(
        itemId: String,
        server: ServerProfile,
        fetch: @escaping () async throws -> PlaybackInfoResponse,
        prewarmHead: @escaping (PlaybackInfoResponse) -> Void
    ) {
        let key = Key(itemId, server)
        lock.lock()
        defer { lock.unlock() }
        let started = now()
        if let entry, entry.key == key, started - entry.started < lifetime { return }
        if let previous = entry {
            previous.cancel()
            LocalStreamProxy.shared.discardPrewarm(itemId: previous.key.itemId)
        }
        let tap = ProcessInfo.processInfo.systemUptime
        let metadata = Task<PlaybackInfoResponse?, Never> {
            guard !Task.isCancelled else { return nil }
            return try? await fetch()
        }
        let delayedHead = Task<Void, Never> { [weak self] in
            guard let info = await metadata.value else {
                self?.discardFailed(metadata)
                return
            }
            guard !Task.isCancelled else { return }
            // 从进入详情开始计时，慢元数据请求不再额外等待；快速划过时仍可取消。
            let elapsed = ProcessInfo.processInfo.systemUptime - tap
            if elapsed < 0.20 {
                do { try await Task.sleep(nanoseconds: UInt64((0.20 - max(0, elapsed)) * 1e9)) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            prewarmHead(info)
        }
        entry = Entry(key: key, started: started, metadata: metadata, delayedHead: delayedHead)
    }

    private func discardFailed(_ request: Task<PlaybackInfoResponse?, Never>) {
        lock.lock()
        defer { lock.unlock() }
        if entry?.metadata == request { entry = nil }
    }

    func cancelDetailPrewarm(itemId: String) {
        lock.lock()
        defer { lock.unlock() }
        if entry?.key.itemId == itemId {
            entry?.cancel()
            entry = nil
            LocalStreamProxy.shared.discardPrewarm(itemId: itemId)
        }
    }

    func invalidateAllOnPlaybackStart(exceptItemId: String) {
        LocalStreamProxy.shared.cancelPrewarms(exceptItemId: exceptItemId)
        lock.lock()
        defer { lock.unlock() }
        if entry?.key.itemId != exceptItemId {
            entry?.cancel()
            entry = nil
        }
    }

    private func take(_ key: Key) -> Task<PlaybackInfoResponse?, Never>? {
        lock.lock()
        defer { lock.unlock() }
        guard let current = entry, current.key.itemId == key.itemId else { return nil }
        entry = nil
        current.delayedHead.cancel()
        guard current.key == key, now() - current.started < lifetime else {
            current.metadata.cancel()
            return nil
        }
        return current.metadata
    }

    func consumePrewarmedPlayback(itemId: String, server: ServerProfile) async -> PlaybackInfoResponse? {
        guard let metadata = take(Key(itemId, server)) else { return nil }
        return await withTaskCancellationHandler(operation: {
            let info = await metadata.value
            return Task.isCancelled ? nil : info
        }, onCancel: { metadata.cancel() })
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
