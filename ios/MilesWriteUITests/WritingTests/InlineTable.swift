import XCTest

extension WritingTests {
    @MainActor
    func testInlineTableDoneDoesNotResurrectUndoneTableOrConsumeRedo() throws {
        continueAfterFailure = false
        let seedA = UUID(), seedB = UUID()
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = seedA.uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = seedB.uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launch()

        let home = app.buttons["go-home"].firstMatch
        let paper = app.scrollViews["writing-surface"].firstMatch
        let page = app.buttons["note-page-count"].firstMatch
        let pen = app.buttons["tool-pencil"].firstMatch
        let undo = app.buttons["undo-action"].firstMatch
        let redo = app.buttons["redo-action"].firstMatch
        let done = app.buttons["inline-sheet-done"].firstMatch
        let cancel = app.buttons["inline-sheet-cancel"].firstMatch
        let cell = app.textFields["第 1 行，第 1 列"].firstMatch
        let files = app.buttons["tool-file"].firstMatch
        let filePanel = app.descendants(matching: .any)["file-panel"].firstMatch
        let spreadsheet = filePanel.buttons.matching(NSPredicate(format: "label == %@", "下载 Excel 表格"))

        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        func showFiles() {
            tap(files)
            XCTAssertTrue(filePanel.appears(within: 6))
        }
        func openExistingTable() {
            showFiles()
            let excel = spreadsheet.firstMatch
            XCTAssertTrue(excel.appears(within: 6))
            XCTAssertEqual(spreadsheet.count, 1)
            // This is the normal document-list selection, not the Excel share.
            tap(filePanel.buttons["表格"].firstMatch)
            XCTAssertTrue(filePanel.disappearsAfterInteraction(within: 5))
            tap(app.buttons["打开或编辑"].firstMatch)
            XCTAssertTrue(done.becomesHittable(within: 6))
        }
        func replaceCell(with value: String) {
            tap(cell)
            cell.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + value)
            XCTAssertTrue(cell.hasValue(value, within: 6))
        }

        tap(app.buttons["library-create"].firstMatch)
        XCTAssertTrue(home.becomesHittable(within: 8))
        let notebookID = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        XCTAssertNotEqual(notebookID, seedA)
        XCTAssertNotEqual(notebookID, seedB)
        XCTAssertTrue(page.hasValue("第 1 页，共 2 页", within: 6))
        XCTAssertTrue(paper.hasValue("0", within: 6))
        if !pen.isSelected { tap(pen) }
        XCTAssertTrue(pen.isSelected)
        tap(pen)
        let finger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(finger.appears(within: 6))
        if finger.value as? String == "1" { tap(pen) }
        else {
            XCTAssertEqual(finger.value as? String, "0")
            finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap()
        }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 5))
        let start = paper.coordinate(withNormalizedOffset: .init(dx: 0.25, dy: 0.40))
        let end = paper.coordinate(withNormalizedOffset: .init(dx: 0.44, dy: 0.44))
        start.press(forDuration: 0.08, thenDragTo: end)
        XCTAssertTrue(paper.hasValue("1", within: 6))

        tap(app.buttons["board-picker"].firstMatch)
        tap(app.buttons["更多操作"].firstMatch)
        tap(app.buttons["添加表格"].firstMatch)
        tap(cell)
        cell.typeText("42")
        XCTAssertTrue(cell.hasValue("42", within: 6))
        tap(app.navigationBars["表格"].buttons["完成"].firstMatch)
        XCTAssertTrue(cell.disappearsAfterInteraction(within: 8))
        let edit = app.buttons["打开或编辑"].firstMatch
        tap(edit)
        XCTAssertTrue(cell.hasValue("42", within: 6))
        XCTAssertTrue(done.becomesHittable(within: 6))
        let tableID = try XCTUnwrap(UUID(uuidString: done.value as? String ?? ""))

        // The untouched editor has no keyboard focus. Use the actual desk history.
        tap(undo)
        XCTAssertTrue(redo.becomesEnabled(within: 6))
        XCTAssertTrue(edit.waitForNonExistence(timeout: 6))
        XCTAssertTrue(cell.hasValue("42", within: 6))
        tap(done)
        XCTAssertTrue(done.disappearsAfterInteraction(within: 6))
        showFiles()
        XCTAssertTrue(spreadsheet.firstMatch.waitForNonExistence(timeout: 6))
        XCTAssertFalse(filePanel.buttons["表格"].firstMatch.exists)
        tap(files)
        XCTAssertTrue(filePanel.disappearsAfterInteraction(within: 5))
        XCTAssertTrue(redo.becomesEnabled(within: 6))
        tap(redo)

        openExistingTable()
        XCTAssertEqual(done.value as? String, tableID.uuidString)
        XCTAssertTrue(cell.hasValue("42", within: 6))
        replaceCell(with: "73")
        tap(cancel)
        XCTAssertTrue(done.disappearsAfterInteraction(within: 6))
        openExistingTable()
        XCTAssertTrue(cell.hasValue("42", within: 6))
        replaceCell(with: "43")
        tap(done)
        XCTAssertTrue(done.disappearsAfterInteraction(within: 6))

        openExistingTable()
        XCTAssertEqual(done.value as? String, tableID.uuidString)
        XCTAssertTrue(cell.hasValue("43", within: 6))
        replaceCell(with: "74")
        tap(undo)
        XCTAssertTrue(redo.becomesEnabled(within: 6))
        tap(done)
        XCTAssertTrue(app.staticTexts["inline-sheet-conflict"].firstMatch.appears(within: 6))
        XCTAssertTrue(cell.hasValue("74", within: 6))
        tap(cancel)
        XCTAssertTrue(done.disappearsAfterInteraction(within: 6))
        openExistingTable()
        XCTAssertEqual(done.value as? String, tableID.uuidString)
        XCTAssertTrue(cell.hasValue("42", within: 6))
        tap(cancel)
        tap(redo)
        openExistingTable()
        XCTAssertEqual(done.value as? String, tableID.uuidString)
        XCTAssertTrue(cell.hasValue("43", within: 6))
        tap(cancel)
        tap(pen)
        XCTAssertTrue(page.hasValue("第 1 页，共 2 页", within: 6))
        XCTAssertTrue(paper.hasValue("1", within: 6))
        tap(home)
        let saved = app.buttons["library-board-\(notebookID)"].firstMatch
        XCTAssertTrue(saved.becomesHittable(within: 8))

        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launch()
        tap(saved)
        XCTAssertTrue(home.hasValue(notebookID.uuidString, within: 8))
        XCTAssertTrue(page.hasValue("第 1 页，共 2 页", within: 6))
        XCTAssertTrue(paper.hasValue("1", within: 6))
        openExistingTable()
        XCTAssertEqual(done.value as? String, tableID.uuidString)
        XCTAssertTrue(cell.hasValue("43", within: 6))
        tap(cancel)
    }
}
