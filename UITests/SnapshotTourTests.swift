import XCTest

/// 1c 一次启动、连续切换截图巡游（每张固定等 1.2s，打印 [SHOT] <scene> ok/fail，单页异常不影响其余页）。
final class SnapshotTourTests: XCTestCase {
    private static let allScenes: [String] = [
        "01_welcome",
        "01b_login",
        "02_home_gallery",
        "02b_tab_rooms_selected",
        "02c_tab_settings_selected",
        "02d_bottom_bar_light_bg",
        "03_detail_hero",
        "03_detail_hero_nologo",
        "03_detail_info",
        "03_detail_mid",
        "03_detail_scrolled",
        "03b_detail_minimal",
        "04_series",
        "04b_series_bottom",
        "05_server_sheet",
        "06_settings",
        "07_all_libraries",
        "08_icon",
        "09_search",
        "10_favorites",
        "14_lines_line2",
        "14b_lines_main_only",
        "15_genre_list",
        "16_photo_viewer",
        "17_home_landscape_row",
        "18_player_controls",
        "18b_player_aspect_toast",
        "19_player_subtitle_sheet",
        "20_watch_party_overlay",
        "21_update_dialog_and_states",
        "22_server_edit",
        "23_server_icon_picker",
        "components",
    ]

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    private func launchTour(startIndex: Int) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ui-snapshot-tour", "-ui-snapshot-tour-start", String(startIndex)]
        app.launchEnvironment["LG_UI_SNAPSHOT_TOUR"] = "1"
        app.launch()
        return app
    }

    func testCaptureAllSnapshots() throws {
        let shotDirPath = ProcessInfo.processInfo.environment["LG_SHOT_DIR"] ?? ""
        guard !shotDirPath.isEmpty else {
            XCTFail("[SHOT] LG_SHOT_DIR 未设置")
            return
        }
        let dirURL = URL(fileURLWithPath: shotDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let tourStart = Date()
        var app = launchTour(startIndex: 0)
        var failedScenes: [String] = []
        var restartCount = 0

        for (idx, sceneName) in Self.allScenes.enumerated() {
            let sceneStart = Date()
            if app.state != .runningForeground {
                restartCount += 1
                app = launchTour(startIndex: idx)
            }

            let label = app.descendants(matching: .any)["lg_shot_current_scene"].firstMatch
            var matched = false
            let deadline = Date().addingTimeInterval(4.0)
            while Date() < deadline {
                if label.exists {
                    let actualScene = (label.value as? String) ?? label.label
                    if actualScene == sceneName {
                        matched = true
                        break
                    }
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            if !matched {
                restartCount += 1
                app.terminate()
                app = launchTour(startIndex: idx)
                let retryReady = app.descendants(matching: .any)["lg_shot_current_scene"].firstMatch.waitForExistence(timeout: 8)
                if !retryReady {
                    NSLog("[SHOT] %@ fail (%.2fs)", sceneName, Date().timeIntervalSince(sceneStart))
                    failedScenes.append(sceneName)
                    continue
                }
            }

            // 等待本地图片与布局渲染稳定（一次启动连续切换）
            Thread.sleep(forTimeInterval: 0.4)

            let shot = XCUIScreen.main.screenshot()
            let fileURL = dirURL.appendingPathComponent("\(sceneName).png")
            do {
                try shot.pngRepresentation.write(to: fileURL, options: .atomic)
                NSLog("[SHOT] %@ ok (%.2fs)", sceneName, Date().timeIntervalSince(sceneStart))
            } catch {
                NSLog("[SHOT] %@ fail (%.2fs)", sceneName, Date().timeIntervalSince(sceneStart))
                failedScenes.append(sceneName)
            }

            // 推进到下一个场景（零重启）
            if idx + 1 < Self.allScenes.count {
                let nextBtn = app.buttons["lg_shot_next_button"].firstMatch
                if nextBtn.exists {
                    nextBtn.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                } else {
                    restartCount += 1
                    app.terminate()
                    app = launchTour(startIndex: idx + 1)
                }
            }
        }

        app.terminate()
        let totalElapsed = Date().timeIntervalSince(tourStart)
        NSLog("[SHOT] TOTAL count=%d failed=%d restarts=%d elapsed=%.1fs", Self.allScenes.count, failedScenes.count, restartCount, totalElapsed)
        XCTAssertTrue(failedScenes.isEmpty, "[SHOT] 以下场景截图失败：\(failedScenes.joined(separator: ", "))")
    }
}
