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
    func testShelfRestoresTheSameNotebookFromRecentlyRemovedAfterRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        let prefix = "library-board-"
        let boards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))

        func createNotebook() throws -> String {
            XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 12))
            let existing = boards.allElementsBoundByIndex.map(\.identifier)
            create.tap()
            let home = app.buttons["go-home"].firstMatch
            XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 10))
            home.tap()
            let newIdentifier = NSPredicate(format: "NOT (identifier IN %@)", argumentArray: [existing as NSArray])
            let created = boards.matching(newIdentifier).firstMatch
            XCTAssertTrue(created.wait(for: \.isHittable, toEqual: true, timeout: 10))
            let id = String(created.identifier.dropFirst(prefix.count))
            _ = try XCTUnwrap(UUID(uuidString: id))
            return id
        }

        func requestRemoval(_ id: String) {
            let more = app.buttons["library-category-\(id)"].firstMatch
            XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 5))
            more.tap()
            let remove = app.buttons["library-delete-\(id)"].firstMatch
            XCTAssertTrue(remove.wait(for: \.isHittable, toEqual: true, timeout: 5))
            remove.tap()
        }

        func confirmRemoval(_ id: String) {
            let confirm = app.alerts.buttons["移除"].firstMatch
            XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 5))
            confirm.tap()
            XCTAssertTrue(app.buttons[prefix + id].firstMatch.waitForNonExistence(timeout: 8))
        }

        let id: String
        let newerID: String
        do { id = try createNotebook(); newerID = try createNotebook() }
        catch { XCTFail("Expected two synthetic notebooks with independent identities: \(error)"); return }
        XCTAssertNotEqual(id, newerID)
        let original = app.buttons[prefix + id].firstMatch

        requestRemoval(id)
        let cancel = app.alerts.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 5))
        cancel.tap()
        XCTAssertTrue(original.wait(for: \.isHittable, toEqual: true, timeout: 5))
        requestRemoval(id)
        confirmRemoval(id)
        requestRemoval(newerID)
        confirmRemoval(newerID)

        app.terminate()
        app.launch()
        let removed = app.buttons["library-recently-removed"].firstMatch
        XCTAssertTrue(removed.wait(for: \.isHittable, toEqual: true, timeout: 12))
        XCTAssertFalse(original.exists)
        removed.tap()
        let restore = app.buttons["library-restore-\(id)"].firstMatch
        let restoreNewer = app.buttons["library-restore-\(newerID)"].firstMatch
        XCTAssertTrue(restore.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let dismiss = app.buttons["library-recovery-close"].firstMatch
        XCTAssertTrue(dismiss.wait(for: \.isHittable, toEqual: true, timeout: 5))
        dismiss.tap()
        XCTAssertTrue(removed.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(original.exists)
        removed.tap()

        // The last removed notebook is a different identity. Restoring this
        // row must not pick that newer notebook as an implicit default.
        XCTAssertTrue(restoreNewer.waitForExistence(timeout: 5))
        XCTAssertTrue(restore.wait(for: \.isHittable, toEqual: true, timeout: 8))
        restore.tap()
        XCTAssertTrue(original.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertTrue(create.isHittable, "Restoring does not enter the notebook.")
        XCTAssertFalse(app.buttons[prefix + newerID].firstMatch.exists)

        // Leave both synthetic fixtures reactivated for other shelf tests.
        removed.tap()
        XCTAssertTrue(restoreNewer.wait(for: \.isHittable, toEqual: true, timeout: 8))
        restoreNewer.tap()
        XCTAssertTrue(app.buttons[prefix + newerID].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 8))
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
    func testShelfCanUndoOnlyTheLatestRemovalInOneTapWithoutEnteringEditor() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        let prefix = "library-board-"
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        func makeNotebook() throws -> String {
            XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 12))
            let old = cards.allElementsBoundByIndex.map(\.identifier)
            create.tap()
            let home = app.buttons["go-home"].firstMatch
            XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 10))
            home.tap()
            let fresh = cards.matching(NSPredicate(format: "NOT (identifier IN %@)", argumentArray: [old as NSArray])).firstMatch
            XCTAssertTrue(fresh.wait(for: \.isHittable, toEqual: true, timeout: 10))
            let id = String(fresh.identifier.dropFirst(prefix.count))
            _ = try XCTUnwrap(UUID(uuidString: id))
            return id
        }
        func remove(_ id: String) {
            let more = app.buttons["library-category-\(id)"].firstMatch
            XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 8)); more.tap()
            let remove = app.buttons["library-delete-\(id)"].firstMatch
            XCTAssertTrue(remove.wait(for: \.isHittable, toEqual: true, timeout: 5)); remove.tap()
            let confirm = app.alerts.buttons["移除"].firstMatch
            XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 5)); confirm.tap()
            XCTAssertTrue(app.buttons[prefix + id].firstMatch.waitForNonExistence(timeout: 8))
        }
        let a = try makeNotebook(), b = try makeNotebook()
        XCTAssertNotEqual(a, b)
        remove(a)
        let undoA = app.buttons["library-undo-removal-\(a)"].firstMatch
        XCTAssertTrue(undoA.wait(for: \.isHittable, toEqual: true, timeout: 8))
        remove(b) // B is current. Replacing the canvas must not lose the shelf action.
        let undoB = app.buttons["library-undo-removal-\(b)"].firstMatch
        XCTAssertTrue(undoB.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(undoA.exists)
        undoB.tap()
        XCTAssertTrue(app.buttons[prefix + b].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(app.buttons[prefix + a].firstMatch.exists)
        XCTAssertFalse(undoB.exists)
        XCTAssertTrue(create.isHittable, "Undo restores to the shelf, not into the editor.")
        // Persistent recovery remains available for A; restore only our fixture.
        let recent = app.buttons["library-recently-removed"].firstMatch
        XCTAssertTrue(recent.wait(for: \.isHittable, toEqual: true, timeout: 8)); recent.tap()
        let restore = app.buttons["library-restore-\(a)"].firstMatch
        XCTAssertTrue(restore.wait(for: \.isHittable, toEqual: true, timeout: 8)); restore.tap()
        XCTAssertTrue(app.buttons[prefix + a].firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 8))
    }
}
