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
    func testFirstVisitCanSkipOrFinishWithoutAnotherPrompt() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let base = ["-AppleLanguages", "(zh-Hans)"]
        let paper = app.scrollViews["writing-surface"].firstMatch
        func writeStroke(y: CGFloat, count: Int) {
            let pencil = app.buttons["tool-pencil"].firstMatch
            XCTAssertTrue(pencil.becomesHittable(within: 8))
            if !pencil.isSelected { pencil.tap() }
            pencil.tap()
            let finger = app.switches["finger-input"].firstMatch
            XCTAssertTrue(finger.appears(within: 6))
            if finger.value as? String == "1" { pencil.tap() }
            else { finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap() }
            XCTAssertTrue(finger.waitForNonExistence(timeout: 6))
            app.coordinate(withNormalizedOffset: .init(dx: 0.38, dy: y)).press(forDuration: 0.10,
                thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.55, dy: y + 0.07)))
            XCTAssertTrue(paper.hasValue(String(count), within: 8))
        }
        // Direct writing, deliberately skipping an opened guide, and finishing all
        // five lessons are independent first-visit paths.
        for path in ["write", "close", "finish"] {
            // Simulate a fresh, still-pending offer without deleting anybody's boards.
            app.launchArguments = base + ["--reset-tutorial-offer"]
            var writtenID: UUID?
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
                let id = app.buttons["go-home"].firstMatch.value as? String
                writtenID = try XCTUnwrap(UUID(uuidString: id ?? ""))
                XCTAssertTrue(paper.hasValue("0", within: 6))
                writeStroke(y: 0.39, count: 1)
                XCUIDevice.shared.press(.home)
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
            if let writtenID {
                let saved = app.buttons["library-board-\(writtenID)"].firstMatch
                XCTAssertTrue(saved.becomesHittable(within: 8))
                saved.tap()
                XCTAssertTrue(paper.hasValue("1", within: 8))
                writeStroke(y: 0.51, count: 2)
            }
            app.terminate()
        }
    }

    @MainActor
    func testFormulaOverwriteCanBeDismissedThenExplicitlyAccepted() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "--fixture-formula"]
        app.launch()
        func tap(_ name: String) {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.becomesHittable(within: 12), name)
            button.tap()
        }
        tap("library-create")
        tap("tool-search")
        tap("应用修改")
        let replace = app.buttons["替换公式"].firstMatch
        XCTAssertTrue(replace.becomesHittable(within: 6))
        // Regular-width iPad shows a popover and can omit the cancel row.
        let cancel = app.buttons["取消"].firstMatch
        if cancel.exists && cancel.isHittable { cancel.tap() }
        else { app.coordinate(withNormalizedOffset: .init(dx: 0.08, dy: 0.12)).tap() }
        XCTAssertTrue(replace.waitForNonExistence(timeout: 6))
        tap("应用修改")
        tap("替换公式")
        XCTAssertTrue(app.buttons["应用修改"].waitForNonExistence(timeout: 6))
        tap("chat-close")
        tap("undo-action")
        XCTAssertTrue(app.buttons["undo-action"].firstMatch.becomesEnabled(within: 6),
                      "Undoing the replacement must leave the inserted sheet")
        tap("redo-action")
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
                attachPreview(app, "Canvas assistant")
                button("chat-more").tap()
                XCTAssertTrue(button("新对话").isHittable)
                XCTAssertFalse(app.buttons["助教偏好"].exists)
                button("历史对话").tap()
                let history = app.navigationBars["历史对话"]
                XCTAssertTrue(history.appears(within: 6))
                button("完成").tap()
                XCTAssertTrue(history.waitForNonExistence(timeout: 6))
                XCTAssertFalse(app.buttons["chat-preferences"].exists)
                button("学习工具与偏好").tap()
                XCTAssertTrue(button("搜索画板").exists)
                let transcript = app.scrollViews["chat-transcript"].firstMatch
                let preferences = app.buttons["chat-preferences"].firstMatch
                for _ in 0..<5 where !preferences.isHittable && transcript.exists { transcript.swipeUp() }
                XCTAssertTrue(preferences.isHittable)
                preferences.tap()
                let sheet = app.navigationBars["助教偏好"]
                XCTAssertTrue(sheet.appears(within: 6))
                button("取消").tap()
                XCTAssertTrue(sheet.waitForNonExistence(timeout: 6))
                let shelf = app.buttons["学习工具与偏好"].firstMatch
                for _ in 0..<5 where !shelf.isHittable && transcript.exists { transcript.swipeDown() }
                XCTAssertTrue(shelf.isHittable)
                shelf.tap()
            }
            if round == 1 {
                XCTAssertTrue(app.descendants(matching: .any)["chat-scope-summary"].firstMatch.appears(within: 8))
                for manual in ["数学与经济学作图", "AI 整理草图", "AI 模型", "搜索画板", "chat-capture"] {
                    XCTAssertFalse(app.buttons[manual].firstMatch.exists, "Unexpected front-row control: \(manual)")
                }
                button("chat-more").tap()
                XCTAssertTrue(button("历史对话").isHittable)
                XCTAssertFalse(app.buttons["搜索画板"].exists)
                button("新对话").tap()
                button("chat-scope-summary").tap()
                XCTAssertTrue(app.images["chat-review-image"].firstMatch.appears(within: 8))
                button("chat-review-done").tap()
            }
            let minimize = button("chat-minimize")
            XCTAssertTrue(minimize.isHittable)
            minimize.tap()
            XCTAssertTrue(app.buttons["chat-minimize"].waitForNonExistence(timeout: 6))
            XCTAssertEqual(app.state, .runningForeground)
            button("tool-search").tap()
            XCTAssertTrue(button("chat-minimize").isHittable)
            XCTAssertTrue(app.descendants(matching: .any)["chat-scope-summary"].firstMatch.appears(within: 8))
            button("chat-close").tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(button("tool-pencil").isHittable)
    }
    @MainActor
    func testCollapsedTutorYieldsLocalInstrumentKeyOnlyWhenConversationIsIdle() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        func button(_ id: String) -> XCUIElement {
            let element = app.buttons[id].firstMatch
            XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 8))
            return element
        }
        button("library-create").tap()
        let select = button("tool-select"), pencil = button("tool-pencil")
        select.tap()
        XCTAssertTrue(select.wait(for: \.isSelected, toEqual: true, timeout: 5))
        button("tool-search").tap()
        let collapse = button("chat-minimize")
        collapse.tap()
        XCTAssertTrue(collapse.waitForNonExistence(timeout: 6))
        app.typeKey("p", modifierFlags: [])
        XCTAssertTrue(pencil.wait(for: \.isSelected, toEqual: true, timeout: 5),
                      "An idle collapsed Tutor must leave the physical-tool shortcut available on this canvas.")
        button("tool-search").tap()
        let input = app.descendants(matching: .any)["chat-input"].firstMatch
        XCTAssertTrue(input.wait(for: \.isHittable, toEqual: true, timeout: 6))
        input.tap()
        input.typeText("unsent fixture")
        button("chat-minimize").tap()
        XCTAssertTrue(collapse.waitForNonExistence(timeout: 6))
        app.typeKey("v", modifierFlags: [])
        XCTAssertTrue(pencil.isSelected)
        button("tool-search").tap()
        XCTAssertTrue(input.waitForExistence(timeout: 6))
        XCTAssertEqual(input.value as? String, "unsent fixture")
        button("chat-close").tap()
    }

}

