import UIKit
import XCTest

extension HomeTests {
    @MainActor
    func testSearchOpensTheChosenNotebookAndRestoresBothTitleMatches() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let first = UUID().uuidString, second = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-localOCR", "NO",
                               "-imageOCR", "NO", "-semanticSearch", "NO"]
        app.launchEnvironment["MW_UI_OPENING_A"] = first
        app.launchEnvironment["MW_UI_OPENING_B"] = second
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launch()
        let selected = app.buttons["library-board-" + second].firstMatch
        XCTAssertTrue(selected.becomesHittable(within: 15))
        XCTAssertTrue(selected.isSelected)
        // Reopen the isolated two-book shelf to disarm the delayed-open gate on A.
        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launch()
        let device = XCUIDevice.shared
        let original = device.orientation
        defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
        device.orientation = .landscapeLeft
        let search = app.buttons["library-search"].firstMatch
        XCTAssertTrue(search.becomesHittable(within: 15))
        XCTAssertTrue(selected.isSelected)
        search.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.becomesHittable(within: 8))

        func capture(_ stage: String) {
            XCTAssertGreaterThan(app.frame.width, app.frame.height)
            guard ProcessInfo.processInfo.environment["MW_CAPTURE_SHELF"] == "1" else { return }
            let image = XCTAttachment(data: app.windows.firstMatch.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = "SyntheticSearch-\(stage)"
            image.lifetime = .keepAlways
            add(image)
        }
        func result(_ suffix: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ AND NOT (identifier BEGINSWITH %@)",
                                             "Opening fixture " + suffix, "library-board-")).firstMatch
        }
        let hint = app.descendants(matching: .any)["search-empty-scope"].firstMatch
        XCTAssertTrue(hint.appears(within: 5))
        XCTAssertTrue(hint.label.contains("搜索不含手写笔迹和图片、扫描页中的文字。"))
        capture("ready")
        // A fresh, unseeded search must accept keyboard input without another tap.
        field.typeText("fixture\n")
        let a = result("A"), b = result("B")
        XCTAssertTrue(a.becomesHittable(within: 15))
        XCTAssertTrue(b.becomesHittable(within: 6))
        XCTAssertFalse(hint.exists)
        XCTAssertFalse(a.frame.intersects(b.frame.insetBy(dx: 1, dy: 1)))
        XCTAssertGreaterThanOrEqual(a.frame.height, 44)
        let notice = app.staticTexts["search-handwriting-scope"].firstMatch
        XCTAssertTrue(notice.appears(within: 5))
        let imageScope = app.staticTexts["search-image-scope"].firstMatch
        XCTAssertTrue(imageScope.appears(within: 5))
        XCTAssertEqual(a.label.components(separatedBy: "Opening fixture A").count, 2)
        capture("results")
        a.tap()
        XCTAssertTrue(app.buttons["go-home"].firstMatch.hasValue(first, within: 15))
        XCTAssertTrue(app.scrollViews["writing-surface"].firstMatch.hasValue("1", within: 10))
        let back = app.buttons["返回搜索结果"].firstMatch
        XCTAssertTrue(back.becomesHittable(within: 8))
        back.tap()
        XCTAssertTrue(field.hasValue("fixture", within: 8))
        XCTAssertTrue(a.becomesHittable(within: 12))
        XCTAssertTrue(b.becomesHittable(within: 6))
        XCTAssertTrue(notice.appears(within: 5))

        // Returning from A must keep the original meaning of “current” (B).
        let area = app.buttons["search-area"].firstMatch
        let source = app.buttons["search-source"].firstMatch
        XCTAssertTrue(area.becomesHittable(within: 5))
        XCTAssertTrue(source.becomesHittable(within: 5))
        for control in [area, source] {
            XCTAssertGreaterThanOrEqual(control.frame.height, 44)
            XCTAssertGreaterThanOrEqual(control.frame.width, 44)
        }
        XCTAssertFalse(area.frame.intersects(source.frame.insetBy(dx: 1, dy: 1)))
        area.tap()
        let originalBook = app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@", "搜索开始时的画板")).firstMatch
        XCTAssertTrue(originalBook.becomesHittable(within: 5))
        originalBook.tap()
        XCTAssertTrue(a.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(b.becomesHittable(within: 8))
        // The list also clears while the new request is starting.
        let count = app.descendants(matching: .any)["search-results-count"].firstMatch
        XCTAssertTrue(count.appears(within: 8))
        XCTAssertEqual(count.label, "找到 1 条")
        XCTAssertFalse(a.exists)
        XCTAssertTrue(b.isHittable)

        source.tap()
        let pictures = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "图片")).firstMatch
        XCTAssertTrue(pictures.becomesHittable(within: 5))
        pictures.tap()
        let settings = app.buttons["查看识别设置"].firstMatch
        XCTAssertTrue(settings.becomesHittable(within: 6))
        XCTAssertGreaterThanOrEqual(settings.frame.height, 44)
        XCTAssertGreaterThanOrEqual(settings.frame.width, 44)
        // Tap above the glyphs to verify the padded label actually receives touches.
        settings.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.15)).tap()
        for identifier in ["search-local-handwriting", "search-local-images"] {
            let option = app.switches[identifier].firstMatch
            XCTAssertTrue(option.appears(within: 6))
            XCTAssertEqual(option.value as? String, "0")
        }
        let done = app.buttons["search-settings-done"].firstMatch
        XCTAssertTrue(done.becomesHittable(within: 6))
        done.tap()
        let reset = app.buttons["改查整个书架"].firstMatch
        XCTAssertTrue(reset.becomesHittable(within: 8))
        XCTAssertFalse(b.exists)
        reset.tap()
        XCTAssertTrue(a.becomesHittable(within: 10))
        XCTAssertTrue(b.becomesHittable(within: 6))
        XCTAssertTrue(imageScope.appears(within: 5))
        XCTAssertTrue(field.hasValue("fixture", within: 5))
    }
}
