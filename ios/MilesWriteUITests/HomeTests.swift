import XCTest

final class HomeTests: XCTestCase {
    @MainActor
    func testNativeDemoAndOpenLocalBoard() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.appears(within: 15))
        XCTAssertTrue(app.buttons["library-search"].firstMatch.exists)
        XCTAssertTrue(app.buttons["library-settings"].firstMatch.exists)
        XCTAssertTrue(app.buttons["library-account"].firstMatch.exists)
        XCTAssertFalse(app.buttons["home-google"].firstMatch.exists)
        // The document preview and title open the note. Its separate menu
        // must remain discoverable and tappable without opening the canvas.
        let board = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-")).firstMatch
        XCTAssertTrue(board.becomesHittable(within: 6))
        let id = String(board.identifier.dropFirst("library-board-".count))
        let more = app.buttons["library-category-\(id)"].firstMatch
        XCTAssertTrue(more.isHittable)
        XCTAssertGreaterThanOrEqual(more.frame.height, 44)
        more.tap()
        let rename = app.buttons["重命名"].firstMatch
        XCTAssertTrue(rename.appears(within: 5))
        rename.tap()
        let cancel = app.alerts.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.appears(within: 5))
        cancel.tap()
        XCTAssertTrue(board.becomesHittable(within: 5))
        attachPreview(app, "Personal shelf")
        app.buttons["library-account"].firstMatch.tap()
        let close = app.buttons["settings-close"].firstMatch
        XCTAssertTrue(close.appears(within: 10))
        XCTAssertTrue(app.buttons["settings-sign-in"].firstMatch.appears(within: 10))
        attachPreview(app, "Account in settings")
        close.tap()
        XCTAssertTrue(create.becomesHittable(within: 6))
        let intro = app.buttons["library-intro"].firstMatch
        XCTAssertTrue(intro.appears(within: 5))
        intro.tap()
        let start = app.buttons["home-start"].firstMatch
        XCTAssertTrue(start.appears(within: 15))
        XCTAssertTrue(start.becomesHittable(within: 5))
        XCTAssertTrue(app.buttons["home-google"].firstMatch.exists)
        let demo = app.descendants(matching: .any)["home-demo"].firstMatch
        XCTAssertTrue(demo.appears(within: 5))
        XCTAssertGreaterThan(demo.frame.width, 250)
        XCTAssertGreaterThan(demo.frame.height, 300)
        attachPreview(app, "Home intro")

        let seeded = try XCTUnwrap(Int(demo.value as? String ?? ""))
        XCTAssertGreaterThan(seeded, 0)
        let from = demo.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.52))
        let to = demo.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.72))
        from.press(forDuration: 0.10, thenDragTo: to)
        XCTAssertTrue(demo.hasValue(String(seeded + 1), within: 5))
        attachPreview(app, "Home handwriting")
        start.tap()

        let pencil = app.buttons["tool-pencil"].firstMatch
        XCTAssertTrue(pencil.appears(within: 10))
        XCTAssertTrue(pencil.becomesHittable(within: 5))
        XCTAssertFalse(start.exists)
        let microphone = app.buttons["record-audio"].firstMatch
        XCTAssertTrue(microphone.appears(within: 5))
        XCTAssertGreaterThanOrEqual(pencil.frame.height, 44)
        XCTAssertGreaterThanOrEqual(microphone.frame.height, 44)
        XCTAssertEqual(pencil.frame.midX, microphone.frame.midX, accuracy: 2)
        XCTAssertFalse(app.buttons["view-zoom"].firstMatch.frame.intersects(app.buttons["redo-action"].firstMatch.frame))
        attachPreview(app, "Home to local canvas")
        app.buttons["go-home"].firstMatch.tap()
        XCTAssertTrue(create.becomesHittable(within: 8))
        create.tap()
        XCTAssertTrue(app.scrollViews["writing-surface"].firstMatch.hasValue("0", within: 8))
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
            XCTAssertTrue(create.becomesHittable(within: 12))
            let existing = boards.allElementsBoundByIndex.map(\.identifier)
            create.tap()
            let home = app.buttons["go-home"].firstMatch
            XCTAssertTrue(home.becomesHittable(within: 10))
            home.tap()
            let newIdentifier = NSPredicate(format: "NOT (identifier IN %@)", argumentArray: [existing as NSArray])
            let created = boards.matching(newIdentifier).firstMatch
            XCTAssertTrue(created.becomesHittable(within: 10))
            let id = String(created.identifier.dropFirst(prefix.count))
            _ = try XCTUnwrap(UUID(uuidString: id))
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
        do { id = try createNotebook(); newerID = try createNotebook() }
        catch { XCTFail("Expected two synthetic notebooks with independent identities: \(error)"); return }
        XCTAssertNotEqual(id, newerID)
        let original = app.buttons[prefix + id].firstMatch

        requestRemoval(id)
        let cancel = app.alerts.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.becomesHittable(within: 5))
        cancel.tap()
        XCTAssertTrue(original.becomesHittable(within: 5))
        requestRemoval(id)
        confirmRemoval(id)
        requestRemoval(newerID)
        confirmRemoval(newerID)

        app.terminate()
        app.launch()
        let removed = app.buttons["library-recently-removed"].firstMatch
        XCTAssertTrue(removed.becomesHittable(within: 12))
        XCTAssertFalse(original.exists)
        removed.tap()
        let restore = app.buttons["library-restore-\(id)"].firstMatch
        let restoreNewer = app.buttons["library-restore-\(newerID)"].firstMatch
        XCTAssertTrue(restore.becomesHittable(within: 8))
        let dismiss = app.buttons["library-recovery-close"].firstMatch
        XCTAssertTrue(dismiss.becomesHittable(within: 5))
        dismiss.tap()
        XCTAssertTrue(removed.becomesHittable(within: 5))
        XCTAssertFalse(original.exists)
        removed.tap()

        // The last removed notebook is a different identity. Restoring this
        // row must not pick that newer notebook as an implicit default.
        XCTAssertTrue(restoreNewer.appears(within: 5))
        XCTAssertTrue(restore.becomesHittable(within: 8))
        restore.tap()
        XCTAssertTrue(original.becomesHittable(within: 10))
        XCTAssertTrue(create.isHittable, "Restoring does not enter the notebook.")
        XCTAssertFalse(app.buttons[prefix + newerID].firstMatch.exists)

        // Leave both synthetic fixtures reactivated for other shelf tests.
        removed.tap()
        XCTAssertTrue(restoreNewer.becomesHittable(within: 8))
        restoreNewer.tap()
        XCTAssertTrue(app.buttons[prefix + newerID].firstMatch.becomesHittable(within: 8))
    }

    @MainActor
    func testQuestionBoardEntryAndPersistence() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let entry = app.buttons["library-questions"].firstMatch
        XCTAssertTrue(entry.appears(within: 12))
        entry.tap()
        let add = app.buttons["questions-add"].firstMatch
        XCTAssertTrue(add.becomesHittable(within: 10))
        // A previous review may have left the persisted question board in grid mode.
        let handwriting = app.buttons["手写画板"].firstMatch
        if handwriting.exists {
            XCTAssertTrue(handwriting.becomesHittable(within: 5))
            handwriting.tap()
            XCTAssertTrue(app.buttons["紧凑网格"].firstMatch.becomesHittable(within: 5))
        }
        attachPreview(app, "Question board start")
        add.tap()
        let field = app.descendants(matching: .any)["questions-prompt"].firstMatch
        XCTAssertTrue(field.appears(within: 8))
        field.tap()
        let question = "Solve \(Int.random(in: 100000...999999))x + 5 = 17"
        field.typeText(question)
        app.buttons["questions-save"].firstMatch.tap()
        let close = app.buttons["questions-close"].firstMatch
        XCTAssertTrue(close.becomesHittable(within: 8))
        let next = app.buttons["questions-待作答"].firstMatch
        XCTAssertTrue(next.appears(within: 5))
        next.tap()
        let finger = app.buttons["questions-finger"].firstMatch
        XCTAssertTrue(finger.becomesHittable(within: 6))
        XCTAssertGreaterThan(finger.frame.midY, app.frame.height * 0.85)
        attachPreview(app, "Question selected")
        let pen = app.buttons["questions-tool-pencil"].firstMatch
        let marker = app.buttons["questions-tool-marker"].firstMatch
        let eraser = app.buttons["questions-tool-eraser"].firstMatch
        let move = app.buttons["questions-tool-select"].firstMatch
        let tools = [pen, marker, eraser, move]

        func choose(_ tool: XCUIElement) {
            XCTAssertTrue(tool.becomesHittable(within: 6))
            if !tool.isSelected { tool.tap() }
            XCTAssertTrue(tool.wait(for: \.isSelected, toEqual: true, timeout: 5))
            XCTAssertTrue(tools.allSatisfy(\.exists))
            XCTAssertEqual(tools.filter(\.isSelected).map(\.identifier), [tool.identifier])
        }
        choose(pen)
        choose(eraser)
        choose(marker)
        choose(move)
        choose(pen)
        let fingerBeforePalette = finger.isSelected
        pen.tap()
        let paletteFinger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(paletteFinger.becomesHittable(within: 6), "Tapping the selected pen still opens its native palette.")
        XCTAssertEqual(paletteFinger.value as? String, fingerBeforePalette ? "1" : "0")
        // Tap the native switch thumb, not the center of its labelled accessibility row.
        paletteFinger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap()
        XCTAssertTrue(paletteFinger.waitForNonExistence(timeout: 6))
        XCTAssertTrue(finger.wait(for: \.isSelected, toEqual: !fingerBeforePalette, timeout: 5))
        XCTAssertEqual(tools.filter(\.isSelected).map(\.identifier), [pen.identifier],
                       "Finger drawing is a separate option; toggling it does not change the selected tool.")
        if !finger.isSelected { finger.tap() }
        let surface = app.scrollViews["writing-surface"].firstMatch
        XCTAssertTrue(surface.appears(within: 6))
        let initial = try XCTUnwrap(Int(surface.value as? String ?? ""))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.69))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.63, dy: 0.72))
        start.press(forDuration: 0.08, thenDragTo: end)
        let undo = app.buttons["questions-undo"].firstMatch
        let redo = app.buttons["questions-redo"].firstMatch
        XCTAssertTrue(undo.becomesEnabled(within: 5))
        XCTAssertTrue(surface.hasValue(String(initial + 1), within: 5))
        undo.tap()
        XCTAssertTrue(surface.hasValue(String(initial), within: 5))
        XCTAssertTrue(redo.becomesEnabled(within: 5))
        redo.tap()
        XCTAssertTrue(undo.becomesEnabled(within: 5))
        XCTAssertTrue(surface.hasValue(String(initial + 1), within: 5))
        finger.tap()
        attachPreview(app, "Question board")
        close.tap()
        XCTAssertTrue(entry.becomesHittable(within: 8))
        entry.tap()
        let search = app.buttons["questions-index"].firstMatch
        XCTAssertTrue(search.becomesHittable(within: 10))
        search.tap()
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", question)).firstMatch
        XCTAssertTrue(saved.becomesHittable(within: 8))
        attachPreview(app, "Question index")
        saved.tap()
        XCTAssertTrue(finger.becomesHittable(within: 6))
        XCTAssertTrue(surface.hasValue(String(initial + 1), within: 6))
        if !finger.isSelected { finger.tap() }
        app.coordinate(withNormalizedOffset: .init(dx: 0.38, dy: 0.77)).press(forDuration: 0.08,
            thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.63, dy: 0.78)))
        XCTAssertTrue(surface.hasValue(String(initial + 2), within: 5))
        finger.tap()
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

