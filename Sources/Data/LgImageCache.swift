import CryptoKit
import Foundation
import ImageIO
import UIKit

/// 图片加载来源（供 Q2 DETAILPUSH 诊断记录 mem/disk/net）。
enum LgImageSource: String, Sendable {
    case mem
    case disk
    case net
    case none
}

/// 图片内存 + 磁盘缓存（100MB 磁盘上限 + 36MB 内存缓存 + 后台降采样/preparingForDisplay 解码 + 并发去重）。
final class LgImageCache: @unchecked Sendable {
    static let shared = LgImageCache()

    private let memoryCache = NSCache<NSString, UIImage>()
    private let keyCache = NSCache<NSString, NSString>()
    private let hdKeyCache = NSCache<NSString, NSString>()
    private static let noHdMarker: NSString = ""
    private let diskDirectory: URL
    private let maxDiskBytes: UInt64 = 100 * 1024 * 1024
    private let ioQueue = DispatchQueue(label: "com.liuguang.player.imagecache.io", qos: .utility)
    private let diskReadQueue = DispatchQueue(label: "com.liuguang.player.imagecache.read", qos: .userInitiated, attributes: .concurrent)
    private let screenScale: CGFloat

    private let lock = NSLock()
    private var inFlight: [String: Task<(UIImage?, LgImageSource), Never>] = [:]
    private var session: URLSession
    /// 限制图片网络下载并发上限为 6，彻底杜绝进首页/快滑列表时瞬间打出上百路并发 HTTPS 请求冲击 Wi-Fi 与路由器。
    private let maxConcurrentNet = 6
    private var activeNetCount = 0
    private var netWaiters: [CheckedContinuation<Void, Never>] = []

    init(diskDirectory: URL? = nil, urlSession: URLSession? = nil) {
        self.memoryCache.countLimit = 180
        self.memoryCache.totalCostLimit = 64 * 1024 * 1024
        self.keyCache.countLimit = 512
        self.hdKeyCache.countLimit = 512
        self.screenScale = min(max(UIScreen.main.scale, 1.0), 3.0)

        let baseDir = diskDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("LgImageCache", isDirectory: true)
        self.diskDirectory = baseDir
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)

