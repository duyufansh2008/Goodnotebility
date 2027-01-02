import XCTest

extension WritingTests {
    @MainActor
    func testBothPageControlsOpenThumbnailsAndJumpWithoutAddingPages() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.becomesHittable(within: 12))
        create.tap()
        let home = app.buttons["go-home"].firstMatch
        let thumbnails = app.buttons["note-pages"].firstMatch
        let number = app.buttons["note-page-count"].firstMatch
        XCTAssertTrue(home.becomesHittable(within: 10))
        let notebook = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        XCTAssertTrue(thumbnails.becomesHittable(within: 8))
        XCTAssertTrue(number.becomesHittable(within: 8))
        XCTAssertEqual(thumbnails.label, "页面缩略图")
        XCTAssertEqual(number.label, "页码")
        XCTAssertGreaterThanOrEqual(number.frame.width, 44)
        XCTAssertGreaterThanOrEqual(number.frame.height, 44)
        XCTAssertTrue(number.hasValue("第 1 页，共 1 页", within: 8))
        attachPreview(app, "Paper page controls")
        thumbnails.tap()
        let reserve = app.buttons["下一张空白纸，写后加入"].firstMatch
        XCTAssertTrue(reserve.becomesHittable(within: 8))
        reserve.tap()
        XCTAssertTrue(reserve.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(number.hasValue("下一张空白纸，写后加入", within: 8))
        XCTAssertTrue(number.becomesHittable(within: 8))
        number.tap()
        let first = app.buttons.matching(NSPredicate(format: "label == %@", "第 1 页，共 1 页")).firstMatch
        XCTAssertTrue(first.becomesHittable(within: 8))
        first.tap()
        XCTAssertTrue(first.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(number.hasValue("第 1 页，共 1 页", within: 8))
        XCTAssertEqual(UUID(uuidString: home.value as? String ?? ""), notebook)
        XCTAssertTrue(reserve.waitForNonExistence(timeout: 5))
        XCTAssertTrue(thumbnails.isHittable)

        // Use the existing page organization entry to create two more real pages.
        // Keep the original reserve assertions above intact.
        for page in 2...3 {
            thumbnails.tap()
            // The canvas tray below the sheet has the same visible label.
            // Select the page list's actual navigation-bar action, not the
            // hidden underlying control exposed by XCTest.
            let addQuery = app.buttons.matching(identifier: "note-page-list-add")
            let add = addQuery.firstMatch
            XCTAssertTrue(add.becomesHittable(within: 8))
            XCTAssertEqual(addQuery.count, 1)
            XCTAssertEqual(add.label, "加一页同样的纸")
            add.tap()
            XCTAssertTrue(add.disappearsAfterInteraction(within: 8))
            XCTAssertTrue(number.hasValue("第 \(page) 页，共 \(page) 页", within: 8))
            XCTAssertTrue(thumbnails.becomesHittable(within: 8))
        }
        number.tap()
        let jump = app.buttons["note-jump-page"].firstMatch
        let field = app.textFields["note-jump-input"].firstMatch
        let confirmQuery = app.buttons.matching(identifier: "note-jump-confirm")
        let cancelQuery = app.buttons.matching(identifier: "note-jump-cancel")
        let go = confirmQuery.firstMatch
        let cancel = cancelQuery.firstMatch

        func startJump() {
            XCTAssertTrue(jump.becomesHittable(within: 8))
            jump.tap()
            XCTAssertTrue(field.becomesHittable(within: 8))
            XCTAssertFalse(app.alerts["跳到指定页"].firstMatch.exists)
            XCTAssertEqual(field.identifier, "note-jump-input")
            let value = field.value as? String
            XCTAssertTrue(value == nil || value?.isEmpty == true || value == field.placeholderValue,
                          "Each attempt starts with an empty number.")
            XCTAssertTrue(cancel.becomesHittable(within: 8))
            XCTAssertEqual(cancelQuery.count, 1)
            XCTAssertEqual(cancel.label, "取消")
            XCTAssertEqual(confirmQuery.count, 1)
            XCTAssertEqual(go.label, "前往")
            XCTAssertFalse(go.isEnabled)
        }

        startJump()
        field.tap()
        field.typeText("4")
        XCTAssertTrue(field.hasValue("4", within: 5))
        XCTAssertFalse(go.isEnabled, "The unwritten reserve is not page 4.")
        // The keyboard can arrive after the input first becomes hittable.
        // Check both actual controls again after typing, including the
        // navigation button that the iPad number-pad popover had covered.
        XCTAssertTrue(field.isHittable, "The page field must remain reachable after typing.")
        XCTAssertTrue(cancel.isHittable, "Cancel must remain reachable with the keyboard shown.")
        // A single, real Cancel in the same sheet must clear the input and
        // restore the jump button, not merely dismiss a software keyboard.
        cancel.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 8))
        XCTAssertTrue(go.waitForNonExistence(timeout: 8))
        XCTAssertTrue(jump.becomesHittable(within: 8))
        XCTAssertTrue(app.buttons["note-page-list-add"].firstMatch.becomesHittable(within: 8))
        XCTAssertTrue(number.hasValue("第 3 页，共 3 页", within: 8))
        XCTAssertEqual(UUID(uuidString: home.value as? String ?? ""), notebook)

        startJump()
        field.tap()
        field.typeText("1")
        XCTAssertTrue(field.hasValue("1", within: 5))
        XCTAssertTrue(go.becomesHittable(within: 5))
        XCTAssertTrue(go.isEnabled)
        go.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertTrue(jump.disappearsAfterInteraction(within: 8))
        // The collapsed jump button was absent while editing too. Check
        // the actual canvas and page-list dismissal, not that alone.
        XCTAssertTrue(number.becomesHittable(within: 8))
        XCTAssertTrue(thumbnails.becomesHittable(within: 8))
        XCTAssertFalse(app.buttons["note-page-list-add"].firstMatch.exists)
        XCTAssertTrue(number.hasValue("第 1 页，共 3 页", within: 8))
        XCTAssertEqual(UUID(uuidString: home.value as? String ?? ""), notebook)
    }
}
