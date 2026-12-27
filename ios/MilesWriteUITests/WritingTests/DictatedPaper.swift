import XCTest

extension WritingTests {
    @MainActor
    func testWritingDirectSendOnPageFourAllowsPausesCompletesAndRetracts() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let id = UUID().uuidString
        app.launchEnvironment["MW_UI_SCAN_BOOK"] = id
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-nativeTutorial.firstOffer","seen","-nativePrivacyNoticeSeen","YES"]
        let initial = XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = initial.isPortrait || initial.isLandscape ? initial : .portrait
        }
        app.launch()
        func capture(_ name:String) {
            let shot = XCTAttachment(screenshot:app.screenshot())
            shot.lifetime = .keepAlways
            shot.name = name
            add(shot)
        }
        func button(_ name:String) -> XCUIElement { app.buttons[name].firstMatch }
        func tap(_ name:String,file:StaticString = #filePath,line:UInt = #line) {
            let control = button(name)
            XCTAssertTrue(control.becomesHittable(within:15),app.debugDescription,file:file,line:line)
            XCTAssertTrue(control.becomesEnabled(within:8),file:file,line:line)
            control.tap()
        }
        tap("library-board-"+id)
        tap("tool-search")
        let field = app.descendants(matching:.any)["chat-input"].firstMatch
        XCTAssertTrue(field.becomesHittable(within:10),app.debugDescription)
        field.tap()
        field.typeKey("v",modifierFlags:.command)
        XCTAssertTrue(field.hasValue("你看他整个 PDF，你把每道题都给我一个答案把选项写带题后正下方并且在题目的右下方写上每道题的呢解析简短的解析。",within:6),app.debugDescription)
        tap("chat-send")
        let allow = button("tutor-write-allow")
        XCTAssertTrue(allow.appears(within:10),app.debugDescription)
        XCTAssertTrue(app.staticTexts["允许助教在这里书写吗？"].exists)
        XCTAssertTrue(app.staticTexts["1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11"].exists)
        XCTAssertFalse(button("chat-stop").exists)
        capture("PaperReview-consent")
        if !allow.isHittable { app.staticTexts["允许助教在这里书写吗？"].swipeUp() }
        tap("tutor-write-allow")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.appears(within:12),app.debugDescription)
        alert.buttons["允许发送"].tap()
        let undo = button("撤回上题")
        XCTAssertTrue(undo.becomesEnabled(within:25),app.debugDescription)
        tap("tutor-write-pause")
        let pause = button("tutor-write-pause")
        XCTAssertEqual(pause.label,"继续书写")
        let progress = button("tutor-write-progress")
        XCTAssertTrue(progress.label.contains("1/11"),progress.label)
        capture("PaperReview-first")
        tap("tutor-write-progress")
        XCTAssertTrue(button("4 · 11").appears(within:8),app.debugDescription)
        tap("快速")
        tap("tutor-write-resume")
        let complete = app.buttons.matching(NSPredicate(format:"identifier == %@ AND label CONTAINS %@",
                                                        "tutor-write-progress","书写结束")).firstMatch
        XCTAssertTrue(complete.appears(within:150),app.debugDescription)
        XCTAssertTrue(complete.label.contains("34"),complete.label)
        capture("PaperReview-complete")
        tap("撤回上题")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format:"identifier == %@ AND label CONTAINS %@",
                    "tutor-write-progress","33")).firstMatch.appears(within:8),app.debugDescription)
        tap("tutor-write-progress")
        tap("tutor-write-retract-all")
        XCTAssertTrue(undo.wait(for:\.isEnabled,toEqual:false,timeout:8),app.debugDescription)
        XCTAssertTrue(progress.label.contains("0"),progress.label)
        capture("PaperReview-restored")
    }
}
