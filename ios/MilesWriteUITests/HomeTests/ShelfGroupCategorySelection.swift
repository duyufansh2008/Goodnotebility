import UIKit
import XCTest

extension HomeTests {
    @MainActor
    func testBatchCategoryUsesSearchForManyTargetsAndMovesOnlyAfterConfirmation() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let a = UUID().uuidString, b = UUID().uuidString
        let course = "Audit subject 7"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_COURSE_B"] = b
        app.launchEnvironment["MW_UI_GROUP_CATEGORIES"] = b
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        device.orientation = .portrait
        app.launch()
        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.becomesHittable(within: 12), file: file, line: line)
            XCTAssertTrue(element.isEnabled, file: file, line: line)
            element.tap()
        }

        let cardA = app.buttons["library-board-" + a].firstMatch
        let cardB = app.buttons["library-board-" + b].firstMatch
        XCTAssertTrue(cardA.becomesHittable(within: 15))
        XCTAssertTrue(cardB.becomesHittable(within: 8))
        tap(app.buttons["library-category-" + a].firstMatch)
        let entry = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
            "library-group-selection", "批量归类")).firstMatch
        XCTAssertTrue(entry.appears(within: 8))
        XCTAssertEqual(entry.label, "批量归类")
        tap(entry)
        let first = app.buttons["shelf-group-book-" + a].firstMatch
        let second = app.buttons["shelf-group-book-" + b].firstMatch
        XCTAssertTrue(first.becomesHittable(within: 8))
        XCTAssertTrue(first.isSelected)
        tap(second)
        XCTAssertTrue(second.isSelected)
        let confirm = app.buttons["shelf-group-apply"].firstMatch
        XCTAssertFalse(confirm.isEnabled)
        tap(app.buttons["shelf-group-choose-category"].firstMatch)

        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText(course)
        app.dismissSoftwareKeyboard()
        let choice = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                     "shelf-category-choice", course)).firstMatch
        tap(choice)
        XCTAssertTrue(confirm.becomesHittable(within: 8))
        XCTAssertTrue(confirm.isEnabled)
        XCTAssertTrue(confirm.label.contains("2"))
        let target = app.textFields["shelf-group-target"].firstMatch
        XCTAssertTrue(target.appears(within: 8))
        XCTAssertEqual(target.value as? String, course)
        XCTAssertTrue(first.isSelected && second.isSelected)
        tap(confirm)
        XCTAssertTrue(confirm.disappearsAfterInteraction(within: 8))

        // The original owner of the selected category plus the two chosen books.
        // Use the existing move receipt's direct route, including compact shelves.
        tap(app.buttons["查看分类「\(course)」"].firstMatch)
        let filter = app.buttons.matching(NSPredicate(format: "label == %@", course)).firstMatch
        XCTAssertTrue(filter.wait(for: \.isSelected, toEqual: true, timeout: 8))
        XCTAssertTrue(cardA.becomesHittable(within: 8))
        XCTAssertTrue(cardB.becomesHittable(within: 8))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-")).count, 3)
        attachPreview(app, "Batch category from native search")
    }
}