// XCTest's first polling interval can cost a second even for a visible control.
// Probe positive states immediately, then let XCTest synchronize transitions.
// Keep disappearance checks and gesture completion waits independent.
extension XCUIElement {
    @MainActor
    func hasValue(_ expected: String, within timeout: TimeInterval) -> Bool {
        if exists, value as? String == expected { return true }
        let check = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: self)
        return XCTWaiter.wait(for: [check], timeout: timeout) == .completed
    }

    @MainActor
    func appears(within timeout: TimeInterval) -> Bool {
        exists || waitForExistence(timeout: timeout)
    }

    @MainActor
    func becomesHittable(within timeout: TimeInterval) -> Bool {
        (exists && isHittable) || wait(for: \.isHittable, toEqual: true, timeout: timeout)
    }

    @MainActor
    func becomesEnabled(within timeout: TimeInterval) -> Bool {
        (exists && isEnabled) || wait(for: \.isEnabled, toEqual: true, timeout: timeout)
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

extension HomeTests {
    @MainActor
    func testSavedTwoPageGuestNotebookOffersReadOnlyReferenceAfterRelaunch() throws {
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
            "note-add-following-page", "加一页同样的纸")).firstMatch
        XCTAssertTrue(addPage.wait(for: \.isHittable, toEqual: true, timeout: 6))
        addPage.tap()
        typeInPage(2, second)
        app.buttons["go-home"].firstMatch.tap()
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let added = shelfIDs().subtracting(originalIDs)
        XCTAssertEqual(added.count, 1)
        let card = try XCTUnwrap(added.first)
        let menu = app.buttons["library-category-" + card.dropFirst("library-board-".count)].firstMatch

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons[card].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(menu.wait(for: \.isHittable, toEqual: true, timeout: 8))
        menu.tap()
        let open = app.buttons["在新窗口只读对照"].firstMatch
        XCTAssertTrue(open.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(open.isEnabled)
    }
}

