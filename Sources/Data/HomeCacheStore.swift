import Foundation

struct HomeCacheData: Codable, Equatable {
    var userId: String
    var serverId: String = ServerProfile.galleryServerId
    var resumeItems: [EmbyItem] = []
    var views: [EmbyItem] = []
    var latestByViewId: [String: [EmbyItem]] = [:]
    var showcaseItems: [EmbyItem] = []
    var showcaseBadges: [String: String] = [:]
    var movieCount: Int = 0
    var seriesCount: Int = 0
    var libraryFingerprint: String = ""
}

enum HomeRefreshPolicy {
    static let refreshTtlMs: Int64 = 30 * 60 * 1000
    static let probeIntervalMs: Int64 = 5 * 60 * 1000

    static func shouldAutoRefresh(
        hasInMemoryData: Bool,
        lastRefreshSuccessMs: Int64,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> Bool {
        if !hasInMemoryData || lastRefreshSuccessMs <= 0 { return true }
        return (nowMs - lastRefreshSuccessMs) >= refreshTtlMs
    }

    static func shouldProbeForChanges(
        lastProbeMs: Int64,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> Bool {
        if lastProbeMs <= 0 { return true }
        return (nowMs - lastProbeMs) >= probeIntervalMs
    }

    static func shouldRefreshResumeOnlyOnCacheHit(returningFromPlayback: Bool) -> Bool {
        returningFromPlayback
    }
}

final class HomeCacheStore {
    private let lock = NSLock()
    private let baseDir: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var memoryByServer: [String: HomeCacheData] = [:]
    private var lastRefreshByServer: [String: Int64] = [:]
    private var lastProbeByServer: [String: Int64] = [:]

    init(directory: URL? = nil) {
        if let directory {
            self.baseDir = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDir = caches.appendingPathComponent("home_cache", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
    }

    private func cacheFile(for serverId: String) -> URL {
        let safe = serverId.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        return baseDir.appendingPathComponent("home_cache_\(safe.isEmpty ? "default" : safe).json")
    }

    func lastProbeMs(serverId: String) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return lastProbeByServer[serverId] ?? 0
    }

    func markProbeNow(serverId: String, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        lock.lock()
        defer { lock.unlock() }
        lastProbeByServer[serverId] = nowMs
    }

    func getMemoryCache(userId: String, serverId: String) -> HomeCacheData? {
        lock.lock()
        defer { lock.unlock() }
        guard let mem = memoryByServer[serverId], mem.userId == userId else { return nil }
        return mem
    }

    func lastRefreshSuccessMs(userId: String, serverId: String) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let mem = memoryByServer[serverId], mem.userId == userId else { return 0 }
        return lastRefreshByServer[serverId] ?? 0
    }

    func loadSync(userId: String, serverId: String) -> HomeCacheData? {
        if let mem = getMemoryCache(userId: userId, serverId: serverId) { return mem }
        let file = cacheFile(for: serverId)
        guard let data = try? Data(contentsOf: file),
              var decoded = try? decoder.decode(HomeCacheData.self, from: data),
              decoded.userId == userId else { return nil }
        decoded.serverId = serverId
        lock.lock()
        memoryByServer[serverId] = decoded
        lock.unlock()
        return decoded
    }

    func save(_ data: HomeCacheData, markRefreshSuccess: Bool = false) {
        lock.lock()
        memoryByServer[data.serverId] = data
        if markRefreshSuccess {
            lastRefreshByServer[data.serverId] = Int64(Date().timeIntervalSince1970 * 1000)
        }
        lock.unlock()

        if let encoded = try? encoder.encode(data) {
            let target = cacheFile(for: data.serverId)
            try? encoded.write(to: target, options: .atomic)
        }
    }

    func clearForServer(_ serverId: String) {
        lock.lock()
        memoryByServer.removeValue(forKey: serverId)
        lastRefreshByServer.removeValue(forKey: serverId)
        lock.unlock()
        try? FileManager.default.removeItem(at: cacheFile(for: serverId))
    }

    func clearAll() {
        lock.lock()
        memoryByServer.removeAll()
        lastRefreshByServer.removeAll()
        lock.unlock()
        if let files = try? FileManager.default.contentsOfDirectory(at: baseDir, includingPropertiesForKeys: nil) {
            for f in files { try? FileManager.default.removeItem(at: f) }
        }
    }

    func sizeBytes() -> Int64 {
        guard let files = try? FileManager.default.contentsOfDirectory(at: baseDir, includingPropertiesForKeys: [.fileSizeKey]) else {
            return 0
        }
        return files.reduce(0) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + Int64(size)
        }
    }
}

/// 线程安全有界 LRU 内存缓存（复用于详情缓存 20 条、分集缓存 10 部、卡片预览缓存 50 条）。
final class BoundedLRUCache<Value> {
    private let maxEntries: Int
    private let lock = NSLock()
    private var storage: [String: Value] = [:]
    private var order: [String] = []

