import XCTest

final class SettingsNavigationTests: XCTestCase {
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

    // The normal composer, not a debug provider: the hosted simulator is a Guest
    // with no configured receiver. Only the two local receipts allow a Send tap.
    @MainActor
    func testGuestTutorKeepsEditedWebQuestionLocalWhenSearchIsUnavailable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let newNote = app.buttons["library-create"].firstMatch
        XCTAssertTrue(newNote.waitForExistence(timeout: 15))
        newNote.tap()
        let open = app.buttons["tool-search"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        open.tap()
        let input = app.descendants(matching: .any)["chat-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 15))
        let preview = app.staticTexts["chat-blocked-preview"].firstMatch
        let feedback = app.staticTexts["chat-send-feedback"].firstMatch
        let unavailable = "这次没有发送联网查询。可以直接普通提问；若要搜索，请在设置中开启并验证网页搜索。"
        input.tap()
        input.typeText("Search the web for study tips")
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertEqual(preview.label, unavailable)
        input.typeText(" for revision")
        XCTAssertEqual(input.value as? String, "Search the web for study tips for revision")
        XCTAssertEqual(preview.label, unavailable)
        XCTAssertFalse(feedback.exists)
        let send = app.buttons["chat-send"].firstMatch
        XCTAssertTrue(send.isHittable && send.isEnabled)
        send.tap()
        XCTAssertTrue(feedback.waitForExistence(timeout: 8))
        XCTAssertEqual(feedback.label, unavailable)
        XCTAssertFalse(app.descendants(matching: .any)["chat-outgoing"].firstMatch.exists)
        XCTAssertEqual(input.value as? String, "Search the web for study tips for revision")

        // A student can change their mind without closing the assistant or
        // granting search access. Do not send this second, ordinary question.
        input.tap()
        input.typeKey("a", modifierFlags: .command)
        input.typeText("Explain fractions")
        XCTAssertEqual(input.value as? String, "Explain fractions")
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8))
        XCTAssertTrue(send.isEnabled)
    }
}
