import XCTest

final class HomeTests: XCTestCase {
    @MainActor
    func testNativeDemoAndOpenLocalBoard() {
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

        let from = demo.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.52))
        let to = demo.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.72))
        from.press(forDuration: 0.10, thenDragTo: to)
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
    }

    @MainActor
    func testQuestionBoardEntryAndPersistence() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let entry = app.buttons["library-questions"].firstMatch
        XCTAssertTrue(entry.appears(within: 12))
        entry.tap()
        let add = app.buttons["questions-add"].firstMatch
        XCTAssertTrue(add.becomesHittable(within: 10))
        attachPreview(app, "Question board start")
        add.tap()
        let field = app.descendants(matching: .any)["questions-prompt"].firstMatch
        XCTAssertTrue(field.appears(within: 8))
        field.tap()
        field.typeText("Solve 2x + 5 = 17")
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
        finger.tap()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.69))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.63, dy: 0.72))
        start.press(forDuration: 0.08, thenDragTo: end)
        let undo = app.buttons["questions-undo"].firstMatch
        let redo = app.buttons["questions-redo"].firstMatch
        XCTAssertTrue(undo.becomesEnabled(within: 5))
        undo.tap()
        XCTAssertTrue(redo.becomesEnabled(within: 5))
        redo.tap()
        XCTAssertTrue(undo.becomesEnabled(within: 5))
        finger.tap()
        attachPreview(app, "Question board")
        close.tap()
        XCTAssertTrue(entry.becomesHittable(within: 8))
        entry.tap()
        let search = app.buttons["questions-index"].firstMatch
        XCTAssertTrue(search.becomesHittable(within: 10))
        search.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "2x + 5")).firstMatch.appears(within: 8))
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

// XCTest's first polling interval can cost a second even for a visible control.
// Probe positive states immediately, then let XCTest synchronize transitions.
// Keep disappearance checks and gesture completion waits independent.
extension XCUIElement {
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
