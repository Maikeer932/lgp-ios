import Foundation
import XCTest
@testable import LiuguangPlayer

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

        let proxyURL = try XCTUnwrap(
            proxy.registerSession(
                itemId: "proxy_item_1",
                upstreamURL: URL(string: "https://example.invalid/video.mp4")!,
                headers: [:],
                isGallery: true
            )
        )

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
}
