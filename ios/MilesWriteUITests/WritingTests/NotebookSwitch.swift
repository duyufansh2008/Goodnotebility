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
        XCTAssertTrue(math.becomesHittable(within: 6))
        XCTAssertTrue(physics.becomesHittable(within: 6))
        XCTAssertFalse(math.frame.intersects(physics.frame))
        XCTAssertTrue(button("重命名").isHittable)
        XCTAssertTrue(button("更多操作").isHittable)
        if ProcessInfo.processInfo.environment["MW_CAPTURE_DESK"] == "1" {
            // The accessibility tree can be ready while the menu is still
            // expanding. Only attach a window after the row pixels settle.
            let anchor = button("自习 12")
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(5)
            var previous = anchor.screenshot().pngRepresentation
            var stable = 0
            while stable < 2 && clock.now < deadline {
                let sample = anchor.screenshot().pngRepresentation
                stable = sample == previous ? stable + 1 : 0
                previous = sample
            }
            XCTAssertEqual(stable, 2, "Menu did not finish opening")
            let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = "SyntheticCourse-switch"
            image.lifetime = .keepAlways
            add(image)
        }
        physics.tap()
        verify(a, strokes: "1")
        picker.tap()
        XCTAssertTrue(math.becomesHittable(within: 6))
        math.tap()
        verify(b, strokes: "0")
    }
}
