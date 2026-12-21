import UIKit
import XCTest
@testable import LiuguangPlayer

private final class PosterRequestProbe: URLProtocol {
    static let lock = NSLock()
    static var requests: [URL] = []
    static var image = Data()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.lock.lock()
        Self.requests.append(url)
        let bytes = Self.image
        Self.lock.unlock()
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class LgPosterCacheTests: XCTestCase {
    private let card = URL(string: "https://example.test/emby/Items/42/Images/Primary?maxWidth=360&quality=85&tag=v1")!
    private let hero = URL(string: "https://example.test/emby/Items/42/Images/Primary?maxWidth=1080&quality=90&tag=v1")!

    func testPosterMatchRequiresSameServerItemTagAndPrimary() {
        XCTAssertEqual(LgImageCache.hdPosterURL(for: card), hero)
        XCTAssertNil(LgImageCache.hdPosterURL(for: hero))
        for (old, new) in [("example", "other"), ("42", "45"), ("v1", "v2"), ("Primary", "Thumb"),
                           ("emby", "other"), ("v1", ""), ("v1", "v1&tag=v1")] {
            let other = URL(string: card.absoluteString.replacingOccurrences(of: old, with: new))!
            XCTAssertNotEqual(LgImageCache.hdPosterURL(for: other), hero)
        }
    }

    @MainActor
    func testCardCannotSatisfyHeroAndConcurrentHeroLoadsShareOneRequest() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PosterRequestProbe.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let cache = LgImageCache(diskDirectory: dir, urlSession: session)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 12)).pngData { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 12))
        }
        PosterRequestProbe.lock.withLock {
            PosterRequestProbe.requests = []
            PosterRequestProbe.image = png
        }
        try png.write(to: dir.appendingPathComponent(cache.cacheKey(for: card)))
        let small = await cache.loadImageWithSource(from: card)
        XCTAssertEqual(small.source, .disk)
        XCTAssertNotNil(small.image)
        XCTAssertNil(cache.cachedImage(for: hero))
        let url = hero
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<32 { group.addTask { await cache.loadImage(from: url) != nil } }
            for await loaded in group { XCTAssertTrue(loaded) }
        }
        XCTAssertEqual(PosterRequestProbe.lock.withLock { PosterRequestProbe.requests }, [hero])
        XCTAssertFalse(small.image === cache.cachedImage(for: hero))
        XCTAssertTrue(cache.cachedImage(for: card) === cache.cachedImage(for: hero))
    }

    @MainActor
    func testCardUsesExistingHeroDiskEntryWithoutCopyingIt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = LgImageCache(diskDirectory: dir)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 12)).pngData { _ in }
        try png.write(to: dir.appendingPathComponent(cache.cacheKey(for: hero)))
        let result = await cache.loadImageWithSource(from: card)
        XCTAssertEqual(result.source, .disk)
        XCTAssertNotNil(result.image)
        XCTAssertTrue(result.image === cache.cachedImage(for: hero))
        XCTAssertFalse(cache.hasDiskCache(for: card))
    }
}
