import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testLandscapePageNumberRejectsAnInvalidPageAndPreservesTheReserveOnReturn() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_JUMP_TRACE"] = "1"
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        app.launch()
        device.orientation = .landscapeLeft

        func capturePageEntry(_ state: String) {
            guard ProcessInfo.processInfo.environment["MW_CAPTURE_DESK"] == "1" else { return }
            let image = XCTAttachment(data: app.windows.firstMatch.screenshot().pngRepresentation,
                                      uniformTypeIdentifier: "public.png")
            image.name = "SyntheticPageJump-" + state
            image.lifetime = .keepAlways
            add(image)
        }

        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        let field = app.textFields["note-jump-number"].firstMatch
        let number = button("note-page-count"), home = button("go-home")
        let go = button("note-jump-go"), clear = button("note-jump-clear")
        let error = app.staticTexts["note-jump-error"].firstMatch
        let reserve = button("前往末尾空白页")
        let first = "第 1 页，共 2 页", last = "第 2 页，共 2 页"
        func enter(_ value: String) {
            tap(field)
            field.typeText(value)
            XCTAssertTrue(field.hasValue(value, within: 6))
            XCTAssertEqual(field.label, "页码")
            XCTAssertTrue(go.becomesEnabled(within: 6))
        }

        tap(button("library-create"))
        XCTAssertTrue(home.becomesHittable(within: 10))
        let notebook = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        XCTAssertTrue(number.hasValue(first, within: 8))
        tap(button("note-pages"))
        XCTAssertTrue(reserve.becomesHittable(within: 8))
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(window.width, window.height)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertTrue(go.appears(within: 5))
        XCTAssertFalse(go.isEnabled)
        XCTAssertFalse(reserve.isSelected)
        XCTAssertGreaterThanOrEqual(field.frame.height, 44)
        XCTAssertLessThanOrEqual(field.frame.maxY, reserve.frame.minY)
        XCTAssertTrue(window.contains(reserve.frame))

        capturePageEntry("ready")
        enter("3")
        tap(go)
        XCTAssertTrue(error.appears(within: 8))
        XCTAssertEqual(error.label, "请输入 1 到 2 之间的页码。")
        XCTAssertTrue(field.hasValue("3", within: 5))
        capturePageEntry("invalid")
        XCTAssertFalse(reserve.isSelected)
        tap(clear)
        XCTAssertTrue(error.waitForNonExistence(timeout: 5))
        enter("2")
        tap(go)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertTrue(number.hasValue(last, within: 8))

        tap(number)
        XCTAssertTrue(reserve.becomesHittable(within: 8))
        XCTAssertTrue(reserve.isSelected)
        enter("1")
        tap(app.navigationBars["页面"].buttons["完成"].firstMatch)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertTrue(number.hasValue(last, within: 8), "Dismissing the list should discard the draft.")

        tap(number)
        XCTAssertTrue(reserve.becomesHittable(within: 8))
        XCTAssertFalse(go.isEnabled)
        enter("1")
        // Touch the on-screen submit key. A synthesized Return is a separate path.
        let keyboard = app.keyboards.firstMatch
        let keyboardGo = keyboard.descendants(matching: .any)["Go"].firstMatch
        tap(keyboardGo)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8))
        XCTAssertTrue(number.hasValue(first, within: 8))

        tap(number)
        XCTAssertTrue(reserve.becomesHittable(within: 8))
        enter("2")
        XCTAssertTrue(keyboardGo.becomesHittable(within: 6))
        // Use the physical Return character here and the named key below.
        // Both must submit from the focused number field without a button tap.
        field.typeKey("\r", modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 8), "Return events: \(field.placeholderValue ?? "none")")
        XCTAssertTrue(number.hasValue(last, within: 8))

        tap(number)
        XCTAssertTrue(reserve.becomesHittable(within: 8))
        enter("1")
        XCTAssertTrue(keyboardGo.becomesHittable(within: 6))
        field.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(field.waitForNonExistence(timeout: 8), "Named Return events: \(field.placeholderValue ?? "none")")
        XCTAssertTrue(number.hasValue(first, within: 8))
        XCTAssertTrue(home.hasValue(notebook.uuidString, within: 8))
        XCTAssertTrue(app.scrollViews["writing-surface"].firstMatch.hasValue("0", within: 8))
    }
}
