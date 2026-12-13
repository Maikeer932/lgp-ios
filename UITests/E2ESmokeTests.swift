import XCTest

/// 端到端冒烟测试（仅在 workflow_dispatch 时执行；公开仓库不落盘截图、不输出真实片名）。
/// 流程：启动 → 欢迎页 → 登录 → 首页 → 进媒体库 → 进详情 → 返回分类页 → 返回首页 → 断言请求数。
final class E2ESmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func requireDiagnostics(_ app: XCUIApplication, step: String) -> (total: Int, max1m: Int, path: String) {
        let probe = app.staticTexts["lg_e2e_diag_probe"]
        guard probe.waitForExistence(timeout: 8) else {
            XCTFail("[E2E] 无法读取请求计数探针（步骤：\(step)）")
            return (-1, -1, "probe_missing")
        }
        let raw = (probe.value as? String) ?? probe.label
        var total = -1
        var max1m = -1
        var worstPath = ""
        for part in raw.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "total": total = Int(kv[1]) ?? -1
            case "max1m": max1m = Int(kv[1]) ?? -1
            case "path": worstPath = String(kv[1])
            default: break
            }
        }
        if total < 0 || max1m < 0 {
            XCTFail("[E2E] 请求计数探针格式无效（步骤：\(step)）")
        }
        return (total, max1m, worstPath)
    }

    func testGalleryColdStartBrowseAndBackZeroRefetch() {
        var passed = false
        var coldCount = -1
        var detailCount = -1
        var backCategoryDelta = -1
        var backHomeDelta = -1
        var max1m = -1
        var worstPath = "none"

        defer {
            let status = passed ? "PASS" : "FAIL"
            NSLog(
                "[E2E] RESULT %@ cold=%d detail=%d backCategoryDelta=%d backHomeDelta=%d max1m=%d path=%@",
                status, coldCount, detailCount, backCategoryDelta, backHomeDelta, max1m, worstPath
            )
        }

        let env = ProcessInfo.processInfo.environment
        let username = (env["LG_TEST_USER"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let password = (env["LG_TEST_PASS"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if username.isEmpty || password.isEmpty {
            XCTFail("[E2E] LG_TEST_USER / LG_TEST_PASS secrets 未配置")
            return
        }

        let app = XCUIApplication()
        app.launchArguments = ["-e2e-reset"]
        app.launchEnvironment["LG_E2E_RESET"] = "1"
        app.launch()

        // 1. 欢迎页
        let loginEntry = app.staticTexts["登录流光画廊"]
        guard loginEntry.waitForExistence(timeout: 15) else {
            XCTFail("[E2E] 冷启动未显示欢迎页登录入口")
            return
        }

        // 2. 登录页
        loginEntry.tap()
        let userField = app.textFields.firstMatch
        guard userField.waitForExistence(timeout: 10) else {
            XCTFail("[E2E] 未找到用户名输入框")
            return
        }
        userField.tap()
        userField.typeText(username)

        let passField = app.secureTextFields.firstMatch
        guard passField.waitForExistence(timeout: 10) else {
            XCTFail("[E2E] 未找到密码输入框")
            return
        }
        passField.tap()
        passField.typeText(password)

        let submitBtn = app.staticTexts["登录"]
        guard submitBtn.waitForExistence(timeout: 5) else {
            XCTFail("[E2E] 未找到登录按钮")
            return
        }
        submitBtn.tap()

        // 3. 首页首屏
        let homeLoaded = app.staticTexts["媒体库"].waitForExistence(timeout: 25)
            || app.staticTexts["继续观看"].waitForExistence(timeout: 5)
        guard homeLoaded else {
            XCTFail("[E2E] 登录后首页未在超时内加载出媒体库或继续观看")
            return
        }
        sleep(2)

        let diagHome = requireDiagnostics(app, step: "home")
        coldCount = diagHome.total
        max1m = diagHome.max1m
        worstPath = diagHome.path.isEmpty ? "none" : diagHome.path
        XCTAssertGreaterThan(coldCount, 0, "[E2E] 首页加载后 API 请求数应大于 0")
        XCTAssertLessThanOrEqual(coldCount, 8, "[E2E] 冷启动到首页首屏请求数超标：cold=\(coldCount) > 8")

        // 4. 点进一个媒体库（「全部」入口）
        let allButton = app.staticTexts["全部"].firstMatch
        guard allButton.waitForExistence(timeout: 8) else {
            XCTFail("[E2E] 首页未找到「全部」入口进入媒体库")
            return
        }
        allButton.tap()
        sleep(2)

        // 5. 进第一张卡片详情
        let firstCard = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'category_item_'"))
            .firstMatch
        guard firstCard.waitForExistence(timeout: 15) else {
            XCTFail("[E2E] 分类页未加载出 category_item_ 卡片")
            return
        }
        firstCard.tap()
        sleep(2)

        let diagDetail = requireDiagnostics(app, step: "detail")
        detailCount = diagDetail.total

        // 6. 返回分类页（左边缘右滑）
        let startCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
        let endCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        startCoord.press(forDuration: 0.05, thenDragTo: endCoord)
        sleep(2)

        let diagBackCategory = requireDiagnostics(app, step: "back_category")
        backCategoryDelta = diagBackCategory.total - detailCount
        XCTAssertEqual(
            backCategoryDelta,
            0,
            "[E2E] 从详情返回分类页必须 0 次新增请求，实际新增 \(backCategoryDelta)"
        )

        // 7. 返回首页并断言 0 次新增请求
        startCoord.press(forDuration: 0.05, thenDragTo: endCoord)
        sleep(2)

        let diagBackHome = requireDiagnostics(app, step: "back_home")
        backHomeDelta = diagBackHome.total - diagBackCategory.total
        max1m = diagBackHome.max1m
        worstPath = diagBackHome.path.isEmpty ? "none" : diagBackHome.path

        XCTAssertEqual(
            backHomeDelta,
            0,
            "[E2E] 从分类页返回首页必须 0 次新增请求，实际新增 \(backHomeDelta)"
        )
        XCTAssertLessThanOrEqual(
            max1m,
            5,
            "[E2E] 单接口 1 分钟内请求超过 5 次：path=\(worstPath) count=\(max1m)"
        )

        passed = (coldCount > 0 && coldCount <= 8 && backCategoryDelta == 0 && backHomeDelta == 0 && max1m <= 5)
    }
}
