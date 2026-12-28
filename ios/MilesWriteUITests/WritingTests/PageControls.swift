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
    }
}
