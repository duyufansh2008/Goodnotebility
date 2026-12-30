import UIKit
import XCTest

extension WritingTests {
    @MainActor func testReaderReturnForLiveFirstClosesNormallyAndRequiresAnExplicitKeyboardLaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let book = UUID().uuidString
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-nativeTutorial.firstOffer","seen",
                               "-nativePrivacyNoticeSeen","YES","-fingerDrawing","YES",
                               "-readerThumbnails","YES","-focusMode","NO"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = book
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_SPREAD_B"] = book
        app.launchEnvironment["MW_UI_SPREAD_WINDOW"] = "full"
        let device = XCUIDevice.shared, orientation = device.orientation
        defer {
            app.terminate()
            device.orientation = orientation.isValidInterfaceOrientation ? orientation : .portrait
        }
        device.orientation = .landscapeLeft
        app.launch()
        func button(_ id:String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ control:XCUIElement,file:StaticString = #filePath,line:UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within:12),file:file,line:line)
            XCTAssertTrue(control.isEnabled,file:file,line:line)
            control.tap()
        }
        let home = button("go-home"), fileTool = button("tool-file")
        let surface = app.scrollViews["writing-surface"].firstMatch
        let position = app.sliders["页码"].firstMatch
        let reader = app.navigationBars["运动学.pdf"].firstMatch
        let readerReturn = reader.buttons["reader-return-for-live"].firstMatch
        let launch = button("global-live")
        let directKeyboard = button("live-keyboard-direct")
        let liveInput = app.descendants(matching:.any)["live-input"].firstMatch
        func assertLiveNotStarted() {
            XCTAssertFalse(button("live-orb").exists)
            XCTAssertFalse(button("live-close").exists)
            XCTAssertFalse(liveInput.exists)
        }
        func openFixtureCard() {
            let card = button("library-board-"+book)
            XCTAssertTrue(card.becomesHittable(within:12))
            let window = app.windows.firstMatch
            let initial = window.frame.size
            let wide = CGSize(width:max(initial.width,initial.height),height:min(initial.width,initial.height))
            XCTAssertTrue(window.wait(for: \.frame.size,toEqual:wide,timeout:8))
            XCTAssertGreaterThan(window.frame.width,window.frame.height)
            XCTAssertTrue(window.frame.contains(card.frame))
            tap(card)
        }
        func openHandout() {
            XCTAssertTrue(home.hasValue(book,within:10))
            XCTAssertTrue(surface.becomesHittable(within:8))
            tap(fileTool)
            let files = app.descendants(matching:.any)["file-panel"].firstMatch
            tap(files.buttons["运动学.pdf"].firstMatch)
            XCTAssertTrue(files.disappearsAfterInteraction(within:6))
            tap(button("打开或编辑"))
            XCTAssertTrue(reader.appears(within:8))
            XCTAssertTrue(position.appears(within:8))
            XCTAssertTrue(fileTool.disappearsAfterInteraction(within:6))
            XCTAssertTrue(surface.disappearsAfterInteraction(within:6))
            XCTAssertFalse(launch.isHittable)
            XCTAssertFalse(directKeyboard.isHittable)
            assertLiveNotStarted()
            XCTAssertTrue(reader.buttons["完成"].becomesHittable(within:8))
            XCTAssertTrue(readerReturn.becomesHittable(within:8))
            XCTAssertEqual(readerReturn.label,"返回画板后手动开启 Live")
        }
        func awaitCanvas() {
            XCTAssertTrue(reader.disappearsAfterInteraction(within:8))
            XCTAssertTrue(position.disappearsAfterInteraction(within:8))
            XCTAssertTrue(home.becomesHittable(within:8))
            XCTAssertTrue(home.hasValue(book,within:8))
            XCTAssertTrue(surface.appears(within:8))
            XCTAssertTrue(surface.becomesHittable(within:8))
            XCTAssertTrue(fileTool.becomesHittable(within:8))
            XCTAssertTrue(launch.becomesHittable(within:8))
            assertLiveNotStarted()
        }

        openFixtureCard()
        openHandout()
        XCTAssertTrue(position.hasValue("第 1 页，共 3 页",within:8))
        tap(button("reader-page-next"))
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页",within:8))

        // Leave a real synthetic PDF mark before the alternate return.
        let markup = button("批注")
        XCTAssertTrue(markup.hasValue("第 3 页",within:8))
        tap(markup)
        let third = app.navigationBars["批注第 3 页"].firstMatch
        let save = third.buttons["保存"].firstMatch
        XCTAssertTrue(save.becomesEnabled(within:8))
        app.coordinate(withNormalizedOffset:.init(dx:0.42,dy:0.47)).press(forDuration:0.1,
            thenDragTo:app.coordinate(withNormalizedOffset:.init(dx:0.58,dy:0.54)))
        XCTAssertTrue(save.hasValue("edited",within:8))
        tap(save)
        XCTAssertTrue(third.disappearsAfterInteraction(within:10))
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页",within:8))

        tap(readerReturn)
        awaitCanvas() // The reader is gone; Live definitely has not opened.
        // Handle the existing context menu and the separately audited visible
        // keyboard menu; neither path invokes the actual microphone.
        if directKeyboard.isHittable {
            tap(directKeyboard)
        } else {
            if launch.label == "选择 Live 输入方式" { tap(launch) }
            else { launch.press(forDuration:1) }
            let typing = app.buttons.matching(NSPredicate(format:
                "identifier == %@ OR label == %@ OR label == %@","live-keyboard","键盘输入","Live 键盘输入")).firstMatch
            tap(typing)
        }
        XCTAssertTrue(liveInput.appears(within:10))
        let send = button("live-send")
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled)
        tap(button("live-close"))
        XCTAssertTrue(liveInput.waitForNonExistence(timeout:8))

        // The same physical document/page and annotation are still there;
        // the ordinary Done path also remains independently available.
        openHandout()
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页",within:8))
        tap(button("目录"))
        let filter = app.segmentedControls.buttons["批注"].firstMatch
        tap(filter)
        XCTAssertTrue(filter.wait(for: \.isSelected,toEqual:true,timeout:8))
        let saved = button("reader-thumbnail-3")
        XCTAssertTrue(saved.becomesHittable(within:8))
        XCTAssertTrue(saved.label.contains("批注"))
        XCTAssertTrue(button("reader-thumbnail-1").waitForNonExistence(timeout:8))
        XCTAssertTrue(button("reader-thumbnail-2").waitForNonExistence(timeout:8))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@","reader-thumbnail-")).count,1)
        tap(saved)
        XCTAssertTrue(filter.disappearsAfterInteraction(within:8))
        tap(reader.buttons["完成"].firstMatch)
        awaitCanvas()

        tap(home)
        XCTAssertTrue(button("library-board-"+book).becomesHittable(within:10))
        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launch()
        openFixtureCard()
        openHandout()
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页",within:8))
        tap(button("目录"))
        tap(filter)
        XCTAssertTrue(filter.wait(for: \.isSelected,toEqual:true,timeout:8))
        XCTAssertTrue(saved.becomesHittable(within:8))
        XCTAssertTrue(saved.label.contains("批注"))
        XCTAssertTrue(button("reader-thumbnail-1").waitForNonExistence(timeout:8))
        XCTAssertTrue(button("reader-thumbnail-2").waitForNonExistence(timeout:8))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@","reader-thumbnail-")).count,1)
        tap(saved)
        XCTAssertTrue(filter.disappearsAfterInteraction(within:8))
        tap(reader.buttons["完成"].firstMatch)
        awaitCanvas()
    }
}
