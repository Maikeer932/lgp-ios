import Foundation

/// T9 第 2 步：短期区间字节缓存（照安卓 ShortTermRangeCache.kt & §6.6）。
/// 每部最多 48MB、最多 2 部、10 分钟过期；预读（头 2MB / 尾 2MB）与正式播放共用。
final class ShortTermRangeCache: @unchecked Sendable {
    static let shared = ShortTermRangeCache()

    static let maxBytesPerItem: Int64 = 48 * 1024 * 1024
    static let maxItems: Int = 2
    static let ttlSeconds: TimeInterval = 600.0

    private struct ChunkMeta {
        let offset: Int64
        let length: Int64
        let fileName: String
        var lastAccess: Date
    }

    private struct ItemEntry {
        let cacheKey: String
        let safeDirName: String
        var totalLength: Int64?
        var etag: String?
        var lastModified: String?
        var updatedAt: Date
        var chunks: [ChunkMeta] = []
        var totalBytes: Int64 = 0
    }

    private let lock = NSLock()
    private let baseDir: URL
    private var items: [String: ItemEntry] = [:]

    init(directory: URL? = nil) {
        if let directory {
            self.baseDir = directory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDir = caches.appendingPathComponent("lg_short_range_cache", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
    }

    func totalLength(for cacheKey: String) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        pruneExpiredLocked()
        return items[cacheKey]?.totalLength
    }

    func read(cacheKey: String, offset: Int64, maxLength: Int) -> Data? {
        guard offset >= 0, maxLength > 0 else { return nil }
        lock.lock()
        pruneExpiredLocked()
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
        totalLength: Int64? = nil,
        etag: String? = nil,
        lastModified: String? = nil
    ) {
        guard !cacheKey.isEmpty, offset >= 0, !data.isEmpty else { return }
        let dataLen = Int64(data.count)
        guard dataLen <= Self.maxBytesPerItem else { return }

        lock.lock()
        pruneExpiredLocked()

        var entry = items[cacheKey] ?? ItemEntry(
            cacheKey: cacheKey,
            safeDirName: Self.sanitizeKey(cacheKey),
            totalLength: totalLength,
            etag: etag,
            lastModified: lastModified,
            updatedAt: Date()
        )

        // 元信息不一致时作废旧条目
        if let existingTotal = entry.totalLength, let newTotal = totalLength, existingTotal != newTotal {
            removeEntryDirLocked(entry.safeDirName)
            entry.chunks.removeAll()
            entry.totalBytes = 0
            entry.totalLength = newTotal
        } else if entry.totalLength == nil {
            entry.totalLength = totalLength
        }
        if let existingTag = entry.etag, let newTag = etag, !existingTag.isEmpty, !newTag.isEmpty, existingTag != newTag {
            removeEntryDirLocked(entry.safeDirName)
            entry.chunks.removeAll()
            entry.totalBytes = 0
            entry.etag = newTag
        } else if entry.etag == nil {
            entry.etag = etag
        }
        if entry.lastModified == nil {
            entry.lastModified = lastModified
        }

        // 若完全被已有分块覆盖则跳过重复写盘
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
        let wrote = (try? data.write(to: fileURL, options: .atomic)) != nil
        if wrote {
            entry.chunks.append(ChunkMeta(offset: offset, length: dataLen, fileName: fileName, lastAccess: Date()))
            entry.totalBytes += dataLen
            entry.updatedAt = Date()
            // 单片超过 48MB 时按最久未访问淘汰旧分块
            while entry.totalBytes > Self.maxBytesPerItem, entry.chunks.count > 1 {
                if let oldestIdx = entry.chunks.indices.min(by: { entry.chunks[$0].lastAccess < entry.chunks[$1].lastAccess }) {
                    let removed = entry.chunks.remove(at: oldestIdx)
                    entry.totalBytes = max(0, entry.totalBytes - removed.length)
                    try? FileManager.default.removeItem(at: dirURL.appendingPathComponent(removed.fileName))
                } else {
                    break
                }
            }
            items[cacheKey] = entry
            enforceItemCountCapLocked()
        }
        lock.unlock()
    }

    func invalidate(cacheKey: String) {
        lock.lock()
        if let removed = items.removeValue(forKey: cacheKey) {
            removeEntryDirLocked(removed.safeDirName)
        }
        lock.unlock()
    }

    func pruneExpired() {
        lock.lock()
        pruneExpiredLocked()
        lock.unlock()
    }

    func clearAll() {
        lock.lock()
        items.removeAll()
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

    private func pruneExpiredLocked() {
        let now = Date()
        let expiredKeys = items.compactMap { (k, v) -> String? in
            now.timeIntervalSince(v.updatedAt) > Self.ttlSeconds ? k : nil
        }
        for k in expiredKeys {
            if let removed = items.removeValue(forKey: k) {
                removeEntryDirLocked(removed.safeDirName)
            }
        }
    }

    private func enforceItemCountCapLocked() {
        while items.count > Self.maxItems {
            guard let oldestKey = items.min(by: { $0.value.updatedAt < $1.value.updatedAt })?.key else { break }
            if let removed = items.removeValue(forKey: oldestKey) {
                removeEntryDirLocked(removed.safeDirName)
            }
        }
    }

    private func removeEntryDirLocked(_ safeDirName: String) {
        let dir = baseDir.appendingPathComponent(safeDirName, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    private static func sanitizeKey(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let s = String(cleaned)
        return s.isEmpty ? "item" : String(s.prefix(48))
    }
}
