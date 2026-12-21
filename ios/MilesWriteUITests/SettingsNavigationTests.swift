import XCTest

final class SettingsNavigationTests: XCTestCase {
    @MainActor
    func testCanvasTextCommitsAndUndoesFromPaper() {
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
        let point = CGPoint(x: title.frame.midX, y: title.frame.maxY + title.frame.width * 0.35)
        XCTAssertTrue(paper.frame.contains(point))
        let offset = CGVector(dx: point.x - paper.frame.minX, dy: point.y - paper.frame.minY)
        paper.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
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
        let term = "Miles\(Int.random(in: 100000...999999))"
        editor.typeText(term)
        XCTAssertEqual(editor.value as? String, term)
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
        // A redone edit must reach the searchable notebook, including a return to the same query.
        button("go-home").tap()
        button("library-search").tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.becomesHittable(within: 8))
        field.tap()
        field.typeText(term)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", term)).firstMatch
        XCTAssertTrue(row.becomesHittable(within: 12))
        row.tap()
        button("返回搜索结果").tap()
        XCTAssertTrue(field.hasValue(term, within: 8))
        XCTAssertTrue(row.becomesHittable(within: 10))
    }
}

extension SettingsNavigationTests {
    @MainActor
    func testRestoringFromSettingsKeepsTheWorkingNotebookAcrossRelaunch() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil,
                          "This flow uses disposable iPad notebooks and the simulator's notebook identity.")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launch()

        func button(_ identifier: String) -> XCUIElement { app.buttons[identifier].firstMatch }
        let create = button("library-create"), home = button("go-home"), close = button("settings-close")
        let paper = app.descendants(matching: .any)["writing-surface"].firstMatch
        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 10), "Control is unavailable: \(control)", file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        func ink(_ count: Int, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(paper.hasValue(String(count), within: 12), "Expected \(count) strokes.", file: file, line: line)
        }
        func currentID() throws -> String {
            XCTAssertTrue(home.becomesHittable(within: 10))
            let id = try XCTUnwrap(home.value as? String)
            _ = try XCTUnwrap(UUID(uuidString: id))
            return id
        }
        func draw(from start: CGVector, to end: CGVector) {
            app.coordinate(withNormalizedOffset: start).press(forDuration: 0.10,
                thenDragTo: app.coordinate(withNormalizedOffset: end))
        }
        func makeNote(strokes: Int) throws -> String {
            tap(create)
            ink(0)
            let pen = button("tool-pencil")
            if !pen.isSelected { tap(pen) }
            tap(pen)
            let finger = app.switches["finger-input"].firstMatch
            XCTAssertTrue(finger.appears(within: 8))
            if finger.value as? String == "1" { tap(pen) }
            else { finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap() }
            XCTAssertTrue(finger.waitForNonExistence(timeout: 6))
            draw(from: .init(dx: 0.38, dy: 0.39), to: .init(dx: 0.55, dy: 0.46))
            if strokes == 2 {
                draw(from: .init(dx: 0.38, dy: 0.51), to: .init(dx: 0.55, dy: 0.58))
            }
            ink(strokes)
            return try currentID()
        }
        let boards = button("settings-page-book.closed")
        let boardList = app.scrollViews["settings-content-book.closed"].firstMatch
        func openBoards() {
            tap(button("tool-settings"))
            if !boards.isHittable {
                let navigation = app.scrollViews.containing(.button, identifier: "settings-page-pencil.tip").firstMatch
                for _ in 0..<4 where navigation.exists && !boards.isHittable { navigation.swipeLeft() }
            }
            tap(boards)
            XCTAssertTrue(boardList.becomesHittable(within: 10))
        }
        func reveal(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0..<12 {
                if control.exists && control.isHittable {
                    let list = boardList.frame, frame = control.frame
                    if list.contains(CGPoint(x: frame.midX, y: frame.midY)) { break }
                }
                boardList.swipeUp()
            }
            XCTAssertTrue(control.becomesHittable(within: 8), file: file, line: line)
            let frame = control.frame
            XCTAssertTrue(boardList.frame.contains(CGPoint(x: frame.midX, y: frame.midY)), file: file, line: line)
        }

        let working = try makeNote(strokes: 1)
        tap(home)
        let toRemove = try makeNote(strokes: 2)
        XCTAssertNotEqual(toRemove, working)
        openBoards()
        let remove = button("settings-remove-\(toRemove)")
        reveal(remove)
        tap(remove)
        tap(app.alerts.buttons["移除"].firstMatch)
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        // Do not open B again from the shelf: doing so moves it ahead of A
        // and would hide the active-editor change on the broken route.
        XCTAssertEqual(try currentID(), working)
        ink(1)

        openBoards()
        let restore = button("settings-restore-\(toRemove)")
        reveal(restore)
        tap(restore)
        XCTAssertTrue(restore.waitForNonExistence(timeout: 8))
        let receipt = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "已恢复到画板列表")).firstMatch
        XCTAssertTrue(receipt.appears(within: 5))
        tap(close)
        XCTAssertEqual(try currentID(), working)
        ink(1)
        tap(home)

        app.terminate()
        app.launch()
        let workingTile = button("library-board-\(working)")
        let restoredTile = button("library-board-\(toRemove)")
        XCTAssertTrue(workingTile.wait(for: \.isSelected, toEqual: true, timeout: 12))
        XCTAssertTrue(restoredTile.becomesHittable(within: 12))
        XCTAssertFalse(restoredTile.isSelected)
        // After verifying the restored selection, take the explicit Settings
        // route to distinguish restoring to the shelf from opening a notebook.
        tap(workingTile)
        XCTAssertEqual(try currentID(), working)
        ink(1)
        openBoards()
        let openRestored = button("settings-open-\(toRemove)")
        reveal(openRestored)
        tap(openRestored)
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        XCTAssertEqual(try currentID(), toRemove)
        ink(2)
    }
}