extension HomeTests {
    @MainActor
    func testUnratedReviewCardRestoresNativeTextAndInkAfterCloseAndColdLaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        let question = "Review \(Int.random(in: 100000...999999)): 7 plus 11"
        let answer = "1"
        let finalAnswer = "18"
        let entry = app.buttons["library-questions"].firstMatch
        let add = app.buttons["questions-add"].firstMatch
        let reviewText = app.textViews["question-review-attempt"].firstMatch
        let scratch = app.descendants(matching: .any)["question-review-scratch"].firstMatch
        let reveal = app.buttons["question-reveal"].firstMatch
        let reviewForm = app.collectionViews.firstMatch
        let reviewHeader = app.navigationBars["待作答"].firstMatch

        func openBoard() {
            XCTAssertTrue(entry.becomesHittable(within: 12))
            entry.tap()
            XCTAssertTrue(add.becomesHittable(within: 10))
        }

        func openExactCard() {
            let grid = app.buttons["紧凑网格"].firstMatch
            if grid.exists && grid.isHittable { grid.tap() }
            let item = app.buttons[question].firstMatch
            XCTAssertTrue(item.becomesHittable(within: 8))
            item.tap()
            XCTAssertTrue(reviewText.becomesEnabled(within: 8))
            XCTAssertEqual(app.collectionViews.count, 1)
            XCTAssertTrue(reviewForm.textViews["question-review-attempt"].exists)
        }

