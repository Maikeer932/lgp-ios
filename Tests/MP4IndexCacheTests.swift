import Foundation
import XCTest
@testable import LiuguangPlayer

final class MP4IndexCacheTests: XCTestCase {
    private let start: Int64 = 30_551_162_225
    private let total: Int64 = 30_576_866_045

    private var headers: [String: String] {
        ["content-range": "bytes \(start)-\(total - 1)/\(total)", "content-length": String(total - start)]
    }

    func testOnlyCoveredBytesFromThisSessionAreServed() throws {
        let cache = MP4IndexCache()
        let writer = try XCTUnwrap(cache.capture(start: start, end: nil, total: total, status: 206, headers: headers))
        writer.append(Data([0, 1]))
        XCTAssertNil(cache.read(start: start, end: start + 2, total: total))
        writer.append(Data([2, 3]))
        XCTAssertEqual(cache.read(start: start + 1, end: start + 3, total: total), Data([1, 2, 3]))
        XCTAssertNil(cache.read(start: start, end: start + 3, total: total + 1))
        XCTAssertNil(cache.read(start: start - 1, end: start, total: total))
        XCTAssertNil(MP4IndexCache().read(start: start, end: start, total: total))
    }

    func testNewResponseDiscardsStaleWriterAndLimitsMemory() throws {
        let cache = MP4IndexCache()
        let old = try XCTUnwrap(cache.capture(start: start, end: nil, total: total, status: 206, headers: headers))
        let writer = try XCTUnwrap(cache.capture(start: start, end: nil, total: total, status: 206, headers: headers))
        old.append(Data([1]))
        let cap = 4 * 1024 * 1024
        writer.append(Data(repeating: 2, count: cap + 1))
        XCTAssertEqual(cache.read(start: start, end: start, total: total), Data([2]))
        XCTAssertNil(cache.read(start: start, end: start + Int64(cap), total: total))
    }

    func testRejectsUnverifiedAndNonTailRanges() {
        let cache = MP4IndexCache()
        XCTAssertNil(cache.capture(start: start, end: nil, total: total, status: 200, headers: headers))
        XCTAssertNil(cache.capture(start: start, end: nil, total: nil, status: 206, headers: headers))
        XCTAssertNil(cache.capture(start: start, end: start + 1, total: total, status: 206, headers: headers))
        XCTAssertNil(cache.capture(start: 1, end: 2, total: total, status: 206,
                                   headers: ["content-range": "bytes 1-2/\(total)", "content-length": "2"]))
        for (k,v) in [("content-range","bytes 0-3/4"), ("content-length","1"), ("content-encoding","gzip")] {
            var invalid = headers
            invalid[k] = v
            XCTAssertNil(cache.capture(start: start, end: nil, total: total, status: 206, headers: invalid))
        }
    }
}
