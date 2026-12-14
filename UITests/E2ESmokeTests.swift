import XCTest

/// 端到端冒烟测试 + 真播放测试（公开仓库不落盘截图、登录后绝不打印元素树或片名）。
final class E2ESmokeTests: XCTestCase {
    // 实例级状态，确保 tearDown 在任何中途失败时都能打印完整 RESULT 行并执行退出登录
    private var activeApp: XCUIApplication?
    private var isLoggedIn = false
    private var emitBrowseResultInTearDown = false

    private var browsePassed = false
    private var coldCount = -1
    private var detailCount = -1
    private var backCategoryDelta = -1
    private var backHomeDelta = -1
    private var max1m = -1
    private var latestDistinct = -1
    private var worstPath = "none"
    private var play5mDelta = -1
    private var emittedPlayerDiagLines: Set<String> = []

    override func setUpWithError() throws {
        continueAfterFailure = false
        activeApp = nil
        isLoggedIn = false
        emitBrowseResultInTearDown = false
        browsePassed = false
        coldCount = -1
        detailCount = -1
        backCategoryDelta = -1
        backHomeDelta = -1
        max1m = -1
        latestDistinct = -1
        worstPath = "none"
        play5mDelta = -1
        emittedPlayerDiagLines = []
    }

    override func tearDown() {
        if let app = activeApp, isLoggedIn {
            performBestEffortLogout(app)
            isLoggedIn = false
        }
        if emitBrowseResultInTearDown {
            let status = browsePassed ? "PASS" : "FAIL"
            NSLog(
                "[E2E] RESULT %@ cold=%d detail=%d backCategoryDelta=%d backHomeDelta=%d max1m=%d latestDistinct=%d play5mDelta=%d path=%@",
                status, coldCount, detailCount, backCategoryDelta, backHomeDelta, max1m, latestDistinct, play5mDelta, worstPath
            )
        }
        super.tearDown()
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

    /// 一次性从 app.debugDescription 快照提取所有非空 identifier（绝不输出 label/片名，避免逐元素 IPC 报过期快照错）。
    private func collectVisibleIdentifiers(_ app: XCUIApplication) -> String {
        let desc = app.debugDescription
        guard let regex = try? NSRegularExpression(pattern: "identifier: '([^']+)'") else {
            return ""
        }
        let nsRange = NSRange(desc.startIndex..<desc.endIndex, in: desc)
        var seen = Set<String>()
        var ids: [String] = []
        for match in regex.matches(in: desc, range: nsRange) {
            if let r = Range(match.range(at: 1), in: desc) {
                let ident = String(desc[r])
                if !ident.isEmpty && !seen.contains(ident) {
                    seen.insert(ident)
                    ids.append(ident)
                    if ids.count >= 40 { break }
                }
            }
        }
        return ids.joined(separator: ",")
    }

    // 跨用例记录导航打开耗时，最终在播放用例汇总打印单行 [E2E] NAV
    private static var measuredDetailOpenMs: Int = -1

    private struct DiagnosticsSnapshot {
        let total: Int
        let max1m: Int
        let latestDistinct: Int
        let latestMaxPerParent: Int
        let activeMpv: Int
        let hitches: Int
        let worstMs: Int
        let frames: Int
        let catCount: Int
        let catPath: String
        let navCount: Int
        let footprintMB: Double
        let path: String
    }

    private struct PlayerProbeSnapshot {
        let state: String
        let pos: Double
        let dur: Double
        let restart: Int
        let startup: Double
        let sid: String
        let cnSub: Int
        let dlMB: Double
        let hwdec: String
        let aspect: String
        let err: String
    }

    private func requireDiagnostics(_ app: XCUIApplication, step: String) -> DiagnosticsSnapshot {
        let probe = element(in: app, id: "lg_e2e_diag_probe")
        guard probe.waitForExistence(timeout: 8) else {
            XCTFail("[E2E] 无法读取请求计数探针（步骤：\(step)）")
            return DiagnosticsSnapshot(total: -1, max1m: -1, latestDistinct: -1, latestMaxPerParent: -1, activeMpv: -1, hitches: 0, worstMs: 0, frames: 0, catCount: -1, catPath: "none", navCount: -1, footprintMB: -1, path: "probe_missing")
        }
        let raw = (probe.value as? String) ?? probe.label
        var total = -1
        var max1m = -1
        var latestDistinct = -1
        var latestMaxPerParent = -1
        var activeMpv = -1
        var hitches = 0
        var worstMs = 0
        var frames = 0
        var catCount = -1
        var catPath = "none"
        var navCount = -1
        var footprintMB = -1.0
        var worstPath = ""
        for part in raw.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "total": total = Int(kv[1]) ?? -1
            case "max1m": max1m = Int(kv[1]) ?? -1
            case "latestDistinct": latestDistinct = Int(kv[1]) ?? -1
            case "latestMaxPerParent": latestMaxPerParent = Int(kv[1]) ?? -1
            case "activeMpv": activeMpv = Int(kv[1]) ?? -1
            case "hitches": hitches = Int(kv[1]) ?? 0
            case "worstMs": worstMs = Int(kv[1]) ?? 0
            case "frames": frames = Int(kv[1]) ?? 0
            case "catCount": catCount = Int(kv[1]) ?? -1
            case "catPath": catPath = String(kv[1])
            case "navCount": navCount = Int(kv[1]) ?? -1
            case "memMB": footprintMB = Double(kv[1]) ?? -1.0
            case "path": worstPath = String(kv[1])
            default: break
            }
        }
        if total < 0 || max1m < 0 || latestDistinct < 0 || latestMaxPerParent < 0 || activeMpv < 0 {
            XCTFail("[E2E] 请求计数探针格式无效（步骤：\(step)）")
        }
        return DiagnosticsSnapshot(
            total: total,
            max1m: max1m,
            latestDistinct: latestDistinct,
            latestMaxPerParent: latestMaxPerParent,
            activeMpv: activeMpv,
            hitches: hitches,
            worstMs: worstMs,
            frames: frames,
            catCount: catCount,
            catPath: catPath,
            navCount: navCount,
            footprintMB: footprintMB,
            path: worstPath
        )
    }

    private func dumpTraceAndHitches(_ app: XCUIApplication, tag: String) {
        let traceProbe = element(in: app, id: "lg_e2e_trace_probe")
        if traceProbe.exists {
            let raw = (traceProbe.value as? String) ?? ""
            if !raw.isEmpty {
                let items = raw.components(separatedBy: " | ")
                var chunks: [String] = []
                var current = ""
                for item in items {
                    let candidate = current.isEmpty ? item : "\(current) | \(item)"
                    if candidate.count > 550 && !current.isEmpty {
                        chunks.append(current)
                        current = item
                    } else {
                        current = candidate
                    }
                }
                if !current.isEmpty {
                    chunks.append(current)
                }
                for (idx, chunk) in chunks.enumerated() {
                    NSLog("[E2E] TRACE_DUMP tag=%@ part=%d/%d %@", tag, idx + 1, chunks.count, chunk)
                }
            }
        }
        let hitchProbe = element(in: app, id: "lg_e2e_hitch_probe")
        if hitchProbe.exists {
            let raw = (hitchProbe.value as? String) ?? ""
            if !raw.isEmpty {
                NSLog("[E2E] HITCH_TOP tag=%@ %@", tag, raw)
            }
        }
        flushPlayerDiagLogs(app)
    }

    @discardableResult
    private func flushPlayerDiagLogs(_ app: XCUIApplication) -> [String] {
        let pdiagMain = element(in: app, id: "lg_e2e_pdiag_probe")
        let pdiagPlayer = element(in: app, id: "lg_e2e_player_pdiag_probe")
        var raw = ""
        if pdiagMain.exists {
            raw = (pdiagMain.value as? String) ?? ""
        }
        if raw.isEmpty && pdiagPlayer.exists {
            raw = (pdiagPlayer.value as? String) ?? ""
        }
        guard !raw.isEmpty else { return [] }
        var emittedNow: [String] = []
        for sub in raw.split(separator: "\n") {
            let line = String(sub)
            if !line.isEmpty && !emittedPlayerDiagLines.contains(line) {
                emittedPlayerDiagLines.insert(line)
                emittedNow.append(line)
                NSLog("%@", line)
            }
        }
        return emittedNow
    }

    private func readPlayerProbe(_ app: XCUIApplication) -> PlayerProbeSnapshot? {
        let probe = element(in: app, id: "lg_e2e_player_probe")
        guard probe.exists else { return nil }
        let raw = (probe.value as? String) ?? probe.label
        var state = "idle"
        var pos = 0.0
        var dur = 0.0
        var restart = 0
        var startup = 0.0
        var sid = "no"
        var cnSub = 0
        var dlMB = 0.0
        var hwdec = "no"
        var aspect = "fit"
        var err = ""
        for part in raw.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "state": state = String(kv[1])
            case "pos": pos = Double(kv[1]) ?? 0.0
            case "dur": dur = Double(kv[1]) ?? 0.0
            case "restart": restart = Int(kv[1]) ?? 0
            case "startup": startup = Double(kv[1]) ?? 0.0
            case "sid": sid = String(kv[1])
            case "cnSub": cnSub = Int(kv[1]) ?? 0
            case "dlMB": dlMB = Double(kv[1]) ?? 0.0
            case "hwdec": hwdec = String(kv[1])
            case "aspect": aspect = String(kv[1])
            case "err": err = String(kv[1])
            default: break
            }
        }
        return PlayerProbeSnapshot(state: state, pos: pos, dur: dur, restart: restart, startup: startup, sid: sid, cnSub: cnSub, dlMB: dlMB, hwdec: hwdec, aspect: aspect, err: err)
    }

    private func launchAndLogin(openDetailItemId: String? = nil) -> XCUIApplication? {
        let env = ProcessInfo.processInfo.environment
        let username = (env["LG_TEST_USER"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let password = (env["LG_TEST_PASS"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if username.isEmpty || password.isEmpty {
            XCTFail("[E2E] LG_TEST_USER / LG_TEST_PASS secrets 未配置")
            return nil
        }

        let app = XCUIApplication()
        var args = ["-e2e-reset"]
        if let openDetailItemId, !openDetailItemId.isEmpty {
            args.append(contentsOf: ["-e2e-open-detail", openDetailItemId])
            app.launchEnvironment["LG_E2E_OPEN_DETAIL"] = openDetailItemId
        }
        app.launchArguments = args
        app.launchEnvironment["LG_E2E_RESET"] = "1"
        app.launch()
        activeApp = app

        let loginEntry = element(in: app, id: "welcome_gallery_login_button")
        guard loginEntry.waitForExistence(timeout: 15) else {
            logPreLoginDebugTree(app, reason: "missing welcome_gallery_login_button")
            XCTFail("[E2E] 冷启动未显示欢迎页登录入口 (welcome_gallery_login_button)")
            return nil
        }
        loginEntry.tap()

        let userField = app.textFields["login_username_field"].firstMatch
        guard userField.waitForExistence(timeout: 10) else {
            logPreLoginDebugTree(app, reason: "missing login_username_field")
            XCTFail("[E2E] 未找到用户名输入框 (login_username_field)")
            return nil
        }
        userField.tap()
        userField.typeText(username)

        let passField = app.secureTextFields["login_password_field"].firstMatch
        guard passField.waitForExistence(timeout: 10) else {
            logPreLoginDebugTree(app, reason: "missing login_password_field")
            XCTFail("[E2E] 未找到密码输入框 (login_password_field)")
            return nil
        }
        passField.tap()
        passField.typeText(password)

        let submitBtn = element(in: app, id: "login_submit_button")
        guard submitBtn.waitForExistence(timeout: 5) else {
            logPreLoginDebugTree(app, reason: "missing login_submit_button")
            XCTFail("[E2E] 未找到登录按钮 (login_submit_button)")
            return nil
        }
        submitBtn.tap()
        return app
    }

    private func performBestEffortLogout(_ app: XCUIApplication) {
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
        settingsTab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let logoutBtn = element(in: app, id: "settings_logout_button")
        for _ in 0..<2 {
            if logoutBtn.waitForExistence(timeout: 3) && logoutBtn.isHittable {
                break
            }
            app.swipeUp()
            usleep(400_000)
        }
        if logoutBtn.exists {
            if logoutBtn.isHittable {
                logoutBtn.tap()
            } else {
                logoutBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            _ = element(in: app, id: "welcome_gallery_login_button").waitForExistence(timeout: 6)
            sleep(1)
        }
    }

    // MARK: - 用例 1：冷启动、浏览、两次返回 0 请求

    func testGalleryColdStartBrowseAndBackZeroRefetch() {
        emitBrowseResultInTearDown = true
        guard let app = launchAndLogin() else { return }

        let homeLoaded = element(in: app, id: "home_libraries_section").waitForExistence(timeout: 25)
            || element(in: app, id: "home_resume_section").waitForExistence(timeout: 5)
            || element(in: app, id: "home_category_all_button").waitForExistence(timeout: 5)
        guard homeLoaded else {
            XCTFail("[E2E] 登录后首页未在超时内加载出媒体库或继续观看")
            return
        }
        isLoggedIn = true
        sleep(2)

        let diagHome = requireDiagnostics(app, step: "home")
        coldCount = diagHome.total
        max1m = diagHome.max1m
        latestDistinct = diagHome.latestDistinct
        worstPath = diagHome.path.isEmpty ? "none" : diagHome.path

        // 按顺序输出冷启动发出的每条脱敏 API 路径，便于直接定位任何超标来源
        let coldReqProbe = element(in: app, id: "lg_e2e_coldreq_probe")
        if coldReqProbe.exists, let rawColdPaths = coldReqProbe.value as? String, !rawColdPaths.isEmpty {
            let paths = rawColdPaths.split(separator: "\n").map(String.init)
            for (idx, p) in paths.enumerated() {
                NSLog("[E2E] COLDREQ n=%d path=%@", idx + 1, p)
            }
        }

        XCTAssertGreaterThan(coldCount, 0, "[E2E] 首页加载后 API 请求数应大于 0")
        XCTAssertLessThanOrEqual(
            coldCount,
            E2EThresholds.coldRequestMax,
            "[E2E] 冷启动到首页首屏请求数超标：cold=\(coldCount) > \(E2EThresholds.coldRequestMax)"
        )

        // 10.3 滚动流畅度采样：首页上下各快速滑 3 次（仅记录不设门槛）
        let diagBeforeScroll = requireDiagnostics(app, step: "before_scroll")
        for _ in 0..<3 {
            app.swipeUp(velocity: .fast)
            app.swipeDown(velocity: .fast)
        }

        // M1-P10：输出首页各顶层分区宽度与起点，校验无横向溢出或左偏
        let screenWidth = app.frame.width
        let screenHeight = app.frame.height
        let homeBoxIds = ["home_box_showcase", "home_box_resume", "home_box_libraries", "home_box_category_0", "home_box_category_1"]
        var homeWParts: [String] = []
        for boxId in homeBoxIds {
            let el = element(in: app, id: boxId)
            if el.exists {
                let f = el.frame
                homeWParts.append(String(format: "%@=%.0f,%.0f", boxId, f.minX, f.width))
                XCTAssertGreaterThanOrEqual(
                    f.minX,
                    -1.0,
                    "[E2E] 首页分区左偏：\(boxId) minX=\(Int(f.minX.rounded())) < 0"
                )
                XCTAssertLessThanOrEqual(
                    f.width,
                    screenWidth + 1.0,
                    "[E2E] 首页分区超宽：\(boxId) width=\(Int(f.width.rounded())) > screenW=\(Int(screenWidth.rounded()))"
                )
            }
        }
        NSLog("[E2E] HOMEW screenW=%.0f %@", screenWidth, homeWParts.joined(separator: " "))

        // 首页有展台+继续观看+媒体库，首个分类行在 LazyVStack 首屏下方：每次向上滑 0.3 屏并逐次检查 frame 与可点击性（最多 8 次）
        let categoryAllBtn = element(in: app, id: "home_category_all_button")
        for _ in 0..<8 {
            if categoryAllBtn.exists {
                let f = categoryAllBtn.frame
                if f.maxX > screenWidth + 1.0 {
                    NSLog("[E2E] OVERFLOW id=home_category_all_button frame=%.0f,%.0f,%.0f,%.0f screenW=%.0f", f.minX, f.minY, f.width, f.height, screenWidth)
                    XCTFail("[E2E] 首页分类「全部」按钮横向溢出屏幕：maxX=\(Int(f.maxX.rounded())) > screenW=\(Int(screenWidth.rounded()))")
                    return
                }
                if f.minY >= 0 && f.maxY <= screenHeight && categoryAllBtn.isHittable {
                    break
                }
            }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            start.press(forDuration: 0.02, thenDragTo: end)
            usleep(450_000)
        }
        guard categoryAllBtn.waitForExistence(timeout: 10) else {
            NSLog("[E2E] MISSING id=home_category_all_button visibleIds=%@", collectVisibleIdentifiers(app))
            XCTFail("[E2E] 首页未找到分类「全部」入口 (home_category_all_button)")
            return
        }
        let diagBeforeCat = requireDiagnostics(app, step: "before_cat_tap")
        let catBtnFrame = categoryAllBtn.frame
        if catBtnFrame.maxX > screenWidth + 1.0 {
            NSLog("[E2E] OVERFLOW id=home_category_all_button frame=%.0f,%.0f,%.0f,%.0f screenW=%.0f", catBtnFrame.minX, catBtnFrame.minY, catBtnFrame.width, catBtnFrame.height, screenWidth)
            XCTFail("[E2E] 首页分类「全部」按钮横向溢出屏幕：maxX=\(Int(catBtnFrame.maxX.rounded())) > screenW=\(Int(screenWidth.rounded()))")
            return
        }
        let catBtnHittable = categoryAllBtn.isHittable ? 1 : 0
        NSLog(
            "[E2E] CAT_TAP_BEFORE navCount=%d hittable=%d frame=%.0f,%.0f,%.0f,%.0f visibleIds=%@",
            diagBeforeCat.navCount,
            catBtnHittable,
            catBtnFrame.minX,
            catBtnFrame.minY,
            catBtnFrame.width,
            catBtnFrame.height,
            collectVisibleIdentifiers(app)
        )
        categoryAllBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let categoryRoot = element(in: app, id: "category_screen_root")
        let enteredCat = categoryRoot.waitForExistence(timeout: 8)
        let diagAfterCat = requireDiagnostics(app, step: "after_cat_tap")
        NSLog(
            "[E2E] CAT_TAP_AFTER navCount=%d entered=%d visibleIds=%@",
            diagAfterCat.navCount,
            enteredCat ? 1 : 0,
            enteredCat ? "entered" : collectVisibleIdentifiers(app)
        )
        NSLog("[E2E] NAVSTACK before=%d after=%d", diagBeforeCat.navCount, diagAfterCat.navCount)

        let firstCard = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'category_item_'"))
            .firstMatch
        guard firstCard.waitForExistence(timeout: 25) else {
            let diagFail = requireDiagnostics(app, step: "category_fail")
            NSLog("[E2E] CATEGORY_FAIL entered=%d catPath=%@ catCount=%d total=%d", categoryRoot.exists ? 1 : 0, diagFail.catPath, diagFail.catCount, diagFail.total)
            XCTFail("[E2E] 分类页未加载出 category_item_ 卡片 (entered=\(categoryRoot.exists), catPath=\(diagFail.catPath), catCount=\(diagFail.catCount))")
            return
        }

        // 分类页快速滑 3 次并输出 [E2E] SCROLL
        for _ in 0..<3 {
            app.swipeUp(velocity: .fast)
        }
        for _ in 0..<3 {
            app.swipeDown(velocity: .fast)
        }
        let diagAfterScroll = requireDiagnostics(app, step: "after_scroll")
        let scrollHitches = max(0, diagAfterScroll.hitches - diagBeforeScroll.hitches)
        let scrollFrames = max(0, diagAfterScroll.frames - diagBeforeScroll.frames)
        NSLog("[E2E] SCROLL hitches=%d worstMs=%d frames=%d", scrollHitches, diagAfterScroll.worstMs, scrollFrames)
        dumpTraceAndHitches(app, tag: "after_scroll")

        // 11.4 记录从点击海报到详情页播放按钮出现的时间（等滚动惯性停稳后选处于可视安全区内的卡片）
        usleep(800_000)
        let allCategoryCards = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'category_item_'"))
        var targetCard = firstCard
        let cardCount = min(allCategoryCards.count, 12)
        for idx in 0..<cardCount {
            let candidate = allCategoryCards.element(boundBy: idx)
            if candidate.exists {
                let f = candidate.frame
                if f.width > 20 && f.height > 20 && f.minY > 140 && f.maxY < screenHeight - 80 {
                    targetCard = candidate
                    break
                }
            }
        }
        var detailTapStart = Date()
        targetCard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let detailPlayBtn = element(in: app, id: "detail_play_button")
        let detailBackdrop = element(in: app, id: "detail_backdrop_layer")
        let detailContentReady = element(in: app, id: "lg_e2e_detail_content_ready")
        var retriedCardTap = false
        var tapToFirstFrameMs = -1
        var tapToContentMs = -1
        let detailDeadline = Date().addingTimeInterval(15)
        while Date() < detailDeadline {
            if detailPlayBtn.exists {
                tapToFirstFrameMs = Int(Date().timeIntervalSince(detailTapStart) * 1000.0)
                Self.measuredDetailOpenMs = tapToFirstFrameMs
                break
            }
            if !retriedCardTap && Date().timeIntervalSince(detailTapStart) > 2.5 && categoryRoot.exists {
                retriedCardTap = true
                detailTapStart = Date()
                targetCard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            usleep(50_000)
        }
        if tapToFirstFrameMs >= 0 {
            let contentDeadline = Date().addingTimeInterval(5)
            while Date() < contentDeadline {
                if detailContentReady.exists {
                    tapToContentMs = Int(Date().timeIntervalSince(detailTapStart) * 1000.0)
                    break
                }
                usleep(50_000)
            }
            let hitchProbe = element(in: app, id: "lg_e2e_hitch_probe")
            let rawHitch = (hitchProbe.exists ? (hitchProbe.value as? String) : nil) ?? ""
            let top5 = rawHitch.split(separator: ",").suffix(5).joined(separator: ",")
            NSLog("[E2E] DETAILPUSH tapToFirstFrameMs=%d tapToContentMs=%d hitchTop=%@", tapToFirstFrameMs, tapToContentMs, top5.isEmpty ? "none" : top5)
        }
        if Self.measuredDetailOpenMs < 0 {
            NSLog("[E2E] DETAIL_WAIT_TIMEOUT playExists=%d backdropExists=%d catExists=%d", detailPlayBtn.exists ? 1 : 0, detailBackdrop.exists ? 1 : 0, categoryRoot.exists ? 1 : 0)
        }
        sleep(1)

        let diagDetail = requireDiagnostics(app, step: "detail")
        detailCount = diagDetail.total

        let startCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
        let endCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        startCoord.press(forDuration: 0.05, thenDragTo: endCoord)
        sleep(2)

        let diagBackCategory = requireDiagnostics(app, step: "back_category")
        backCategoryDelta = diagBackCategory.total - detailCount
        XCTAssertEqual(
            backCategoryDelta,
            E2EThresholds.backCategoryDeltaExpected,
            "[E2E] 从详情返回分类页必须 \(E2EThresholds.backCategoryDeltaExpected) 次新增请求，实际新增 \(backCategoryDelta)"
        )

        startCoord.press(forDuration: 0.05, thenDragTo: endCoord)
        sleep(2)

        let diagBackHome = requireDiagnostics(app, step: "back_home")
        backHomeDelta = diagBackHome.total - diagBackCategory.total
        max1m = diagBackHome.max1m
        latestDistinct = diagBackHome.latestDistinct
        worstPath = diagBackHome.path.isEmpty ? "none" : diagBackHome.path

        XCTAssertEqual(
            backHomeDelta,
            E2EThresholds.backHomeDeltaExpected,
            "[E2E] 从分类页返回首页必须 \(E2EThresholds.backHomeDeltaExpected) 次新增请求，实际新增 \(backHomeDelta)"
        )
        XCTAssertLessThanOrEqual(
            diagBackHome.latestMaxPerParent,
            E2EThresholds.latestMaxPerParentMax,
            "[E2E] 同一个 ParentId 的 Latest 只能请求 \(E2EThresholds.latestMaxPerParentMax) 次，实际 \(diagBackHome.latestMaxPerParent)"
        )
        XCTAssertLessThanOrEqual(
            max1m,
            E2EThresholds.maxRequestsPerMinuteMax,
            "[E2E] 单接口 1 分钟内请求超过 \(E2EThresholds.maxRequestsPerMinuteMax) 次：path=\(worstPath) count=\(max1m)"
        )

        browsePassed = (
            coldCount > 0 && coldCount <= E2EThresholds.coldRequestMax
            && backCategoryDelta == E2EThresholds.backCategoryDeltaExpected
            && backHomeDelta == E2EThresholds.backHomeDeltaExpected
            && diagBackHome.latestMaxPerParent <= E2EThresholds.latestMaxPerParentMax
            && max1m <= E2EThresholds.maxRequestsPerMinuteMax
        )
    }

    // MARK: - 用例 2：真播放测试（同一会话连播 3 部：93715 -> 91616 -> 93715，验证问题 A/B/C/D）

    func testPlaybackStartsForFixedItems() {
        let isFullSuite = (ProcessInfo.processInfo.environment["LG_E2E_FULL_PLAYBACK"] == "1")
        let itemIds: [String] = isFullSuite
            ? ["93715", "91616", "94795", "93094", "92251"]
            : ["93715", "91616", "93715", "91616"]

        let queueArg = itemIds.joined(separator: ",")
        guard let app = launchAndLogin(openDetailItemId: queueArg) else { return }
        isLoggedIn = true
        var memAfterExitMB: [Double] = []

        for (seqIdx, itemId) in itemIds.enumerated() {
            let isManualHighBitrate = isFullSuite && E2EThresholds.manualHighBitrateItemIds.contains(itemId)

            // 等待详情页确认显示目标 itemId 且播放按钮出现可点
            let playBtn = element(in: app, id: "detail_play_button")
            let detailItemProbe = element(in: app, id: "lg_e2e_detail_item_probe")
            let detailWaitStart = Date()
            let detailWaitDeadline = Date().addingTimeInterval(25)
            var shownItemId = "missing"
            var playExists = 0
            var playHittable = 0
            while Date() < detailWaitDeadline {
                if detailItemProbe.exists {
                    let v = (detailItemProbe.value as? String) ?? ""
                    shownItemId = v.isEmpty ? "empty" : v
                } else {
                    shownItemId = "missing"
                }
                playExists = playBtn.exists ? 1 : 0
                playHittable = (playExists == 1 && playBtn.isHittable) ? 1 : 0
                if shownItemId == itemId && playExists == 1 && playHittable == 1 {
                    break
                }
                usleep(200_000)
            }
            let waitedMs = Int(Date().timeIntervalSince(detailWaitStart) * 1000.0)
            NSLog(
                "[E2E] NEXTDETAIL seq=%d shownItemId=%@ playExists=%d playHittable=%d waitedMs=%d",
                seqIdx + 1, shownItemId, playExists, playHittable, waitedMs
            )
            guard playBtn.exists else {
                flushPlayerDiagLogs(app)
                NSLog("[E2E] PLAY id=%@ startup=-1 advanced=-1 downloadedMB=-1 hwdec=none activeMpvAfterExit=-1 result=FAIL err=detail_play_button_missing", itemId)
                XCTFail("[E2E] PLAY id=\(itemId) (seq=\(seqIdx + 1)) 详情页未显示播放按钮 (detail_play_button)")
                return
            }

            let diagBeforePlay = requireDiagnostics(app, step: "detail_\(itemId)_\(seqIdx)")
            let playerOpenStart = Date()
            if playBtn.isHittable {
                playBtn.tap()
            } else {
                playBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }

            // 等待播放页探针出现并在 30 秒内 restart=1
            let probe = element(in: app, id: "lg_e2e_player_probe")
            guard probe.waitForExistence(timeout: 15) else {
                dumpTraceAndHitches(app, tag: "probe_missing_\(itemId)_seq\(seqIdx + 1)")
                NSLog("[E2E] PLAY id=%@ startup=-1 advanced=-1 downloadedMB=-1 hwdec=none activeMpvAfterExit=-1 result=FAIL err=player_probe_missing", itemId)
                XCTFail("[E2E] PLAY id=\(itemId) (seq=\(seqIdx + 1)) 未找到播放器探针 (lg_e2e_player_probe)")
                return
            }
            let playerOpenMs = Int(Date().timeIntervalSince(playerOpenStart) * 1000.0)

            var startedSnap: PlayerProbeSnapshot? = nil
            let waitDeadline = Date().addingTimeInterval(30)
            while Date() < waitDeadline {
                if let snap = readPlayerProbe(app) {
                    if snap.state == "error" {
                        flushPlayerDiagLogs(app)
                        let errText = snap.err.isEmpty ? "unknown_player_error" : snap.err
                        NSLog("[E2E] PLAY id=%@ startup=%.2f advanced=0.00 downloadedMB=%.2f hwdec=%@ activeMpvAfterExit=-1 result=FAIL err=%@", itemId, snap.startup, snap.dlMB, snap.hwdec, errText)
                        XCTFail("[E2E] PLAY id=\(itemId) 播放出错：\(errText)")
                        return
                    }
                    if snap.restart == 1 {
                        startedSnap = snap
                        break
                    }
                }
                Thread.sleep(forTimeInterval: 0.5)
            }

            guard let firstSnap = startedSnap else {
                flushPlayerDiagLogs(app)
                let lastErr = readPlayerProbe(app)?.err ?? "restart_timeout_30s"
                NSLog("[E2E] PLAY id=%@ startup=-1 advanced=0.00 downloadedMB=-1 hwdec=none activeMpvAfterExit=-1 result=FAIL err=%@", itemId, lastErr.isEmpty ? "restart_timeout_30s" : lastErr)
                XCTFail("[E2E] PLAY id=\(itemId) 30 秒内未收到 playback-restart：\(lastErr)")
                return
            }

            // 起播后观察 10 秒（手动全量模式下首部 93715 观察 300 秒测 5 分钟请求数）
            let pos0 = firstSnap.pos
            let observeSec: TimeInterval = (isFullSuite && seqIdx == 0 && itemId == "93715") ? 300.0 : E2EThresholds.autoPlayObserveSec
            let observeDeadline = Date().addingTimeInterval(observeSec)
            var latestSnap = firstSnap
            while Date() < observeDeadline {
                if let snap = readPlayerProbe(app) {
                    latestSnap = snap
                    if snap.state == "error" {
                        flushPlayerDiagLogs(app)
                        let errText = snap.err.isEmpty ? "unknown_player_error" : snap.err
                        NSLog("[E2E] PLAY id=%@ startup=%.2f advanced=%.2f downloadedMB=%.2f hwdec=%@ activeMpvAfterExit=-1 result=FAIL err=%@", itemId, firstSnap.startup, max(0, snap.pos - pos0), snap.dlMB, snap.hwdec, errText)
                        XCTFail("[E2E] PLAY id=\(itemId) 播放中途出错：\(errText)")
                        return
                    }
                }
                Thread.sleep(forTimeInterval: 1.0)
            }

            let advanced = max(0, latestSnap.pos - pos0)
            let isSimSpecLimited = E2EThresholds.simSpecLimitedItemIds.contains(itemId)
            let startupMaxSec: Double = {
                if isManualHighBitrate {
                    return E2EThresholds.manualHighBitrateStartupMaxSec
                }
                if seqIdx == 0 && itemId == "93715" {
                    return E2EThresholds.coldMoov93715FirstStartupMaxSec
                }
                return E2EThresholds.autoPlayStartupMaxSec
            }()

            // P1（Claude 授权）：对 93715 第 1 部测两次拖动：50% 和 90%，两次都要求 advancedAfter >= 3
            if seqIdx == 0 && itemId == "93715" {
                let dur = latestSnap.dur
                let seekTargets: [(pct: Int, dx: CGFloat)] = [(50, 0.50), (90, 0.90)]
                let pdiagPlayer = element(in: app, id: "lg_e2e_player_pdiag_probe")
                let pdiagMain = element(in: app, id: "lg_e2e_pdiag_probe")

                func currentSeekTraceLines() -> [String] {
                    var raw = ""
                    if pdiagPlayer.exists {
                        raw = (pdiagPlayer.value as? String) ?? ""
                    }
                    if raw.isEmpty && pdiagMain.exists {
                        raw = (pdiagMain.value as? String) ?? ""
                    }
                    return raw.split(separator: "\n").map(String.init).filter { $0.contains("[E2E] SEEKTRACE ") }
                }

                for seekTarget in seekTargets {
                    let existingCount = currentSeekTraceLines().count
                    let targetSec = dur > 0 ? (dur * Double(seekTarget.dx)) : 0.0
                    var seekMs = -1
                    var advancedAfter = 0.0

                    let seekSlider = element(in: app, id: "player_seek_slider")
                    if !seekSlider.exists {
                        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                        _ = seekSlider.waitForExistence(timeout: 3)
                    }

                    if dur > 20.0 && seekSlider.exists {
                        let curSnap = readPlayerProbe(app) ?? latestSnap
                        let thumbDx = CGFloat(max(0.02, min(0.95, curSnap.pos / dur)))
                        if abs(thumbDx - seekTarget.dx) >= 0.06 {
                            let dragStart = seekSlider.coordinate(withNormalizedOffset: CGVector(dx: thumbDx, dy: 0.5))
                            let dragEnd = seekSlider.coordinate(withNormalizedOffset: CGVector(dx: seekTarget.dx, dy: 0.5))
                            dragStart.press(forDuration: 0.1, thenDragTo: dragEnd)
                        } else {
                            // 距离较近时直接点击目标位置（PlayerSeekBar 支持点击轨道任意位置跳转）
                            seekSlider.coordinate(withNormalizedOffset: CGVector(dx: seekTarget.dx, dy: 0.5)).tap()
                        }

                        // 等待 App 侧新增的 SEEKTRACE 落盘（包含 firstAdvance 和 firstAdvance 后 5 秒的 advancedAfter）
                        let seekDeadline = Date().addingTimeInterval(20.0)
                        while Date() < seekDeadline {
                            let traces = currentSeekTraceLines()
                            if traces.count > existingCount, let traceLine = traces.last {
                                var parsedFirstAdv = -1
                                var parsedAdvAfter = -1.0
                                for token in traceLine.split(separator: " ") {
                                    let kv = token.split(separator: "=", maxSplits: 1)
                                    guard kv.count == 2 else { continue }
                                    if kv[0] == "firstAdvance" {
                                        parsedFirstAdv = Int(kv[1]) ?? -1
                                    } else if kv[0] == "advancedAfter" {
                                        parsedAdvAfter = Double(kv[1]) ?? -1.0
                                    }
                                }
                                if parsedFirstAdv >= 0 && parsedAdvAfter >= 0 {
                                    seekMs = parsedFirstAdv
                                    advancedAfter = parsedAdvAfter
                                    break
                                }
                            }
                            usleep(300_000)
                        }
                    }

                    NSLog("[E2E] SEEK id=%@ pct=%d target=%.1f seekMs=%d advancedAfter=%.2f", itemId, seekTarget.pct, targetSec, seekMs, advancedAfter)
                    let prevContinue = continueAfterFailure
                    continueAfterFailure = true
                    XCTAssertGreaterThanOrEqual(seekMs, 0, "[E2E] SEEK(\(seekTarget.pct)%) 未在超时内收到完整 SEEKTRACE：target=\(targetSec)")
                    XCTAssertLessThanOrEqual(
                        seekMs,
                        E2EThresholds.seekMaxMs,
                        "[E2E] SEEK(\(seekTarget.pct)%) 耗时超标：seekMs=\(seekMs) > \(E2EThresholds.seekMaxMs)"
                    )
                    XCTAssertGreaterThanOrEqual(
                        advancedAfter,
                        E2EThresholds.seekMinAdvanceAfterSec,
                        "[E2E] SEEK(\(seekTarget.pct)%) 跳转后 5 秒推进不足：advancedAfter=\(advancedAfter) < \(E2EThresholds.seekMinAdvanceAfterSec)"
                    )
                    continueAfterFailure = prevContinue
                }
            }

            // R2（Claude 授权）：在第 2 部（91616）上测播放页手势：双击右侧前进 >= 步长×0.8（默认 10s -> >= 8s）；向右横向拖动位置前进
            if seqIdx == 1 && itemId == "91616" && latestSnap.dur > 60.0 {
                let beforeDT = readPlayerProbe(app)?.pos ?? latestSnap.pos
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.50)).doubleTap()
                var afterDT = beforeDT
                let dtDeadline = Date().addingTimeInterval(6.0)
                while Date() < dtDeadline {
                    if let cur = readPlayerProbe(app) {
                        afterDT = cur.pos
                        if afterDT - beforeDT >= 8.0 {
                            break
                        }
                    }
                    usleep(300_000)
                }
                let deltaDT = afterDT - beforeDT
                NSLog("[E2E] GESTURE id=%@ op=double_tap_right before=%.2f after=%.2f delta=%.2f min=8.00", itemId, beforeDT, afterDT, deltaDT)

                let beforeDrag = readPlayerProbe(app)?.pos ?? afterDT
                let dragStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.50))
                let dragEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.50))
                dragStart.press(forDuration: 0.05, thenDragTo: dragEnd)
                var afterDrag = beforeDrag
                let dragDeadline = Date().addingTimeInterval(6.0)
                while Date() < dragDeadline {
                    if let cur = readPlayerProbe(app) {
                        afterDrag = cur.pos
                        if afterDrag > beforeDrag + 2.0 {
                            break
                        }
                    }
                    usleep(300_000)
                }
                let deltaDrag = afterDrag - beforeDrag
                NSLog("[E2E] GESTURE id=%@ op=drag_seek_right before=%.2f after=%.2f delta=%.2f", itemId, beforeDrag, afterDrag, deltaDrag)

                let prevContinue = continueAfterFailure
                continueAfterFailure = true
                XCTAssertGreaterThanOrEqual(deltaDT, 8.0, "[E2E] GESTURE 双击右侧前进不足：delta=\(deltaDT) < 8.0")
                XCTAssertGreaterThan(deltaDrag, 0.0, "[E2E] GESTURE 向右横向拖动未向前进：delta=\(deltaDrag)")
                continueAfterFailure = prevContinue

                // S5（Claude 授权）：验证画面比例按钮切换与「关闭字幕」
                let aspectBtn = element(in: app, id: "player_aspect_button")
                if !aspectBtn.exists {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    _ = aspectBtn.waitForExistence(timeout: 3)
                }
                let aspectBefore = readPlayerProbe(app)?.aspect ?? "unknown"
                if aspectBtn.exists {
                    aspectBtn.tap()
                    usleep(400_000)
                }
                let aspectAfter = readPlayerProbe(app)?.aspect ?? "unknown"
                NSLog("[E2E] ASPECT id=%@ before=%@ after=%@", itemId, aspectBefore, aspectAfter)

                let tracksBtn = element(in: app, id: "player_tracks_button")
                if !tracksBtn.exists {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    _ = tracksBtn.waitForExistence(timeout: 3)
                }
                if tracksBtn.exists {
                    tracksBtn.tap()
                    let subOffBtn = element(in: app, id: "player_subtitle_off_button")
                    if subOffBtn.waitForExistence(timeout: 4) {
                        subOffBtn.tap()
                        usleep(400_000)
                    }
                }
                let sidAfterOff = readPlayerProbe(app)?.sid ?? "unknown"
                NSLog("[E2E] SUBOFF id=%@ sid=%@", itemId, sidAfterOff)

                let prevContinueS5 = continueAfterFailure
                continueAfterFailure = true
                XCTAssertNotEqual(aspectAfter, aspectBefore, "[E2E] ASPECT 点击画面比例按钮后未切换：before=\(aspectBefore) after=\(aspectAfter)")
                XCTAssertEqual(sidAfterOff, "no", "[E2E] SUBOFF 点击关闭字幕后 sid 未变为 no：sid=\(sidAfterOff)")
                continueAfterFailure = prevContinueS5
            }

            // 先退出播放页返回详情，拿到完整 PSTAGE 和 activeMpvAfterExit，再统一按 E2EThresholds 判定
            let backBtn = element(in: app, id: "player_back_button")
            if !backBtn.exists {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                _ = backBtn.waitForExistence(timeout: 3)
            }
            let playerCloseStart = Date()
            if backBtn.exists {
                backBtn.tap()
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
                    .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
            }
            _ = playBtn.waitForExistence(timeout: 10)
            let playerCloseMs = Int(Date().timeIntervalSince(playerCloseStart) * 1000.0)
            let exitFrame = app.frame
            let exitOrient = exitFrame.height >= exitFrame.width ? "portrait" : "landscape"
            NSLog("[E2E] ORIENT after_exit=%@ round=%d w=%.0f h=%.0f", exitOrient, seqIdx + 1, exitFrame.width, exitFrame.height)
            XCTAssertEqual(exitOrient, "portrait", "[E2E] 退出播放器第 \(seqIdx + 1) 次后屏幕方向非竖屏：\(exitOrient)")
            if seqIdx == 0 {
                NSLog("[E2E] NAV detailOpenMs=%d playerOpenMs=%d playerCloseMs=%d", Self.measuredDetailOpenMs, playerOpenMs, playerCloseMs)
                if playBtn.exists {
                    let screenW = Int(app.frame.width.rounded())
                    let pf = playBtn.frame
                    let playW = Int(pf.width.rounded())
                    let playMinX = Int(pf.minX.rounded())
                    let playMaxX = Int(pf.maxX.rounded())
                    NSLog("[E2E] DETAILW playW=%d screenW=%d minX=%d maxX=%d", playW, screenW, playMinX, playMaxX)
                    XCTAssertGreaterThanOrEqual(
                        playMinX,
                        -E2EThresholds.layoutWidthTolerancePt,
                        "[E2E] 退出播放器后详情页左偏：minX=\(playMinX) < 0"
                    )
                    XCTAssertLessThanOrEqual(
                        playMaxX,
                        screenW + E2EThresholds.layoutWidthTolerancePt,
                        "[E2E] 退出播放器后详情页横向溢出：maxX=\(playMaxX) > screenW=\(screenW)"
                    )
                }
            }

            // 退出播放页 3 秒后检查存活 mpv 实例数并输出完整 MPVOPTS / PTRACE / PSTAGE / MEM
            sleep(3)
            let diagAfterExit3s = requireDiagnostics(app, step: "after_exit_3s_\(itemId)_\(seqIdx)")
            NSLog("[E2E] MEM id=%@ footprintMB=%.1f activeMpv=%d", itemId, diagAfterExit3s.footprintMB, diagAfterExit3s.activeMpv)
            memAfterExitMB.append(diagAfterExit3s.footprintMB)
            let seqDiagLines = flushPlayerDiagLogs(app)

            // S1（Claude 授权）：第 1 部播完切后台 5 秒再回前台后，播第 2 部要求 PROXY 显示 probe=ok 且未触发 fallback
            if seqIdx == 1 {
                let hasProxyOk = seqDiagLines.contains { $0.contains("[E2E] PROXY ") && $0.contains("probe=ok") }
                let hasProxyFallback = seqDiagLines.contains { $0.contains("[E2E] PROXY fallback=direct") }
                NSLog(
                    "[E2E] BG_PROXY id=%@ seq=%d probeOk=%d fallback=%d",
                    itemId, seqIdx + 1, hasProxyOk ? 1 : 0, hasProxyFallback ? 1 : 0
                )
                let prevContinue = continueAfterFailure
                continueAfterFailure = true
                XCTAssertTrue(
                    hasProxyOk,
                    "[E2E] 后台切回前台后播第 2 部未检测到 PROXY probe=ok"
                )
                XCTAssertFalse(
                    hasProxyFallback,
                    "[E2E] 后台切回前台后播第 2 部触发了 PROXY fallback=direct"
                )
                continueAfterFailure = prevContinue
            }

            // 按 E2EThresholds 统一判定（仅 simSpecLimitedItemIds 与手动高码率集合豁免 advanced 判定，其余照常）
            var failReason: String? = nil
            if firstSnap.startup > startupMaxSec {
                if E2EThresholds.enforceStartupTimeMax {
                    failReason = String(format: "startup_too_slow(%.2f>%.1f)", firstSnap.startup, startupMaxSec)
                } else {
                    NSLog("[E2E] WARN startup id=%@ seq=%d startup=%.2f max=%.1f", itemId, seqIdx + 1, firstSnap.startup, startupMaxSec)
                }
            }
            if failReason == nil && !isManualHighBitrate && !isSimSpecLimited && advanced < E2EThresholds.autoPlayMinAdvanceSec {
                failReason = String(format: "pos_advance_too_small(%.2f<%.1f)", advanced, E2EThresholds.autoPlayMinAdvanceSec)
            } else if failReason == nil && diagAfterExit3s.activeMpv != E2EThresholds.activeMpvAfterExitExpected {
                failReason = "active_mpv_leak(\(diagAfterExit3s.activeMpv))"
            } else if failReason == nil && itemId == "94795" {
                let subOk = (latestSnap.sid != "no" && !latestSnap.sid.isEmpty && latestSnap.cnSub == 1)
                if !subOk {
                    failReason = "subtitle_not_chinese(sid=\(latestSnap.sid),cnSub=\(latestSnap.cnSub))"
                }
            }

            if let failReason {
                NSLog(
                    "[E2E] PLAY id=%@ startup=%.2f advanced=%.2f downloadedMB=%.2f hwdec=%@ activeMpvAfterExit=%d result=FAIL err=%@",
                    itemId, firstSnap.startup, advanced, latestSnap.dlMB, latestSnap.hwdec, diagAfterExit3s.activeMpv, failReason
                )
                XCTFail("[E2E] PLAY id=\(itemId) 未达标：\(failReason)")
                return
            }

            if isFullSuite && seqIdx == 0 && itemId == "93715" {
                play5mDelta = diagAfterExit3s.total - diagBeforePlay.total
                NSLog("[E2E] RESULT PLAY5M id=93715 play5mDelta=%d", play5mDelta)
                XCTAssertLessThanOrEqual(
                    play5mDelta,
                    E2EThresholds.play5mDeltaMax,
                    "[E2E] 详情->播放5分钟->返回 新增接口请求超标：\(play5mDelta) > \(E2EThresholds.play5mDeltaMax)"
                )
            }

            NSLog(
                "[E2E] PLAY id=%@ startup=%.2f advanced=%.2f downloadedMB=%.2f hwdec=%@ activeMpvAfterExit=%d result=PASS err=none",
                itemId, firstSnap.startup, advanced, latestSnap.dlMB, latestSnap.hwdec, diagAfterExit3s.activeMpv
            )

            // B. 在最后一部播完退回详情页时，验证下拉 200pt 背景固定不动 + 上滑 300pt 背景跟随上移（此时详情正文已 100% 加载完）
            if seqIdx == itemIds.count - 1 {
                let backdrop = element(in: app, id: "detail_backdrop_layer")
                if backdrop.waitForExistence(timeout: 5) {
                    let readBackdropState: () -> (t: Double, raw: Double, n: Int) = {
                        if let rawStr = backdrop.value as? String {
                            if rawStr.contains("t=") {
                                var tVal = Double(backdrop.frame.minY)
                                var rawVal = 0.0
                                var nVal = 0
                                for part in rawStr.split(separator: ";") {
                                    let kv = part.split(separator: "=", maxSplits: 1)
                                    guard kv.count == 2 else { continue }
                                    switch kv[0] {
                                    case "t": tVal = Double(kv[1]) ?? tVal
                                    case "raw": rawVal = Double(kv[1]) ?? rawVal
                                    case "n": nVal = Int(kv[1]) ?? nVal
                                    default: break
                                    }
                                }
                                return (tVal, rawVal, nVal)
                            }
                            if let v = Double(rawStr) {
                                return (v, 0.0, 0)
                            }
                        }
                        return (Double(backdrop.frame.minY), 0.0, 0)
                    }
                    let s0 = readBackdropState()
                    let y0 = s0.t
                    let pullStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                    let pullEnd = pullStart.withOffset(CGVector(dx: 0, dy: 200))
                    pullStart.press(forDuration: 0.05, thenDragTo: pullEnd, withVelocity: .slow, thenHoldForDuration: 0.2)
                    let sPull = readBackdropState()
                    let pullDownDelta = abs(sPull.t - y0)

                    let playY0 = playBtn.exists ? Double(playBtn.frame.minY) : -1.0
                    let sBeforeUp = readBackdropState()
                    let scrollStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                    let scrollEnd = scrollStart.withOffset(CGVector(dx: 0, dy: -300))
                    scrollStart.press(forDuration: 0.05, thenDragTo: scrollEnd)
                    usleep(500_000)
                    let sUp = readBackdropState()
                    let playY1 = playBtn.exists ? Double(playBtn.frame.minY) : -1.0
                    let scrollUpDelta = y0 - sUp.t

                    NSLog("[E2E] BACKDROP pullDownDelta=%.1f scrollUpDelta=%.1f", pullDownDelta, scrollUpDelta)
                    NSLog(
                        "[E2E] BACKDROP2 playY0=%.1f playY1=%.1f raw0=%.1f raw1=%.1f n0=%d n1=%d",
                        playY0, playY1, sBeforeUp.raw, sUp.raw, sBeforeUp.n, sUp.n
                    )
                    let prevContinue = continueAfterFailure
                    continueAfterFailure = true
                    XCTAssertLessThan(
                        pullDownDelta,
                        E2EThresholds.backdropPullDownMaxDeltaPt,
                        "[E2E] 详情页下拉回弹时背景不应下移：pullDownDelta=\(pullDownDelta)"
                    )
                    XCTAssertGreaterThan(
                        scrollUpDelta,
                        E2EThresholds.backdropScrollUpMinDeltaPt,
                        "[E2E] 详情页上滑 300pt 后背景应跟随上移：scrollUpDelta=\(scrollUpDelta)"
                    )
                    continueAfterFailure = prevContinue
                }
            }

            // 若还有下一部，在同一会话内立即切到下一部详情页，并验证退出后 1.5 秒内能发出新请求（主线程不卡死）
            if seqIdx + 1 < itemIds.count {
                // S1（Claude 授权）：播完第 1 部后切后台 5 秒再回前台，验证本地中转 listener 无条件重建且第 2 部直通 ok
                var totalBeforeNext = diagAfterExit3s.total
                if seqIdx == 0 {
                    XCUIDevice.shared.press(.home)
                    sleep(5)
                    app.activate()
                    _ = app.wait(for: .runningForeground, timeout: 10)
                    sleep(1)
                    let diagAfterBgResume = requireDiagnostics(app, step: "after_bg_resume_\(seqIdx)")
                    totalBeforeNext = diagAfterBgResume.total
                    NSLog("[E2E] BG_RESUME afterItem=%@ appState=%lu", itemId, app.state.rawValue)
                }
                let nextDetailBtn = app.buttons["lg_e2e_next_detail_button"].firstMatch
                guard nextDetailBtn.waitForExistence(timeout: 5) else {
                    XCTFail("[E2E] 未找到 lg_e2e_next_detail_button 切换下一部")
                    return
                }
                nextDetailBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                Thread.sleep(forTimeInterval: E2EThresholds.nextRequestWindowSec)
                let diagAfterSwitch = requireDiagnostics(app, step: "after_switch_\(seqIdx)")
                if diagAfterSwitch.total <= totalBeforeNext {
                    dumpTraceAndHitches(app, tag: "next_req_timeout_seq\(seqIdx + 1)")
                }
                XCTAssertGreaterThan(
                    diagAfterSwitch.total,
                    totalBeforeNext,
                    "[E2E] 退出播放页后切下一部未在 \(E2EThresholds.nextRequestWindowSec) 秒内发出新请求（主线程可能阻塞）：before=\(totalBeforeNext) after=\(diagAfterSwitch.total)"
                )
            }
        }
        // S6：凑足连续 5 次横屏播放→退出，校验每次退出后均为竖屏
        if itemIds.count < 5 {
            let extraPlayBtn = element(in: app, id: "detail_play_button")
            if extraPlayBtn.waitForExistence(timeout: 5) {
                if extraPlayBtn.isHittable {
                    extraPlayBtn.tap()
                } else {
                    extraPlayBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                }
                let extraProbe = element(in: app, id: "lg_e2e_player_probe")
                _ = extraProbe.waitForExistence(timeout: 12)
                sleep(2)
                let extraBack = element(in: app, id: "player_back_button")
                if !extraBack.exists {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    _ = extraBack.waitForExistence(timeout: 3)
                }
                if extraBack.exists {
                    extraBack.tap()
                }
                _ = extraPlayBtn.waitForExistence(timeout: 10)
                sleep(1)
                let f5 = app.frame
                let ori5 = f5.height >= f5.width ? "portrait" : "landscape"
                NSLog("[E2E] ORIENT after_exit=%@ round=5 w=%.0f h=%.0f", ori5, f5.width, f5.height)
                XCTAssertEqual(ori5, "portrait", "[E2E] 退出播放器第 5 次后屏幕方向非竖屏：\(ori5)")
            }
        }
        dumpTraceAndHitches(app, tag: "after_playback_loop")

        // A. 退出播放器后回到首页验证主界面宽度与底部导航栏位置（先点详情页返回按钮，若未到首页再点底栏首页按钮，不用左边缘滑动）
        let mainShell = element(in: app, id: "main_tab_shell_root")
        let bottomBar = element(in: app, id: "lg_bottom_bar_pill")
        let detailBackBtn = element(in: app, id: "detail_back_button")
        let diagBeforeBack = requireDiagnostics(app, step: "before_detail_back")
        if detailBackBtn.waitForExistence(timeout: 3) {
            if detailBackBtn.isHittable {
                detailBackBtn.tap()
            } else {
                detailBackBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        sleep(1)
        let diagAfterBack = requireDiagnostics(app, step: "after_detail_back")
        let visibleTop1 = mainShell.exists ? "main_tab_shell_root" : (detailBackBtn.exists ? "detail_back_button" : "other")
        NSLog("[E2E] BACKSTATE t=1 navCount=%d visibleTop=%@", diagAfterBack.navCount, visibleTop1)
        NSLog("[E2E] NAVSTACK before=%d after=%d", diagBeforeBack.navCount, diagAfterBack.navCount)
        sleep(2)
        let diagAfterBack3 = requireDiagnostics(app, step: "after_detail_back_3s")
        let visibleTop3 = mainShell.exists ? "main_tab_shell_root" : (detailBackBtn.exists ? "detail_back_button" : "other")
        NSLog("[E2E] BACKSTATE t=3 navCount=%d visibleTop=%@", diagAfterBack3.navCount, visibleTop3)
        dumpTraceAndHitches(app, tag: "back_stuck")
        if !mainShell.waitForExistence(timeout: 5) {
            let homeTab = element(in: app, id: "bottom_tab_home")
            if homeTab.waitForExistence(timeout: 3) {
                homeTab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        if mainShell.waitForExistence(timeout: 5) && bottomBar.waitForExistence(timeout: 5) {
            let screenW = Int(app.frame.width.rounded())
            let afterW = Int(mainShell.frame.width.rounded())
            let barBottomGap = Int((app.frame.height - bottomBar.frame.maxY).rounded())
            NSLog("[E2E] LAYOUT afterPlayerWidth=%d screenWidth=%d barBottomGap=%d", afterW, screenW, barBottomGap)
            XCTAssertLessThanOrEqual(
                abs(afterW - screenW),
                E2EThresholds.layoutWidthTolerancePt,
                "[E2E] 退出播放器后首页宽度异常：after=\(afterW) screen=\(screenW)"
            )
            XCTAssertGreaterThanOrEqual(
                barBottomGap,
                E2EThresholds.barBottomGapMinPt,
                "[E2E] 底部导航栏超出屏幕底部：barBottomGap=\(barBottomGap)"
            )
            XCTAssertLessThanOrEqual(
                barBottomGap,
                E2EThresholds.barBottomGapMaxPt,
                "[E2E] 退出播放器后底部导航栏距底过大：barBottomGap=\(barBottomGap) > \(E2EThresholds.barBottomGapMaxPt)"
            )
        } else {
            NSLog("[E2E] MISSING id=main_tab_shell_root visibleIds=%@", collectVisibleIdentifiers(app))
            XCTFail("[E2E] 退出播放器后未能返回首页验证 LAYOUT")
        }

        // M1-P9：连播 3 部后内存增长校验（第 3 部退出比第 1 部退出增长不超过 memGrowthMaxMB）
        if memAfterExitMB.count >= 3, memAfterExitMB[0] > 0, memAfterExitMB[2] > 0 {
            let memGrowth = memAfterExitMB[2] - memAfterExitMB[0]
            NSLog("[E2E] MEM_GROWTH first=%.1f third=%.1f delta=%.1f max=%.1f", memAfterExitMB[0], memAfterExitMB[2], memGrowth, E2EThresholds.memGrowthMaxMB)
            XCTAssertLessThanOrEqual(
                memGrowth,
                E2EThresholds.memGrowthMaxMB,
                String(format: "[E2E] 连播 3 部后内存增长超标：delta=%.1fMB > %.1fMB", memGrowth, E2EThresholds.memGrowthMaxMB)
            )
        }

        // M1-P9：播放退出后依次切「房间」和「设置」tab，确认不闪退
        let roomsTab = element(in: app, id: "bottom_tab_rooms")
        if roomsTab.waitForExistence(timeout: 5) {
            roomsTab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            sleep(1)
            XCTAssertEqual(app.state, .runningForeground, "[E2E] 退出播放器后切到「房间」tab 时 App 闪退")
        }
        let settingsTabCheck = element(in: app, id: "bottom_tab_settings")
        if settingsTabCheck.waitForExistence(timeout: 5) {
            settingsTabCheck.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            sleep(1)
            XCTAssertEqual(app.state, .runningForeground, "[E2E] 退出播放器后切到「设置」tab 时 App 闪退")
        }

        // 3 部全部连播完后统一登出，避免设备堆积
        performBestEffortLogout(app)
        isLoggedIn = false
        app.terminate()
    }
}