        func isVisibleInReview(_ element: XCUIElement, interactive: Bool = true) -> Bool {
            guard element.exists, !interactive || element.isHittable else { return false }
            let frame = element.frame
            let center = CGPoint(x: frame.midX, y: frame.midY)
            return reviewForm.frame.contains(center) && center.y >= reviewHeader.frame.maxY
        }

        func scrollReview(towardBottom: Bool) {
            XCTAssertTrue(reviewForm.exists)
            XCTAssertTrue(reviewHeader.exists)
            let gutter: CGFloat = 0.026
            if scratch.exists {
                let frame = reviewForm.frame
                XCTAssertLessThan(frame.minX + frame.width * gutter, scratch.frame.minX,
                                  "Scroll beside PencilKit; touching its canvas would add ink")
            }
            let upper = reviewForm.coordinate(withNormalizedOffset: CGVector(dx: gutter, dy: 0.23))
            let lower = reviewForm.coordinate(withNormalizedOffset: CGVector(dx: gutter, dy: 0.79))
            if towardBottom { lower.press(forDuration: 0.05, thenDragTo: upper) }
            else { upper.press(forDuration: 0.05, thenDragTo: lower) }
        }

        func showUnrevealedAnswer() {
            // A visible, hittable button has already satisfied both checks.
            if isVisibleInReview(reveal) { return }
            scrollReview(towardBottom: true)
            XCTAssertTrue(reveal.becomesHittable(within: 6))
            XCTAssertTrue(isVisibleInReview(reveal), "The reveal button belongs to this visible review form")
        }

