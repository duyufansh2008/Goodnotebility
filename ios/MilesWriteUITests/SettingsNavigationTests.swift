import XCTest

final class SettingsNavigationTests: XCTestCase {
    /// A local, rejected-before-transport endpoint exercises the actual setup view without
    /// a keychain write, external provider, remote search, or sending any notebook content.
    @MainActor
    func testModelSetupRecoversFromUnavailableCatalogWithoutMarkingUnverifiedAbilitiesAsReady() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let settings = app.buttons["tool-settings"].firstMatch
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 10))
        settings.tap()
        let board = app.buttons["settings-page-book.closed"].firstMatch
        let strip = app.scrollViews.containing(.button, identifier: "settings-page-pencil.tip").firstMatch
        for _ in 0..<4 where !board.isHittable && strip.exists { strip.swipeLeft() }
        XCTAssertTrue(board.wait(for: \.isHittable, toEqual: true, timeout: 5))
        board.tap()
        let row = app.buttons["settings-ai-models"].firstMatch
        let unconfigured = NSPredicate(format: "label CONTAINS %@", "尚未设置自定义模型")
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: unconfigured, object: row)], timeout: 6), .completed)
        row.tap()
        let address = app.textFields["model-endpoint"].firstMatch, key = app.secureTextFields["model-api-key"].firstMatch
        XCTAssertTrue(address.wait(for: \.isHittable, toEqual: true, timeout: 6))
        address.tap()
        address.typeText("http://setup.invalid/v1")
        key.tap()
        key.typeText("synthetic-key")
        func reveal(_ element: XCUIElement) {
            // Scroll inside the actual form; do not scroll the keyboard or use screen coordinates.
            let form = app.collectionViews.containing(.textField, identifier: "model-endpoint").firstMatch
            for _ in 0..<4 where !element.isHittable && form.exists { form.swipeUp() }
            XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 6))
        }
        let next = app.buttons["models-discover"].firstMatch
        reveal(next)
        next.tap()
        let manual = app.buttons["手动输入助教模型 ID"].firstMatch
        reveal(manual)
        manual.tap()
        let id = app.textFields["assistant-model-id"].firstMatch
        reveal(id)
        id.tap()
        id.typeText("manual-fixture")
        let verify = app.buttons["tutor-text-verify"].firstMatch
        reveal(verify)
        verify.tap()
        let status = app.descendants(matching: .any)["tutor-text-verification"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 6))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "未能验证普通文字回答"), object: status)], timeout: 6), .completed)
        XCTAssertFalse(app.buttons["models-save"].firstMatch.isEnabled)
        XCTAssertFalse(app.switches["tutor-relay-web"].exists)
        let webStatus = app.descendants(matching: .any)["tutor-search-draft-unverified"].firstMatch
        reveal(webStatus)
        let cancel = app.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.isHittable)
        cancel.tap()
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 6))
        XCTAssertTrue(unconfigured.evaluate(with: row))
    }

    @MainActor
    func testFilesTutorialAndJournalReturnToBoard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()

        func button(_ id: String) -> XCUIElement {
            let control = app.buttons[id].firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 10), "Missing button: \(id)")
            return control
        }
        func capture(_ name: String) {
            attachPreview(app, name)
        }

        let tool = button("tool-text")
        tool.tap()
        XCTAssertTrue(tool.wait(for: \.isSelected, toEqual: true, timeout: 6))
        let paper = app.descendants(matching: .any)["writing-surface"].firstMatch
        XCTAssertTrue(paper.wait(for: \.isHittable, toEqual: true, timeout: 6))
        paper.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32)).tap()
        let editor = app.textViews["canvas-editor"].firstMatch
        XCTAssertTrue(editor.wait(for: \.isHittable, toEqual: true, timeout: 6), app.debugDescription)
        XCTAssertFalse(app.buttons["text-done"].exists)
        XCTAssertFalse(app.buttons["text-cancel"].exists)
        editor.typeText("Miles")
        XCTAssertEqual(editor.value as? String, "Miles")
        capture("Inline text")
        button("tool-pencil").tap() // no confirmation or second toolbar tap
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))
        button("undo-action").tap()
        button("redo-action").tap()
        button("tool-search").tap()
        XCTAssertTrue(button("chat-close").isHittable)
        capture("Canvas assistant")
        let chatClose = button("chat-close")
        chatClose.tap()
        XCTAssertTrue(chatClose.waitForNonExistence(timeout: 4), app.debugDescription)
        button("tool-file").tap()
        XCTAssertTrue(button("file-import").isHittable)
        XCTAssertTrue(button("photo-import").isHittable)
        XCTAssertTrue(button("file-export-board").isHittable)
        capture("File panel")
        button("tool-file").tap()
        button("tool-settings").tap()
        let close = button("settings-close")
        capture("Paper settings")
        let about = app.buttons["settings-page-info.circle"].firstMatch
        let strip = app.scrollViews.containing(.button, identifier: "settings-page-pencil.tip").firstMatch
        for _ in 0..<4 where !about.isHittable && strip.exists { strip.swipeLeft() }
        button("settings-page-info.circle").tap()
        let tutorial = button("settings-tutorial")
        if !tutorial.isHittable { app.swipeUp() }
        tutorial.tap()
        let previous = button("tutorial-previous")
        // A different test or a previous run may have left a lesson open.
        for _ in 0..<4 where previous.isEnabled { previous.tap() }
        XCTAssertTrue(app.staticTexts["把第一笔写在纸上"].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 8))
        button("tutorial-next").tap()
        let markupTitle = app.staticTexts["直接写在讲义上"].firstMatch
        XCTAssertTrue(markupTitle.wait(for: \.isHittable, toEqual: true, timeout: 8))
        capture("Tutorial")
        button("tutorial-close").tap()
        XCTAssertTrue(tutorial.wait(for: \.isHittable, toEqual: true, timeout: 8))
        tutorial.tap()
        XCTAssertTrue(markupTitle.wait(for: \.isHittable, toEqual: true, timeout: 8))
        button("tutorial-previous").tap()
        button("tutorial-close").tap()
        let journal = button("settings-journal")
        if !journal.isHittable { app.swipeUp() }
        journal.tap()
        XCTAssertTrue(app.descendants(matching: .any)["journal-status"].firstMatch.waitForExistence(timeout: 10))
        capture("Journal")
        button("返回主页").tap()
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(button("tool-pencil").isHittable)
    }
}

