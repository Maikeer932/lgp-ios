import Foundation

/// T9 第 3 步：续播字节缓存与续播预读（照安卓 ResumeByteCache.kt & ResumePrerollGuard.kt & §6.2/§6.6）。
/// - 每部只保留：开头 8MB + 结尾 2MB + 最后播放位置附近 64MB；
/// - 全局最多 5 部 / 总量 ≤ 300MB，LRU 淘汰；
/// - ETag / Last-Modified / totalLength 变化时立刻作废；
/// - 有续播进度（>30 秒）进入详情页时，在续播位置附近预读 4MB（全局同时最多 1 个预读，同片 10 分钟内最多 1 次，离开或起播立即取消）。
final class ResumeByteCache: @unchecked Sendable {
    static let shared = ResumeByteCache()

    static let headKeepBytes: Int64 = 8 * 1024 * 1024
    static let tailKeepBytes: Int64 = 2 * 1024 * 1024
    static let resumeWindowBytes: Int64 = 64 * 1024 * 1024
    static let maxItems: Int = 5
    static let maxTotalBytes: Int64 = 300 * 1024 * 1024
    static let prewarmBytes: Int64 = 4 * 1024 * 1024
    static let prewarmCooldownSec: TimeInterval = 600.0

    private struct ChunkMeta: Codable {
        let offset: Int64
        let length: Int64
        let fileName: String
        var lastAccess: Date
    }

    private struct ItemEntry: Codable {
        let cacheKey: String
        let safeDirName: String
        var totalLength: Int64
        var etag: String?
        var lastModified: String?
        var lastResumeOffset: Int64
        var updatedAt: Date
        var chunks: [ChunkMeta]
        var totalBytes: Int64
    }

    private let lock = NSLock()
    private let baseDir: URL
    private let indexFileURL: URL
    private var items: [String: ItemEntry] = [:]
    private var activePrewarmTask: Task<Void, Never>?
    private var activePrewarmItemId: String?
    private var lastPrewarmAtByItem: [String: Date] = [:]

