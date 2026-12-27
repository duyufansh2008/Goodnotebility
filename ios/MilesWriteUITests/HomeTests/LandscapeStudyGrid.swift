import UIKit
import XCTest

extension HomeTests {
    @MainActor
    func testLandscapeGridOpensTheSavedQuestionAtBothTextSizes() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let device = XCUIDevice.shared
        let original = device.orientation
        // An XCTest failure can abort the method before Swift unwinds it.
        // Restore the display even if a query fails during the first launch.
        addTeardownBlock {
            await MainActor.run {
                XCUIApplication().terminate()
                XCUIDevice.shared.orientation = original.isValidInterfaceOrientation ? original : .portrait
            }
        }
        // Start both shelf layouts in landscape. During an in-app rotation
        // the old portrait hit point can still be reported as hittable.
        device.orientation = .landscapeLeft
        let question = "Circuit \(Int.random(in: 100000...999999)): A lamp and a resistor are connected in series. " +
            "How does the current through the lamp change when a second identical resistor is added in series?"
        let addButton = app.buttons["questions-add"].firstMatch
        let card = app.buttons.matching(NSPredicate(format: "label == %@", question)).firstMatch
        let window = app.windows.firstMatch

        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 12), file: file, line: line)
            XCTAssertTrue(control.becomesEnabled(within: 8), file: file, line: line)
            control.tap()
        }

        func openGrid(_ category: UIContentSizeCategory) {
            app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                                   "-nativePrivacyNoticeSeen", "YES", "-questionGrid", "YES",
                                   "-UIPreferredContentSizeCategoryName", category.rawValue]
            app.launch()
            XCTAssertTrue(window.appears(within: 8))
            XCTAssertGreaterThan(window.frame.width, window.frame.height)
            tap(app.buttons["library-questions"].firstMatch)
            XCTAssertTrue(addButton.becomesEnabled(within: 10))
            XCTAssertTrue(app.buttons["手写画板"].firstMatch.becomesHittable(within: 6))
            XCTAssertGreaterThan(window.frame.width, window.frame.height)
        }

        func review(_ stage: String) -> CGRect {
            // The other review tests may already have added synthetic questions.
            for _ in 0..<4 {
                if card.exists && card.isHittable && window.frame.contains(card.frame) { break }
                app.swipeUp()
            }
            XCTAssertTrue(card.becomesHittable(within: 8))
            XCTAssertEqual(card.label, question)
            let frame = card.frame
            XCTAssertTrue(window.frame.contains(frame))
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            if ProcessInfo.processInfo.environment["MW_CAPTURE_GRID"] == "1" {
                let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
                image.name = "SyntheticGrid-" + stage
                image.lifetime = .keepAlways
                add(image)
            }
            tap(card)
            let close = app.buttons["question-review-close"].firstMatch
            XCTAssertTrue(close.becomesHittable(within: 8))
            // The review toolbar identifies the opened question by its first 100 UTF-16 units.
            let identity = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "question-delete-")).firstMatch
            XCTAssertTrue(identity.hasValue(String(question.prefix(100)), within: 6))
            tap(close)
            XCTAssertTrue(card.becomesHittable(within: 8))
            return frame
        }

        openGrid(.large)
        tap(addButton)
        let prompt = app.descendants(matching: .any)["questions-prompt"].firstMatch
        tap(prompt)
        prompt.typeText(question)
        tap(app.buttons["questions-save"].firstMatch)
        XCTAssertTrue(addButton.becomesHittable(within: 8))
        let standard = review("wide")
        XCTAssertEqual(standard.height, 252, accuracy: 1)
        app.terminate()
        openGrid(.accessibilityExtraLarge)
        let accessible = review("accessible")
        XCTAssertGreaterThan(accessible.width, standard.width)
        XCTAssertGreaterThan(accessible.width, window.frame.width * 0.8)
        XCTAssertGreaterThan(accessible.height, standard.height, "The long prompt needs a taller preview at this size.")
    }
}
