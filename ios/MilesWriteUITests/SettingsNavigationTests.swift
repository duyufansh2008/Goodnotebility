import XCTest

final class SettingsNavigationTests: XCTestCase {
    @MainActor
    func testFilesTutorialAndJournalReturnToBoard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)"]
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
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = name
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }

        button("tool-text").tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.20)).tap()
        let editor = app.textViews["canvas-editor"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        editor.tap()
        editor.typeText("Miles")
        XCTAssertEqual(editor.value as? String, "Miles")
        capture("Inline text")
        button("text-cancel").tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 4))
        button("tool-pencil").tap()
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
        button("settings-page-info.circle").tap()
        let tutorial = button("settings-tutorial")
        if !tutorial.isHittable { app.swipeUp() }
        tutorial.tap()
        button("tutorial-next").tap()
        capture("Tutorial")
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
    func testOpenMinimizeReopenTutorFromToolbar() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)"]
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
            if round == 1 {
                button("chat-capture").tap()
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