    private lazy var prewarmSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6.5
        cfg.timeoutIntervalForResource = 20.0
        return URLSession(configuration: cfg)
    }()

    init(directory: URL? = nil) {
        if let directory {
            self.baseDir = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDir = caches.appendingPathComponent("lg_resume_byte_cache", isDirectory: true)
        }
        self.indexFileURL = baseDir.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        loadIndexLocked()
    }

    func totalLength(for cacheKey: String) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        return items[cacheKey]?.totalLength
    }

    func read(cacheKey: String, offset: Int64, maxLength: Int) -> Data? {
        guard offset >= 0, maxLength > 0 else { return nil }
        lock.lock()
        guard var entry = items[cacheKey] else {
            lock.unlock()
            return nil
        }
        guard let idx = entry.chunks.firstIndex(where: { offset >= $0.offset && offset < ($0.offset + $0.length) }) else {
            lock.unlock()
            return nil
        }
        let chunk = entry.chunks[idx]
        entry.chunks[idx].lastAccess = Date()
        entry.updatedAt = Date()
        items[cacheKey] = entry
        let fileURL = baseDir.appendingPathComponent(entry.safeDirName, isDirectory: true)
            .appendingPathComponent(chunk.fileName)
        lock.unlock()

        guard let fh = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? fh.close() }
        let localOffset = UInt64(offset - chunk.offset)
        let avail = Int(min(Int64(maxLength), (chunk.offset + chunk.length) - offset))
        guard avail > 0 else { return nil }
        do {
            try fh.seek(toOffset: localOffset)
            let data = try fh.read(upToCount: avail)
            return (data?.isEmpty == false) ? data : nil
        } catch {
            return nil
        }
    }

    func write(
        cacheKey: String,
        offset: Int64,
        data: Data,
        totalLength: Int64?,
        etag: String?,
        lastModified: String?,
        resumeHintOffset: Int64? = nil
    ) {
        guard !cacheKey.isEmpty, offset >= 0, !data.isEmpty, let total = totalLength, total > 0 else { return }
        let dataLen = Int64(data.count)

        lock.lock()
        var entry = items[cacheKey] ?? ItemEntry(
            cacheKey: cacheKey,
            safeDirName: Self.sanitizeKey(cacheKey),
            totalLength: total,
            etag: etag,
            lastModified: lastModified,
            lastResumeOffset: resumeHintOffset ?? offset,
            updatedAt: Date(),
            chunks: [],
            totalBytes: 0
        )

        // 元信息不一致立刻作废
        let totalMismatch = entry.totalLength != total
        let etagMismatch = (entry.etag != nil && etag != nil && entry.etag != etag)
        let modMismatch = (entry.lastModified != nil && lastModified != nil && entry.lastModified != lastModified)
        if totalMismatch || etagMismatch || modMismatch {
            removeEntryDirLocked(entry.safeDirName)
            entry.chunks.removeAll()
            entry.totalBytes = 0
            entry.totalLength = total
            entry.etag = etag
            entry.lastModified = lastModified
        }
        if let resumeHintOffset {
            entry.lastResumeOffset = resumeHintOffset
        } else if offset >= Self.headKeepBytes && offset < max(0, total - Self.tailKeepBytes) {
            entry.lastResumeOffset = offset
        }

        // 仅保留：开头 8MB + 结尾 2MB + 最后播放位置附近 64MB
        guard isOffsetInRetentionZones(offset: offset, length: dataLen, total: total, resumeOffset: entry.lastResumeOffset) else {
            lock.unlock()
            return
        }

        if entry.chunks.contains(where: { offset >= $0.offset && (offset + dataLen) <= ($0.offset + $0.length) }) {
            entry.updatedAt = Date()
            items[cacheKey] = entry
            lock.unlock()
            return
        }

        let dirURL = baseDir.appendingPathComponent(entry.safeDirName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let fileName = "\(offset)_\(dataLen).bin"
        let fileURL = dirURL.appendingPathComponent(fileName)
        if (try? data.write(to: fileURL, options: .atomic)) != nil {
            entry.chunks.append(ChunkMeta(offset: offset, length: dataLen, fileName: fileName, lastAccess: Date()))
            entry.totalBytes += dataLen
            entry.updatedAt = Date()
            pruneOutOfZoneChunksLocked(&entry, dirURL: dirURL)
            items[cacheKey] = entry
            enforceGlobalCapsLocked()
            saveIndexLocked()
        }
        lock.unlock()
    }

    /// 详情页续播预读：有进度（>30s）时在续播位置附近预读 4MB；全局同时最多 1 个，同片 10 分钟冷却。
    func prewarmResumeRange(
        itemId: String,
        finalURL: URL,
        headers: [String: String],
        totalLength: Int64,
        etag: String?,
        lastModified: String?,
        resumeTicks: Int64,
        runTimeTicks: Int64
    ) {
        let resumeSec = Double(resumeTicks) / Double(TimeTicks.ticksPerSecond)
        let totalSec = Double(runTimeTicks) / Double(TimeTicks.ticksPerSecond)
        guard resumeSec > 30.0, totalSec > 60.0, totalLength > Self.headKeepBytes else { return }

        let now = Date()
        lock.lock()
        if let last = lastPrewarmAtByItem[itemId], now.timeIntervalSince(last) < Self.prewarmCooldownSec {
            lock.unlock()
            return
        }
        activePrewarmTask?.cancel()
        activePrewarmItemId = itemId
        lastPrewarmAtByItem[itemId] = now

        let frac = min(max(resumeSec / totalSec, 0.0), 0.98)
        let estByte = Int64(Double(totalLength) * frac)
        let startByte = max(0, estByte - 512 * 1024)
        let endByte = min(totalLength - 1, startByte + Self.prewarmBytes - 1)

        let task = Task { [weak self] in
            guard let self, endByte >= startByte else { return }
            if self.read(cacheKey: itemId, offset: startByte, maxLength: Int(endByte - startByte + 1))?.count == Int(endByte - startByte + 1) {
                return
            }
            var req = URLRequest(url: finalURL)
            req.httpMethod = "GET"
            req.timeoutInterval = 6.5
            req.setValue("bytes=\(startByte)-\(endByte)", forHTTPHeaderField: "Range")
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            do {
                let (data, resp) = try await self.prewarmSession.data(for: req)
                guard !Task.isCancelled, let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), !data.isEmpty else {
                    return
                }
                self.write(
                    cacheKey: itemId,
                    offset: startByte,
                    data: data,
                    totalLength: totalLength,
                    etag: etag,
                    lastModified: lastModified,
                    resumeHintOffset: estByte
                )
            } catch {
                // 续播预读失败不影响正常播放
            }
        }
        activePrewarmTask = task
        lock.unlock()
    }

    func cancelPrewarm(itemId: String? = nil) {
        lock.lock()
        if itemId == nil || activePrewarmItemId == itemId {
            activePrewarmTask?.cancel()
            activePrewarmTask = nil
            activePrewarmItemId = nil
        }
        lock.unlock()
    }

    func enforceCaps() {
        lock.lock()
        enforceGlobalCapsLocked()
        saveIndexLocked()
        lock.unlock()
    }

    func clearAll() {
        lock.lock()
        activePrewarmTask?.cancel()
        activePrewarmTask = nil
        activePrewarmItemId = nil
        items.removeAll()
        lastPrewarmAtByItem.removeAll()
        if let children = try? FileManager.default.contentsOfDirectory(at: baseDir, includingPropertiesForKeys: nil) {
            for c in children { try? FileManager.default.removeItem(at: c) }
        }
        lock.unlock()
    }

    func currentTotalBytes() -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return items.values.reduce(0) { $0 + $1.totalBytes }
    }

    func itemCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return items.count
    }

    private func isOffsetInRetentionZones(offset: Int64, length: Int64, total: Int64, resumeOffset: Int64) -> Bool {
        let end = offset + length
        if offset < Self.headKeepBytes { return true }
        if end > max(0, total - Self.tailKeepBytes) { return true }
        let winStart = max(0, resumeOffset - 4 * 1024 * 1024)
        let winEnd = min(total, winStart + Self.resumeWindowBytes)
        return end > winStart && offset < winEnd
    }

    private func pruneOutOfZoneChunksLocked(_ entry: inout ItemEntry, dirURL: URL) {
        let maxPerItem = Self.headKeepBytes + Self.tailKeepBytes + Self.resumeWindowBytes
        var kept: [ChunkMeta] = []
        var totalBytes: Int64 = 0
        for c in entry.chunks {
            if isOffsetInRetentionZones(offset: c.offset, length: c.length, total: entry.totalLength, resumeOffset: entry.lastResumeOffset) {
                kept.append(c)
                totalBytes += c.length
            } else {
                try? FileManager.default.removeItem(at: dirURL.appendingPathComponent(c.fileName))
            }
        }
        while totalBytes > maxPerItem, kept.count > 1 {
            if let oldest = kept.indices.min(by: { kept[$0].lastAccess < kept[$1].lastAccess }) {
                let removed = kept.remove(at: oldest)
                totalBytes = max(0, totalBytes - removed.length)
                try? FileManager.default.removeItem(at: dirURL.appendingPathComponent(removed.fileName))
            } else {
                break
            }
        }
        entry.chunks = kept
        entry.totalBytes = totalBytes
    }

    private func enforceGlobalCapsLocked() {
        while items.count > Self.maxItems {
            guard let oldest = items.min(by: { $0.value.updatedAt < $1.value.updatedAt })?.key else { break }
            if let removed = items.removeValue(forKey: oldest) {
                removeEntryDirLocked(removed.safeDirName)
            }
        }
        while items.values.reduce(0, { $0 + $1.totalBytes }) > Self.maxTotalBytes, !items.isEmpty {
            guard let oldest = items.min(by: { $0.value.updatedAt < $1.value.updatedAt })?.key else { break }
            if let removed = items.removeValue(forKey: oldest) {
                removeEntryDirLocked(removed.safeDirName)
            }
        }
    }

    private func removeEntryDirLocked(_ safeDirName: String) {
        let dir = baseDir.appendingPathComponent(safeDirName, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    private func loadIndexLocked() {
        guard let data = try? Data(contentsOf: indexFileURL),
              let decoded = try? JSONDecoder().decode([String: ItemEntry].self, from: data) else {
            return
        }
        items = decoded
        enforceGlobalCapsLocked()
    }

    private func saveIndexLocked() {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }

    private static func sanitizeKey(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let s = String(cleaned)
        return s.isEmpty ? "item" : String(s.prefix(48))
    }
}
