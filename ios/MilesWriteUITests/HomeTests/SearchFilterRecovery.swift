import XCTest

extension HomeTests {
    @MainActor
    func testEmptySearchWidensOnlyTheRequestedFilter() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        // The case only needs ordinary local keyword search. Do not prepare or
        // download recognition/semantic resources just to reach an empty result.
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-localOCR", "NO", "-imageOCR", "NO", "-semanticSearch", "NO",
                               "-fingerDrawing", "YES"]
        app.launch()
        // Own a fresh notebook; the search always has a valid current-book scope.
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.becomesHittable(within: 15))
        create.tap()
        let home = app.buttons["go-home"].firstMatch
        XCTAssertTrue(home.becomesHittable(within: 12))
        let paper = app.scrollViews["writing-surface"].firstMatch
        XCTAssertTrue(paper.hasValue("0", within: 10))
        let start = paper.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.42))
        let end = paper.coordinate(withNormalizedOffset: CGVector(dx: 0.56, dy: 0.45))
        start.press(forDuration: 0.08, thenDragTo: end)
        XCTAssertTrue(paper.hasValue("1", within: 8))
        let book = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        XCTAssertTrue(home.becomesHittable(within: 8))
        XCTAssertTrue(home.becomesEnabled(within: 8))
        home.tap()
        // Returning to the shelf must retire the native PencilKit hit/AX
        // surface under it, not merely draw the SwiftUI shelf over it.
        XCTAssertTrue(paper.waitForNonExistence(timeout: 8), app.debugDescription)
        let card = app.buttons["library-board-" + book.uuidString].firstMatch
        XCTAssertTrue(card.becomesHittable(within: 8), app.debugDescription)
        let title = card.label
        XCTAssertFalse(title.isEmpty)
        // A new notebook title contains its creation date. Search an actual
        // digit run from that title using the simulator's hardware keyboard.
        let dateRange = try XCTUnwrap(title.range(of: "[0-9]+", options: .regularExpression))
        let titleNeedle = String(title[dateRange])
        let search = app.buttons["library-search"].firstMatch
        XCTAssertTrue(search.becomesHittable(within: 8), app.debugDescription)
        search.tap()

        let query = app.searchFields.firstMatch
        XCTAssertTrue(query.becomesHittable(within: 8))
        let needle = "uxfilter" + String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))
        query.tap()
        query.typeText(needle + "\n")

        let area = app.descendants(matching: .any)["search-area-picker"].firstMatch
        let source = app.descendants(matching: .any)["search-source-picker"].firstMatch
        let expandArea = app.buttons["search-expand-area"].firstMatch
        let expandSource = app.buttons["search-expand-source"].firstMatch
        let empty = app.descendants(matching: .any)["search-no-matches"].firstMatch

        func choose(_ picker: XCUIElement, _ label: String) {
            XCTAssertTrue(picker.becomesHittable(within: 8))
            XCTAssertTrue(picker.isEnabled)
            picker.tap()
            let choice = app.buttons[label].firstMatch
            XCTAssertTrue(choice.becomesHittable(within: 5), app.debugDescription)
            XCTAssertTrue(choice.isEnabled)
            choice.tap()
        }

        func check(areaRestricted: Bool, sourceRestricted: Bool) {
            // First verify any old action has disappeared; then wait for the
            // new request's settled empty state and its available actions.
            if !areaRestricted { XCTAssertTrue(expandArea.waitForNonExistence(timeout: 12)) }
            if !sourceRestricted { XCTAssertTrue(expandSource.waitForNonExistence(timeout: 12)) }
            XCTAssertTrue(empty.appears(within: 12), app.debugDescription)
            if areaRestricted { XCTAssertTrue(expandArea.becomesHittable(within: 12), app.debugDescription) }
            if sourceRestricted { XCTAssertTrue(expandSource.becomesHittable(within: 12), app.debugDescription) }
            XCTAssertTrue(area.hasValue(areaRestricted ? "当前画板" : "所有画板", within: 8))
            XCTAssertTrue(source.hasValue(sourceRestricted ? "正文" : "全部来源", within: 8))
            XCTAssertEqual(query.value as? String, needle, "Widening a filter retains the query.")
        }

        // All/all: neither action can meaningfully widen an already broad search.
        check(areaRestricted: false, sourceRestricted: false)
        choose(area, "当前画板")
        check(areaRestricted: true, sourceRestricted: false)
        choose(source, "正文")
        check(areaRestricted: true, sourceRestricted: true)
        expandArea.tap()
        // The old implementation silently cleared the source as well.
        check(areaRestricted: false, sourceRestricted: true)
        expandSource.tap()
        check(areaRestricted: false, sourceRestricted: false)

        choose(source, "正文")
        check(areaRestricted: false, sourceRestricted: true)
        choose(area, "当前画板")
        check(areaRestricted: true, sourceRestricted: true)
        expandSource.tap()
        // Widening the source must not search other notebooks.
        check(areaRestricted: true, sourceRestricted: false)
        expandArea.tap()
        check(areaRestricted: false, sourceRestricted: false)

        // A real title match in the same new notebook must not show either
        // recovery action even while both filters are restricted.
        let done = app.buttons["完成"].firstMatch
        XCTAssertTrue(done.becomesHittable(within: 5))
        done.tap()
        XCTAssertTrue(search.becomesHittable(within: 8))
        search.tap()
        choose(area, "当前画板")
        choose(source, "正文")
        XCTAssertTrue(query.becomesHittable(within: 5))
        query.tap()
        query.typeText(titleNeedle + "\n")
        // The underlying shelf still exposes a card with this same title
        // while the modal search is visible. Only the actual results list
        // owns this match; a global firstMatch can select the blocked card.
        let results = app.collectionViews.containing(.button, identifier: "search-area-picker").firstMatch
        XCTAssertTrue(results.appears(within: 8), app.debugDescription)
        XCTAssertTrue(results.staticTexts["找到 1 条"].firstMatch.appears(within: 12), app.debugDescription)
        let matches = results.buttons.matching(NSPredicate(format: "label CONTAINS %@", title))
        let hit = matches.firstMatch
        XCTAssertTrue(hit.becomesHittable(within: 12), app.debugDescription)
        XCTAssertEqual(matches.count, 1)
        XCTAssertFalse(hit.identifier.hasPrefix("library-board-"))
        XCTAssertFalse(expandArea.exists)
        XCTAssertFalse(expandSource.exists)
        XCTAssertFalse(empty.exists)
        XCTAssertTrue(area.hasValue("当前画板", within: 5))
        XCTAssertTrue(source.hasValue("正文", within: 5))
        XCTAssertTrue(query.hasValue(titleNeedle, within: 5))

        // The visible match must actually lead to the owned notebook and
        // preserve the stroke. Then exercise the original shelf and cold
        // reopen checks independently of search navigation.
        hit.tap()
        XCTAssertTrue(results.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(home.hasValue(book.uuidString, within: 10))
        XCTAssertTrue(paper.hasValue("1", within: 10))
        XCTAssertTrue(home.becomesHittable(within: 8))
        XCTAssertTrue(home.becomesEnabled(within: 8))
        home.tap()
        XCTAssertTrue(paper.waitForNonExistence(timeout: 8))
        XCTAssertTrue(card.becomesHittable(within: 8))
        card.tap()
        XCTAssertTrue(home.hasValue(book.uuidString, within: 10))
        XCTAssertTrue(paper.hasValue("1", within: 10), "Returning through the shelf must not lose the original stroke.")
        // A loaded editor can be reused by the shelf. Cold-open the same ID
        // as well, so the preserved stroke is verified after a real disk read.
        XCTAssertTrue(home.becomesHittable(within: 8))
        XCTAssertTrue(home.becomesEnabled(within: 8))
        home.tap()
        XCTAssertTrue(paper.waitForNonExistence(timeout: 8))
        XCTAssertTrue(card.becomesHittable(within: 8))
        app.terminate()
        app.launch()
        XCTAssertTrue(card.becomesHittable(within: 12))
        card.tap()
        XCTAssertTrue(home.hasValue(book.uuidString, within: 10))
        XCTAssertTrue(paper.hasValue("1", within: 10), "The stroke must also survive closing the app.")
    }
}
