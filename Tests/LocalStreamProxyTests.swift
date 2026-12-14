import Foundation
import Network
import XCTest
@testable import LiuguangPlayer

/// 极简本地回环上游服务器，用于单测验证 LocalStreamProxy 的缓存拼接、total 未知直通与无 Range 完整长度返回。
private final class LoopbackMockUpstreamServer: @unchecked Sendable {
    let payload: Data
    private let listener: NWListener
    private let queue = DispatchQueue(label: "lg.test.mock.upstream")
    private let lock = NSLock()
    private(set) var port: UInt16 = 0
    private var _requestCount: Int = 0
    private var _receivedRanges: [String?] = []

    var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _requestCount
    }

    var receivedRanges: [String?] {
        lock.lock()
        defer { lock.unlock() }
        return _receivedRanges
    }

    init(payload: Data) throws {
        self.payload = payload
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        self.listener = try NWListener(using: params)

        let readySem = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                self.port = self.listener.port?.rawValue ?? 0
                readySem.signal()
            } else if case .failed = state {
                readySem.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        listener.start(queue: queue)
        _ = readySem.wait(timeout: .now() + 5)
        guard port > 0 else {
            throw NSError(domain: "LoopbackMockUpstreamServer", code: -1)
        }
    }

    var url: URL {
        URL(string: "http://127.0.0.1:\(port)/video.mp4")!
    }

    func stop() {
        listener.cancel()
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let raw = String(data: data ?? Data(), encoding: .utf8) ?? ""
            var rangeHeader: String? = nil
            for line in raw.components(separatedBy: "\r\n").dropFirst() {
                if let colon = line.firstIndex(of: ":") {
                    let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    if k == "range" {
                        rangeHeader = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    }
                }
            }
            self.lock.lock()
            self._requestCount += 1
            self._receivedRanges.append(rangeHeader)
            self.lock.unlock()

            let total = self.payload.count
            let responseData: Data
            if let parsed = LocalStreamProxy.parseByteRange(rangeHeader) {
                let start = Int(parsed.start)
                let end = min(Int(parsed.end ?? Int64(total - 1)), total - 1)
                let slice = (start <= end && start < total) ? self.payload[start...end] : Data()
                let header = "HTTP/1.1 206 Partial Content\r\n"
                    + "Accept-Ranges: bytes\r\n"
                    + "Content-Type: application/octet-stream\r\n"
                    + "Content-Range: bytes \(start)-\(end)/\(total)\r\n"
                    + "Content-Length: \(slice.count)\r\n"
                    + "Connection: close\r\n\r\n"
                var d = Data(header.utf8)
                d.append(slice)
                responseData = d
            } else {
                let header = "HTTP/1.1 200 OK\r\n"
                    + "Accept-Ranges: bytes\r\n"
                    + "Content-Type: application/octet-stream\r\n"
                    + "Content-Length: \(total)\r\n"
                    + "Connection: close\r\n\r\n"
                var d = Data(header.utf8)
                d.append(self.payload)
                responseData = d
            }

            conn.send(content: responseData, completion: .contentProcessed { _ in
                conn.cancel()
            })
        }
    }
}

