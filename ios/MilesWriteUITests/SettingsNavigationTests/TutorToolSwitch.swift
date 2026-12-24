import UIKit
import XCTest

extension SettingsNavigationTests {
    @MainActor
    func testLandscapeTutorDraftSurvivesFileAndPaletteSwitches() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let a = UUID(), b = UUID()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-toolbarEdge", "right"]
        app.launchEnvironment["MW_UI_OPENING_A"] = a.uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = b.uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        app.launch()
        device.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 12), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }

        tap(button("library-create"))
        let home = button("go-home")
        XCTAssertTrue(home.becomesHittable(within: 10))
        let book = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        XCTAssertNotEqual(book, a)
        XCTAssertNotEqual(book, b)
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        let pencil = button("tool-pencil")
        XCTAssertTrue(pencil.becomesHittable(within: 8))
        if !pencil.isSelected { tap(pencil) }
        XCTAssertTrue(pencil.isSelected)
        let tutor = button("tool-search")
        let input = app.descendants(matching: .any)["chat-input"].firstMatch
        let transcript = app.descendants(matching: .any)["chat-transcript"].firstMatch
        let draft = "unsent geometry worksheet"
        func checkDraft() {
            XCTAssertTrue(input.hasValue(draft, within: 8))
            XCTAssertTrue(transcript.appears(within: 6))
            XCTAssertFalse(transcript.staticTexts[draft].exists)
            XCTAssertTrue(button("chat-send").becomesEnabled(within: 6))
            XCTAssertFalse(button("chat-stop").exists)
            XCTAssertFalse(app.descendants(matching: .any)["chat-outgoing"].firstMatch.exists)
            XCTAssertTrue(tutor.isSelected)
            XCTAssertTrue(home.hasValue(book.uuidString, within: 6))
        }

        tap(tutor)
        tap(input)
        input.typeText(draft)
        XCTAssertTrue(input.hasValue(draft, within: 6))
        // The software keyboard can shorten the right rail to a scrolling strip.
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            tap(keyboard.buttons["隐藏键盘"].firstMatch)
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 6))
        }
        checkDraft()
        XCTAssertTrue(button("chat-minimize").becomesHittable(within: 8))
        let covered = transcript.frame
        tap(button("tool-file"))
        XCTAssertTrue(input.waitForNonExistence(timeout: 6))
        XCTAssertTrue(transcript.waitForNonExistence(timeout: 6))
        XCTAssertFalse(tutor.isSelected)
        let fileImport = button("file-import")
        XCTAssertTrue(fileImport.becomesHittable(within: 8))
        XCTAssertTrue(covered.intersects(fileImport.frame))
        XCTAssertTrue(button("file-export-board").becomesHittable(within: 8))
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        if ProcessInfo.processInfo.environment["MW_CAPTURE_FILES"] == "1" {
            let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = "SyntheticFiles-tutor-switch"
            image.lifetime = .keepAlways
            add(image)
        }
        tap(button("页面操作"))
        XCTAssertTrue(button("本页纸张").becomesHittable(within: 8))
        XCTAssertTrue(fileImport.waitForNonExistence(timeout: 6))
        tap(tutor)
        checkDraft()

        XCTAssertTrue(pencil.isSelected)
        tap(pencil)
        XCTAssertTrue(input.waitForNonExistence(timeout: 6))
        XCTAssertTrue(transcript.waitForNonExistence(timeout: 6))
        let finger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(finger.becomesHittable(within: 8))
        XCTAssertTrue(button("蓝").becomesHittable(within: 8))
        tap(tutor)
        XCTAssertTrue(finger.waitForNonExistence(timeout: 6))
        checkDraft()
        tap(button("chat-minimize"))
        XCTAssertTrue(input.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.scrollViews["writing-surface"].firstMatch.hasValue("0", within: 8))
        XCTAssertTrue(button("note-page-count").hasValue("第 1 页，共 2 页", within: 8))
        XCTAssertTrue(home.hasValue(book.uuidString, within: 8))
    }
}
