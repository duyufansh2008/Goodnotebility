import XCTest

extension WritingTests {
    // This fixture never starts a microphone. Exercise the real UI and
    // scene transitions. Audio continuity and Data Protection need hardware.
    @MainActor
    func testBackgroundRecordingRequiresAChoiceForEachTake() {
        continueAfterFailure = false
        let a = UUID().uuidString, b = UUID().uuidString
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_INTERRUPTED_RECORDING"] = b
        app.launch()

        let card = app.buttons["library-board-" + b].firstMatch
        let record = app.buttons["record-audio"].firstMatch
        let home = app.buttons["go-home"].firstMatch
        let enabled = "正在录音，本次已开启后台录音"

        func choose(_ label: String, expected: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(record.becomesHittable(within: 8), file: file, line: line)
            record.press(forDuration: 1)
            let action = app.buttons[label].firstMatch
            XCTAssertTrue(action.becomesHittable(within: 6), file: file, line: line)
            action.tap()
            XCTAssertTrue(record.hasValue(expected, within: 6), file: file, line: line)
        }

        XCTAssertTrue(card.becomesHittable(within: 15))
        card.tap()
        XCTAssertTrue(home.hasValue(b, within: 8))
        XCTAssertTrue(record.becomesHittable(within: 8))
        record.tap()
        XCTAssertTrue(record.hasValue("正在录音", within: 6))
        choose("锁屏或切换应用时继续本次录音", expected: enabled)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(home.hasValue(b, within: 8))
        XCTAssertTrue(record.hasValue(enabled, within: 6))
        choose("关闭本次后台录音", expected: "正在录音")
        choose("锁屏或切换应用时继续本次录音", expected: enabled)
        record.tap()
        let failure = app.alerts["录音笔记"].firstMatch
        XCTAssertTrue(failure.appears(within: 8))
        XCTAssertTrue(failure.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "中断的原始录音")).firstMatch.exists)
        failure.buttons["好"].tap()
        XCTAssertTrue(failure.disappearsAfterInteraction(within: 6))
        XCTAssertTrue(record.becomesHittable(within: 8))
        XCTAssertEqual(record.label, "开始录音")
        record.tap()
        XCTAssertTrue(record.hasValue("正在录音", within: 6))
        XCTAssertTrue(home.hasValue(b, within: 6))
    }
}
