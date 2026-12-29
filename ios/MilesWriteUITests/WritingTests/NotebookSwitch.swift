import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testLandscapeSwitchesSameTitleCoursesWithoutLosingTheOriginalNotebook() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let original = device.orientation
        let app = XCUIApplication()
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        let a = UUID().uuidString, b = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_COURSE_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        let card = button("library-board-" + b)
        app.launch()
        XCTAssertTrue(card.becomesHittable(within: 12))
        // Reopen before entering either book. The fixture's delayed first read
        // is only for the separate interrupted-opening regression.
        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launch()
        XCTAssertTrue(card.becomesHittable(within: 12))
        device.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        XCTAssertTrue(card.becomesHittable(within: 8))
        card.tap()
        let home = button("go-home"), picker = button("board-picker")
        let surface = app.scrollViews["writing-surface"].firstMatch
        let math = button("高等数学 · 课堂笔记"), physics = button("大学物理 · 课堂笔记")
        func verify(_ id: String, strokes: String, line: UInt = #line) {
            XCTAssertTrue(home.hasValue(id, within: 10), line: line)
            XCTAssertTrue(surface.hasValue(strokes, within: 12), line: line)
            XCTAssertTrue(picker.hasValue(id == a ? "大学物理 · 课堂笔记" : "高等数学 · 课堂笔记", within: 6), line: line)
            XCTAssertTrue(picker.becomesHittable(within: 6), line: line)
        }
        verify(b, strokes: "0")
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        picker.tap()
        XCTAssertTrue(button("自习 12").becomesHittable(within: 6))
        if ProcessInfo.processInfo.environment["MW_CAPTURE_DESK"] == "1" {
            let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = "SyntheticCourse-switch"
            image.lifetime = .keepAlways
            add(image)
        }
        XCTAssertTrue(math.becomesHittable(within: 6))
        XCTAssertTrue(physics.becomesHittable(within: 6))
        XCTAssertFalse(math.frame.intersects(physics.frame))
        XCTAssertTrue(button("重命名").isHittable)
        XCTAssertTrue(button("更多操作").isHittable)
        physics.tap()
        verify(a, strokes: "1")
        picker.tap()
        XCTAssertTrue(math.becomesHittable(within: 6))
        math.tap()
        verify(b, strokes: "0")

        // The large library has a native searchable chooser for older books;
        // the recently used pair still follows the original two-tap menu path.
        let others = button("notebook-switch-others")
        picker.tap()
        XCTAssertTrue(others.becomesHittable(within: 6))
        others.tap()
        var search = app.searchFields.firstMatch
        XCTAssertTrue(search.becomesHittable(within: 8))
        search.tap()
        search.typeText("3")
        let older = app.buttons.matching(NSPredicate(format: "label == %@", "自习 3")).firstMatch
        XCTAssertTrue(older.becomesHittable(within: 8))
        XCTAssertFalse(button("自习 1").exists)
        let cancel = button("notebook-lookup-cancel")
        XCTAssertTrue(cancel.becomesHittable(within: 6))
        cancel.tap()
        XCTAssertTrue(search.disappearsAfterInteraction(within: 8))
        verify(b, strokes: "0")
        picker.tap()
        XCTAssertTrue(others.becomesHittable(within: 6))
        others.tap()
        search = app.searchFields.firstMatch
        XCTAssertTrue(search.becomesHittable(within: 8))
        search.tap()
        search.typeText("3")
        XCTAssertTrue(older.becomesHittable(within: 8))
        older.tap()
        XCTAssertTrue(search.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(picker.hasValue("自习 3", within: 10))
        XCTAssertTrue(picker.becomesHittable(within: 6))
        XCTAssertTrue(surface.hasValue("0", within: 10))
        XCTAssertNotEqual(home.value as? String, b)
        picker.tap()
        XCTAssertTrue(math.becomesHittable(within: 6))
        math.tap()
        verify(b, strokes: "0")
    }
}
