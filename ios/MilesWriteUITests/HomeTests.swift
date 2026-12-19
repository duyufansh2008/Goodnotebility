import XCTest

final class HomeTests: XCTestCase {
    @MainActor
    func testNativeDemoAndOpenLocalBoard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["library-search"].firstMatch.exists)
        XCTAssertTrue(app.buttons["library-settings"].firstMatch.exists)
        XCTAssertTrue(app.buttons["library-account"].firstMatch.exists)
        XCTAssertFalse(app.buttons["home-google"].firstMatch.exists)
        // The document preview and title open the note. Its separate menu
        // must remain discoverable and tappable without opening the canvas.
        let board = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-")).firstMatch
        XCTAssertTrue(board.wait(for: \.isHittable, toEqual: true, timeout: 6))
        let id = String(board.identifier.dropFirst("library-board-".count))
        let more = app.buttons["library-category-\(id)"].firstMatch
        XCTAssertTrue(more.isHittable)
        XCTAssertGreaterThanOrEqual(more.frame.height, 44)
        more.tap()
        let rename = app.buttons["重命名"].firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 5))
        rename.tap()
        let cancel = app.alerts.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(board.wait(for: \.isHittable, toEqual: true, timeout: 5))
        attachPreview(app, "Personal shelf")
        app.buttons["library-account"].firstMatch.tap()
        let close = app.buttons["settings-close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["settings-sign-in"].firstMatch.waitForExistence(timeout: 10))
        attachPreview(app, "Account in settings")
        close.tap()
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 6))
        let intro = app.buttons["library-intro"].firstMatch
        XCTAssertTrue(intro.waitForExistence(timeout: 5))
        intro.tap()
        let start = app.buttons["home-start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.buttons["home-google"].firstMatch.exists)
        let demo = app.descendants(matching: .any)["home-demo"].firstMatch
        XCTAssertTrue(demo.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(demo.frame.width, 250)
        XCTAssertGreaterThan(demo.frame.height, 300)
        attachPreview(app, "Home intro")

        let from = demo.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.52))
        let to = demo.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.72))
        from.press(forDuration: 0.10, thenDragTo: to)
        attachPreview(app, "Home handwriting")
        start.tap()

        let pencil = app.buttons["tool-pencil"].firstMatch
        XCTAssertTrue(pencil.waitForExistence(timeout: 10))
        XCTAssertTrue(pencil.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(start.exists)
        let microphone = app.buttons["record-audio"].firstMatch
        XCTAssertTrue(microphone.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(pencil.frame.height, 44)
        XCTAssertGreaterThanOrEqual(microphone.frame.height, 44)
        XCTAssertEqual(pencil.frame.midX, microphone.frame.midX, accuracy: 2)
        XCTAssertFalse(app.buttons["view-zoom"].firstMatch.frame.intersects(app.buttons["redo-action"].firstMatch.frame))
        attachPreview(app, "Home to local canvas")
    }

    @MainActor
    func testQuestionBoardEntryAndPersistence() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let entry = app.buttons["library-questions"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 12))
        entry.tap()
        let add = app.buttons["questions-add"].firstMatch
        XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 10))
        attachPreview(app, "Question board start")
        add.tap()
        let field = app.descendants(matching: .any)["questions-prompt"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Solve 2x + 5 = 17")
        app.buttons["questions-save"].firstMatch.tap()
        let close = app.buttons["questions-close"].firstMatch
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let next = app.buttons["questions-待作答"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        let finger = app.buttons["questions-finger"].firstMatch
        XCTAssertTrue(finger.wait(for: \.isHittable, toEqual: true, timeout: 6))
        XCTAssertGreaterThan(finger.frame.midY, app.frame.height * 0.85)
        attachPreview(app, "Question selected")
        finger.tap()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.69))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.63, dy: 0.72))
        start.press(forDuration: 0.08, thenDragTo: end)
        let undo = app.buttons["questions-undo"].firstMatch
        let redo = app.buttons["questions-redo"].firstMatch
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        undo.tap()
        XCTAssertTrue(redo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        redo.tap()
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        finger.tap()
        attachPreview(app, "Question board")
        close.tap()
        XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 8))
        entry.tap()
        let search = app.buttons["questions-index"].firstMatch
        XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 10))
        search.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "2x + 5")).firstMatch.waitForExistence(timeout: 8))
        attachPreview(app, "Question index")
    }

}

