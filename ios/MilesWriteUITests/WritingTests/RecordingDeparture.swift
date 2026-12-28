import XCTest

extension WritingTests {
    @MainActor
    func testUnfinishedRecordingRequiresAnExplicitChoiceBeforeChangingNotebooksOrReturningHome() {
        continueAfterFailure = false
        let a = UUID().uuidString, b = UUID().uuidString
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_INTERRUPTED_RECORDING"] = b
        app.launch()

        let home = app.buttons["go-home"].firstMatch
        let card = app.buttons["library-board-" + b].firstMatch
        let record = app.buttons["record-audio"].firstMatch
        let alert = app.alerts["录音草稿仍保留"].firstMatch
        let picker = app.buttons["board-picker"].firstMatch

        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        func attach(_ control: XCUIElement, _ name: String) {
            let preview = XCTAttachment(screenshot: control.screenshot())
            preview.name = name
            preview.lifetime = .keepAlways
            add(preview)
        }
        func start() {
            XCTAssertTrue(home.hasValue(b, within: 8))
            tap(record)
            XCTAssertTrue(record.hasValue("正在录音", within: 6))
        }
        func requestSwitch() {
            tap(picker)
            tap(app.buttons["Opening fixture A"].firstMatch)
            tap(app.alerts["要结束当前录音吗？"].buttons["结束录音并打开"])
            XCTAssertTrue(alert.appears(within: 8))
            XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "中断的原始录音")).firstMatch.exists)
        }

        tap(card)
        start()
        tap(app.buttons["tool-settings"].firstMatch)
        tap(app.buttons["settings-close"].firstMatch)
        XCTAssertTrue(home.hasValue(b, within: 5))
        XCTAssertTrue(record.hasValue("正在录音", within: 6))
        tap(home)
        let confirm = app.alerts["要结束当前录音吗？"].firstMatch
        XCTAssertTrue(confirm.buttons["结束录音并返回书架"].appears(within: 8))
        tap(confirm.buttons["继续录音"])
        XCTAssertTrue(confirm.disappearsAfterInteraction(within: 5))
        XCTAssertTrue(home.hasValue(b, within: 5))
        XCTAssertTrue(record.hasValue("正在录音", within: 6))
        requestSwitch()
        attach(alert, "Recording departure warning")
        tap(alert.buttons["留在本笔记"])
        XCTAssertTrue(alert.disappearsAfterInteraction(within: 5))
        XCTAssertTrue(home.hasValue(b, within: 5))
        XCTAssertTrue(record.becomesHittable(within: 5))
        XCTAssertEqual(record.label, "开始录音")

        let notice = app.staticTexts["recording-draft-notice"].firstMatch
        tap(home)
        tap(alert.buttons["仍然离开"])
        XCTAssertTrue(notice.appears(within: 8))
        XCTAssertTrue(notice.label.contains("Opening fixture B"))
        XCTAssertTrue(notice.label.contains("中断的原始录音"))
        tap(app.buttons["dismiss-recording-notice"].firstMatch)
        XCTAssertTrue(notice.disappearsAfterInteraction(within: 6))
        tap(card)
        start()
        requestSwitch()
        tap(alert.buttons["仍然离开"])
        XCTAssertTrue(app.staticTexts["opening-fixture-held"].firstMatch.appears(within: 12))
        XCTAssertTrue(home.hasValue(a, within: 6))
        XCTAssertTrue(notice.appears(within: 6))
        XCTAssertTrue(notice.label.contains("Opening fixture B"))
        XCTAssertTrue(notice.label.contains("中断的原始录音"))
        attach(notice, "Interrupted audio stays in the source notebook")
    }
}
