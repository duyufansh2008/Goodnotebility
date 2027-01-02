import XCTest

extension SettingsNavigationTests {
    @MainActor
    func testLiveReadAloudToggleExposesActionAndStateWithoutStartingTheMicrophone() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launch()

        func button(_ id: String) -> XCUIElement {
            let item = app.buttons[id].firstMatch
            XCTAssertTrue(item.becomesHittable(within: 12), id)
            XCTAssertTrue(item.isEnabled, id)
            return item
        }

        // Only use the normal keyboard entry. Do not trigger the microphone
        // permission dialog or submit a question to a configured receiver.
        button("global-live").press(forDuration: 0.8)
        button("live-keyboard").tap()
        let editor = app.descendants(matching: .any)["live-input"].firstMatch
        XCTAssertTrue(editor.appears(within: 8))

        let read = button("live-read-aloud-control")
        let input = button("live-input-mode-control")
        XCTAssertTrue(input.hasValue("键盘输入已展开", within: 6))
        XCTAssertEqual(input.label, "改用语音输入")
        for control in [read, input] {
            XCTAssertGreaterThanOrEqual(control.frame.width, 43.9)
            XCTAssertGreaterThanOrEqual(control.frame.height, 43.9)
        }

        let originalValue = read.value as? String
        XCTAssertTrue(originalValue == "朗读已开启" || originalValue == "朗读已关闭")
        let originallyOn = originalValue == "朗读已开启"
        XCTAssertEqual(read.label, originallyOn ? "关闭朗读" : "开启朗读")
        let changedValue = originallyOn ? "朗读已关闭" : "朗读已开启"
        read.tap()
        XCTAssertTrue(read.hasValue(changedValue, within: 6))
        XCTAssertEqual(read.label, originallyOn ? "开启朗读" : "关闭朗读")
        XCTAssertEqual(input.value as? String, "键盘输入已展开")
        XCTAssertEqual(input.label, "改用语音输入")
        XCTAssertTrue(editor.exists)
        let send = app.buttons["live-send"].firstMatch
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled)

        // Restore the original global read-aloud preference in this same
        // untouched session. The input mode must never have been toggled.
        read.tap()
        XCTAssertTrue(read.hasValue(originalValue ?? "", within: 6))
        XCTAssertEqual(read.label, originallyOn ? "关闭朗读" : "开启朗读")
        XCTAssertEqual(input.value as? String, "键盘输入已展开")
        XCTAssertTrue(editor.exists)
        button("live-close").tap()
        XCTAssertTrue(read.waitForNonExistence(timeout: 6))
        XCTAssertTrue(button("global-live").isHittable)
    }
}
