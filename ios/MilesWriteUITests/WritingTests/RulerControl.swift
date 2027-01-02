import XCTest

extension WritingTests {
    @MainActor
    func testRulerIsAvailableInPenParametersAndKeepsItsStateWhenParametersClose() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        func tap(_ element: XCUIElement) {
            XCTAssertTrue(element.becomesHittable(within: 10))
            XCTAssertTrue(element.isEnabled)
            element.tap()
        }

        tap(app.buttons["library-create"].firstMatch)
        let pencil = app.buttons["tool-pencil"].firstMatch
        let paper = app.scrollViews["writing-surface"].firstMatch
        XCTAssertTrue(paper.hasValue("0", within: 10))
        XCTAssertTrue(pencil.becomesHittable(within: 8))
        if !pencil.isSelected { tap(pencil) }
        let ruler = app.switches["brush-ruler"].firstMatch
        XCTAssertFalse(ruler.exists, "No additional permanent dock button")
        tap(pencil)
        func revealRuler() {
            let palette = app.otherElements["brush-palette"].firstMatch
            for _ in 0..<4 where !ruler.isHittable && palette.exists { palette.swipeUp() }
            XCTAssertTrue(ruler.becomesHittable(within: 8))
        }
        revealRuler()
        XCTAssertEqual(ruler.label, "直尺")
        XCTAssertTrue(ruler.hasValue("0", within: 8))
        ruler.coordinate(withNormalizedOffset: .init(dx: 0.85, dy: 0.5)).tap()
        XCTAssertTrue(ruler.hasValue("1", within: 8))
        XCTAssertTrue(pencil.isSelected)
        XCTAssertTrue(paper.hasValue("0", within: 8))
        tap(pencil)
        XCTAssertTrue(ruler.disappearsAfterInteraction(within: 8))
        tap(pencil)
        revealRuler()
        XCTAssertTrue(ruler.hasValue("1", within: 8), "The palette reads the canvas's current ruler state")
        ruler.coordinate(withNormalizedOffset: .init(dx: 0.85, dy: 0.5)).tap()
        XCTAssertTrue(ruler.hasValue("0", within: 8))
        XCTAssertTrue(pencil.isSelected)
        XCTAssertTrue(paper.hasValue("0", within: 8))
        tap(pencil)
        XCTAssertTrue(ruler.disappearsAfterInteraction(within: 8))
    }
}