        // Use the real software keyboard. The simulator exposes this UIKit
        // TextView as focused but XCTest's TextView.typeText cannot route to it.
        func enterReviewDigit(_ digit: String, expecting value: String) {
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.appears(within: 5))
            let key = keyboard.keys[digit].firstMatch
            if !key.isHittable {
                let numbers = keyboard.keys["more"].firstMatch
                XCTAssertTrue(numbers.becomesHittable(within: 4))
                numbers.tap()
            }
            XCTAssertTrue(key.becomesHittable(within: 5))
            key.tap()
            XCTAssertTrue(reviewText.hasValue(value, within: 5), "The actual card answer must receive the key")
        }

        func hideReviewKeyboard() {
            let keyboard = app.keyboards.firstMatch
            guard keyboard.exists else { return }
            let hide = keyboard.buttons["隐藏键盘"].firstMatch
            XCTAssertTrue(hide.becomesHittable(within: 5))
            hide.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        }

        app.launch()
        openBoard()
        add.tap()
        let prompt = app.descendants(matching: .any)["questions-prompt"].firstMatch
        XCTAssertTrue(prompt.becomesHittable(within: 8))
        prompt.tap()
        prompt.typeText(question)
        app.buttons["questions-save"].firstMatch.tap()
        XCTAssertTrue(add.becomesHittable(within: 8))
        openExactCard()

        XCTAssertTrue(reviewText.becomesHittable(within: 6))
        reviewText.tap()
        enterReviewDigit("1", expecting: answer)
        hideReviewKeyboard()
        if !scratch.isHittable || scratch.frame.maxY > app.frame.maxY { app.swipeUp() }
        XCTAssertTrue(scratch.becomesHittable(within: 8))
        XCTAssertTrue(scratch.hasValue("0", within: 4))
        scratch.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.40)).press(forDuration: 0.08,
            thenDragTo: scratch.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.55)))
        XCTAssertTrue(scratch.hasValue("1", within: 5))
        showUnrevealedAnswer()
        let saved = app.staticTexts["question-review-draft-saved"].firstMatch
        XCTAssertTrue(saved.appears(within: 8))
        XCTAssertTrue(isVisibleInReview(saved, interactive: false), "The saved receipt must be present in the visible form")

        let close = app.buttons["question-review-close"].firstMatch
        // Make an unsynced final change, then close via the regular button.
        // Do not wait for the autosave indicator or seed storage.
        if !isVisibleInReview(reviewText) {
            scrollReview(towardBottom: false)
            XCTAssertTrue(reviewText.becomesHittable(within: 6))
            XCTAssertTrue(isVisibleInReview(reviewText))
        }
        XCTAssertTrue(scratch.hasValue("1", within: 5), "The form scroll must not add another stroke")
        reviewText.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.30)).tap()
        enterReviewDigit("8", expecting: finalAnswer)
        hideReviewKeyboard()
        XCTAssertTrue(scratch.becomesHittable(within: 8))
        scratch.coordinate(withNormalizedOffset: CGVector(dx: 0.22, dy: 0.64)).press(forDuration: 0.08,
            thenDragTo: scratch.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.69)))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 8), "The reviewed card must actually close")
        openExactCard()
        XCTAssertTrue(reviewText.hasValue(finalAnswer, within: 6))
        XCTAssertTrue(scratch.hasValue("2", within: 6))
        showUnrevealedAnswer()

        app.terminate()
        app.launch()
        openBoard()
        openExactCard()
        XCTAssertTrue(reviewText.hasValue(finalAnswer, within: 6))
        XCTAssertTrue(scratch.hasValue("2", within: 6))
        showUnrevealedAnswer()
    }
}

