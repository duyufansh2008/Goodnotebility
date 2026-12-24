import XCTest

extension HomeTests {
    @MainActor
    func testQuestionDeletionPreservesCancellationAndRestoresAfterUndo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let entry = app.buttons["library-questions"].firstMatch
        XCTAssertTrue(entry.becomesHittable(within: 12))
        entry.tap()
        let add = app.buttons["questions-add"].firstMatch
        XCTAssertTrue(add.becomesHittable(within: 10))
        add.tap()
        let field = app.descendants(matching: .any)["questions-prompt"].firstMatch
        XCTAssertTrue(field.becomesHittable(within: 8))
        let question = "Delete \(Int.random(in: 100000...999999))"
        field.tap()
        field.typeText(question)
        let save = app.buttons["questions-save"].firstMatch
        XCTAssertTrue(save.becomesHittable(within: 8))
        XCTAssertTrue(save.becomesEnabled(within: 8))
        save.tap()
        XCTAssertTrue(add.becomesHittable(within: 8))
        let grid = app.buttons["紧凑网格"].firstMatch
        if grid.exists && grid.isHittable { grid.tap() }
        let card = app.buttons[question].firstMatch
        XCTAssertTrue(card.becomesHittable(within: 8))
        card.tap()
        let close = app.buttons["question-review-close"].firstMatch
        XCTAssertTrue(close.becomesHittable(within: 8))
        let delete = app.buttons["删除题目"].firstMatch
        XCTAssertTrue(delete.becomesHittable(within: 6))
        XCTAssertTrue(delete.becomesEnabled(within: 6))
        delete.tap()
        let alert = app.alerts["删除题目？"]
        XCTAssertTrue(alert.appears(within: 6))
        let warning = alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "可撤销最近一次删除")).firstMatch
        XCTAssertTrue(warning.exists, "Deletion confirmation must explain the undo window.")
        alert.buttons["取消"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(close.exists)
        close.tap()
        XCTAssertTrue(card.becomesHittable(within: 8), "Cancel preserves the exact question.")
        card.tap()
        XCTAssertTrue(delete.becomesHittable(within: 8))
        XCTAssertTrue(delete.becomesEnabled(within: 8))
        delete.tap()
        let confirm = alert.buttons["删除题目"].firstMatch
        XCTAssertTrue(confirm.becomesHittable(within: 5))
        confirm.tap()
        let undo = app.buttons["question-undo-delete"].firstMatch
        XCTAssertTrue(undo.becomesHittable(within: 8))
        XCTAssertEqual(undo.value as? String, question)
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5))
        XCTAssertTrue(card.becomesHittable(within: 8))
        let leave = app.buttons["questions-close"].firstMatch
        XCTAssertTrue(leave.becomesHittable(within: 8))
        leave.tap()
        XCTAssertTrue(entry.becomesHittable(within: 8))
        app.terminate()
        app.launch()
        XCTAssertTrue(entry.becomesHittable(within: 12))
        entry.tap()
        XCTAssertTrue(add.becomesHittable(within: 10))
        if grid.exists && grid.isHittable { grid.tap() }
        XCTAssertTrue(card.becomesHittable(within: 8), "Restored question persists across launch.")
        XCTAssertFalse(undo.exists)
    }
}
