import XCTest

extension HomeTests {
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
        app.dismissSoftwareKeyboard()
        XCTAssertTrue(field.hasValue(question, within: 5))
        let save = app.buttons["questions-save"].firstMatch
        XCTAssertTrue(save.becomesEnabled(within: 5))
        save.tap()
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
            XCTAssertTrue(tool.isSelected || tool.wait(for: \.isSelected, toEqual: true, timeout: 5))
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

        var scrolledForReceipt = false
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
            scrolledForReceipt = towardBottom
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
            // UIKit exposes the keyboard before its slide-in transition finishes.
            // Let XCTest synchronize with the first real key before changing layouts.
            if !key.isHittable {
                let numbers = keyboard.keys["more"].firstMatch
                XCTAssertTrue(numbers.wait(for: \.isHittable, toEqual: true, timeout: 4))
                numbers.tap()
            }
            XCTAssertTrue(key.wait(for: \.isHittable, toEqual: true, timeout: 5))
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
        // Return to the original editing position even when the center of
        // the text view is still hittable below the navigation bar. Otherwise
        // focusing it can move the form while the software keyboard slides in.
        if scrolledForReceipt || !isVisibleInReview(reviewText) {
            scrollReview(towardBottom: false)
        }
        XCTAssertTrue(reviewText.wait(for: \.isHittable, toEqual: true, timeout: 6))
        XCTAssertTrue(isVisibleInReview(reviewText))
        XCTAssertTrue(reviewText.hasValue(answer, within: 5))
        XCTAssertTrue(scratch.hasValue("1", within: 5), "The form scroll must not add another stroke")
        reviewText.tap()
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

        // Let the cleared draft reach disk before undoing it. A stale saved
        // snapshot must not hide a failed restoration on the next cold launch.
        let clear = app.buttons["question-review-clear-ink"].firstMatch
        let restore = app.buttons["question-review-restore-ink"].firstMatch
        XCTAssertTrue(clear.becomesHittable(within: 6))
        XCTAssertTrue(clear.isEnabled)
        clear.tap()
        XCTAssertTrue(scratch.hasValue("0", within: 6))
        XCTAssertTrue(restore.becomesHittable(within: 6))
        XCTAssertTrue(saved.hasValue("no-ink", within: 8))
        restore.tap()
        XCTAssertTrue(scratch.hasValue("2", within: 6))
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5))
        XCTAssertTrue(clear.becomesHittable(within: 6))
        XCTAssertTrue(saved.hasValue("has-ink", within: 8))

        app.terminate()
        app.launch()
        openBoard()
        openExactCard()
        XCTAssertTrue(reviewText.hasValue(finalAnswer, within: 6))
        XCTAssertTrue(scratch.hasValue("2", within: 6))
        showUnrevealedAnswer()
    }
}