extension SettingsNavigationTests {
    @MainActor
    func testLocalHistoryRestoresAnIndependentCopyWithoutOverwritingTheNotebook() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil,
                          "History recovery uses a synthetic notebook in a disposable iPad simulator.")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()

        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 12),
                          "Missing or obstructed control: \(control)", file: file, line: line)
            control.tap()
        }
        func button(_ identifier: String) -> XCUIElement { app.buttons[identifier].firstMatch }
        func containsText(_ fragment: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", fragment)).firstMatch
        }
        let shelf = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-"))
        let pencil = button("tool-pencil"), accounts = button("settings-page-person")
        let history = app.navigationBars["历史版本"].firstMatch
        let surface = app.descendants(matching: .any)["writing-surface"].firstMatch
        func ink(_ count: Int, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(surface.hasValue(String(count), within: 10),
                           "Expected \(count) stored pencil strokes.", file: file, line: line)
        }
        func draw(from start: CGVector, to end: CGVector) {
            app.coordinate(withNormalizedOffset: start).press(forDuration: 0.10,
                thenDragTo: app.coordinate(withNormalizedOffset: end))
        }
        func openHistory() {
            tap(button("tool-settings"))
            if !accounts.isHittable {
                let horizontal = app.scrollViews.containing(.button, identifier: "settings-page-pencil.tip").firstMatch
                for _ in 0..<4 where horizontal.exists && !accounts.isHittable { horizontal.swipeLeft() }
            }
            tap(accounts)
            let entry = button("board-history")
            let content = app.scrollViews.containing(.switch, identifier: "icloud-auto-backup").firstMatch
            for _ in 0..<2 where content.exists && !entry.isHittable { content.swipeUp() }
            tap(entry)
            XCTAssertTrue(history.appears(within: 10))
        }
        func closeHistoryAndSettings() {
            tap(history.buttons["完成"].firstMatch)
            XCTAssertTrue(history.waitForNonExistence(timeout: 8))
            tap(button("settings-close"))
            XCTAssertTrue(pencil.becomesHittable(within: 10))
        }

        tap(button("library-create"))
        ink(0)
        tap(button("note-title"))
        let rename = app.alerts["重命名画板"].firstMatch
        let name = rename.textFields.firstMatch, suffix = "F24-" + String(UUID().uuidString.prefix(12))
        tap(name); name.typeText(suffix)
        let title = try XCTUnwrap(name.value as? String)
        XCTAssertTrue(title.contains(suffix))
        tap(rename.buttons["保存"].firstMatch)

        // Follow the same finger-input interaction used by the writing tests.
        XCTAssertTrue(pencil.becomesHittable(within: 10))
        if !pencil.isSelected { tap(pencil) }
        tap(pencil)
        let finger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(finger.appears(within: 8))
        if finger.value as? String == "1" { tap(pencil) }
        else { finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap() }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 6))
        draw(from: .init(dx: 0.38, dy: 0.39), to: .init(dx: 0.55, dy: 0.46))
        ink(1)

        let manual = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier CONTAINS %@",
                                                        "history-version-", "_manual_"))
        openHistory()
        // Finishing the first stroke can already create an automatic version.
        // Require a loaded history (not an error) without assuming it is empty.
        let listing = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR label CONTAINS %@",
                                                     "尚无历史版本", "这本笔记的版本文件合计")).firstMatch
        XCTAssertTrue(listing.appears(within: 8))
        XCTAssertEqual(manual.count, 0)
        XCTAssertFalse(app.buttons["history-list-retry"].exists)
        tap(button("保存当前版本"))
        XCTAssertTrue(app.staticTexts["当前版本已保存在本机。"].firstMatch.appears(within: 8))
        XCTAssertTrue(containsText("这本笔记的版本文件合计").appears(within: 8))
        XCTAssertTrue(containsText("手动 1 个").appears(within: 8))
        XCTAssertFalse(app.staticTexts["尚无历史版本"].exists)
        closeHistoryAndSettings()

        draw(from: .init(dx: 0.38, dy: 0.51), to: .init(dx: 0.55, dy: 0.58))
        ink(2)
        openHistory()
        XCTAssertTrue(manual.firstMatch.appears(within: 8))
        XCTAssertEqual(manual.count, 1, "Only the intentionally created manual snapshot should be offered.")
        tap(manual.firstMatch)
        let preview = app.navigationBars["版本预览"].firstMatch
        XCTAssertTrue(preview.appears(within: 8))
        let restore = preview.buttons["history-preview-restore"].firstMatch
        XCTAssertTrue(restore.becomesEnabled(within: 12))
        tap(restore)
        XCTAssertTrue(containsText("另存到当前空间？").appears(within: 8))
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@",
                                                         "恢复为本机副本", "history-preview-restore")).firstMatch
        tap(confirm)
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8))
        XCTAssertTrue(containsText("已另存为本机恢复副本。当前画板保持不变。").appears(within: 8))
        closeHistoryAndSettings()
        ink(2) // Restore must not replace or switch the visible original.
        tap(button("go-home"))

        let original = shelf.matching(NSPredicate(format: "label == %@", title)).firstMatch
        let copy = shelf.matching(NSPredicate(format: "label == %@", "恢复副本 · " + title)).firstMatch
        XCTAssertTrue(original.appears(within: 10))
        let originalID = original.identifier
        // The restored copy is appended, not moved into the current notebook's
        // slot. Reveal that exact tile even after other UI tests add notebooks.
        let grid = app.scrollViews.containing(.button, identifier: "library-create").firstMatch
        func reveal(_ tile: XCUIElement, towardEnd: Bool, file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0..<6 where !tile.isHittable && grid.isHittable {
                if towardEnd { grid.swipeUp() } else { grid.swipeDown() }
            }
            XCTAssertTrue(tile.becomesHittable(within: 10),
                          "The named notebook did not appear in the shelf.", file: file, line: line)
        }
        reveal(copy, towardEnd: true)
        let copyID = copy.identifier
        XCTAssertNotEqual(originalID, copyID)

        // Reopen through the normal shelf after termination; these are persisted
        // notebook contents, not a rendered preview or a shared drawing object.
        app.terminate()
        app.launch()
        XCTAssertTrue(button("library-create").appears(within: 15))
        reveal(button(copyID), towardEnd: true)
        tap(button(copyID)); ink(1)
        tap(button("go-home"))
        reveal(button(originalID), towardEnd: false)
        tap(button(originalID)); ink(2)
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
        // Delete the exact synthetic draft; software-keyboard simulators may not deliver Command-A.
        let draft = "Search the web for study tips for revision"
        input.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: draft.count))
        input.typeText("Explain fractions")
        XCTAssertEqual(input.value as? String, "Explain fractions")
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8))
        XCTAssertTrue(send.isEnabled)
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

