import XCTest

extension SettingsNavigationTests {
    @MainActor
    func testShelfSettingsNeverShowHiddenPaperControlsAndEditorNamesItsPage() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        func tap(_ control: XCUIElement) {
            XCTAssertTrue(control.becomesHittable(within: 10))
            control.tap()
        }
        let create = app.buttons["library-create"].firstMatch
        let close = app.buttons["settings-close"].firstMatch
        tap(app.buttons["library-settings"].firstMatch)
        XCTAssertTrue(app.staticTexts["应用外观"].firstMatch.appears(within: 8))
        XCTAssertTrue(app.staticTexts["settings-paper-open-board"].firstMatch.appears(within: 8))
        XCTAssertFalse(app.buttons["本页纹理"].exists)
        XCTAssertFalse(app.buttons["画板纹理"].exists)
        XCTAssertFalse(app.buttons["整本底色"].exists)
        XCTAssertFalse(app.buttons["画板底色"].exists)
        tap(close)
        tap(create)

        let editorSettings = app.buttons["tool-settings"].firstMatch
        let paper = app.scrollViews["writing-surface"].firstMatch
        XCTAssertTrue(paper.hasValue("0", within: 10))
        tap(editorSettings)
        let pattern = app.buttons["本页纹理"].firstMatch
        let tone = app.buttons["整本底色"].firstMatch
        XCTAssertTrue(app.staticTexts["settings-paper-book"].firstMatch.appears(within: 8))
        let page = app.staticTexts["settings-paper-page"].firstMatch
        XCTAssertTrue(page.appears(within: 8))
        XCTAssertEqual(page.label, "第 1 页")
        XCTAssertTrue(pattern.becomesHittable(within: 8))
        XCTAssertTrue(tone.appears(within: 8))
        XCTAssertTrue(pattern.hasValue("空白", within: 8))
        tap(pattern)
        tap(app.buttons["方格"].firstMatch)
        XCTAssertTrue(pattern.hasValue("方格", within: 8))
        tap(close)
        XCTAssertTrue(paper.hasValue("0", within: 8))
        // Settings save to the real note; the undo path remains the existing
        // page-pattern change rather than a global preference.
        tap(editorSettings)
        XCTAssertTrue(pattern.hasValue("方格", within: 8))
        tap(close)
        let undo = app.buttons["undo-action"].firstMatch
        XCTAssertTrue(undo.becomesEnabled(within: 8))
        tap(undo)
        tap(editorSettings)
        XCTAssertTrue(pattern.hasValue("空白", within: 8))
        tap(close)
        XCTAssertTrue(paper.hasValue("0", within: 8))
    }
}
