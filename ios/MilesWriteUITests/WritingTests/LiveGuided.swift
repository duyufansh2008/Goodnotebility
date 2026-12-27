import XCTest

extension WritingTests {
    @MainActor
    func testLiveGuidedLessonAndFollowups() {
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
        func listening() {
            XCTAssertTrue(app.buttons.matching(NSPredicate(format:"identifier == %@ AND label == %@", "live-orb","发送")).firstMatch.appears(within:38),app.debugDescription)
        }
        func state(file:StaticString = #filePath,line:UInt = #line) -> String {
            let value = button("live-orb").value as? String ?? ""
            print("Live synthetic snapshot " + value)
            XCTAssertFalse(value.isEmpty,file:file,line:line)
            return value
        }
        capture("PaperReview-first")
        tap("chat-live")
        XCTAssertTrue(button("live-approve").appears(within:14),app.debugDescription)
        capture("PaperReview-consent")
        tap("live-approve")
        let grant = app.alerts.firstMatch.buttons["允许发送"]
        if grant.appears(within:6) { grant.tap() }
        for index in 0..<9 {
            capture("PaperReview-motion\(index)")
            RunLoop.current.run(until:Date(timeIntervalSinceNow:0.26))
        }
        listening()
        XCTAssertTrue(button("live-erase").exists,app.debugDescription)
        let first = state()
        XCTAssertTrue(first.contains("page=4,sheets=11"),first)
        XCTAssertFalse(first.contains("ink=0"),first)
        XCTAssertFalse(first.contains("graphs=0"),first)
        capture("PaperReview-finish")
        tap("live-orb")
        XCTAssertTrue(button("live-pause").appears(within:10),app.debugDescription)
        if grant.appears(within:5) { grant.tap() }
        listening()
        tap("live-orb")
        XCTAssertTrue(button("live-pin").appears(within:18),app.debugDescription)
        XCTAssertTrue(state().contains("page=3,sheets=11"))
        capture("PaperReview-complete")
        listening()
        tap("live-orb")
        XCTAssertTrue(button("live-pause").appears(within:10),app.debugDescription)
        listening()
        let added = state()
        XCTAssertTrue(added.contains("page=4,sheets=12"),added)
        XCTAssertTrue(added.contains("onSheet=0"),added)
        XCTAssertFalse(button("live-pin").exists)
        capture("PaperReview-motion9")
        tap("live-erase")
        XCTAssertTrue(button("live-erase").waitForNonExistence(timeout:10),app.debugDescription)
        let restored = state()
        XCTAssertTrue(restored.contains("sheets=11,ink=0,onSheet=0,graphs=0,annotations=0"),restored)
        capture("PaperReview-restored")
        tap("live-close")
        XCTAssertTrue(button("global-live").appears(within:10),app.debugDescription)
    }
}
