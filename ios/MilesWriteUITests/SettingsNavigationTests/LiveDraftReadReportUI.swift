import XCTest

extension SettingsNavigationTests {
    @MainActor func testLiveDraftNoticeKeepsReadableNotesAvailableAndRetriesUnknownFiles() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-focusMode", "NO"]
        let b = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_LIVE_READ_REPORT"] = b
        app.launch()
        func button(_ id:String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ id:String,file:StaticString = #filePath,line:UInt = #line) {
            let control = button(id)
            XCTAssertTrue(control.becomesHittable(within:12),id,file:file,line:line)
            XCTAssertTrue(control.isEnabled,id,file:file,line:line)
            control.tap()
        }
        tap("library-board-"+b)
        XCTAssertTrue(button("go-home").hasValue(b,within:10))
        let drafts = button("live-drafts")
        let warning = app.staticTexts["live-draft-unconfirmed"].firstMatch
        func partial() {
            XCTAssertTrue(drafts.becomesHittable(within:10))
            XCTAssertEqual(drafts.label,"本页便签 · 1")
            XCTAssertTrue(warning.appears(within:8))
            XCTAssertEqual(warning.label,"未能确认 1 个草稿文件。")
            XCTAssertTrue(button("live-draft-retry").becomesHittable(within:8))
        }
        partial()
        tap("live-draft-retry")
        partial() // Still damaged: must neither promise repair nor hide the remaining file.
        tap("live-drafts")
        let content = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "Recovered fixture 7")).firstMatch
        XCTAssertTrue(content.appears(within:10))
        tap("live-close")
        XCTAssertTrue(button("live-close").waitForNonExistence(timeout:8))
        partial() // Opening the valid note does not delete the unverified file.
        attachPreview(app,"Partial Live note recovery")
    }
}