extension HomeTests {
    @MainActor
    func testCancellingARealPendingNotebookReturnsToShelfAndKeepsTheNextNotebook() {
        continueAfterFailure = false
        let a = UUID().uuidString, b = UUID().uuidString
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launch()

        let shelf = app.buttons["library-create"].firstMatch
        let cardA = app.buttons["library-board-" + a].firstMatch
        let cardB = app.buttons["library-board-" + b].firstMatch
        let cancel = app.buttons["cancel-opening-return-to-shelf"].firstMatch
        let home = app.buttons["go-home"].firstMatch
        let paper = app.scrollViews["writing-surface"].firstMatch
        let progress = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "正在读取当前画面")).firstMatch
        let held = app.staticTexts["opening-fixture-held"].firstMatch
        let late = app.staticTexts["opening-fixture-returned"].firstMatch

        func checkNotebook(_ id: String, strokes: Int) {
            XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertEqual(home.value as? String, id)
            XCTAssertTrue(paper.hasValue(String(strokes), within: 8))
        }

        func draw(_ y: CGFloat) {
            let from = paper.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: y))
            let to = paper.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: y + 0.04))
            from.press(forDuration: 0.08, thenDragTo: to)
        }

        XCTAssertTrue(shelf.wait(for: \.isHittable, toEqual: true, timeout: 12))
        XCTAssertTrue(cardA.isHittable)
        XCTAssertTrue(cardB.isHittable)
        cardA.tap()
        XCTAssertTrue(held.waitForExistence(timeout: 10), "Wait for the real A decode, not merely its progress UI.")
        XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(progress.exists, "The live progress surface must remain accessible.")
        let returnActions = app.buttons.matching(NSPredicate(format: "label == %@", "返回书架"))
            .allElementsBoundByIndex.filter { $0.isEnabled && $0.isHittable }
        XCTAssertEqual(returnActions.map(\.identifier), ["cancel-opening-return-to-shelf"])
        XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(cancel.frame), "The return target must be fully on screen.")
        XCTAssertFalse(late.exists)
        cancel.tap()

        XCTAssertTrue(shelf.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 6))
        XCTAssertTrue(cardB.wait(for: \.isHittable, toEqual: true, timeout: 8))
        cardB.tap()
        checkNotebook(b, strokes: 0)
        let pen = app.buttons["tool-pencil"].firstMatch
        XCTAssertTrue(pen.wait(for: \.isHittable, toEqual: true, timeout: 6))
        if !pen.isSelected { pen.tap() }
        XCTAssertTrue(pen.isSelected)
        pen.tap()
        let finger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(finger.becomesHittable(within: 6))
        if finger.value as? String == "1" { pen.tap() }
        else {
            XCTAssertEqual(finger.value as? String, "0")
            // The accessibility frame includes the label. Target the switch at its trailing edge.
            let toggle = finger.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5))
                .withOffset(.init(dx: -25, dy: 0))
            toggle.tap()
            // Only repeat a missed setup tap while the same palette is still visibly off.
            if !finger.waitForNonExistence(timeout: 1.5), finger.exists, finger.isHittable,
               finger.value as? String == "0", pen.isSelected {
                toggle.tap()
            }
        }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 5))
        draw(0.42)
        XCTAssertTrue(paper.hasValue("1", within: 6))
        XCTAssertTrue(late.waitForExistence(timeout: 10), "A's real result must return after B saves its first stroke.")
        checkNotebook(b, strokes: 1)
        draw(0.56)
        XCTAssertTrue(paper.hasValue("2", within: 6))
        home.tap()
        XCTAssertTrue(shelf.wait(for: \.isHittable, toEqual: true, timeout: 8))

        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launch()
        XCTAssertTrue(shelf.wait(for: \.isHittable, toEqual: true, timeout: 12))
        XCTAssertTrue(cardB.isSelected, "The cold bookshelf should still select B before any new tap.")
        cardB.tap()
        checkNotebook(b, strokes: 2)
        home.tap()
        XCTAssertTrue(cardA.wait(for: \.isHittable, toEqual: true, timeout: 8))
        cardA.tap()
        checkNotebook(a, strokes: 1)
        XCTAssertFalse(late.exists, "Explicitly reopening A does not rearm the temporary fixture.")
    }
}

