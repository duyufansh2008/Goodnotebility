import UIKit
import XCTest

extension SettingsNavigationTests {
    @MainActor
    func testLandscapeTextToolLeavesTheLowerLineVisibleAboveTheKeyboard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-toolbarEdge", "right"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_TEXT_FOCUS"] = "1"
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        app.launch()
        device.orientation = .landscapeLeft
        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
            let target = button(id)
            XCTAssertTrue(target.becomesHittable(within: 12), id, file: file, line: line)
            XCTAssertTrue(target.isEnabled, id, file: file, line: line)
            target.tap()
        }
        tap("library-create")
        let title = button("note-title")
        XCTAssertTrue(title.becomesHittable(within: 8))
        let window = app.windows.firstMatch
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        let pageAction = button("加一页同样的纸")
        XCTAssertTrue(pageAction.becomesHittable(within: 8))
        tap("tool-text")
        XCTAssertTrue(button("tool-text").wait(for: \.isSelected, toEqual: true, timeout: 6))
        let paper = app.scrollViews["writing-surface"].firstMatch
        XCTAssertTrue(paper.becomesHittable(within: 6))
        let point = CGPoint(x: title.frame.midX, y: min(window.frame.maxY - 138, title.frame.maxY + title.frame.width * 0.72))
        XCTAssertTrue(paper.frame.contains(point))
        XCTAssertFalse(pageAction.frame.contains(point))
        let offset = CGVector(dx: point.x - paper.frame.minX, dy: point.y - paper.frame.minY)
        paper.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
        let editor = app.textViews["canvas-editor"].firstMatch
        XCTAssertTrue(editor.becomesHittable(within: 8), paper.label)
        XCTAssertTrue(pageAction.disappearsAfterInteraction(within: 4))
        editor.typeText("v = 12 m/s")
        XCTAssertEqual(editor.value as? String, "v = 12 m/s")
        let keyboard = app.keyboards.firstMatch
        if ProcessInfo.processInfo.environment["MW_CAPTURE_FILES"] == "1" {
            let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = "SyntheticDesk-typing"
            image.lifetime = .keepAlways
            add(image)
        }
        XCTAssertTrue(editor.isHittable)
        XCTAssertGreaterThanOrEqual(editor.frame.minY, window.frame.minY)
        if keyboard.exists && keyboard.frame.intersects(editor.frame) {
            XCTFail("Text input overlaps the keyboard: \(editor.frame), \(keyboard.frame)")
        }
        let stepper = button("note-page-count").frame.insetBy(dx: 0, dy: -44)
        XCTAssertFalse(stepper.intersects(editor.frame))
        XCTAssertGreaterThanOrEqual(stepper.minY, button("go-home").frame.maxY)
        let pencil = button("tool-pencil")
        XCTAssertTrue(pencil.appears(within: 5))
        let hitArea = pencil.frame.intersection(window.frame)
        XCTAssertGreaterThanOrEqual(hitArea.width, 44)
        XCTAssertGreaterThanOrEqual(hitArea.height, 44)
        if keyboard.exists {
            XCTAssertLessThanOrEqual(hitArea.maxY, keyboard.frame.minY)
            XCTAssertLessThanOrEqual(stepper.maxY, keyboard.frame.minY)
        }
        tap("tool-pencil")
        XCTAssertTrue(pencil.wait(for: \.isSelected, toEqual: true, timeout: 6))
        XCTAssertTrue(editor.disappearsAfterInteraction(within: 6))
        let undo = button("undo-action")
        XCTAssertTrue(undo.becomesEnabled(within: 6))
        tap("undo-action")
        XCTAssertTrue(button("redo-action").becomesEnabled(within: 6))
    }
}
