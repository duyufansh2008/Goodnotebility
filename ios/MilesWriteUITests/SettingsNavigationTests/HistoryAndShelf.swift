import XCTest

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
            let horizontal = app.scrollViews.containing(.button, identifier: "settings-page-pencil.tip").firstMatch
            for _ in 0..<4 {
                if accounts.isHittable { break }
                if horizontal.exists { horizontal.swipeLeft() }
            }
            tap(accounts)
            let entry = button("board-history")
            let content = app.scrollViews.containing(.switch, identifier: "icloud-auto-backup").firstMatch
            for _ in 0..<2 {
                if entry.isHittable { break }
                if content.exists { content.swipeUp() }
            }
            tap(entry)
            XCTAssertTrue(history.appears(within: 10))
        }
        func closeHistoryAndSettings() {
            tap(history.buttons["完成"].firstMatch)
            XCTAssertTrue(history.disappearsAfterInteraction(within: 8))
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

        tap(button("board-picker"))
        tap(button("notebook-local-history"))
        XCTAssertTrue(history.appears(within: 8))
        XCTAssertTrue(manual.firstMatch.appears(within: 8))
        tap(history.buttons["完成"].firstMatch)
        XCTAssertTrue(history.disappearsAfterInteraction(within: 8))
        ink(1)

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
        XCTAssertTrue(preview.disappearsAfterInteraction(within: 8))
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
            for _ in 0..<6 {
                if tile.isHittable { break }
                guard grid.isHittable else { continue }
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
            app.dismissSoftwareKeyboard()
            XCTAssertEqual(input.value as? String, name)
            tap(prompt.buttons[action].firstMatch)
            XCTAssertTrue(prompt.disappearsAfterInteraction(within: 8))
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
