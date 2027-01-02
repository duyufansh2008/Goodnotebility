import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testPictureMarkupCancelProtectsDirtyDraftAndUndoRestoresCleanExit() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Picture markup requires iOS 26.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        let book = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = book
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_PICTURE_B"] = book
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        device.orientation = .landscapeLeft
        app.launch()

        func button(_ identifier: String) -> XCUIElement { app.buttons[identifier].firstMatch }
        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(element.isEnabled, file: file, line: line)
            element.tap()
        }
        let fileTool = button("tool-file")
        let home = button("go-home")
        let title = "课堂样图.png"
        let files = app.descendants(matching: .any)["file-panel"].firstMatch
        let cancel = button("picture-markup-cancel")
        let save = button("picture-markup-save")
        let discardDialog = app.alerts["放弃未保存的图片批注？"].firstMatch
        let tools = app.scrollViews["picture-markup-tools"].firstMatch

        tap(button("library-board-" + book))
        XCTAssertTrue(home.hasValue(book, within: 10))

        func openMarkup() {
            tap(fileTool)
            let row = files.buttons[title].firstMatch
            tap(row)
            XCTAssertTrue(files.disappearsAfterInteraction(within: 6))
            XCTAssertTrue(button("打开或编辑").becomesHittable(within: 8))
            tap(button("更多操作"))
            tap(button("图片批注"))
            XCTAssertTrue(cancel.becomesHittable(within: 10))
            XCTAssertTrue(save.becomesEnabled(within: 8))
        }

        func markImage() {
            let rectangle = button("picture-markup-rectangle")
            XCTAssertTrue(tools.appears(within: 8))
            if !rectangle.isHittable { tools.swipeLeft() }
            tap(rectangle)
        }

        func verifyClosed() {
            XCTAssertTrue(cancel.disappearsAfterInteraction(within: 8))
            XCTAssertFalse(discardDialog.exists)
            XCTAssertTrue(fileTool.becomesHittable(within: 8))
            XCTAssertTrue(home.hasValue(book, within: 8))
        }

        openMarkup()
        XCTAssertEqual(save.label, "保存副本")
        tap(cancel)
        verifyClosed()

        openMarkup()
        markImage()
        tap(cancel)
        XCTAssertTrue(discardDialog.appears(within: 5))
        tap(discardDialog.buttons["继续编辑图片"])
        XCTAssertTrue(discardDialog.disappearsAfterInteraction(within: 5))
        XCTAssertTrue(cancel.becomesHittable(within: 5))

        // Continuing must retain the draft, not merely dismiss the prompt.
        tap(cancel)
        XCTAssertTrue(discardDialog.appears(within: 5))
        tap(discardDialog.buttons["继续编辑图片"])
        XCTAssertTrue(discardDialog.disappearsAfterInteraction(within: 5))
        let undo = button("picture-markup-undo")
        if !undo.isHittable { tools.swipeLeft() }
        tap(undo)
        tap(cancel)
        verifyClosed()

        openMarkup()
        markImage()
        tap(cancel)
        XCTAssertTrue(discardDialog.appears(within: 5))
        tap(discardDialog.buttons["放弃图片批注"])
        verifyClosed()

        openMarkup()
        XCTAssertEqual(save.label, "保存副本")
        markImage()
        tap(save)
        verifyClosed()
        tap(fileTool)
        XCTAssertTrue(files.appears(within: 8))
        let copies = files.buttons.matching(identifier: title)
        XCTAssertTrue(copies.element(boundBy: 1).appears(within: 8))
        XCTAssertEqual(copies.count, 2, "Saving once creates one copy; all prior exits must leave just the original.")
    }
}