#if DEBUG && targetEnvironment(simulator)
extension HomeTests {
    @MainActor
    func testFailedLastNotebookRemovalKeepsTheSameNoteWithoutOfferingUndo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let a = UUID().uuidString, b = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_LAST_REMOVAL_ARCHIVED"] = a
        app.launchEnvironment["MW_UI_LAST_REMOVAL_CURRENT"] = b
        app.launchEnvironment["MW_UI_LAST_REMOVAL_MODE"] = "fresh"
        app.launch()

        let shelf = app.buttons["library-create"].firstMatch
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-"))
        let current = app.buttons["library-board-\(b)"].firstMatch
        let home = app.buttons["go-home"].firstMatch
        let paper = app.scrollViews["writing-surface"].firstMatch
        let undos = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-undo-removal-"))
        let confirmation = app.alerts.containing(.button, identifier: "移除").firstMatch
        let failure = app.alerts["Goodnotebility"].firstMatch
        let sentinel = "Last notebook fixture: index write failed."

        func sameShelf() {
            XCTAssertTrue(shelf.becomesHittable(within: 12))
            XCTAssertTrue(current.becomesHittable(within: 8))
            XCTAssertEqual(cards.allElementsBoundByIndex.map(\.identifier), ["library-board-\(b)"])
            XCTAssertEqual(current.label, "Removal fixture B")
            XCTAssertTrue(current.isSelected, "The original must still be current before tapping it.")
            XCTAssertEqual(undos.count, 0, "A failed or cancelled removal must not offer Undo.")
        }

        func openOriginal() {
            current.tap()
            XCTAssertTrue(home.becomesHittable(within: 10))
            XCTAssertTrue(home.hasValue(b, within: 8))
            XCTAssertTrue(paper.hasValue("1", within: 8))
        }

        func askToRemoveOriginal() {
            let more = app.buttons["library-category-\(b)"].firstMatch
            XCTAssertTrue(more.becomesHittable(within: 5))
            more.tap()
            let remove = app.buttons["library-delete-\(b)"].firstMatch
            XCTAssertTrue(remove.becomesHittable(within: 5))
            remove.tap()
            XCTAssertTrue(confirmation.buttons["移除"].firstMatch.becomesHittable(within: 5))
        }

        sameShelf()
        openOriginal()
        home.tap()
        sameShelf()

        askToRemoveOriginal()
        let cancel = confirmation.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.becomesHittable(within: 5))
        cancel.tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        sameShelf()
        XCTAssertFalse(failure.exists)

        askToRemoveOriginal()
        confirmation.buttons["移除"].firstMatch.tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        XCTAssertTrue(failure.staticTexts[sentinel].firstMatch.appears(within: 8),
                      "Only the real archive path reaching the final index write can report this error.")
        let okay = failure.buttons["好"].firstMatch
        XCTAssertTrue(okay.becomesHittable(within: 5))
        okay.tap()
        XCTAssertTrue(failure.waitForNonExistence(timeout: 5))
        sameShelf()

        let recent = app.buttons["library-recently-removed"].firstMatch
        XCTAssertTrue(recent.becomesHittable(within: 5))
        recent.tap()
        let archived = app.buttons["library-restore-\(a)"].firstMatch
        XCTAssertTrue(archived.becomesHittable(within: 8))
        XCTAssertFalse(app.buttons["library-restore-\(b)"].firstMatch.exists)
        let close = app.buttons["library-recovery-close"].firstMatch
        XCTAssertTrue(close.becomesHittable(within: 5))
        close.tap()
        sameShelf()

        app.terminate()
        app.launchEnvironment["MW_UI_LAST_REMOVAL_MODE"] = "reopen"
        app.launch()
        sameShelf()
        XCTAssertFalse(failure.exists)
        openOriginal()
    }
}
#endif
