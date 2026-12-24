import XCTest

extension HomeTests {
    @MainActor
    func testNarrowShelfKeepsBothCreationPathsReachable() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        for (size, width, language) in [("compact", CGFloat(320), "zh-Hans"), ("accessible", 375, "en")] {
            app.launchArguments = ["-AppleLanguages", "(\(language))", "-nativeTutorial.firstOffer", "seen",
                                   "-nativePrivacyNoticeSeen", "YES"]
            app.launchEnvironment["MW_UI_SHELF_WINDOW"] = size
            app.launch()
            let create = app.buttons["library-create"].firstMatch
            XCTAssertTrue(create.becomesHittable(within: 15))
            let shelf = app.scrollViews.containing(.button, identifier: "library-create").firstMatch
            XCTAssertTrue(shelf.appears(within: 5))
            let bounds = shelf.frame
            XCTAssertEqual(bounds.width, width, accuracy: 1)
            XCTAssertEqual(bounds.height, 568, accuracy: 1)
            if ProcessInfo.processInfo.environment["MW_CAPTURE_SHELF"] == "1" {
                let capture = XCTAttachment(data: shelf.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
                capture.name = "SyntheticShelf-\(size)"
                capture.lifetime = .keepAlways
                add(capture)
            }

            if size == "compact" {
                XCTAssertEqual(create.frame.height, 44, accuracy: 1, "The standard-size new notebook title must fit on one line.")
            }
            var targets = [CGRect]()
            for name in ["intro", "search", "settings", "create", "create-more", "account", "questions"] {
                let button = app.buttons["library-\(name)"].firstMatch
                XCTAssertTrue(button.becomesHittable(within: 5), name)
                XCTAssertFalse(button.label.isEmpty, name)
                let frame = button.frame
                XCTAssertGreaterThanOrEqual(frame.width, 44, name)
                XCTAssertGreaterThanOrEqual(frame.height, 44, name)
                XCTAssertTrue(bounds.insetBy(dx: -1, dy: -1).contains(frame), name)
                XCTAssertFalse(targets.contains { $0.intersects(frame.insetBy(dx: 1, dy: 1)) }, name)
                targets.append(frame)
            }

            let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-"))
            let current = cards.matching(NSPredicate(format: "label == %@", "Geometry")).firstMatch
            XCTAssertTrue(current.becomesHittable(within: 5))
            XCTAssertTrue(current.isSelected)
            let original = try XCTUnwrap(UUID(uuidString: String(current.identifier.dropFirst("library-board-".count))))
            let more = app.buttons["library-category-\(original)"].firstMatch
            XCTAssertTrue(more.becomesHittable(within: 5))
            for target in [current, more] {
                XCTAssertTrue(bounds.insetBy(dx: -1, dy: -1).contains(target.frame),
                              "The current notebook and its menu must fit on the first screen.")
                XCTAssertGreaterThanOrEqual(target.frame.width, 44)
                XCTAssertGreaterThanOrEqual(target.frame.height, 44)
                XCTAssertFalse(targets.contains { $0.intersects(target.frame.insetBy(dx: 1, dy: 1)) })
                targets.append(target.frame)
            }
            current.tap()
            let home = app.buttons["go-home"].firstMatch
            XCTAssertTrue(home.becomesHittable(within: 10))
            XCTAssertTrue(home.hasValue(original.uuidString, within: 5))
            XCTAssertTrue(app.buttons["note-page-count"].firstMatch.becomesHittable(within: 8))
            home.tap()
            XCTAssertTrue(create.becomesHittable(within: 8))
            XCTAssertTrue(current.becomesHittable(within: 5))
            XCTAssertTrue(current.isSelected)

            var initialIDs = Set(cards.allElementsBoundByIndex.map(\.identifier))
            // The single-column grid may not have materialized its second card.
            if initialIDs.count < 2 {
                shelf.swipeUp()
                initialIDs.formUnion(cards.allElementsBoundByIndex.map(\.identifier))
                shelf.swipeDown()
                XCTAssertTrue(create.becomesHittable(within: 5))
            }
            XCTAssertEqual(initialIDs.count, 2)
            if size == "compact" {
                createInfiniteWhiteboard(in: app)
            } else {
                create.tap()
            }
            XCTAssertTrue(home.becomesHittable(within: 10))
            let id = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
            XCTAssertFalse(initialIDs.contains("library-board-\(id)"))
            let canvas = app.descendants(matching: .any)["writing-surface"].firstMatch
            XCTAssertTrue(canvas.becomesHittable(within: 8))
            let pages = app.buttons["note-page-count"].firstMatch
            if size == "compact" {
                XCTAssertFalse(pages.exists)
            } else {
                XCTAssertTrue(pages.appears(within: 8))
            }
            home.tap()
            XCTAssertTrue(create.becomesHittable(within: 8))
            let created = app.buttons["library-board-\(id)"].firstMatch
            XCTAssertTrue(created.appears(within: 8))
            app.terminate()
        }
    }
}
