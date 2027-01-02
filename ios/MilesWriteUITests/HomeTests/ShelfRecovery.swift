import XCTest

extension HomeTests {
    @MainActor
    func testShelfRestoresTheSameNotebookFromRecentlyRemovedAfterRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        let prefix = "library-board-"
        let boards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))

        func createNotebook() throws -> String {
            XCTAssertTrue(create.becomesHittable(within: 12))
            let existing = boards.allElementsBoundByIndex.map(\.identifier)
            create.tap()
            let home = app.buttons["go-home"].firstMatch
            XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 10))
            let opened = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
            home.tap()
            // The shelf overlays the mounted editor. Verify the destination
            // and the exact notebook, independent of its background controls.
            XCTAssertTrue(create.becomesHittable(within: 10))
            let newIdentifier = NSPredicate(format: "NOT (identifier IN %@)", argumentArray: [existing as NSArray])
            let created = boards.matching(newIdentifier).firstMatch
            XCTAssertTrue(created.becomesHittable(within: 10))
            let id = String(created.identifier.dropFirst(prefix.count))
            let listed = try XCTUnwrap(UUID(uuidString: id))
            XCTAssertEqual(listed, opened)
            return id
        }

        func requestRemoval(_ id: String) {
            let more = app.buttons["library-category-\(id)"].firstMatch
            XCTAssertTrue(more.becomesHittable(within: 5))
            more.tap()
            let remove = app.buttons["library-delete-\(id)"].firstMatch
            XCTAssertTrue(remove.becomesHittable(within: 5))
            remove.tap()
        }

        func confirmRemoval(_ id: String) {
            let confirm = app.alerts.buttons["移除"].firstMatch
            XCTAssertTrue(confirm.becomesHittable(within: 5))
            confirm.tap()
            XCTAssertTrue(app.buttons[prefix + id].firstMatch.waitForNonExistence(timeout: 8))
        }

        let id: String
        let newerID: String
        let lastID: String
        do { id = try createNotebook(); newerID = try createNotebook(); lastID = try createNotebook() }
        catch { XCTFail("Expected three synthetic notebooks with independent identities: \(error)"); return }
        XCTAssertEqual(Set([id, newerID, lastID]).count, 3)
        let original = app.buttons[prefix + id].firstMatch

        requestRemoval(id)
        let cancel = app.alerts.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.becomesHittable(within: 5))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(original.becomesHittable(within: 5))
        requestRemoval(id)
        confirmRemoval(id)
        requestRemoval(newerID)
        confirmRemoval(newerID)
        requestRemoval(lastID)
        confirmRemoval(lastID)

        app.terminate()
        app.launch()
        let removed = app.buttons["library-recently-removed"].firstMatch
        XCTAssertTrue(removed.becomesHittable(within: 12))
        XCTAssertFalse(original.exists)
        removed.tap()
        let restore = app.buttons["library-restore-\(id)"].firstMatch
        let restoreNewer = app.buttons["library-restore-\(newerID)"].firstMatch
        let restoreLast = app.buttons["library-restore-\(lastID)"].firstMatch
        let continueNewer = app.buttons["library-restore-continue-\(newerID)"].firstMatch
        XCTAssertTrue(restore.becomesHittable(within: 8))
        let dismiss = app.buttons["library-recovery-close"].firstMatch
        XCTAssertTrue(dismiss.becomesHittable(within: 5))
        dismiss.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 5))
        XCTAssertTrue(removed.becomesHittable(within: 5))
        XCTAssertFalse(original.exists)
        removed.tap()

        // The last removed notebook is a different identity. Restoring this
        // row must not pick that newer notebook as an implicit default.
        XCTAssertTrue(restoreNewer.appears(within: 5))
        XCTAssertTrue(restore.becomesHittable(within: 8))
        XCTAssertEqual(restore.label, "恢复并返回书架")
        restore.tap()
        XCTAssertTrue(original.becomesHittable(within: 10))
        XCTAssertTrue(create.isHittable, "Restoring does not enter the notebook.")
        XCTAssertFalse(app.buttons[prefix + newerID].firstMatch.exists)
        XCTAssertFalse(app.buttons[prefix + lastID].firstMatch.exists)

        // The primary action above still returns to the shelf in one tap.
        // For the remaining two notebooks, the secondary action leaves the
        // same recovery page open, so the last restore needs no reentry.
        removed.tap()
        XCTAssertTrue(restoreNewer.becomesHittable(within: 8))
        XCTAssertTrue(continueNewer.becomesHittable(within: 8))
        XCTAssertEqual(continueNewer.label, "恢复并继续")
        continueNewer.tap()
        XCTAssertTrue(restoreNewer.waitForNonExistence(timeout: 8))
        XCTAssertTrue(dismiss.becomesHittable(within: 8), "Stays in recently removed")
        XCTAssertTrue(restoreLast.becomesHittable(within: 8))
        restoreLast.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons[prefix + newerID].firstMatch.becomesHittable(within: 8))
        XCTAssertTrue(app.buttons[prefix + lastID].firstMatch.becomesHittable(within: 8))
        XCTAssertTrue(create.isHittable, "No restore opens the editor")
    }

    @MainActor
    func testShelfCanUndoOnlyTheLatestRemovalInOneTapWithoutEnteringEditor() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        let prefix = "library-board-"
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        func makeNotebook() throws -> String {
            XCTAssertTrue(create.becomesHittable(within: 12))
            let old = cards.allElementsBoundByIndex.map(\.identifier)
            create.tap()
            let home = app.buttons["go-home"].firstMatch
            XCTAssertTrue(home.becomesHittable(within: 10))
            home.tap()
            let fresh = cards.matching(NSPredicate(format: "NOT (identifier IN %@)", argumentArray: [old as NSArray])).firstMatch
            XCTAssertTrue(fresh.becomesHittable(within: 10))
            let id = String(fresh.identifier.dropFirst(prefix.count))
            _ = try XCTUnwrap(UUID(uuidString: id))
            return id
        }
        func remove(_ id: String) {
            let more = app.buttons["library-category-\(id)"].firstMatch
            XCTAssertTrue(more.becomesHittable(within: 8)); more.tap()
            let remove = app.buttons["library-delete-\(id)"].firstMatch
            XCTAssertTrue(remove.becomesHittable(within: 5)); remove.tap()
            let confirm = app.alerts.buttons["移除"].firstMatch
            XCTAssertTrue(confirm.becomesHittable(within: 5)); confirm.tap()
            XCTAssertTrue(app.buttons[prefix + id].firstMatch.waitForNonExistence(timeout: 8))
        }
        let a = try makeNotebook(), b = try makeNotebook()
        XCTAssertNotEqual(a, b)
        remove(a)
        let undoA = app.buttons["library-undo-removal-\(a)"].firstMatch
        XCTAssertTrue(undoA.becomesHittable(within: 8))
        remove(b) // B is current. Replacing the canvas must not lose the shelf action.
        let undoB = app.buttons["library-undo-removal-\(b)"].firstMatch
        XCTAssertTrue(undoB.becomesHittable(within: 8))
        XCTAssertFalse(undoA.exists)
        undoB.tap()
        XCTAssertTrue(app.buttons[prefix + b].firstMatch.becomesHittable(within: 8))
        XCTAssertFalse(app.buttons[prefix + a].firstMatch.exists)
        XCTAssertFalse(undoB.exists)
        XCTAssertTrue(create.isHittable, "Undo restores to the shelf, not into the editor.")
        // Persistent recovery remains available for A; restore only our fixture.
        let recent = app.buttons["library-recently-removed"].firstMatch
        XCTAssertTrue(recent.becomesHittable(within: 8)); recent.tap()
        let restore = app.buttons["library-restore-\(a)"].firstMatch
        XCTAssertTrue(restore.becomesHittable(within: 8)); restore.tap()
        XCTAssertTrue(app.buttons[prefix + a].firstMatch.becomesHittable(within: 8))
    }

    @MainActor
    func testSavedTwoPageGuestNotebookOffersReadOnlyReferenceAfterRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_TEXT_FOCUS"] = "1"
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.becomesHittable(within: 15))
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
            XCTAssertTrue(tool.becomesHittable(within: 8))
            XCTAssertTrue(tool.becomesEnabled(within: 6))
            tool.tap()
            XCTAssertTrue(tool.wait(for: \.isSelected, toEqual: true, timeout: 6))
            let canvas = app.descendants(matching: .any)["writing-surface"].firstMatch
            XCTAssertTrue(canvas.wait(for: \.isHittable, toEqual: true, timeout: 6))
            canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32)).tap()
            let editor = app.textViews["canvas-editor"].firstMatch
            guard editor.wait(for: \.isHittable, toEqual: true, timeout: 6) else {
                let image = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
                image.name = "Paper text entry, page \(page)"
                add(image)
                XCTFail("Page \(page), selected=\(tool.isSelected), editor=\(editor.exists), keyboard=\(app.keyboards.firstMatch.exists), focus=\(canvas.label)")
                return
            }
            editor.typeText(word)
            XCTAssertEqual(editor.value as? String, word)
            let pencil = app.buttons["tool-pencil"].firstMatch
            XCTAssertTrue(pencil.becomesHittable(within: 6))
            pencil.tap()
            XCTAssertTrue(pencil.wait(for: \.isSelected, toEqual: true, timeout: 6))
            XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        }
        typeInPage(1, first)
        app.buttons["tool-file"].firstMatch.tap()
        app.buttons["页面操作"].firstMatch.tap()
        let addPage = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
            "note-add-following-page", "加一页同样的纸")).firstMatch
        XCTAssertTrue(addPage.becomesHittable(within: 6))
        addPage.tap()
        typeInPage(2, second)
        let home = app.buttons["go-home"].firstMatch
        XCTAssertTrue(home.becomesHittable(within: 6))
        let opened = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        XCTAssertTrue(app.buttons["note-page-count"].firstMatch.hasValue("第 2 页，共 2 页", within: 6))
        home.tap()
        XCTAssertTrue(create.becomesHittable(within: 10))
        let added = shelfIDs().subtracting(originalIDs)
        XCTAssertEqual(added.count, 1)
        let card = try XCTUnwrap(added.first)
        XCTAssertEqual(card, "library-board-" + opened.uuidString)
        let menu = app.buttons["library-category-" + opened.uuidString].firstMatch

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons[card].firstMatch.appears(within: 10))
        XCTAssertTrue(menu.becomesHittable(within: 8))
        menu.tap()
        let open = app.buttons["在新窗口只读对照"].firstMatch
        XCTAssertTrue(open.becomesHittable(within: 5))
        XCTAssertTrue(open.isEnabled)
    }
}
