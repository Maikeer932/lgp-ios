import XCTest
@testable import LiuguangPlayer

final class Batch1FixesTests: XCTestCase {
    func testDetailHeroGenrePolicyTakesAtMostFour() {
        let eleven = ["剧情", "恋爱", "单体作品", "高清", "经典", "夏末", "海边", "长篇", "导演剪辑", "双语", "精选"]
        XCTAssertEqual(DetailHeroGenrePolicy.visibleGenres(eleven), ["剧情", "恋爱", "单体作品", "高清"])
        XCTAssertEqual(DetailHeroGenrePolicy.visibleGenres(["剧情", "恋爱"]), ["剧情", "恋爱"])
        XCTAssertEqual(DetailHeroGenrePolicy.visibleGenres([]), [])
    }

    func testHomeLibraryCountFormatter() {
        XCTAssertEqual(HomeLibraryCountFormatter.format(movieCount: 9967, seriesCount: 1234), "电影 9,967  ·  剧集 1,234")
        XCTAssertEqual(HomeLibraryCountFormatter.format(movieCount: 1200, seriesCount: 0), "电影 1,200")
        XCTAssertEqual(HomeLibraryCountFormatter.format(movieCount: 0, seriesCount: 56), "剧集 56")
        XCTAssertNil(HomeLibraryCountFormatter.format(movieCount: 0, seriesCount: 0))
    }

    func testServerIconPackParserFormats() {
        // 1. JSON Object with name + icons
        let jsonObj = """
        {"name":"测试图标库","icons":[{"name":"Emby","url":"https://example.com/emby.png"},{"title":"NAS","icon":"http://example.com/nas.jpg"},{"name":"bad","url":"ftp://example.com/bad.png"}]}
        """
        let parsedObj = ServerIconPackParser.parseWithTitle(rawBody: jsonObj, sourceUrl: "https://example.com/pack.json")
        XCTAssertEqual(parsedObj.packName, "测试图标库")
        XCTAssertEqual(parsedObj.icons.count, 2)
        XCTAssertEqual(parsedObj.icons[0].name, "Emby")
        XCTAssertEqual(parsedObj.icons[1].name, "NAS")

        // 2. JSON Array of raw URLs
        let jsonArr = """
        ["https://example.com/a.png","https://example.com/b.png","https://example.com/a.png"]
        """
        let parsedArr = ServerIconPackParser.parse(jsonArr)
        XCTAssertEqual(parsedArr.count, 2)
        XCTAssertEqual(parsedArr[0].name, "a")

        // 3. Plaintext lines
        let lines = """
        https://example.com/one.png
        "https://example.com/two.png",
        javascript:alert(1)
        """
        let parsedLines = ServerIconPackParser.parse(lines)
        XCTAssertEqual(parsedLines.count, 2)
        XCTAssertEqual(parsedLines[1].url, "https://example.com/two.png")
    }
}
