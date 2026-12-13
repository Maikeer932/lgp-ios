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
        let path: String
    }

    private struct PlayerProbeSnapshot {
        let state: String
        let pos: Double
        let restart: Int
        let startup: Double
        let sid: String
        let cnSub: Int
        let dlMB: Double
        let hwdec: String
        let err: String
    }

    private func requireDiagnostics(_ app: XCUIApplication, step: String) -> DiagnosticsSnapshot {
        let probe = element(in: app, id: "lg_e2e_diag_probe")
        guard probe.waitForExistence(timeout: 8) else {
            XCTFail("[E2E] 无法读取请求计数探针（步骤：\(step)）")
            return DiagnosticsSnapshot(total: -1, max1m: -1, latestDistinct: -1, latestMaxPerParent: -1, activeMpv: -1, hitches: 0, worstMs: 0, frames: 0, catCount: -1, catPath: "none", path: "probe_missing")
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
            path: worstPath
        )
    }

    private func dumpTraceAndHitches(_ app: XCUIApplication, tag: String) {
        let traceProbe = element(in: app, id: "lg_e2e_trace_probe")
        if traceProbe.exists {
            let raw = (traceProbe.value as? String) ?? ""
            if !raw.isEmpty {
                NSLog("[E2E] TRACE_DUMP tag=%@ %@", tag, raw)
            }
        }
        let hitchProbe = element(in: app, id: "lg_e2e_hitch_probe")
        if hitchProbe.exists {
            let raw = (hitchProbe.value as? String) ?? ""
            if !raw.isEmpty {
                NSLog("[E2E] HITCH_TOP tag=%@ %@", tag, raw)
            }
        }
    }

    private func readPlayerProbe(_ app: XCUIApplication) -> PlayerProbeSnapshot? {
        let probe = element(in: app, id: "lg_e2e_player_probe")
        guard probe.exists else { return nil }
        let raw = (probe.value as? String) ?? probe.label
        var state = "idle"
        var pos = 0.0
        var restart = 0
        var startup = 0.0
        var sid = "no"
        var cnSub = 0
        var dlMB = 0.0
        var hwdec = "no"
        var err = ""
        for part in raw.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            switch kv[0] {
            case "state": state = String(kv[1])
            case "pos": pos = Double(kv[1]) ?? 0.0
            case "restart": restart = Int(kv[1]) ?? 0
            case "startup": startup = Double(kv[1]) ?? 0.0
            case "sid": sid = String(kv[1])
            case "cnSub": cnSub = Int(kv[1]) ?? 0
            case "dlMB": dlMB = Double(kv[1]) ?? 0.0
            case "hwdec": hwdec = String(kv[1])
            case "err": err = String(kv[1])
            default: break
            }
        }
        return PlayerProbeSnapshot(state: state, pos: pos, restart: restart, startup: startup, sid: sid, cnSub: cnSub, dlMB: dlMB, hwdec: hwdec, err: err)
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
        XCTAssertGreaterThan(coldCount, 0, "[E2E] 首页加载后 API 请求数应大于 0")
        XCTAssertLessThanOrEqual(coldCount, 8, "[E2E] 冷启动到首页首屏请求数超标：cold=\(coldCount) > 8")

        // 10.3 滚动流畅度采样：首页上下各快速滑 3 次（仅记录不设门槛）
        let diagBeforeScroll = requireDiagnostics(app, step: "before_scroll")
        for _ in 0..<3 {
            app.swipeUp(velocity: .fast)
            app.swipeDown(velocity: .fast)
        }

        // 首页有展台+继续观看+媒体库，首个分类行在 LazyVStack 首屏下方：向上滚动直到 home_category_all_button 露出并处于底栏上方安全区
        let categoryAllBtn = element(in: app, id: "home_category_all_button")
        let screenHeight = app.frame.height
        for _ in 0..<8 {
            if categoryAllBtn.exists {
                let f = categoryAllBtn.frame
                if f.width > 1 && f.height > 1 && f.minY > 90 && f.maxY < screenHeight - 135 {
                    break
                }
                if f.minY <= 90 {
                    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
                    start.press(forDuration: 0.02, thenDragTo: end)
                } else {
                    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.68))
                    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
                    start.press(forDuration: 0.02, thenDragTo: end)
                }
            } else {
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
                start.press(forDuration: 0.02, thenDragTo: end)
            }
            usleep(400_000)
        }
        guard categoryAllBtn.waitForExistence(timeout: 8) else {
            XCTFail("[E2E] 首页未找到分类「全部」入口 (home_category_all_button)")
            return
        }
        categoryAllBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()

        let categoryRoot = element(in: app, id: "category_screen_root")
        if !categoryRoot.waitForExistence(timeout: 8) {
            // 若首次点击被手势或底栏吞掉，再重试一次点中心
            if categoryAllBtn.exists {
                categoryAllBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            _ = categoryRoot.waitForExistence(timeout: 8)
        }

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

        // 11.4 记录从点击卡片到详情页（电影或番剧）探针出现的时间（选处于可视安全区内的卡片，避免被顶栏遮挡）
        let allCategoryCards = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'category_item_'"))
        var targetCard = firstCard
        let cardCount = min(allCategoryCards.count, 8)
        for idx in 0..<cardCount {
            let candidate = allCategoryCards.element(boundBy: idx)
            if candidate.exists {
                let f = candidate.frame
                if f.width > 20 && f.height > 20 && f.minY > 140 && f.maxY < screenHeight - 60 {
                    targetCard = candidate
                    break
                }
            }
        }
        let detailTapStart = Date()
        targetCard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let detailPlayBtn = element(in: app, id: "detail_play_button")
        let detailBackdrop = element(in: app, id: "detail_backdrop_layer")
        let detailDeadline = Date().addingTimeInterval(15)
        while Date() < detailDeadline {
            if detailPlayBtn.exists || detailBackdrop.exists {
                Self.measuredDetailOpenMs = Int(Date().timeIntervalSince(detailTapStart) * 1000.0)
                break
            }
            usleep(100_000)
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
            0,
            "[E2E] 从详情返回分类页必须 0 次新增请求，实际新增 \(backCategoryDelta)"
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

        browsePassed = (
            coldCount > 0 && coldCount <= 8
            && backCategoryDelta == 0
            && backHomeDelta == 0
            && diagBackHome.latestMaxPerParent <= 1
            && max1m <= 5
        )
    }

    // MARK: - 用例 2：真播放测试（同一会话连播 3 部：93715 -> 91616 -> 93715，验证问题 A/B/C/D）

    func testPlaybackStartsForFixedItems() {
        let isFullSuite = (ProcessInfo.processInfo.environment["LG_E2E_FULL_PLAYBACK"] == "1")
        let itemIds: [String] = isFullSuite
            ? ["93715", "91616", "94795", "93094", "92251"]
            : ["93715", "91616", "93715"]
        let relaxedAdvanceIds: Set<String> = ["91616", "93094", "92251"]

        let queueArg = itemIds.joined(separator: ",")
        guard let app = launchAndLogin(openDetailItemId: queueArg) else { return }
        isLoggedIn = true

        for (seqIdx, itemId) in itemIds.enumerated() {
            // 等待详情页播放按钮出现
            let playBtn = element(in: app, id: "detail_play_button")
            guard playBtn.waitForExistence(timeout: 25) else {
                NSLog("[E2E] PLAY id=%@ startup=-1 advanced=-1 downloadedMB=-1 hwdec=none activeMpvAfterExit=-1 result=FAIL err=detail_play_button_missing", itemId)
                XCTFail("[E2E] PLAY id=\(itemId) (seq=\(seqIdx + 1)) 详情页未显示播放按钮 (detail_play_button)")
                return
            }

            // B. 在首部电影详情页 93715 播完退出前，先完成播放并验证连播 3 部；此处仅在 seqIdx == 0 且播完退回详情页后再测 BACKDROP（避免滚动手势影响 playBtn 点击）
            let diagBeforePlay = requireDiagnostics(app, step: "detail_\(itemId)_\(seqIdx)")
            let playerOpenStart = Date()
            playBtn.tap()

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
                let lastErr = readPlayerProbe(app)?.err ?? "restart_timeout_30s"
                NSLog("[E2E] PLAY id=%@ startup=-1 advanced=0.00 downloadedMB=-1 hwdec=none activeMpvAfterExit=-1 result=FAIL err=%@", itemId, lastErr.isEmpty ? "restart_timeout_30s" : lastErr)
                XCTFail("[E2E] PLAY id=\(itemId) 30 秒内未收到 playback-restart：\(lastErr)")
                return
            }

            // 起播后观察 10 秒（手动全量模式下首部 93715 观察 300 秒测 5 分钟请求数）
            let pos0 = firstSnap.pos
            let observeSec: TimeInterval = (isFullSuite && seqIdx == 0 && itemId == "93715") ? 300.0 : 10.0
            let observeDeadline = Date().addingTimeInterval(observeSec)
            var latestSnap = firstSnap
            while Date() < observeDeadline {
                if let snap = readPlayerProbe(app) {
                    latestSnap = snap
                    if snap.state == "error" {
                        let errText = snap.err.isEmpty ? "unknown_player_error" : snap.err
                        NSLog("[E2E] PLAY id=%@ startup=%.2f advanced=%.2f downloadedMB=%.2f hwdec=%@ activeMpvAfterExit=-1 result=FAIL err=%@", itemId, firstSnap.startup, max(0, snap.pos - pos0), snap.dlMB, snap.hwdec, errText)
                        XCTFail("[E2E] PLAY id=\(itemId) 播放中途出错：\(errText)")
                        return
                    }
                }
                Thread.sleep(forTimeInterval: 1.0)
            }

            var advanced = max(0, latestSnap.pos - pos0)
            let minRequiredAdvance: Double = (itemId == "91616" && latestSnap.hwdec == "no")
                ? 0.1
                : (relaxedAdvanceIds.contains(itemId) ? 0.5 : 5.0)

            // 模拟器纯软解 4K 高码率流可能略慢于 1.0x 实时，若 10 秒时未满门槛，最多多等 10 秒确认真实推进
            if advanced < minRequiredAdvance {
                let extraDeadline = Date().addingTimeInterval(10.0)
                while Date() < extraDeadline && advanced < minRequiredAdvance {
                    Thread.sleep(forTimeInterval: 1.0)
                    if let snap = readPlayerProbe(app) {
                        latestSnap = snap
                        advanced = max(0, snap.pos - pos0)
                    }
                }
            }

            // 94795 额外断言：已选中内封中文字幕且 sid != no
            if itemId == "94795" {
                let subOk = (latestSnap.sid != "no" && !latestSnap.sid.isEmpty && latestSnap.cnSub == 1)
                if !subOk {
                    let errMsg = "subtitle_not_chinese(sid=\(latestSnap.sid),cnSub=\(latestSnap.cnSub))"
                    NSLog("[E2E] PLAY id=%@ startup=%.2f advanced=%.2f downloadedMB=%.2f hwdec=%@ activeMpvAfterExit=-1 result=FAIL err=%@", itemId, firstSnap.startup, advanced, latestSnap.dlMB, latestSnap.hwdec, errMsg)
                    XCTFail("[E2E] PLAY id=94795 未选中内封中文字幕：\(errMsg)")
                    return
                }
            }

            if advanced < minRequiredAdvance {
                let errMsg = String(format: "pos_advance_too_small(%.2f<%.1f)", advanced, minRequiredAdvance)
                NSLog("[E2E] PLAY id=%@ startup=%.2f advanced=%.2f downloadedMB=%.2f hwdec=%@ activeMpvAfterExit=-1 result=FAIL err=%@", itemId, firstSnap.startup, advanced, latestSnap.dlMB, latestSnap.hwdec, errMsg)
                XCTFail("[E2E] PLAY id=\(itemId) 进度前进不足：\(errMsg)")
                return
            }

            // 退出播放页返回详情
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
            if seqIdx == 0 {
                NSLog("[E2E] NAV detailOpenMs=%d playerOpenMs=%d playerCloseMs=%d", Self.measuredDetailOpenMs, playerOpenMs, playerCloseMs)
            }

            // 退出播放页 3 秒后断言存活 mpv 实例数为 0
            sleep(3)
            let diagAfterExit3s = requireDiagnostics(app, step: "after_exit_3s_\(itemId)_\(seqIdx)")
            XCTAssertEqual(
                diagAfterExit3s.activeMpv,
                0,
                "[E2E] PLAY id=\(itemId) 退出播放页 3 秒后仍有存活 mpv 实例：activeMpv=\(diagAfterExit3s.activeMpv)"
            )

            if isFullSuite && seqIdx == 0 && itemId == "93715" {
                play5mDelta = diagAfterExit3s.total - diagBeforePlay.total
                NSLog("[E2E] RESULT PLAY5M id=93715 play5mDelta=%d", play5mDelta)
                XCTAssertLessThanOrEqual(play5mDelta, 18, "[E2E] 详情->播放5分钟->返回 新增接口请求超标：\(play5mDelta) > 18")
            }

            NSLog(
                "[E2E] PLAY id=%@ startup=%.2f advanced=%.2f downloadedMB=%.2f hwdec=%@ activeMpvAfterExit=%d result=PASS err=none",
                itemId, firstSnap.startup, advanced, latestSnap.dlMB, latestSnap.hwdec, diagAfterExit3s.activeMpv
            )

            // B. 在最后一部播完退回详情页时，验证下拉 200pt 背景固定不动 + 上滑 300pt 背景跟随上移（此时详情正文已 100% 加载完）
            if seqIdx == itemIds.count - 1 {
                let backdrop = element(in: app, id: "detail_backdrop_layer")
                if backdrop.waitForExistence(timeout: 5) {
                    let readOffset: () -> Double = {
                        if let raw = backdrop.value as? String, let v = Double(raw) {
                            return v
                        }
                        return Double(backdrop.frame.minY)
                    }
                    let y0 = readOffset()
                    let pullStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                    let pullEnd = pullStart.withOffset(CGVector(dx: 0, dy: 200))
                    pullStart.press(forDuration: 0.05, thenDragTo: pullEnd, withVelocity: .slow, thenHoldForDuration: 0.2)
                    let yPull = readOffset()
                    let pullDownDelta = abs(yPull - y0)

                    let scrollStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                    let scrollEnd = scrollStart.withOffset(CGVector(dx: 0, dy: -300))
                    scrollStart.press(forDuration: 0.05, thenDragTo: scrollEnd)
                    usleep(500_000)
                    let yUp = readOffset()
                    let scrollUpDelta = y0 - yUp

                    NSLog("[E2E] BACKDROP pullDownDelta=%.1f scrollUpDelta=%.1f", pullDownDelta, scrollUpDelta)
                    let prevContinue = continueAfterFailure
                    continueAfterFailure = true
                    XCTAssertLessThan(pullDownDelta, 2.0, "[E2E] 详情页下拉回弹时背景不应下移：pullDownDelta=\(pullDownDelta)")
                    XCTAssertGreaterThan(scrollUpDelta, 10.0, "[E2E] 详情页上滑 300pt 后背景应跟随上移：scrollUpDelta=\(scrollUpDelta)")
                    continueAfterFailure = prevContinue
                }
            }

            // 若还有下一部，在同一会话内立即切到下一部详情页，并验证退出后 1.5 秒内能发出新请求（主线程不卡死）
            if seqIdx + 1 < itemIds.count {
                let nextDetailBtn = app.buttons["lg_e2e_next_detail_button"].firstMatch
                guard nextDetailBtn.waitForExistence(timeout: 5) else {
                    XCTFail("[E2E] 未找到 lg_e2e_next_detail_button 切换下一部")
                    return
                }
                let totalBeforeNext = diagAfterExit3s.total
                nextDetailBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                Thread.sleep(forTimeInterval: 1.5)
                let diagAfterSwitch = requireDiagnostics(app, step: "after_switch_\(seqIdx)")
                if diagAfterSwitch.total <= totalBeforeNext {
                    dumpTraceAndHitches(app, tag: "next_req_timeout_seq\(seqIdx + 1)")
                }
                XCTAssertGreaterThan(
                    diagAfterSwitch.total,
                    totalBeforeNext,
                    "[E2E] 退出播放页后切下一部未在 1.5 秒内发出新请求（主线程可能阻塞）：before=\(totalBeforeNext) after=\(diagAfterSwitch.total)"
                )
            }
        }
        dumpTraceAndHitches(app, tag: "after_playback_loop")

        // A. 退出播放器后回到首页验证主界面宽度与底部导航栏位置（防横屏退出后排版错乱）
        let backStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
        let backEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        let mainShell = element(in: app, id: "main_tab_shell_root")
        let bottomBar = element(in: app, id: "lg_bottom_bar_pill")
        for _ in 0..<4 {
            if mainShell.exists && bottomBar.exists { break }
            backStart.press(forDuration: 0.05, thenDragTo: backEnd)
            usleep(600_000)
        }
        if mainShell.waitForExistence(timeout: 5) && bottomBar.waitForExistence(timeout: 5) {
            let screenW = Int(app.frame.width.rounded())
            let afterW = Int(mainShell.frame.width.rounded())
            let barBottomGap = Int((app.frame.height - bottomBar.frame.maxY).rounded())
            NSLog("[E2E] LAYOUT afterPlayerWidth=%d screenWidth=%d barBottomGap=%d", afterW, screenW, barBottomGap)
            XCTAssertLessThanOrEqual(abs(afterW - screenW), 2, "[E2E] 退出播放器后首页宽度异常：after=\(afterW) screen=\(screenW)")
            XCTAssertGreaterThanOrEqual(barBottomGap, 0, "[E2E] 底部导航栏超出屏幕底部：barBottomGap=\(barBottomGap)")
            XCTAssertLessThanOrEqual(barBottomGap, 60, "[E2E] 退出播放器后底部导航栏距底过大：barBottomGap=\(barBottomGap) > 60")
        } else {
            XCTFail("[E2E] 退出播放器后未能返回首页验证 LAYOUT")
        }

        // 3 部全部连播完后统一登出，避免设备堆积
        performBestEffortLogout(app)
        isLoggedIn = false
        app.terminate()
    }
}
