import XCTest

extension SettingsNavigationTests {
    @MainActor
    func testTutorSpeechStopsOnlyAfterLeavingForShelfAndDoesNotRestart() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "--fixture-tutor-speech"]
        let notebook = UUID()
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = notebook.uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launch()

        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
            let control = button(id)
            XCTAssertTrue(control.becomesHittable(within: 12), id, file: file, line: line)
            XCTAssertTrue(control.isEnabled, id, file: file, line: line)
            control.tap()
        }

        tap("library-board-" + notebook.uuidString)
        let home = button("go-home")
        XCTAssertTrue(home.hasValue(notebook.uuidString, within: 10))
        tap("tool-search")
        tap("朗读回答")
        let stop = button("停止朗读")
        XCTAssertTrue(stop.becomesHittable(within: 8))
        let first = try XCTUnwrap(stop.value as? String)
        let answer = try XCTUnwrap(UUID(uuidString: String(first.prefix(36))))
        XCTAssertEqual(first, answer.uuidString + ":0")

        // Hide the panel but stay on this paper. Reopening must still expose Stop.
        tap("chat-minimize")
        XCTAssertTrue(stop.waitForNonExistence(timeout: 6))
        tap("tool-search")
        XCTAssertTrue(stop.hasValue(first, within: 8))
        tap("chat-minimize")
        XCTAssertTrue(stop.waitForNonExistence(timeout: 6))
        tap("go-home")
        XCTAssertTrue(button("library-create").becomesHittable(within: 10))
        tap("library-board-" + notebook.uuidString)
        XCTAssertTrue(home.hasValue(notebook.uuidString, within: 10))
        tap("tool-search")

        // Verify a real stop for the original answer, not just a hidden button or a fresh panel.
        let read = button("朗读回答")
        XCTAssertTrue(read.hasValue(answer.uuidString + ":1", within: 8))
        tap("朗读回答")
        XCTAssertTrue(stop.hasValue(answer.uuidString + ":1", within: 8),
                      "A late cancellation must leave the replay of the same answer active")
        tap("停止朗读")
        XCTAssertTrue(read.hasValue(answer.uuidString + ":2", within: 8))
        tap("chat-close")
        XCTAssertTrue(read.waitForNonExistence(timeout: 6))
    }
}
