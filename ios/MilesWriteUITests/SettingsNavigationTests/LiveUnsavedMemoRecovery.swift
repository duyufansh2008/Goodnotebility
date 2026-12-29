import XCTest

extension SettingsNavigationTests {
    @MainActor func testUnsavedLiveMemoCanBeRecoveredAfterVisitingAnotherApp() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-focusMode", "NO"]
        let notebook = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = notebook
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_LIVE_UNSAVED_MEMO"] = notebook
        app.launch()
        func button(_ id:String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ id:String,file:StaticString = #filePath,line:UInt = #line) {
            let control = button(id)
            XCTAssertTrue(control.becomesHittable(within:12),id,file:file,line:line)
            XCTAssertTrue(control.isEnabled,id,file:file,line:line)
            control.tap()
        }
        tap("library-board-"+notebook)
        XCTAssertTrue(button("go-home").hasValue(notebook,within:10))
        tap("global-live")
        let content = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "Live recovery fixture: 42")).firstMatch
        // The failure is a real rejected draft write on a temporary fixture
        // notebook. No remote model or microphone is involved.
        XCTAssertTrue(content.appears(within:10))
        let close = button("live-close")
        XCTAssertTrue(close.becomesHittable(within:8))
        let offer = button("live-recover-unsaved")
        XCTAssertFalse(offer.exists)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for:.runningBackground,timeout:10) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(offer.becomesHittable(within:12))
        XCTAssertFalse(close.exists)
        tap("live-recover-unsaved")
        XCTAssertTrue(content.appears(within:12))
        XCTAssertTrue(close.becomesHittable(within:8))
        XCTAssertFalse(offer.exists)
        tap("live-close")
        let stay = app.buttons["留在这里"].firstMatch
        XCTAssertTrue(stay.becomesHittable(within:8))
        stay.tap()
        XCTAssertTrue(content.appears(within:8))
        attachPreview(app,"Recovered unsaved Live memo")
    }
}