extension SettingsNavigationTests {
    @MainActor
    func testWideShelfDistinguishesSameNameCategoriesAcrossColdLaunch() throws {
        continueAfterFailure = false
        let a = UUID().uuidString, b = UUID().uuidString
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        // Reuse the isolated two-notebook store. In the first launch only
        // mutate categories on the shelf. On reopen the hold is never armed.
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launch()

        let create = app.buttons["library-create"].firstMatch
        let sidebarHeading = app.staticTexts["Board Category"].firstMatch
        let all = app.buttons["All"].firstMatch
        let name = "Uncategorized"
        let customName = "\(name), Custom"
        let systemName = "\(name), System"
        let custom = app.buttons[customName].firstMatch
        let system = app.buttons[systemName].firstMatch
        let boardPrefix = "library-board-"
        let starterCategory = "Fixture Shelf Starter"
        let boardA = app.buttons[boardPrefix + a].firstMatch
        let boardB = app.buttons[boardPrefix + b].firstMatch
        let home = app.buttons["go-home"].firstMatch
        let paper = app.scrollViews["writing-surface"].firstMatch

        func tap(_ item: XCUIElement, timeout: TimeInterval = 8) {
            XCTAssertTrue(item.becomesHittable(within: timeout))
            item.tap()
        }
        func checkWideShelf() {
            XCTAssertTrue(create.becomesHittable(within: 12))
            XCTAssertTrue(sidebarHeading.exists, "This heading is in the wide sidebar only.")
            XCTAssertLessThan(sidebarHeading.frame.maxX, create.frame.minX)
        }

        func visibleCards() -> [XCUIElement] {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-"))
                .allElementsBoundByIndex
        }
        func isolatedStarterID() throws -> String? {
            XCTAssertTrue(boardA.becomesHittable(within: 8))
            XCTAssertTrue(boardB.becomesHittable(within: 8))
            let cards = visibleCards()
            let known = [boardPrefix + a, boardPrefix + b]
            let extra = cards.filter { !known.contains($0.identifier) }
            guard cards.count == 3, extra.count == 1, let starter = extra.first,
                  starter.label == "Board 1" else {
                XCTFail("Expected only the two fresh fixture notes and their own default starter.")
                return nil
            }
            let id = String(starter.identifier.dropFirst(boardPrefix.count))
            XCTAssertEqual(try XCTUnwrap(UUID(uuidString: id)).uuidString, id)
            return id
        }
        func checkAllFixtureCards(starter id: String) {
            for item in [boardA, boardB, app.buttons[boardPrefix + id].firstMatch] {
                XCTAssertTrue(item.becomesHittable(within: 8))
            }
            let cards = visibleCards()
            XCTAssertEqual(cards.count, 3)
            XCTAssertEqual(Set(cards.map(\.identifier)), [boardPrefix + a, boardPrefix + b, boardPrefix + id])
        }
        func enterNewCategory(for id: String, name: String, action: String) {
            tap(app.buttons["library-category-" + id].firstMatch)
            tap(app.buttons["New Category"].firstMatch)
            let prompt = app.alerts["Board Category"].firstMatch
            let input = prompt.textFields.firstMatch
            tap(input)
            input.typeText(name)
            XCTAssertEqual(input.value as? String, name)
            tap(prompt.buttons[action].firstMatch)
            XCTAssertTrue(prompt.waitForNonExistence(timeout: 8))
        }
        func checkStarterCategory(only id: String) {
            let row = app.buttons[starterCategory].firstMatch
            tap(row)
            XCTAssertTrue(row.isSelected || row.wait(for: \.isSelected, toEqual: true, timeout: 8))
            XCTAssertEqual(row.value as? String, "1")
            XCTAssertTrue(app.buttons[boardPrefix + id].firstMatch.becomesHittable(within: 8))
            XCTAssertEqual(visibleCards().map(\.identifier), [boardPrefix + id])
            tap(all)
            checkAllFixtureCards(starter: id)
        }
        func checkBothSources() {
            for (label, item) in [(customName, custom), (systemName, system)] {
                XCTAssertTrue(item.becomesHittable(within: 8))
                XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", label)).count, 1)
                XCTAssertEqual(item.value as? String, "1")
                XCTAssertLessThan(item.frame.maxX, create.frame.minX, "This is a sidebar row, not a narrow filter chip.")
            }
        }
        func select(_ row: XCUIElement, other: XCUIElement, label: String,
                    shown: XCUIElement, hidden: XCUIElement) {
            tap(row)
            XCTAssertTrue(row.isSelected || row.wait(for: \.isSelected, toEqual: true, timeout: 8))
            XCTAssertFalse(other.isSelected)
            XCTAssertTrue(shown.becomesHittable(within: 8))
            XCTAssertTrue(hidden.waitForNonExistence(timeout: 8))
            XCTAssertEqual(visibleCards().map(\.identifier), [shown.identifier])
            let titles = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label))
            let sidebarEdge = row.frame.maxX
            let window = app.windows.firstMatch.frame
            let title = titles.allElementsBoundByIndex.first { element in
                let frame = element.frame
                return frame.minX > sidebarEdge && !frame.isEmpty && window.contains(frame)
            }
            XCTAssertNotNil(title, "The selected source must also be visible in the shelf heading.")
        }
        func openAndCheck(_ board: XCUIElement, id: String, ink: String) {
            tap(board)
            XCTAssertTrue(home.becomesHittable(within: 10))
            XCTAssertEqual(home.value as? String, id)
            XCTAssertTrue(paper.hasValue(ink, within: 10))
            tap(home)
            checkWideShelf()
        }

        checkWideShelf()
        tap(all)
        guard let starterID = try isolatedStarterID() else { return }
        // Keep the automatically seeded synthetic note intact, but outside
        // both groups whose one-notebook counts this test compares.
        enterNewCategory(for: starterID, name: starterCategory, action: "Save")
        checkStarterCategory(only: starterID)
        enterNewCategory(for: a, name: name, action: "Cancel")
        XCTAssertFalse(custom.exists)
        XCTAssertFalse(system.exists)
        checkAllFixtureCards(starter: starterID)
        enterNewCategory(for: a, name: name, action: "Save")
        checkBothSources()
        select(custom, other: system, label: customName, shown: boardA, hidden: boardB)
        select(system, other: custom, label: systemName, shown: boardB, hidden: boardA)

        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launch()
        checkWideShelf()
        tap(all)
        checkAllFixtureCards(starter: starterID)
        checkStarterCategory(only: starterID)
        checkBothSources()
        select(custom, other: system, label: customName, shown: boardA, hidden: boardB)
        openAndCheck(boardA, id: a, ink: "1")
        select(system, other: custom, label: systemName, shown: boardB, hidden: boardA)
        openAndCheck(boardB, id: b, ink: "0")
    }
}
