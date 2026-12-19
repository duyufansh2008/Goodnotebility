import XCTest

final class SettingsNavigationTests: XCTestCase {
    @MainActor
    func testFilesTutorialAndJournalReturnToBoard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.appears(within: 15))
        create.tap()

        func button(_ id: String) -> XCUIElement {
            let control = app.buttons[id].firstMatch
            XCTAssertTrue(control.appears(within: 10), "Missing button: \(id)")
            return control
        }
        func capture(_ name: String) {
            attachPreview(app, name)
        }

        // The full-screen scrolling surface also includes the gutters. Wait for
        // the first page itself and use its title to locate the blank paper.
        let title = button("note-title")
        XCTAssertTrue(title.becomesHittable(within: 6))
        let tool = button("tool-text")
        XCTAssertTrue(tool.becomesEnabled(within: 6))
        tool.tap()
        XCTAssertTrue(tool.wait(for: \.isSelected, toEqual: true, timeout: 6))
        let paper = app.scrollViews["writing-surface"].firstMatch
        XCTAssertTrue(paper.becomesHittable(within: 6))
        let point = CGPoint(x: title.frame.midX, y: title.frame.maxY + 180)
        XCTAssertTrue(paper.frame.contains(point))
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: point.x - app.frame.minX, dy: point.y - app.frame.minY)).tap()
        let editor = app.textViews["canvas-editor"].firstMatch
        guard editor.wait(for: \.isHittable, toEqual: true, timeout: 6) else {
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "First text tap"
            add(screenshot)
            XCTFail("Text tap \(point), selected=\(tool.isSelected), editor exists=\(editor.exists), keyboard=\(app.keyboards.firstMatch.exists)\n\(app.debugDescription)")
            return
        }
        XCTAssertFalse(app.buttons["text-done"].exists)
        XCTAssertFalse(app.buttons["text-cancel"].exists)
        editor.typeText("Miles")
        XCTAssertEqual(editor.value as? String, "Miles")
        capture("Inline text")
        button("tool-pencil").tap() // no confirmation or second toolbar tap
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))
        let undo = button("undo-action")
        XCTAssertTrue(undo.becomesEnabled(within: 4))
        undo.tap()
        let redo = button("redo-action")
        XCTAssertTrue(redo.becomesEnabled(within: 4))
        redo.tap()
        XCTAssertTrue(undo.becomesEnabled(within: 4))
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
        XCTAssertTrue(app.staticTexts["把第一笔写在纸上"].firstMatch.becomesHittable(within: 8))
        button("tutorial-next").tap()
        let markupTitle = app.staticTexts["直接写在讲义上"].firstMatch
        XCTAssertTrue(markupTitle.becomesHittable(within: 8))
        capture("Tutorial")
        button("tutorial-close").tap()
        XCTAssertTrue(tutorial.becomesHittable(within: 8))
        tutorial.tap()
        XCTAssertTrue(markupTitle.becomesHittable(within: 8))
        button("tutorial-previous").tap()
        button("tutorial-close").tap()
        let journal = button("settings-journal")
        if !journal.isHittable { app.swipeUp() }
        journal.tap()
        XCTAssertTrue(app.descendants(matching: .any)["journal-status"].firstMatch.appears(within: 10))
        capture("Journal")
        button("返回主页").tap()
        XCTAssertTrue(close.appears(within: 10))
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
        // Direct writing, deliberately skipping an opened guide, and finishing all
        // five lessons are independent first-visit paths.
        for path in ["write", "close", "finish"] {
            // Simulate a fresh, still-pending offer without deleting anybody's boards.
            app.launchArguments = base + ["-nativeTutorial.firstOffer", "pending"]
            app.launch()
            let close = app.buttons["tutorial-close"].firstMatch
            let create = app.buttons["library-create"].firstMatch
            let offer = app.buttons["tutorial-shelf-open"].firstMatch
            XCTAssertTrue(create.becomesHittable(within: 12))
            XCTAssertTrue(offer.becomesHittable(within: 8))
            XCTAssertFalse(close.exists, "A new student should not need to skip a modal before writing.")
            XCTAssertTrue(app.descendants(matching: .any)["tutorial-privacy"].firstMatch.appears(within: 8))
            XCTAssertFalse(app.alerts["本机笔记与隐私"].exists)
            if path == "write" {
                create.tap()
                XCTAssertTrue(app.buttons["tool-pencil"].firstMatch.becomesHittable(within: 8))
                XCTAssertFalse(close.exists)
            } else {
                offer.tap()
                XCTAssertTrue(close.becomesHittable(within: 8))
                if path == "close" {
                    close.tap()
                } else {
                    let next = app.buttons["tutorial-next"].firstMatch
                    for title in ["把第一笔写在纸上", "直接写在讲义上", "把这道题留给下次复习", "用一个词找回那页笔记", "留一份还能接着写的副本"] {
                        XCTAssertTrue(app.staticTexts[title].firstMatch.becomesHittable(within: 8))
                        next.tap()
                    }
                }
                XCTAssertTrue(create.becomesHittable(within: 8))
            }
            app.terminate()
            app.launchArguments = base
            app.launch()
            XCTAssertTrue(create.becomesHittable(within: 8))
            XCTAssertFalse(close.exists)
            XCTAssertFalse(offer.exists, "Returning students can replay from Settings; do not prompt again.")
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
            XCTAssertTrue(control.appears(within: 15), "Missing \(id)")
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
                XCTAssertTrue(sheet.appears(within: 6))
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
                XCTAssertTrue(app.images["chat-review-image"].firstMatch.appears(within: 8))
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
