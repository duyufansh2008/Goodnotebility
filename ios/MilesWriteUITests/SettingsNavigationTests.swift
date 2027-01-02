import XCTest

final class SettingsNavigationTests: XCTestCase {
    @MainActor
    func testCanvasTextCommitsAndUndoesFromPaper() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES", "-localOCR", "NO"]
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
        // iPadOS can propagate the enclosing strip's identifier to each child.
        let pageActions = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR identifier == %@ OR label == %@",
            "note-new-content", "note-add-following-page", "加一页同样的纸")).firstMatch
        XCTAssertTrue(pageActions.becomesHittable(within: 6))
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
            XCTFail("Text tap \(point), selected=\(tool.isSelected), editor exists=\(editor.exists), keyboard=\(app.keyboards.firstMatch.exists), focus=\(paper.label)\n\(app.debugDescription)")
            return
        }
        XCTAssertTrue(pageActions.disappearsAfterInteraction(within: 4))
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
        app.dismissSoftwareKeyboard()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", term)).firstMatch
        XCTAssertTrue(row.becomesHittable(within: 12))
        let scope = app.staticTexts["search-handwriting-scope"].firstMatch
        XCTAssertTrue(scope.appears(within: 4))
        XCTAssertEqual(scope.label, "手写识别未开启，未查找手写笔迹。")
        capture("Search scope with handwriting off")
        row.tap()
        button("返回搜索结果").tap()
        XCTAssertTrue(field.hasValue(term, within: 8))
        XCTAssertTrue(row.becomesHittable(within: 10))
        XCTAssertTrue(scope.appears(within: 4))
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
        // A previous test may have left an open editor or extra archived
        // notebooks. Reopen this same disposable shelf across termination.
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_INK_DIAGNOSTIC"] = "1"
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
            XCTAssertTrue(paper.hasValue(String(count), within: 12),
                          "Expected \(count) strokes. \(paper.exists ? paper.label : "Surface unavailable")",
                          file: file, line: line)
        }
        func currentID() throws -> String {
            XCTAssertTrue(home.becomesHittable(within: 10))
            let id = try XCTUnwrap(home.value as? String)
            _ = try XCTUnwrap(UUID(uuidString: id))
            return id
        }
        func settledInk(_ count: Int, requireUndo: Bool = false,
                        file: StaticString = #filePath, line: UInt = #line) {
            // The simulator diagnostic is read-only. Require finalized native
            // and observed ink, and an ended input cycle, not just visible ink.
            let state = "native=\(count) observed=\(count) ready=true busy=false tracking=false gesture=0 undo="
            let predicate = requireUndo
                ? NSPredicate(format: "label == %@ AND value == %@", state + "true", String(count))
                : NSPredicate(format: "label BEGINSWITH %@ AND value == %@", state, String(count))
            let settled = XCTNSPredicateExpectation(predicate: predicate, object: paper)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 12), .completed,
                           "Expected settled \(count) strokes. \(paper.exists ? paper.label : "Surface unavailable")",
                           file: file, line: line)
        }
        func draw(from start: CGVector, to end: CGVector, expected: Int,
                  file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(paper.becomesHittable(within: 8), file: file, line: line)
            XCTAssertTrue(button("tool-pencil").isSelected, file: file, line: line)
            settledInk(expected - 1, file: file, line: line)
            let origin = app.coordinate(withNormalizedOffset: start)
            let destination = app.coordinate(withNormalizedOffset: end)
            for point in [origin.screenPoint, destination.screenPoint] {
                XCTAssertTrue(paper.frame.contains(point), "Stroke endpoint outside the writing surface: \(point)",
                              file: file, line: line)
            }
            // Keep one real drag. The failed simulator event placed its final
            // move and release at the same timestamp; separate these events.
            origin.press(forDuration: 0.10, thenDragTo: destination,
                         withVelocity: .default, thenHoldForDuration: 0.15)
            settledInk(expected, requireUndo: true, file: file, line: line)
            XCTAssertTrue(button("undo-action").becomesEnabled(within: 6), file: file, line: line)
        }
        func makeNote(strokes: Int) throws -> String {
            tap(create)
            let id = try currentID()
            ink(0)
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'ready=true'"), object: paper)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, paper.label)
            let pen = button("tool-pencil")
            if !pen.isSelected { tap(pen) }
            tap(pen)
            let finger = app.switches["finger-input"].firstMatch
            XCTAssertTrue(finger.appears(within: 8))
            if finger.value as? String == "1" { tap(pen) }
            else { finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap() }
            XCTAssertTrue(finger.waitForNonExistence(timeout: 6))
            draw(from: .init(dx: 0.38, dy: 0.39), to: .init(dx: 0.55, dy: 0.46), expected: 1)
            if strokes == 2 {
                ink(1)
                draw(from: .init(dx: 0.38, dy: 0.51), to: .init(dx: 0.55, dy: 0.58), expected: 2)
            }
            ink(strokes)
            XCTAssertEqual(try currentID(), id)
            return id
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
        func reveal(_ control: XCUIElement, towardTop: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0..<12 {
                if control.exists && control.isHittable {
                    let list = boardList.frame, frame = control.frame
                    if list.contains(CGPoint(x: frame.midX, y: frame.midY)) { break }
                }
                if towardTop { boardList.swipeDown() }
                else { boardList.swipeUp() }
            }
            XCTAssertTrue(control.becomesHittable(within: 8), file: file, line: line)
            let frame = control.frame
            XCTAssertTrue(boardList.frame.contains(CGPoint(x: frame.midX, y: frame.midY)), file: file, line: line)
        }

        func renameCurrent(suffix: String) throws -> String {
            tap(button("note-title"))
            let alert = app.alerts["重命名画板"].firstMatch
            let field = alert.textFields.firstMatch
            tap(field)
            field.typeText(suffix)
            let title = try XCTUnwrap(field.value as? String)
            XCTAssertTrue(title.contains(suffix))
            tap(alert.buttons["保存"].firstMatch)
            XCTAssertTrue(alert.waitForNonExistence(timeout: 6))
            return title
        }

        func archiveCurrent(_ id: String, title: String) {
            openBoards()
            let remove = button("settings-remove-\(id)")
            reveal(remove)
            XCTAssertTrue(remove.hasValue(title, within: 6), "Archive only the intended fixture.")
            tap(remove)
            tap(app.alerts.buttons["移除"].firstMatch)
            XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        }

        let working = try makeNote(strokes: 1)
        tap(home)
        let toRemove = try makeNote(strokes: 2)
        XCTAssertNotEqual(toRemove, working)
        let restoredTitle = try renameCurrent(suffix: " Restore B " + String(toRemove.prefix(8)))
        archiveCurrent(toRemove, title: restoredTitle)
        // Do not reopen the working notebook from the shelf between removal
        // and restoration; that would hide an unexpected selection change.
        XCTAssertEqual(try currentID(), working)
        ink(1)

        tap(home)
        tap(create)
        ink(0)
        let staysRemoved = try currentID()
        XCTAssertNotEqual(staysRemoved, working)
        XCTAssertNotEqual(staysRemoved, toRemove)
        let archivedTitle = try renameCurrent(suffix: " Restore A " + String(staysRemoved.prefix(8)))
        XCTAssertNotEqual(archivedTitle, restoredTitle)
        archiveCurrent(staysRemoved, title: archivedTitle)
        XCTAssertEqual(try currentID(), working)
        ink(1)

        openBoards()
        let otherRestore = button("settings-restore-\(staysRemoved)")
        reveal(otherRestore)
        XCTAssertEqual(otherRestore.label, "恢复")
        XCTAssertTrue(otherRestore.hasValue(archivedTitle, within: 6))
        let restore = button("settings-restore-\(toRemove)")
        reveal(restore)
        XCTAssertEqual(restore.label, "恢复")
        XCTAssertTrue(restore.hasValue(restoredTitle, within: 6))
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
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launch()
        let workingTile = button("library-board-\(working)")
        let restoredTile = button("library-board-\(toRemove)")
        XCTAssertTrue(workingTile.wait(for: \.isSelected, toEqual: true, timeout: 12))
        XCTAssertTrue(restoredTile.becomesHittable(within: 12))
        XCTAssertFalse(restoredTile.isSelected)
        XCTAssertFalse(button("library-board-\(staysRemoved)").exists)
        // After verifying the restored selection, take the explicit Settings
        // route to distinguish restoring to the shelf from opening a notebook.
        tap(workingTile)
        XCTAssertEqual(try currentID(), working)
        ink(1)
        openBoards()
        reveal(otherRestore)
        XCTAssertTrue(otherRestore.hasValue(archivedTitle, within: 6))
        XCTAssertFalse(restore.exists)
        let openRestored = button("settings-open-\(toRemove)")
        reveal(openRestored, towardTop: true)
        tap(openRestored)
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        XCTAssertEqual(try currentID(), toRemove)
        ink(2)
    }
}
