import Foundation
import XCTest
@testable import LiuguangPlayer

final class ResumeProxyTests: XCTestCase {
    private let received = Data("01234567".utf8)

    func testBufferedProbeUsesInclusiveBoundsAndOnlyArrivedBytes() {
        func read(_ start: Int64, _ end: Int64) -> Data? {
            BufferedHeadRange.read(received, start: start, end: end, total: 1024,
                                   headEnd: 15, contentRange: "bytes 0-15/1024")
        }
        XCTAssertEqual(read(3, 7), Data("34567".utf8))
        XCTAssertEqual(read(7, 7), Data("7".utf8))
        XCTAssertNil(read(0, 3))
        XCTAssertNil(read(7, 8))
        XCTAssertNil(read(4, 3))
        XCTAssertNil(read(500, 530))
    }

    func testMismatchedHeadOrFileLengthCannotSupplyProbe() {
        let invalid: [String?] = [nil, "bytes 1-15/1024", "bytes 0-15/2048", "bytes 0-7/1024"]
        for header in invalid {
            XCTAssertNil(BufferedHeadRange.read(received, start: 2, end: 5, total: 1024,
                                                headEnd: 15, contentRange: header))
        }
    }
}
