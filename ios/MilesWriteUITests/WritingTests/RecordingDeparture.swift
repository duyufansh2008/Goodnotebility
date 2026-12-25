import XCTest

extension WritingTests {
    @MainActor
    func testUnfinishedRecordingRequiresAnExplicitChoiceBeforeChangingNotebooksOrReturningHome() {
        verifyRecordingDeparture(sameTitle: false)
    }

    @MainActor
    func testLandscapeCurrentCourseKeepsRecordingAndNoticeNamesTheSourceAfterSwitching() {
        let device = XCUIDevice.shared
        let original = device.orientation
        defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
        device.orientation = .landscapeLeft
        verifyRecordingDeparture(sameTitle: true)
    }

    @MainActor
    private func verifyRecordingDeparture(sameTitle: Bool) {
        continueAfterFailure = false
        let a = UUID().uuidString, b = UUID().uuidString
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_INTERRUPTED_RECORDING"] = b
        if sameTitle { app.launchEnvironment["MW_UI_COURSE_B"] = b }
        let source = sameTitle ? "高等数学 · 课堂笔记" : "Opening fixture B"
        let destination = sameTitle ? "大学物理 · 课堂笔记" : "Opening fixture A"
        app.launch()
        defer { app.terminate() }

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
            tap(app.buttons[destination].firstMatch)
            XCTAssertTrue(alert.appears(within: 8))
            XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", source)).firstMatch.exists)
            XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "中断的原始录音")).firstMatch.exists)
        }

        tap(card)
        start()
        if sameTitle {
            let frame = app.windows.firstMatch.frame
            XCTAssertGreaterThan(frame.width, frame.height)
            tap(picker)
            tap(app.buttons[source].firstMatch)
            XCTAssertTrue(record.becomesHittable(within: 6))
            XCTAssertTrue(record.hasValue("正在录音", within: 6))
            XCTAssertTrue(home.hasValue(b, within: 6))
            XCTAssertFalse(alert.exists)
        }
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
        XCTAssertTrue(notice.label.contains(source))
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
        XCTAssertTrue(notice.label.contains(source))
        XCTAssertTrue(notice.label.contains("中断的原始录音"))
        attach(notice, "Interrupted audio stays in the source notebook")
    }
}
