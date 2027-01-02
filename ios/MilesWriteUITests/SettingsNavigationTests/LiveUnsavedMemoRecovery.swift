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
            XCTAssertTrue(control.becomesEnabled(within:12),id,file:file,line:line)
            control.tap()
        }
        tap("library-board-"+notebook)
        XCTAssertTrue(button("go-home").hasValue(notebook,within:10))
        tap("global-live")
        let content = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@", "Live recovery fixture: 42")).firstMatch
        // The failure is a real rejected draft write on a temporary fixture
        // notebook. No remote model or microphone is involved.
        XCTAssertTrue(content.appears(within:10))
        let unsaved = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","便签仅暂存在内存")).firstMatch
        XCTAssertTrue(unsaved.appears(within:8))
        XCTAssertEqual(button("live-pin").label,"写入新页")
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
        XCTAssertTrue(unsaved.appears(within:8))
        XCTAssertEqual(button("live-pin").label,"写入新页")
        XCTAssertTrue(close.becomesHittable(within:8))
        XCTAssertFalse(offer.exists)
        tap("live-close")
        let warning = app.sheets["便签尚未保存"].firstMatch
        XCTAssertTrue(warning.appears(within:8))
        let copy = warning.buttons["复制并结束"].firstMatch
        XCTAssertTrue(copy.becomesHittable(within:8))
        XCTAssertTrue(copy.isEnabled)
        let stay = warning.buttons["留在这里"].firstMatch
        if stay.exists {
            XCTAssertTrue(stay.becomesHittable(within:8))
            stay.tap()
        } else {
            // iPadOS displays this confirmation as a popover and omits the
            // cancel-role button. The failed run's actual accessibility tree
            // exposed the system dismiss region and the single Copy action.
            let popover = app.popovers.firstMatch
            XCTAssertTrue(popover.appears(within:8))
            let dismissRegion = app.otherElements["PopoverDismissRegion"].firstMatch
            XCTAssertTrue(dismissRegion.becomesHittable(within:8))
            XCTAssertFalse(popover.frame.contains(CGPoint(x:dismissRegion.frame.midX,y:dismissRegion.frame.midY)))
            dismissRegion.tap()
        }
        XCTAssertTrue(warning.waitForNonExistence(timeout:8))
        XCTAssertTrue(content.appears(within:8))
        XCTAssertTrue(unsaved.appears(within:8))
        XCTAssertEqual(button("live-pin").label,"写入新页")
        XCTAssertTrue(close.becomesHittable(within:8))
        XCTAssertFalse(offer.exists)
        attachPreview(app,"Recovered unsaved Live memo")
    }
}
