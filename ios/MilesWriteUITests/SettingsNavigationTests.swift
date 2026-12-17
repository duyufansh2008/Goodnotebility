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
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32)).tap()
        let editor = app.textViews["canvas-editor"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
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
