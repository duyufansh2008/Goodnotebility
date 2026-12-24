import UIKit
import XCTest

extension SettingsNavigationTests {
    @MainActor
    private func studySettingsApp(language: String = "zh-Hans") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        return app
    }

    @MainActor
    private func captureStudySettings(_ target: XCUIElement, size: String) {
        guard ProcessInfo.processInfo.environment["MW_CAPTURE_FILES"] == "1" else { return }
        let shot = XCTAttachment(data: target.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        shot.name = "SyntheticSettings-\(size)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testLandscapeSettingsReturnToTheSameNotebook() throws {
        continueAfterFailure = false
        let app = studySettingsApp()
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        app.launch()
        let home = app.buttons["go-home"].firstMatch
        let writing = app.buttons["settings-page-pencil.tip"].firstMatch
        let content = app.scrollViews["settings-content-pencil.tip"].firstMatch
        let finger = content.switches["finger-input"].firstMatch
        let window = app.windows.firstMatch

        func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.becomesHittable(within: 12), id, file: file, line: line)
            button.tap()
        }

        tap("library-create")
        XCTAssertTrue(home.becomesHittable(within: 12))
        let book = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        tap("tool-settings")
        tap("settings-page-pencil.tip")
        XCTAssertTrue(finger.becomesHittable(within: 8))
        let initial = try XCTUnwrap(finger.value as? String)
        // During rotation the old portrait switch is still hittable. Wait for
        // the window itself to reach its new bounds before testing the columns.
        let size = window.frame.size
        let landscape = CGSize(width: max(size.width, size.height), height: min(size.width, size.height))
        device.orientation = .landscapeLeft
        XCTAssertTrue(window.wait(for: \.frame.size, toEqual: landscape, timeout: 8))
        XCTAssertTrue(finger.becomesHittable(within: 8))
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        XCTAssertTrue(writing.isSelected)
        XCTAssertLessThanOrEqual(writing.frame.maxX, content.frame.minX)
        XCTAssertTrue(window.frame.insetBy(dx: -1, dy: -1).contains(content.frame))
        XCTAssertTrue(content.buttons["双击笔身"].firstMatch.becomesHittable(within: 8))
        captureStudySettings(window, size: "wide")
        let groupNames = ["学习工具", "笔记与数据", "应用"]
        for group in groupNames {
            XCTAssertTrue(app.staticTexts[group].firstMatch.isHittable, group)
        }
        XCTAssertFalse(app.buttons["settings-index"].exists)
        var targets = [CGRect]()
        for symbol in ["circle.lefthalf.filled", "pencil.tip", "magnifyingglass", "waveform",
                       "book.closed", "person", "gauge.with.dots.needle.67percent", "info.circle"] {
            let target = app.buttons["settings-page-" + symbol].firstMatch
            XCTAssertTrue(target.becomesHittable(within: 8), symbol)
            XCTAssertGreaterThanOrEqual(target.frame.height, 44, symbol)
            XCTAssertLessThanOrEqual(target.frame.maxX, content.frame.minX, symbol)
            XCTAssertFalse(targets.contains { $0.intersects(target.frame.insetBy(dx: 1, dy: 1)) }, symbol)
            targets.append(target.frame)
        }
        XCTAssertEqual(app.buttons["settings-page-person"].firstMatch.label, "账户与备份")

        tap("settings-page-magnifyingglass")
        XCTAssertTrue(app.scrollViews["settings-content-magnifyingglass"].firstMatch.becomesHittable(within: 8))
        tap("settings-page-pencil.tip")
        XCTAssertTrue(finger.hasValue(initial, within: 8))
        tap("settings-close")
        XCTAssertTrue(home.hasValue(book.uuidString, within: 10))
        XCTAssertTrue(app.buttons["tool-pencil"].firstMatch.becomesHittable(within: 8))
        XCTAssertTrue(app.scrollViews["writing-surface"].firstMatch.hasValue("0", within: 8))

        // The account shortcut and paper menu share one settings cover. Opening
        // a different notebook would replace the desk and hide a stale route.
        tap("go-home")
        let card = app.buttons["library-board-" + book.uuidString].firstMatch
        XCTAssertTrue(card.becomesHittable(within: 10))
        XCTAssertTrue(card.isSelected)
        tap("library-account")
        let account = app.scrollViews["settings-content-person"].firstMatch
        XCTAssertTrue(account.becomesHittable(within: 8))
        XCTAssertTrue(app.buttons["settings-page-person"].firstMatch.isSelected)
        tap("settings-close")
        XCTAssertTrue(card.becomesHittable(within: 10))
        XCTAssertTrue(card.isSelected)
        card.tap()
        XCTAssertTrue(home.hasValue(book.uuidString, within: 10))
        tap("tool-file")
        tap("页面操作")
        tap("本页纸张")
        tap("纸张设置")
        let paper = app.scrollViews["settings-content-circle.lefthalf.filled"].firstMatch
        XCTAssertTrue(paper.buttons["画板纹理"].firstMatch.becomesHittable(within: 8))
        XCTAssertTrue(app.buttons["settings-page-circle.lefthalf.filled"].firstMatch.isSelected)
        XCTAssertFalse(account.exists)
        tap("settings-close")
        XCTAssertTrue(home.hasValue(book.uuidString, within: 10))
        XCTAssertTrue(app.scrollViews["writing-surface"].firstMatch.hasValue("0", within: 8))
    }

    @MainActor
    func testCompactSettingsIndexAndDirectWritingTabReturnToTheSameNotebook() throws {
        continueAfterFailure = false
        for (size, width, language, about, backup) in [
            ("compact", CGFloat(320), "zh-Hans", "关于与帮助", "账户与备份"),
            ("accessible", 375, "en", "About & Help", "Account & Backups")
        ] {
            let app = studySettingsApp(language: language)
            app.launchEnvironment["MW_UI_SETTINGS_WINDOW"] = size
            app.launch()
            defer { app.terminate() }
            func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
            func tap(_ button: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
                XCTAssertTrue(button.becomesHittable(within: 12), file: file, line: line)
                button.tap()
            }

            tap(button("library-create"))
            let home = button("go-home")
            XCTAssertTrue(home.becomesHittable(within: 12))
            let book = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
            tap(button("tool-settings"))
            let window = app.descendants(matching: .any)["settings-study-window"].firstMatch
            XCTAssertTrue(window.appears(within: 10))
            XCTAssertTrue(button("settings-close").becomesHittable(within: 8))
            let bounds = window.frame
            XCTAssertEqual(bounds.width, width, accuracy: 1)
            XCTAssertEqual(bounds.height, 568, accuracy: 1)
            let close = button("settings-close"), index = button("settings-index")
            let paper = button("settings-page-circle.lefthalf.filled"), writing = button("settings-page-pencil.tip")
            XCTAssertTrue(paper.isSelected)
            var targets = [CGRect]()
            for target in [close, index, paper, writing] {
                XCTAssertTrue(target.becomesHittable(within: 8))
                XCTAssertGreaterThanOrEqual(target.frame.width, 44)
                XCTAssertGreaterThanOrEqual(target.frame.height, 44)
                XCTAssertTrue(bounds.insetBy(dx: -1, dy: -1).contains(target.frame))
                XCTAssertFalse(targets.contains { $0.intersects(target.frame.insetBy(dx: 1, dy: 1)) })
                targets.append(target.frame)
            }
            if size == "compact" { captureStudySettings(window, size: size) }
            tap(writing)
            let writingPage = app.scrollViews["settings-content-pencil.tip"].firstMatch
            XCTAssertTrue(writingPage.switches["finger-input"].firstMatch.becomesHittable(within: 8))
            XCTAssertTrue(writing.isSelected)
            if size == "accessible" { captureStudySettings(window, size: size) }

            tap(index)
            // UIKit menus may expose only their label. Exclude the scroll
            // strip's identical text behind the native menu.
            func choice(_ symbol: String, _ title: String) -> XCUIElement {
                app.buttons.matching(NSPredicate(format: "identifier == %@ OR (label == %@ AND identifier != %@)",
                                                 "settings-index-" + symbol, title, "settings-page-" + symbol)).firstMatch
            }
            XCTAssertTrue(choice("person", backup).appears(within: 8))
            tap(choice("info.circle", about))
            let detail = app.scrollViews["settings-content-info.circle"].firstMatch
            XCTAssertTrue(detail.becomesHittable(within: 8))
            let selected = button("settings-page-info.circle")
            XCTAssertTrue(selected.becomesHittable(within: 8))
            XCTAssertTrue(selected.isSelected)
            XCTAssertEqual(selected.label, about)
            XCTAssertTrue(index.hasValue(about, within: 6))
            tap(close)
            XCTAssertTrue(home.hasValue(book.uuidString, within: 10))
            XCTAssertTrue(app.buttons["tool-pencil"].firstMatch.becomesHittable(within: 8))
        }
    }
}