final class LocalStreamProxyTests: XCTestCase {
    private func makeTempDir(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lg_t9_test_\(name)_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testShortTermRangeCacheReadWriteAndEviction() {
        let dir = makeTempDir("short_range")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = ShortTermRangeCache(directory: dir)
        let payloadA = Data("0123456789ABCDEF".utf8)
        cache.write(cacheKey: "itemA", offset: 0, data: payloadA, totalLength: 1024, etag: "v1")
        XCTAssertEqual(cache.read(cacheKey: "itemA", offset: 4, maxLength: 4), Data("4567".utf8))
        XCTAssertEqual(cache.totalLength(for: "itemA"), 1024)

        // ETag 变化立即作废旧块
        let payloadA2 = Data("ZZZZZZZZ".utf8)
        cache.write(cacheKey: "itemA", offset: 0, data: payloadA2, totalLength: 1024, etag: "v2")
        XCTAssertEqual(cache.read(cacheKey: "itemA", offset: 0, maxLength: 8), payloadA2)

        // 超过 maxItems=2 时淘汰最旧条目
        cache.write(cacheKey: "itemB", offset: 0, data: Data("BBBB".utf8), totalLength: 512)
        cache.write(cacheKey: "itemC", offset: 0, data: Data("CCCC".utf8), totalLength: 512)
        XCTAssertNil(cache.read(cacheKey: "itemA", offset: 0, maxLength: 4))
        XCTAssertEqual(cache.read(cacheKey: "itemC", offset: 0, maxLength: 4), Data("CCCC".utf8))

        cache.clearAll()
        XCTAssertEqual(cache.currentTotalBytes(), 0)
    }

    func testResumeByteCacheRetentionZonesAndItemCap() {
        let dir = makeTempDir("resume_cache")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = ResumeByteCache(directory: dir)
        let total: Int64 = 200 * 1024 * 1024 // 200MB
        let head = Data(repeating: 0x11, count: 4096)
        let tail = Data(repeating: 0x22, count: 4096)
        let midOutside = Data(repeating: 0x33, count: 4096)

        cache.write(cacheKey: "m1", offset: 0, data: head, totalLength: total, etag: "e1", lastModified: nil, resumeHintOffset: 100 * 1024 * 1024)
        cache.write(cacheKey: "m1", offset: total - 4096, data: tail, totalLength: total, etag: "e1", lastModified: nil, resumeHintOffset: 100 * 1024 * 1024)
        // 落在头 8MB、尾 2MB、续播窗口 [96MB, 160MB) 之外的数据不落盘
        cache.write(cacheKey: "m1", offset: 30 * 1024 * 1024, data: midOutside, totalLength: total, etag: "e1", lastModified: nil, resumeHintOffset: 100 * 1024 * 1024)

        XCTAssertEqual(cache.read(cacheKey: "m1", offset: 0, maxLength: 4096), head)
        XCTAssertEqual(cache.read(cacheKey: "m1", offset: total - 4096, maxLength: 4096), tail)
        XCTAssertNil(cache.read(cacheKey: "m1", offset: 30 * 1024 * 1024, maxLength: 4096))

        // 超过 5 部上限自动 LRU 淘汰
        for i in 2...7 {
            cache.write(cacheKey: "m\(i)", offset: 0, data: head, totalLength: total, etag: "e\(i)", lastModified: nil, resumeHintOffset: 0)
        }
        XCTAssertLessThanOrEqual(cache.itemCount(), ResumeByteCache.maxItems)
        XCTAssertLessThanOrEqual(cache.currentTotalBytes(), ResumeByteCache.maxTotalBytes)
    }

    func testLocalStreamProxyLoopbackServesCachedHeadAndRangeAndRejectsBadToken() async throws {
        let shortDir = makeTempDir("proxy_short")
        let resumeDir = makeTempDir("proxy_resume")
        defer {
            try? FileManager.default.removeItem(at: shortDir)
            try? FileManager.default.removeItem(at: resumeDir)
        }

        let shortCache = ShortTermRangeCache(directory: shortDir)
        let resumeCache = ResumeByteCache(directory: resumeDir)
        let sample = Data("LIUGUANG_LOCAL_PROXY_PAYLOAD_0123456789".utf8)
        shortCache.write(cacheKey: "proxy_item_1", offset: 0, data: sample, totalLength: Int64(sample.count), etag: "t1")

        let proxy = LocalStreamProxy(rangeCache: shortCache, resumeCache: resumeCache)
        defer { proxy.abortActiveUpstreams() }

        let rawProxyURL = await proxy.registerSession(
            itemId: "proxy_item_1",
            upstreamURL: URL(string: "https://example.invalid/video.mp4")!,
            headers: [:],
            isGallery: true
        )
        let proxyURL = try XCTUnwrap(rawProxyURL)

        // 1. HEAD 本地直回总长
        var headReq = URLRequest(url: proxyURL)
        headReq.httpMethod = "HEAD"
        let (_, headResp) = try await URLSession.shared.data(for: headReq)
        let headHttp = try XCTUnwrap(headResp as? HTTPURLResponse)
        XCTAssertEqual(headHttp.statusCode, 200)
        XCTAssertEqual(headHttp.value(forHTTPHeaderField: "Content-Length"), "\(sample.count)")

        // 2. GET Range 命中短期区间缓存，返回 206 + 精确字节
        var getReq = URLRequest(url: proxyURL)
        getReq.httpMethod = "GET"
        getReq.setValue("bytes=0-14", forHTTPHeaderField: "Range")
        let (getData, getResp) = try await URLSession.shared.data(for: getReq)
        let getHttp = try XCTUnwrap(getResp as? HTTPURLResponse)
        XCTAssertEqual(getHttp.statusCode, 206)
        XCTAssertEqual(getData, sample.prefix(15))

        // 3. 错误令牌返回 403
        let badURL = URL(string: proxyURL.absoluteString.replacingOccurrences(of: "/stream/", with: "/stream/BADTOKEN_"))!
        let (_, badResp) = try await URLSession.shared.data(from: badURL)
        let badHttp = try XCTUnwrap(badResp as? HTTPURLResponse)
        XCTAssertEqual(badHttp.statusCode, 403)
    }

    func testLocalStreamProxyOpenRangeCacheHitSplicesUpstreamTail() async throws {
        let shortDir = makeTempDir("proxy_splice_short")
        let resumeDir = makeTempDir("proxy_splice_resume")
        defer {
            try? FileManager.default.removeItem(at: shortDir)
            try? FileManager.default.removeItem(at: resumeDir)
        }

        // 全量 256 字节，缓存里只放前 64 字节（并带正确 totalLength），后 192 字节由上游拼接续传
        let fullPayload = Data((0..<256).map { UInt8($0 & 0xFF) })
        let upstream = try LoopbackMockUpstreamServer(payload: fullPayload)
        defer { upstream.stop() }

        let shortCache = ShortTermRangeCache(directory: shortDir)
        let resumeCache = ResumeByteCache(directory: resumeDir)
        shortCache.write(
            cacheKey: "splice_item",
            offset: 0,
            data: fullPayload.prefix(64),
            totalLength: Int64(fullPayload.count),
            etag: "e_splice"
        )

        let proxy = LocalStreamProxy(rangeCache: shortCache, resumeCache: resumeCache)
        defer { proxy.abortActiveUpstreams() }

        let rawProxyURL = await proxy.registerSession(
            itemId: "splice_item",
            upstreamURL: upstream.url,
            headers: [:],
            isGallery: true
        )
        let proxyURL = try XCTUnwrap(rawProxyURL)

        var req = URLRequest(url: proxyURL)
        req.httpMethod = "GET"
        req.setValue("bytes=0-", forHTTPHeaderField: "Range")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = try XCTUnwrap(resp as? HTTPURLResponse)

        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Range"), "bytes 0-255/256")
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Length"), "256")
        XCTAssertEqual(data, fullPayload)
        XCTAssertEqual(upstream.requestCount, 1)
        XCTAssertEqual(upstream.receivedRanges.first ?? nil, "bytes=64-")
    }

    func testLocalStreamProxyUnknownTotalBypassesCacheAndUsesUpstream() async throws {
        let shortDir = makeTempDir("proxy_nototal_short")
        let resumeDir = makeTempDir("proxy_nototal_resume")
        defer {
            try? FileManager.default.removeItem(at: shortDir)
            try? FileManager.default.removeItem(at: resumeDir)
        }

        let upstreamPayload = Data((0..<128).map { UInt8(0x80 | ($0 & 0x7F)) })
        let upstream = try LoopbackMockUpstreamServer(payload: upstreamPayload)
        defer { upstream.stop() }

        let shortCache = ShortTermRangeCache(directory: shortDir)
        let resumeCache = ResumeByteCache(directory: resumeDir)
        // 写入不同内容但 totalLength = nil，代理必须跳过缓存直连上游
        shortCache.write(
            cacheKey: "unknown_total_item",
            offset: 0,
            data: Data(repeating: 0x11, count: 64),
            totalLength: nil,
            etag: nil
        )

        let proxy = LocalStreamProxy(rangeCache: shortCache, resumeCache: resumeCache)
        defer { proxy.abortActiveUpstreams() }

        let rawProxyURL = await proxy.registerSession(
            itemId: "unknown_total_item",
            upstreamURL: upstream.url,
            headers: [:],
            isGallery: true
        )
        let proxyURL = try XCTUnwrap(rawProxyURL)

        var req = URLRequest(url: proxyURL)
        req.httpMethod = "GET"
        req.setValue("bytes=0-63", forHTTPHeaderField: "Range")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = try XCTUnwrap(resp as? HTTPURLResponse)

        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(data, upstreamPayload.prefix(64))
        XCTAssertEqual(upstream.requestCount, 1)
    }

    func testLocalStreamProxyNoRangeReturnsFullLength206() async throws {
        let shortDir = makeTempDir("proxy_norange_short")
        let resumeDir = makeTempDir("proxy_norange_resume")
        defer {
            try? FileManager.default.removeItem(at: shortDir)
            try? FileManager.default.removeItem(at: resumeDir)
        }

        let fullPayload = Data((0..<200).map { UInt8(($0 * 3) & 0xFF) })
        let upstream = try LoopbackMockUpstreamServer(payload: fullPayload)
        defer { upstream.stop() }

        let shortCache = ShortTermRangeCache(directory: shortDir)
        let resumeCache = ResumeByteCache(directory: resumeDir)
        shortCache.write(
            cacheKey: "norange_item",
            offset: 0,
            data: fullPayload.prefix(50),
            totalLength: Int64(fullPayload.count),
            etag: "e_nr"
        )

        let proxy = LocalStreamProxy(rangeCache: shortCache, resumeCache: resumeCache)
        defer { proxy.abortActiveUpstreams() }

        let rawProxyURL = await proxy.registerSession(
            itemId: "norange_item",
            upstreamURL: upstream.url,
            headers: [:],
            isGallery: true
        )
        let proxyURL = try XCTUnwrap(rawProxyURL)

        // 不带 Range 头：应返回 206 完整总长 200 字节并拼接上游剩余 150 字节
        var req = URLRequest(url: proxyURL)
        req.httpMethod = "GET"
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = try XCTUnwrap(resp as? HTTPURLResponse)

        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Range"), "bytes 0-199/200")
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Length"), "200")
        XCTAssertEqual(data, fullPayload)
        XCTAssertEqual(upstream.requestCount, 1)
    }

    func testContainerAndMoovTailPrewarmPolicy() {
        let mkvURL = URL(string: "https://example.invalid/movie.mkv")!
        let mp4URL = URL(string: "https://example.invalid/movie.mp4")!
        XCTAssertFalse(LocalStreamProxy.isMp4Container(container: "mkv", url: mkvURL))
        XCTAssertFalse(LocalStreamProxy.isMp4Container(container: "matroska,webm", url: mkvURL))
        XCTAssertTrue(LocalStreamProxy.isMp4Container(container: "mp4", url: mp4URL))
        XCTAssertTrue(LocalStreamProxy.isMp4Container(container: nil, url: mp4URL))

        // ftyp(16B) + moov(16B) -> 头部含 moov，不读尾部
        var faststart = Data()
        faststart.append(contentsOf: [0, 0, 0, 16, 0x66, 0x74, 0x79, 0x70]) // ftyp
        faststart.append(Data(repeating: 0, count: 8))
        faststart.append(contentsOf: [0, 0, 0, 16, 0x6D, 0x6F, 0x6F, 0x76]) // moov
        faststart.append(Data(repeating: 0, count: 8))
        XCTAssertTrue(LocalStreamProxy.mp4HeadContainsMoov(faststart))

        // ftyp(16B) + 超大 mdat(10MB) -> moov 在尾部，需要读尾部
        var tailMoov = Data()
        tailMoov.append(contentsOf: [0, 0, 0, 16, 0x66, 0x74, 0x79, 0x70]) // ftyp
        tailMoov.append(Data(repeating: 0, count: 8))
        tailMoov.append(contentsOf: [0x00, 0xA0, 0x00, 0x00, 0x6D, 0x64, 0x61, 0x74]) // mdat 10MB
        tailMoov.append(Data(repeating: 0, count: 32))
        XCTAssertFalse(LocalStreamProxy.mp4HeadContainsMoov(tailMoov))
    }

    func testPlaybackErrorReporterSanitizationAndPayloadLimits() {
        let upstream = "https://jf.example.com/Videos/101579/stream?Static=true&api_key=SECRET123&PlaySessionId=abc"
        XCTAssertEqual(PlaybackErrorReporter.sanitizeURL(upstream), "/Videos/101579/stream")
        XCTAssertFalse(PlaybackErrorReporter.sanitizeURL(upstream).contains("SECRET123"))

        let loopback = "http://127.0.0.1:54321/stream/SUPERSECRETTOKEN/1234567890abcdef"
        let cleanLoopback = PlaybackErrorReporter.sanitizeURL(loopback)
        XCTAssertEqual(cleanLoopback, "http://127.0.0.1:54321/stream/<redacted>/123456")
        XCTAssertFalse(cleanLoopback.contains("SUPERSECRETTOKEN"))

        let reporter = PlaybackErrorReporter.shared
        reporter.resetForNewPlayback()
        for i in 0..<15 {
            reporter.recordMpvLog(level: "err", prefix: "ffmpeg", text: "open \(upstream) fail \(i) token=XYZ")
        }
        let payload = reporter.buildPayload(
            appVersion: "0.5.0",
            versionCode: 1,
            deviceModel: "iPhone17,1 (iOS 18.0)",
            message: String(repeating: "A", count: 400),
            pstageLine: "PSTAGE item=101579 tap=0 mpvCreated=10 loadfileSent=20 firstByte=-1 fileLoaded=-1 firstFrame=-1",
            proxySummaryLine: "PROXY init=ready:54321 live=ready:54321 mode=proxy loadUrl=\(cleanLoopback) fallbackDirect=yes(proxy_5s_no_first_byte)"
        )
        XCTAssertEqual(payload.exceptionClass, "IOSPlaybackError")
        XCTAssertEqual(payload.activity, "player")
        XCTAssertLessThanOrEqual(payload.message.count, 300)
        let stackLines = payload.stack.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertLessThanOrEqual(stackLines.count, 30)
        XCTAssertFalse(payload.stack.contains("SECRET123"))
        XCTAssertFalse(payload.stack.contains("XYZ"))
        reporter.resetForNewPlayback()
    }

    func testLocalStreamProxyRebuildAndLoopbackProbe() async {
        let shortDir = makeTempDir("proxy_s1_short")
        let resumeDir = makeTempDir("proxy_s1_resume")
        defer {
            try? FileManager.default.removeItem(at: shortDir)
            try? FileManager.default.removeItem(at: resumeDir)
        }

        let proxy = LocalStreamProxy(
            rangeCache: ShortTermRangeCache(directory: shortDir),
            resumeCache: ResumeByteCache(directory: resumeDir)
        )
        defer { proxy.abortActiveUpstreams() }

        let port1 = await proxy.ensureListening()
        XCTAssertGreaterThan(port1, 0)
        let ok1 = await proxy.probeLoopbackPort(port1, timeoutMs: 300)
        XCTAssertTrue(ok1)

        let port2 = await proxy.rebuildListener()
        XCTAssertGreaterThan(port2, 0)
        let ok2 = await proxy.probeLoopbackPort(port2, timeoutMs: 300)
        XCTAssertTrue(ok2)

        let outcome = await proxy.ensureReachableListening(probeTimeoutMs: 300)
        XCTAssertEqual(outcome.probe, .ok)
        XCTAssertEqual(outcome.port, port2)
    }

    func testDetailHeroURLAndCacheKeyPrefixConsistent() {
        let suiteName = "lg.s2.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SessionStore(userDefaults: defaults)
        let client = EmbyApiClient(sessionStore: store)
        let item = EmbyItem(
            id: "93715",
            name: "Sample",
            type: "Movie",
            imageTags: ["Primary": "tagABC123"]
        )
        let preview = EmbyItemPreview(item: item)
        let hdFromItem = client.primaryHdImageURL(for: item)
        let hdFromPreview = client.primaryHdImageURL(itemId: preview.id, tag: preview.primaryImageTag)
        XCTAssertNotNil(hdFromItem)
        XCTAssertEqual(hdFromItem, hdFromPreview)
        XCTAssertTrue(hdFromItem?.absoluteString.contains("/Items/93715/Images/Primary?maxWidth=1080&quality=90&tag=tagABC123") == true)
        let k1 = LgImageCache.shared.cacheKeyPrefix(for: hdFromItem)
        let k2 = LgImageCache.shared.cacheKeyPrefix(for: hdFromPreview)
        XCTAssertEqual(k1.count, 8)
        XCTAssertEqual(k1, k2)
        XCTAssertEqual(LgImageCache.shared.cacheKeyPrefix(for: nil), "none")
    }

    func testS3ParallelPrewarmAndInFlightHeadHandoffNoZeroZeroProbe() async throws {
        let shortDir = makeTempDir("proxy_s3_short")
        let resumeDir = makeTempDir("proxy_s3_resume")
        defer {
            try? FileManager.default.removeItem(at: shortDir)
            try? FileManager.default.removeItem(at: resumeDir)
        }

        let fullPayload = Data((0..<4096).map { UInt8(($0 * 7) & 0xFF) })
        let upstream = try LoopbackMockUpstreamServer(payload: fullPayload)
        defer { upstream.stop() }

        let proxy = LocalStreamProxy(
            rangeCache: ShortTermRangeCache(directory: shortDir),
            resumeCache: ResumeByteCache(directory: resumeDir)
        )
        defer { proxy.abortActiveUpstreams() }

        proxy.prewarmHeadAndTail(
            itemId: "s3_handoff_item",
            streamURL: upstream.url,
            headers: [:],
            totalLength: Int64(fullPayload.count),
            etag: nil,
            lastModified: nil,
            container: "mkv"
        )

        let rawURL = await proxy.registerSession(
            itemId: "s3_handoff_item",
            upstreamURL: upstream.url,
            headers: [:],
            isGallery: true,
            knownTotalLength: Int64(fullPayload.count)
        )
        let proxyURL = try XCTUnwrap(rawURL)

        var req = URLRequest(url: proxyURL)
        req.httpMethod = "GET"
        req.setValue("bytes=0-\(fullPayload.count - 1)", forHTTPHeaderField: "Range")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = try XCTUnwrap(resp as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(data, fullPayload)
        XCTAssertFalse(upstream.receivedRanges.contains("bytes=0-0"))
    }
}