extension SettingsNavigationTests {
    @MainActor
    func testFirstVisitCanSkipOrFinishWithoutAnotherPrompt() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let base = ["-AppleLanguages", "(zh-Hans)"]
        for skip in [true, false] {
            // Simulate a fresh, still-pending offer without deleting anybody's boards.
            app.launchArguments = base + ["-nativeTutorial.firstOffer", "pending"]
            app.launch()
            let close = app.buttons["tutorial-close"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 12))
            XCTAssertTrue(app.descendants(matching: .any)["tutorial-privacy"].firstMatch.waitForExistence(timeout: 8))
            XCTAssertFalse(app.alerts["本机笔记与隐私"].exists)
            if skip {
                close.tap()
            } else {
                let next = app.buttons["tutorial-next"].firstMatch
                for title in ["把第一笔写在纸上", "直接写在讲义上", "把这道题留给下次复习", "用一个词找回那页笔记", "留一份还能接着写的副本"] {
                    XCTAssertTrue(app.staticTexts[title].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 8))
                    next.tap()
                }
            }
            let create = app.buttons["library-create"].firstMatch
            XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 8))
            app.terminate()
            app.launchArguments = base
            app.launch()
            XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 8))
            XCTAssertFalse(close.exists)
            app.terminate()
        }
    }

    @MainActor
    func testOpenMinimizeReopenTutorFromToolbar() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        func button(_ id: String) -> XCUIElement {
            let control = app.buttons[id].firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 15), "Missing \(id)")
            return control
        }
        button("library-create").tap()
        for round in 0..<2 {
            button("tool-search").tap()
            let close = button("chat-close")
            XCTAssertTrue(close.isHittable)
            XCTAssertFalse(app.buttons["助教模式"].exists)
            if round == 0 {
                button("chat-more").tap()
                // The native iPad menu exposes this row by its localized
                // label, not the SwiftUI identifier attached to the action.
                let preferences = button("助教偏好")
                XCTAssertTrue(preferences.isHittable)
                preferences.tap()
                let sheet = app.navigationBars["助教偏好"]
                XCTAssertTrue(sheet.waitForExistence(timeout: 6))
                button("取消").tap()
                XCTAssertTrue(sheet.waitForNonExistence(timeout: 6))
            }
            if round == 1 {
                XCTAssertTrue(app.descendants(matching: .any)["chat-scope-summary"].firstMatch.exists)
                for manual in ["数学与经济学作图", "AI 整理草图", "AI 模型", "搜索画板", "chat-capture"] {
                    XCTAssertFalse(app.buttons[manual].firstMatch.exists, "Unexpected front-row control: \(manual)")
                }
                button("chat-more").tap()
                XCTAssertTrue(button("搜索画板").exists)
                button("本次提问资料").tap()
                XCTAssertTrue(app.images["chat-review-image"].firstMatch.waitForExistence(timeout: 8))
                button("chat-review-done").tap()
            }
            let minimize = button("chat-minimize")
            XCTAssertTrue(minimize.isHittable)
            minimize.tap()
            XCTAssertTrue(app.buttons["chat-minimize"].waitForNonExistence(timeout: 6))
            XCTAssertEqual(app.state, .runningForeground)
            button("tool-search").tap()
            button("chat-close").tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(button("tool-pencil").isHittable)
    }
}
