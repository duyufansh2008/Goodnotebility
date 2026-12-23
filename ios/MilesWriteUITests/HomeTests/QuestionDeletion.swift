import XCTest

extension HomeTests {
    @MainActor
    func testQuestionDeletionConfirmsPermanentRemoval() {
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
        let warning = alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "不可恢复")).firstMatch
        XCTAssertTrue(warning.exists, "Deletion confirmation must say the question cannot be recovered.")
        alert.buttons["取消"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(close.exists)
        close.tap()
        XCTAssertTrue(card.becomesHittable(within: 8), "Cancel preserves the exact question.")
    }
}