extension XCTestCase {
    @MainActor
    func attachPreview(_ app: XCUIApplication, _ name: String) {
        guard ProcessInfo.processInfo.environment["MILESWRITE_PREVIEWS"] == "1" else { return }
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}

extension HomeTests {
    @MainActor
    func testReadOnlyReferenceWindowShowsOnlyTheSavedGuestNotebookWhenReadingIsRequested() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 15))
        func shelfIDs() -> Set<String> {
            Set(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-"))
                .allElementsBoundByIndex.map(\.identifier))
        }
        let originalIDs = shelfIDs()
        create.tap()
        let token = String(UUID().uuidString.prefix(8))
        let first = "F09-A-" + token, second = "F09-B-" + token
        func typeInPage(_ page: Int, _ word: String) {
            let location = app.buttons["note-page-count"].firstMatch
            let atPage = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@", "第 \(page) 页"), object: location)
            XCTAssertEqual(XCTWaiter.wait(for: [atPage], timeout: 8), .completed)
            let tool = app.buttons["tool-text"].firstMatch
            XCTAssertTrue(tool.wait(for: \.isHittable, toEqual: true, timeout: 8))
            tool.tap()
            let canvas = app.descendants(matching: .any)["writing-surface"].firstMatch
            XCTAssertTrue(canvas.wait(for: \.isHittable, toEqual: true, timeout: 6))
            canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32)).tap()
            let editor = app.textViews["canvas-editor"].firstMatch
            XCTAssertTrue(editor.wait(for: \.isHittable, toEqual: true, timeout: 6))
            editor.typeText(word)
            XCTAssertEqual(editor.value as? String, word)
            app.buttons["tool-pencil"].firstMatch.tap()
            XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        }
        typeInPage(1, first)
        app.buttons["tool-file"].firstMatch.tap()
        app.buttons["页面操作"].firstMatch.tap()
        let addPage = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
            "note-add-following-page", "在下方插入空白页")).firstMatch
        XCTAssertTrue(addPage.wait(for: \.isHittable, toEqual: true, timeout: 6))
        addPage.tap()
        typeInPage(2, second)
        app.buttons["go-home"].firstMatch.tap()
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let added = shelfIDs().subtracting(originalIDs)
        XCTAssertEqual(added.count, 1)
        let card = try XCTUnwrap(added.first)
        let menu = app.buttons["library-category-" + card.dropFirst("library-board-".count)].firstMatch

        func verifyReference() {
            let windows = app.windows.containing(.button, identifier: "reference-page-reading-mode")
            XCTAssertEqual(windows.count, 0, "Do not attach the assertion to a pre-existing reference scene.")
            XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 8))
            menu.tap()
            let open = app.buttons["在新窗口只读对照"].firstMatch
            // A host incapable of native multiwindow is not positive evidence.
            XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 5))
            open.tap()
            let window = windows.firstMatch
            XCTAssertTrue(window.waitForExistence(timeout: 10))
            XCTAssertEqual(windows.count, 1)
            let mode = window.buttons["reference-page-reading-mode"].firstMatch
            let firstPage = window.staticTexts[first].firstMatch
            let secondPage = window.staticTexts[second].firstMatch
            XCTAssertFalse(firstPage.exists); XCTAssertFalse(secondPage.exists)
            mode.tap()
            XCTAssertTrue(firstPage.waitForExistence(timeout: 10))
            XCTAssertFalse(secondPage.exists)
            window.buttons["下一页"].firstMatch.tap()
            XCTAssertTrue(secondPage.waitForExistence(timeout: 10))
            XCTAssertTrue(firstPage.waitForNonExistence(timeout: 4))
            XCTAssertFalse(window.textViews["canvas-editor"].exists)
            mode.tap()
            XCTAssertTrue(secondPage.waitForNonExistence(timeout: 5))
            window.buttons["关闭"].firstMatch.tap()
            XCTAssertTrue(window.waitForNonExistence(timeout: 8), "The actual reference scene must close.")
            XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 8))
        }
        verifyReference()
        app.terminate()
        app.launch()
        // The same saved source (not a newly created book) can be read again.
        XCTAssertTrue(app.buttons[card].firstMatch.waitForExistence(timeout: 10))
        verifyReference()
    }
}