        if let urlSession {
            self.session = urlSession
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 45
            config.httpMaximumConnectionsPerHost = 6
            config.multipathServiceType = .none
            config.requestCachePolicy = .returnCacheDataElseLoad
            self.session = URLSession(configuration: config)
        }
    }

    private func acquireNetSlot() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if activeNetCount < maxConcurrentNet {
                activeNetCount += 1
                lock.unlock()
                cont.resume()
            } else {
                netWaiters.append(cont)
                lock.unlock()
            }
        }
    }

    private func releaseNetSlot() {
        lock.lock()
        if !netWaiters.isEmpty {
            let next = netWaiters.removeFirst()
            lock.unlock()
            next.resume()
        } else {
            activeNetCount = max(0, activeNetCount - 1)
            lock.unlock()
        }
    }

    func configure(session: URLSession) {
        lock.lock()
        self.session = session
        lock.unlock()
    }

    // 仅认客户端生成的两种 Primary 规格，原样保留服务器、路径、影片和图片版本。
    static func hdPosterURL(for url: URL) -> URL? {
        let prefix = "maxWidth=360&quality=85&tag="
        guard url.absoluteString.contains("/Images/Primary?" + prefix),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https" || parts.scheme == "http",
              parts.fragment == nil, parts.host != nil,
              let query = parts.percentEncodedQuery,
              query.hasPrefix(prefix),
              parts.queryItems?.count == 3,
              let tag = parts.queryItems?.last?.value, !tag.isEmpty else { return nil }
        let path = parts.percentEncodedPath.split(separator: "/")
        guard path.count >= 4, path[path.count - 4] == "Items",
              path.suffix(2).elementsEqual(["Images", "Primary"]) else { return nil }
        parts.percentEncodedQuery = "maxWidth=1080&quality=90&tag=" + String(query.dropFirst(prefix.count))
        return parts.url
    }

    func cachedImage(for url: URL) -> UIImage? {
        let raw = url.absoluteString as NSString
        if let cachedHdKey = hdKeyCache.object(forKey: raw) {
            if cachedHdKey.length > 0, let hd = memoryCache.object(forKey: cachedHdKey) {
                return hd
            }
        } else if let hero = Self.hdPosterURL(for: url) {
            let heroKey = cacheKey(for: hero) as NSString
            hdKeyCache.setObject(heroKey, forKey: raw)
            if let hd = memoryCache.object(forKey: heroKey) {
                return hd
            }
        } else {
            hdKeyCache.setObject(Self.noHdMarker, forKey: raw)
        }
        return memoryCache.object(forKey: cacheKey(for: url) as NSString)
    }

    /// 精确读取已有缓存，不发起请求，也不把预览写入高清缓存。
    private func cachedPoster(for url: URL) async -> UIImage? {
        let key = cacheKey(for: url)
        if let cached = memoryCache.object(forKey: key as NSString) { return cached }
        guard let image = await readFromDisk(key: key, maxPixelSize: targetMaxPixelSize(for: url)) else { return nil }
        storeInMemory(image, key: key)
        return image
    }

    func loadImage(from url: URL) async -> UIImage? {
        await loadImageWithSource(from: url).image
    }

    func loadImageWithSource(from url: URL) async -> (image: UIImage?, source: LgImageSource) {
        if let mem = cachedImage(for: url) {
            return (mem, .mem)
        }
        return await sharedLoad(for: url, key: cacheKey(for: url)).value
    }

    // 查找和注册必须持同一把锁，避免预热与详情同时下载或完成后残留任务。
    private func sharedLoad(for url: URL, key: String) -> Task<(UIImage?, LgImageSource), Never> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = inFlight[key] { return existing }

        let maxPixel = targetMaxPixelSize(for: url)
        let task = Task<(UIImage?, LgImageSource), Never> { [weak self] in
            guard let self else { return (nil, .none) }
            defer {
                self.lock.lock()
                self.inFlight.removeValue(forKey: key)
                self.lock.unlock()
            }

            if let mem = self.memoryCache.object(forKey: key as NSString) { return (mem, .mem) }
            if let hero = Self.hdPosterURL(for: url), let hd = await self.cachedPoster(for: hero) {
                return (hd, .disk)
            }

            // 支持 file:// 本地测试图（截图场景用）
            if url.isFileURL {
                if let decoded = await Self.decodeInBackground(fileURL: url, maxPixelSize: maxPixel) {
                    self.storeInMemory(decoded, key: key)
                    return (decoded, .disk)
                }
                return (nil, .disk)
            }

            if let diskImage = await self.readFromDisk(key: key, maxPixelSize: maxPixel) {
                self.storeInMemory(diskImage, key: key)
                return (diskImage, .disk)
            }

            let activeSession: URLSession = {
                self.lock.lock()
                defer { self.lock.unlock() }
                return self.session
            }()

            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            req.assumesHTTP3Capable = false
            await self.acquireNetSlot()
            let fetchedData: Data?
            do {
                let (data, response) = try await activeSession.data(for: req)
                self.releaseNetSlot()
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    return (nil, .net)
                }
                fetchedData = data
            } catch {
                self.releaseNetSlot()
                return (nil, .net)
            }
            guard let data = fetchedData,
                  let image = await Self.decodeInBackground(data: data, maxPixelSize: maxPixel) else {
                return (nil, .net)
            }
            self.storeInMemory(image, key: key)
            self.writeToDisk(data: data, key: key)
            return (image, .net)
        }

        inFlight[key] = task
        return task
    }

    /// 检查给定 URL 的图片文件是否已存在于磁盘缓存中（不阻塞解码）。
    func hasDiskCache(for url: URL) -> Bool {
        let key = cacheKey(for: url)
        return FileManager.default.fileExists(atPath: diskFileURL(for: key).path)
    }

    func clearAll() {
        memoryCache.removeAllObjects()
        keyCache.removeAllObjects()
        hdKeyCache.removeAllObjects()
        ioQueue.async { [diskDirectory] in
            try? FileManager.default.removeItem(at: diskDirectory)
            try? FileManager.default.createDirectory(at: diskDirectory, withIntermediateDirectories: true)
        }
    }

    func currentDiskUsageBytes() -> UInt64 {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: .skipsHiddenFiles
        ) else { return 0 }
        return urls.reduce(0) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + UInt64(max(0, size))
        }
    }

    private func targetMaxPixelSize(for url: URL) -> Int {
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let rawW = comps.queryItems?.first(where: { $0.name.caseInsensitiveCompare("maxWidth") == .orderedSame })?.value,
           let w = Int(rawW), w > 0 {
            return min(max(Int(CGFloat(w) * screenScale), 180), 2880)
        }
        return Int(720 * screenScale)
    }

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)

    func cacheKey(for url: URL) -> String {
        let raw = url.absoluteString as NSString
        if let cached = keyCache.object(forKey: raw) {
            return cached as String
        }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        var bytes = [UInt8](repeating: 0, count: 64)
        var i = 0
        for byte in digest {
            bytes[i] = Self.hexDigits[Int(byte >> 4)]
            bytes[i + 1] = Self.hexDigits[Int(byte & 0x0F)]
            i += 2
        }
        let hex = String(decoding: bytes, as: UTF8.self)
        keyCache.setObject(hex as NSString, forKey: raw)
        return hex
    }

    func cacheKeyPrefix(for url: URL?, length: Int = 8) -> String {
        guard let url else { return "none" }
        return String(cacheKey(for: url).prefix(max(1, length)))
    }

    private func diskFileURL(for key: String) -> URL {
        diskDirectory.appendingPathComponent(key, isDirectory: false)
    }

    private func storeInMemory(_ image: UIImage, key: String) {
        let cost: Int
        if let cg = image.cgImage {
            cost = max(1, cg.width * cg.height * 4)
        } else {
            cost = max(1, Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        }
        memoryCache.setObject(image, forKey: key as NSString, cost: cost)
    }

    /// 后台线程降采样（CGImageSourceCreateThumbnailAtIndex）+ preparingForDisplay 强制解码，避免主线程卡顿。
    private static func decodeInBackground(data: Data, maxPixelSize: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            decodeSync(data: data, maxPixelSize: maxPixelSize)
        }.value
    }

    private static func decodeInBackground(fileURL: URL, maxPixelSize: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            return decodeSync(data: data, maxPixelSize: maxPixelSize)
        }.value
    }

    private static func decodeSync(data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return UIImage(data: data)?.preparingForDisplay()
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize),
        ]
        if let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
            let uiImg = UIImage(cgImage: cgThumb)
            return uiImg.preparingForDisplay() ?? uiImg
        }
        guard let fallback = UIImage(data: data) else { return nil }
        return fallback.preparingForDisplay() ?? fallback
    }

    private func readFromDisk(key: String, maxPixelSize: Int) async -> UIImage? {
        let fileURL = diskFileURL(for: key)
        return await withCheckedContinuation { continuation in
            diskReadQueue.async {
                guard let data = try? Data(contentsOf: fileURL),
                      let image = Self.decodeSync(data: data, maxPixelSize: maxPixelSize) else {
                    continuation.resume(returning: nil)
                    return
                }
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
                continuation.resume(returning: image)
            }
        }
    }

    private func writeToDisk(data: Data, key: String) {
        let fileURL = diskFileURL(for: key)
        ioQueue.async { [weak self] in
            guard let self else { return }
            try? data.write(to: fileURL, options: .atomic)
            self.trimDiskIfNeeded()
        }
    }

    private func trimDiskIfNeeded() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: diskDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }

        struct Entry {
            let url: URL
            let size: UInt64
            let modified: Date
        }

        var entries: [Entry] = []
        var total: UInt64 = 0
        for url in files {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = UInt64(max(0, vals?.fileSize ?? 0))
            let modified = vals?.contentModificationDate ?? .distantPast
            entries.append(Entry(url: url, size: size, modified: modified))
            total += size
        }

        guard total > maxDiskBytes else { return }
        let targetBytes = maxDiskBytes * 80 / 100
        entries.sort { $0.modified < $1.modified }
        for entry in entries {
            if total <= targetBytes { break }
            try? fm.removeItem(at: entry.url)
            total = total >= entry.size ? total - entry.size : 0
        }
    }
}
