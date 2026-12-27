import XCTest

extension WritingTests {
    @MainActor
    func testWritingDirectSendOnPageFourAllowsPausesCompletesAndRetracts() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let id = UUID().uuidString
        app.launchEnvironment["MW_UI_SCAN_BOOK"] = id
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-nativeTutorial.firstOffer","seen","-nativePrivacyNoticeSeen","YES","-imageOCR","YES"]
        let initial = XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = initial.isPortrait || initial.isLandscape ? initial : .portrait
        }
        app.launch()
        func capture(_ name:String) {
            // Capture the settled native drawing, not a frame still in
            // the presentation pipeline from the preview.
            if !name.contains("motion") { RunLoop.current.run(until:Date(timeIntervalSinceNow:0.85)) }
            let shot = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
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
        XCTAssertTrue(field.hasValue("帮我把这张 PDF 所有的呢卷子里面所有的答案都给我用铅笔写在题号下面，然后在每段题下面呢去给我来一段小小的讲解吧，要中文的讲解，然后呢就是大概讲一下这道题为什么选这个包括怎么判断 然后做一些笔记吧，题上面你也可以做一些荧光笔的圈划什么的。",within:6),app.debugDescription)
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
        XCTAssertTrue(undo.becomesEnabled(within:40),app.debugDescription)
        tap("tutor-write-pause")
        let pause = button("tutor-write-pause")
        XCTAssertEqual(pause.label,"继续书写")
        let progress = button("tutor-write-progress")
        XCTAssertTrue(progress.label.contains("1/11"),progress.label)
        capture("PaperReview-first")
        tap("tutor-write-progress")
        XCTAssertTrue(button("4 · 11").appears(within:8),app.debugDescription)
        tap("tutor-write-resume")
        for index in 0..<22 {
            capture("PaperReview-motion\(index)")
            RunLoop.current.run(until:Date(timeIntervalSinceNow:0.185))
        }
        let complete = app.buttons.matching(NSPredicate(format:"identifier == %@ AND label CONTAINS %@",
                                                        "tutor-write-progress","书写结束")).firstMatch
        XCTAssertTrue(complete.appears(within:320),app.debugDescription)
        XCTAssertTrue(complete.label.contains("34"),complete.label)
        capture("PaperReview-finish")
        RunLoop.current.run(until:Date(timeIntervalSinceNow:2.0))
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
