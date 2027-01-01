import UIKit
import XCTest

extension SettingsNavigationTests {
    @MainActor func testSettingsAndQuestionBoardKeepTheirOwnCloseWithoutAFloatingLiveLaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let book = UUID().uuidString
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-nativeTutorial.firstOffer","seen",
                               "-nativePrivacyNoticeSeen","YES","-focusMode","NO"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = book
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        let device = XCUIDevice.shared, original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        device.orientation = .portrait
        app.launch()
        func button(_ id:String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ control:XCUIElement,file:StaticString = #filePath,line:UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within:12),file:file,line:line)
            XCTAssertTrue(control.isEnabled,file:file,line:line)
            control.tap()
        }
        let launch = button("global-live")
        let keyboard = button("live-keyboard-direct")
        func assertNoFloatingLive() {
            XCTAssertFalse(launch.isHittable)
            XCTAssertFalse(keyboard.isHittable)
            XCTAssertFalse(button("live-orb").exists)
            XCTAssertFalse(button("live-close").exists)
            XCTAssertFalse(app.descendants(matching:.any)["live-input"].firstMatch.exists)
            XCTAssertFalse(button("reader-return-for-live").exists)
        }
        let shelf = button("library-board-"+book)
        let shelfQuestions = button("library-questions")
        let questionNavigation = app.navigationBars["题目本"].firstMatch
        let closeQuestions = questionNavigation.buttons["questions-close"].firstMatch
        let home = button("go-home")
        func awaitQuestionBoard() {
            XCTAssertTrue(questionNavigation.appears(within:10))
            XCTAssertTrue(closeQuestions.becomesHittable(within:10))
            let window = app.windows.firstMatch.frame
            XCTAssertTrue(window.contains(questionNavigation.frame))
            XCTAssertTrue(window.contains(closeQuestions.frame))
            XCTAssertLessThanOrEqual(questionNavigation.frame.minY-window.minY,questionNavigation.frame.height)
        }
        // Shelf question-board entry still uses its own guarded close.
        tap(shelfQuestions)
        awaitQuestionBoard()
        assertNoFloatingLive()
        tap(closeQuestions)
        XCTAssertTrue(questionNavigation.disappearsAfterInteraction(within:8))
        XCTAssertTrue(shelf.becomesHittable(within:10))
        XCTAssertTrue(launch.becomesHittable(within:10))
        tap(shelf)
        XCTAssertTrue(home.hasValue(book,within:10))
        XCTAssertTrue(app.scrollViews["writing-surface"].firstMatch.hasValue("0",within:8))

        tap(button("tool-settings"))
        let closeSettings = button("settings-close")
        XCTAssertTrue(closeSettings.becomesHittable(within:10))
        assertNoFloatingLive()
        tap(closeSettings)
        XCTAssertTrue(closeSettings.disappearsAfterInteraction(within:8))
        XCTAssertTrue(home.hasValue(book,within:10))
        XCTAssertTrue(launch.becomesHittable(within:10))

        // An editor can still intentionally open the QuestionBoard from its
        // existing tutor tools. No external AI question is entered/sent.
        tap(button("tool-search"))
        let learningTools = button("学习工具与偏好")
        tap(learningTools)
        let openQuestions = button("打开题目本")
        let transcript = app.scrollViews["chat-transcript"].firstMatch
        for _ in 0..<5 where !openQuestions.isHittable {
            if transcript.exists { transcript.swipeUp() }
        }
        tap(openQuestions)
        awaitQuestionBoard()
        assertNoFloatingLive()
        tap(closeQuestions)
        XCTAssertTrue(questionNavigation.disappearsAfterInteraction(within:8))
        XCTAssertTrue(home.becomesHittable(within:10))
        XCTAssertTrue(home.hasValue(book,within:10))
        XCTAssertTrue(launch.becomesHittable(within:10))
        XCTAssertFalse(button("live-close").exists)
    }
}
