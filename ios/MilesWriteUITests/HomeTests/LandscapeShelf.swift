import XCTest

extension HomeTests {
    @MainActor
    func testLandscapeShelfOpensTheSelectedNotebookAndReturnsToItsCategory() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let original = device.orientation
        let app = XCUIApplication()
        defer {
            app.terminate()
            switch original {
            case .portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight: device.orientation = original
            default: device.orientation = .portrait
            }
        }
        device.orientation = .landscapeLeft
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_SHELF_WINDOW"] = "landscape"
        app.launch()

        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.becomesHittable(within: 15))
        let heading = app.descendants(matching: .any)["library-heading"].firstMatch
        XCTAssertTrue(heading.wait(for: \.label, toEqual: "书架", timeout: 5))
        let bounds = app.frame
        XCTAssertGreaterThan(bounds.width, bounds.height)
        XCTAssertGreaterThanOrEqual(bounds.width, 1024)
        let prefix = "library-board-"
        let books = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        let current = books.matching(NSPredicate(format: "label == %@", "导数与切线")).firstMatch
        let physics = books.matching(NSPredicate(format: "label == %@", "动量与冲量")).firstMatch
        let category = app.buttons.matching(NSPredicate(format: "label == %@", "大学物理")).firstMatch
        XCTAssertTrue(current.becomesHittable(within: 8))
        XCTAssertTrue(current.isSelected)
        XCTAssertTrue(physics.becomesHittable(within: 5))
        XCTAssertFalse(physics.isSelected)
        XCTAssertTrue(category.becomesHittable(within: 5))
        XCTAssertLessThan(category.frame.maxX, current.frame.minX, "The category belongs in the iPad sidebar.")
        let account = app.buttons["library-account"].firstMatch
        XCTAssertTrue(account.becomesHittable(within: 5))
        XCTAssertLessThan(account.frame.maxX, current.frame.minX)
        XCTAssertLessThan(current.frame.minY - create.frame.maxY, 44,
                          "Account controls must not consume a second row above the notebooks.")
        XCTAssertTrue(bounds.contains(current.frame))
        XCTAssertTrue(bounds.contains(physics.frame))
        let id = try XCTUnwrap(UUID(uuidString: String(physics.identifier.dropFirst(prefix.count))))
        let more = app.buttons["library-category-\(id)"].firstMatch
        XCTAssertTrue(more.becomesHittable(within: 5))
        XCTAssertGreaterThanOrEqual(more.frame.width, 44)
        XCTAssertGreaterThanOrEqual(more.frame.height, 44)
        XCTAssertEqual(Set(books.allElementsBoundByIndex.map(\.label)),
                       ["随手记", "极限与连续", "基因的表达", "课堂讨论与写作", "动量与冲量", "导数与切线"])
        if ProcessInfo.processInfo.environment["MW_CAPTURE_SHELF"] == "1" {
            let capture = XCTAttachment(data: app.windows.firstMatch.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            capture.name = "SyntheticShelf-landscape"
            capture.lifetime = .keepAlways
            add(capture)
        }

        category.tap()
        XCTAssertTrue(category.wait(for: \.isSelected, toEqual: true, timeout: 5))
        XCTAssertTrue(current.disappearsAfterInteraction(within: 5))
        XCTAssertTrue(physics.becomesHittable(within: 5))
        physics.tap()
        let home = app.buttons["go-home"].firstMatch
        XCTAssertTrue(home.becomesHittable(within: 10))
        XCTAssertTrue(home.hasValue(id.uuidString, within: 5))
        XCTAssertTrue(app.buttons["note-page-count"].firstMatch.becomesHittable(within: 8))
        home.tap()
        XCTAssertTrue(physics.becomesHittable(within: 10))
        XCTAssertTrue(physics.isSelected)
        XCTAssertTrue(category.isSelected)
        XCTAssertTrue(heading.wait(for: \.label, toEqual: "大学物理", timeout: 5))
        XCTAssertEqual(books.allElementsBoundByIndex.map(\.identifier), [prefix + id.uuidString])
        let all = app.buttons.matching(NSPredicate(format: "label == %@", "全部")).firstMatch
        XCTAssertTrue(all.becomesHittable(within: 5))
        all.tap()
        XCTAssertTrue(heading.wait(for: \.label, toEqual: "书架", timeout: 5))
        XCTAssertTrue(current.becomesHittable(within: 8))
        XCTAssertFalse(current.isSelected)
        XCTAssertTrue(physics.isSelected)
    }
}
