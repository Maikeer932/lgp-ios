import XCTest

/// 端到端冒烟测试（公开仓库不落盘截图、登录后绝不打印元素树或片名）。
/// 流程：启动 → 欢迎页 → 登录 → 首页 → 进媒体库 → 进详情 → 返回分类页 → 返回首页 → 断言请求数 → 退出登录。
final class E2ESmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func logPreLoginDebugTree(_ app: XCUIApplication, reason: String) {
        NSLog("[E2E] Pre-login debugTree (%@):", reason)
        for line in app.debugDescription.split(separator: "\n").prefix(60) {
            NSLog("[E2E]   %@", String(line))
        }
    }

    private func element(in app: XCUIApplication, id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private struct DiagnosticsSnapshot {
        let total: Int
        let max1m: Int
        let latestDistinct: Int
        let latestMaxPerParent: Int
        let path: String
    }

    private func requireDiagnostics(_ app: XCUIApplication, step: String) -> DiagnosticsSnapshot {
        let probe = element(in: app, id: "lg_e2e_diag_probe")
        guard probe.waitForExistence(timeout: 8) else {
            XCTFail("[E2E] 无法读取请求计数探针（步骤：\(step)）")
            return DiagnosticsSnapshot(total: -1, max1m: -1, latestDistinct: -1, latestMaxPerParent: -1, path: "probe_missing")
        }
        let raw = (probe.value as? String) ?? probe.label
        var total = -1
        var max1m = -1
        var latestDistinct = -1
        var latestMaxPerParent = -1
        var worstPath = ""
        for part in raw.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "total": total = Int(kv[1]) ?? -1
            case "max1m": max1m = Int(kv[1]) ?? -1
            case "latestDistinct": latestDistinct = Int(kv[1]) ?? -1
            case "latestMaxPerParent": latestMaxPerParent = Int(kv[1]) ?? -1
            case "path": worstPath = String(kv[1])
            default: break
            }
        }
        if total < 0 || max1m < 0 || latestDistinct < 0 || latestMaxPerParent < 0 {
            XCTFail("[E2E] 请求计数探针格式无效（步骤：\(step)）")
        }
        return DiagnosticsSnapshot(
            total: total,
            max1m: max1m,
            latestDistinct: latestDistinct,
            latestMaxPerParent: latestMaxPerParent,
            path: worstPath
        )
    }

    private func performBestEffortLogout(_ app: XCUIApplication) {
        // 尽量退回首页并点击设置 -> 退出当前账号，触发 POST /Sessions/Logout 清理设备会话
        let settingsTab = element(in: app, id: "bottom_tab_settings")
        if !settingsTab.waitForExistence(timeout: 3) {
            let startCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
            let endCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
            for _ in 0..<3 {
                startCoord.press(forDuration: 0.05, thenDragTo: endCoord)
                if settingsTab.waitForExistence(timeout: 2) { break }
            }
        }
        guard settingsTab.exists else { return }
        settingsTab.tap()

        let logoutBtn = element(in: app, id: "settings_logout_button")
        if !logoutBtn.waitForExistence(timeout: 4) {
            app.swipeUp()
        }
        if logoutBtn.waitForExistence(timeout: 4) {
            logoutBtn.tap()
            _ = element(in: app, id: "welcome_gallery_login_button").waitForExistence(timeout: 6)
            sleep(1)
        }
    }

    func testGalleryColdStartBrowseAndBackZeroRefetch() {
        var passed = false
        var coldCount = -1
        var detailCount = -1
        var backCategoryDelta = -1
        var backHomeDelta = -1
        var max1m = -1
        var latestDistinct = -1
        var worstPath = "none"
        var loggedIn = false

        let env = ProcessInfo.processInfo.environment
        let username = (env["LG_TEST_USER"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let password = (env["LG_TEST_PASS"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let app = XCUIApplication()

        defer {
            if loggedIn {
                performBestEffortLogout(app)
            }
            let status = passed ? "PASS" : "FAIL"
            NSLog(
                "[E2E] RESULT %@ cold=%d detail=%d backCategoryDelta=%d backHomeDelta=%d max1m=%d latestDistinct=%d path=%@",
                status, coldCount, detailCount, backCategoryDelta, backHomeDelta, max1m, latestDistinct, worstPath
            )
        }

        if username.isEmpty || password.isEmpty {
            XCTFail("[E2E] LG_TEST_USER / LG_TEST_PASS secrets 未配置")
            return
        }

        app.launchArguments = ["-e2e-reset"]
        app.launchEnvironment["LG_E2E_RESET"] = "1"
        app.launch()

        // 1. 欢迎页（登录前找不到元素时可打印 debugDescription 定位）
        let loginEntry = element(in: app, id: "welcome_gallery_login_button")
        guard loginEntry.waitForExistence(timeout: 15) else {
            logPreLoginDebugTree(app, reason: "missing welcome_gallery_login_button")
            XCTFail("[E2E] 冷启动未显示欢迎页登录入口 (welcome_gallery_login_button)")
            return
        }
        loginEntry.tap()

        // 2. 登录页（按 identifier 定位输入框与提交按钮）
        let userField = app.textFields["login_username_field"].firstMatch
        guard userField.waitForExistence(timeout: 10) else {
            logPreLoginDebugTree(app, reason: "missing login_username_field")
            XCTFail("[E2E] 未找到用户名输入框 (login_username_field)")
            return
        }
        userField.tap()
        userField.typeText(username)

        let passField = app.secureTextFields["login_password_field"].firstMatch
        guard passField.waitForExistence(timeout: 10) else {
            logPreLoginDebugTree(app, reason: "missing login_password_field")
            XCTFail("[E2E] 未找到密码输入框 (login_password_field)")
            return
        }
        passField.tap()
        passField.typeText(password)

        let submitBtn = element(in: app, id: "login_submit_button")
        guard submitBtn.waitForExistence(timeout: 5) else {
            logPreLoginDebugTree(app, reason: "missing login_submit_button")
            XCTFail("[E2E] 未找到登录按钮 (login_submit_button)")
            return
        }
        submitBtn.tap()

        // === 以下为登录后阶段：严禁打印 app.debugDescription 或任何片名 ===

        // 3. 首页首屏
        let homeLoaded = element(in: app, id: "home_libraries_section").waitForExistence(timeout: 25)
            || element(in: app, id: "home_resume_section").waitForExistence(timeout: 5)
            || element(in: app, id: "home_category_all_button").waitForExistence(timeout: 5)
        guard homeLoaded else {
            XCTFail("[E2E] 登录后首页未在超时内加载出媒体库或继续观看")
            return
        }
        loggedIn = true
        sleep(2)

        let diagHome = requireDiagnostics(app, step: "home")
        coldCount = diagHome.total
        max1m = diagHome.max1m
        latestDistinct = diagHome.latestDistinct
        worstPath = diagHome.path.isEmpty ? "none" : diagHome.path
        XCTAssertGreaterThan(coldCount, 0, "[E2E] 首页加载后 API 请求数应大于 0")
        XCTAssertLessThanOrEqual(coldCount, 8, "[E2E] 冷启动到首页首屏请求数超标：cold=\(coldCount) > 8")

        // 4. 点进一个分类的「全部」入口
        let categoryAllBtn = element(in: app, id: "home_category_all_button")
        guard categoryAllBtn.waitForExistence(timeout: 10) else {
            XCTFail("[E2E] 首页未找到分类「全部」入口 (home_category_all_button)")
            return
        }
        categoryAllBtn.tap()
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
        latestDistinct = diagBackHome.latestDistinct
        worstPath = diagBackHome.path.isEmpty ? "none" : diagBackHome.path

        XCTAssertEqual(
            backHomeDelta,
            0,
            "[E2E] 从分类页返回首页必须 0 次新增请求，实际新增 \(backHomeDelta)"
        )
        XCTAssertLessThanOrEqual(
            diagBackHome.latestMaxPerParent,
            1,
            "[E2E] 同一个 ParentId 的 Latest 只能请求 1 次，实际 \(diagBackHome.latestMaxPerParent)"
        )
        XCTAssertLessThanOrEqual(
            max1m,
            5,
            "[E2E] 单接口 1 分钟内请求超过 5 次：path=\(worstPath) count=\(max1m)"
        )

        passed = (
            coldCount > 0 && coldCount <= 8
            && backCategoryDelta == 0
            && backHomeDelta == 0
            && diagBackHome.latestMaxPerParent <= 1
            && max1m <= 5
        )
    }
}