    init(maxEntries: Int) {
        self.maxEntries = max(1, maxEntries)
    }

    func get(id: String, serverId: String = "default") -> Value? {
        let key = "\(serverId)::\(id)"
        lock.lock()
        defer { lock.unlock() }
        guard let value = storage[key] else { return nil }
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
            order.append(key)
        }
        return value
    }

    func put(id: String, value: Value, serverId: String = "default") {
        guard !id.isEmpty else { return }
        let key = "\(serverId)::\(id)"
        lock.lock()
        defer { lock.unlock() }
        storage[key] = value
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
        order.append(key)
        while order.count > maxEntries {
            let evicted = order.removeFirst()
            storage.removeValue(forKey: evicted)
        }
    }

    func clearForServer(_ serverId: String) {
        let prefix = "\(serverId)::"
        lock.lock()
        defer { lock.unlock() }
        order.removeAll { $0.hasPrefix(prefix) }
        storage = storage.filter { !$0.key.hasPrefix(prefix) }
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        order.removeAll()
        storage.removeAll()
    }
}

protocol HomeDataSource: AnyObject {
    func getResumeItems(userId: String, limit: Int) async throws -> [EmbyItem]
    func getViews(userId: String) async throws -> [EmbyItem]
    func getLatestItems(userId: String, parentId: String, limit: Int) async throws -> [EmbyItem]
    func getTvShowsHomeItems(userId: String, parentId: String, limit: Int) async throws -> [EmbyItem]
    func getMixedHomeItems(userId: String, parentId: String, limit: Int, isFallback: Bool) async throws -> [EmbyItem]
    func getBoxSetsHomeItems(userId: String, parentId: String, limit: Int) async throws -> [EmbyItem]
}

final class HomeLoader {
    private let dataSource: HomeDataSource
    private let serverIdProvider: () -> String
    private let lock = NSLock()
    private var rememberedRecursiveViews: Set<String> = []

    init(dataSource: HomeDataSource, serverIdProvider: @escaping () -> String = { "" }) {
        self.dataSource = dataSource
        self.serverIdProvider = serverIdProvider
    }

    func loadInitialHeader(userId: String) async throws -> (resume: [EmbyItem], views: [EmbyItem]) {
        async let resumeTask = try? dataSource.getResumeItems(userId: userId, limit: 20)
        async let viewsTask = dataSource.getViews(userId: userId)
        let views = try await viewsTask
        let resume = (await resumeTask) ?? []
        return (resume, views)
    }

    func loadCategoryRow(userId: String, view: EmbyItem, limit: Int = 16) async throws -> [EmbyItem] {
        let memoryKey = "\(serverIdProvider()):\(view.id)"
        lock.lock()
        let isRemembered = rememberedRecursiveViews.contains(memoryKey)
        lock.unlock()
        if isRemembered {
            return try await dataSource.getMixedHomeItems(userId: userId, parentId: view.id, limit: limit, isFallback: false)
        }

        let kind = HomeRowQueryPolicy.resolveKind(collectionType: view.collectionType)
        let initial: [EmbyItem]
        if view.collectionType?.caseInsensitiveCompare("boxsets") == .orderedSame {
            initial = try await dataSource.getBoxSetsHomeItems(userId: userId, parentId: view.id, limit: limit)
        } else {
            switch kind {
            case .tvshows:
                initial = try await dataSource.getTvShowsHomeItems(userId: userId, parentId: view.id, limit: limit)
            case .mixedRecursive:
                initial = try await dataSource.getMixedHomeItems(userId: userId, parentId: view.id, limit: limit, isFallback: false)
            case .latest:
                initial = try await dataSource.getLatestItems(userId: userId, parentId: view.id, limit: limit)
            }
        }

        if kind != .mixedRecursive && HomeRowQueryPolicy.isMajorityGenericFolders(initial) {
            lock.lock()
            rememberedRecursiveViews.insert(memoryKey)
            lock.unlock()
            return try await dataSource.getMixedHomeItems(userId: userId, parentId: view.id, limit: limit, isFallback: true)
        }
        return initial
    }

    func loadInitialVisible(
        userId: String,
        initialVisibleCategoryCount: Int = 2
    ) async throws -> (resume: [EmbyItem], views: [EmbyItem], rows: [String: [EmbyItem]]) {
        let (resume, views) = try await loadInitialHeader(userId: userId)
        let targetViews = Array(views.prefix(max(0, initialVisibleCategoryCount)))
        var rows: [String: [EmbyItem]] = [:]
        for view in targetViews {
            if let items = try? await loadCategoryRow(userId: userId, view: view, limit: 16) {
                rows[view.id] = items
            }
        }
        return (resume, views, rows)
    }
}
