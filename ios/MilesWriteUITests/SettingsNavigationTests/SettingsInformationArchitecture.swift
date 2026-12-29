import XCTest

extension SettingsNavigationTests {
    @MainActor func testBoardSettingsLinksToOneTutorPrivacySectionAndKeepsLargeShelfManagement() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        let a = UUID().uuidString, b = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_COURSE_B"] = b
        app.launch()
        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 12), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        tap(button("library-board-" + b))
        XCTAssertTrue(button("go-home").hasValue(b, within: 10))
        tap(button("tool-settings"))
        let boardPage = button("settings-page-book.closed")
        let strip = app.scrollViews.containing(.button, identifier: "settings-page-pencil.tip").firstMatch
        func openBoardPage() {
            for _ in 0..<8 {
                if boardPage.isHittable { break }
                if strip.exists { strip.swipeRight() }
            }
            if !boardPage.isHittable {
                for _ in 0..<8 where strip.exists && !boardPage.isHittable { strip.swipeLeft() }
            }
            tap(boardPage)
        }
        openBoardPage()
        let boardList = app.scrollViews["settings-content-book.closed"].firstMatch
        func reveal(_ control: XCUIElement, in list: XCUIElement, up: Bool = true, requireHittable:Bool = true,
                    file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(list.becomesHittable(within: 10), file: file, line: line)
            for _ in 0..<12 {
                if control.exists {
                    let frame = control.frame
                    if !frame.isEmpty, list.frame.contains(CGPoint(x:frame.midX,y:frame.midY)),
                       !requireHittable || control.isHittable { break }
                    if !frame.isEmpty && frame.midY < list.frame.minY {
                        list.swipeDown()
                        continue
                    }
                }
                if up { list.swipeUp() } else { list.swipeDown() }
            }
            XCTAssertTrue(control.appears(within:8),file:file,line:line)
            if requireHittable {
                XCTAssertTrue(control.becomesHittable(within:8),file:file,line:line)
            }
            XCTAssertTrue(list.frame.contains(CGPoint(x:control.frame.midX,y:control.frame.midY)),file:file,line:line)
        }

        let model = button("settings-ai-models")
        XCTAssertTrue(model.appears(within: 8))
        let shortcut = button("settings-open-tutor-privacy")
        XCTAssertTrue(shortcut.appears(within: 8))
        let scope = app.switches["settings-tutor-workspace-scope"].firstMatch
        let summon = app.switches["settings-tutor-summon"].firstMatch
        let screenshot = app.switches["settings-tutor-hold-screenshot"].firstMatch
        XCTAssertFalse(scope.exists)
        XCTAssertFalse(summon.exists)
        XCTAssertFalse(screenshot.exists)
        reveal(shortcut,in:boardList)
        tap(shortcut)
        let tutorList = app.scrollViews["settings-content-lock.bubble"].firstMatch
        XCTAssertTrue(tutorList.appears(within: 8))
        XCTAssertTrue(model.appears(within: 8))
        reveal(scope,in:tutorList)
        XCTAssertEqual(app.switches.matching(identifier: "settings-tutor-workspace-scope").count,1)
        reveal(summon,in:tutorList)
        reveal(screenshot,in:tutorList,requireHittable:false) // may legitimately be disabled before setup
        XCTAssertFalse(shortcut.exists)
        // Switches are device preferences, so preserve the original valid
        // pair after exercising the local dependency. No question/screenshot
        // is sent; only the controls in a disposable guest note are used.
        let originalSummon = try XCTUnwrap(summon.value as? String)
        let originalScreenshot = try XCTUnwrap(screenshot.value as? String)
        XCTAssertTrue(["0","1"].contains(originalSummon))
        XCTAssertTrue(["0","1"].contains(originalScreenshot))
        func setSwitch(_ control:XCUIElement,to value:String) throws {
            reveal(control,in:tutorList)
            let row = control.frame
            // SwiftUI exposes both the full labelled row and the actual native
            // switch. On iPad, 90% of a wide row can still be outside the latter.
            let visibleList = tutorList.frame
            let native = app.switches.allElementsBoundByIndex.filter { candidate in
                let frame = candidate.frame
                let center = CGPoint(x:frame.midX,y:frame.midY)
                return candidate.identifier.isEmpty && !frame.isEmpty && visibleList.contains(center) &&
                    frame.width < row.width && abs(frame.midY - row.midY) <= 2 &&
                    row.contains(center) && frame.midX > row.midX
            }
            XCTAssertEqual(native.count,1,"Expected the one native switch in the labelled row")
            let toggle = try XCTUnwrap(native.first)
            XCTAssertEqual(toggle.value as? String,control.value as? String)
            if control.value as? String != value {
                XCTAssertTrue(control.isEnabled)
                tap(toggle)
            }
            XCTAssertTrue(control.hasValue(value,within:8))
            XCTAssertTrue(toggle.hasValue(value,within:8))
        }
        func returnToTutorFromBoard() {
            openBoardPage()
            reveal(shortcut,in:boardList)
            tap(shortcut)
            XCTAssertTrue(tutorList.appears(within:8))
        }
        try setSwitch(summon,to:"1")
        try setSwitch(screenshot,to:"1")
        returnToTutorFromBoard()
        reveal(summon,in:tutorList)
        XCTAssertTrue(summon.hasValue("1",within:8))
        XCTAssertTrue(screenshot.hasValue("1",within:8))
        try setSwitch(summon,to:"0")
        XCTAssertTrue(screenshot.hasValue("0",within:8))
        XCTAssertFalse(screenshot.isEnabled)
        returnToTutorFromBoard()
        try setSwitch(summon,to:"1")
        XCTAssertTrue(screenshot.hasValue("0",within:8))
        XCTAssertTrue(screenshot.isEnabled)
        if originalSummon == "1" {
            try setSwitch(screenshot,to:originalScreenshot)
        } else {
            // A disabled summon must never restore an inconsistent enabled
            // screenshot preference from an older test.
            try setSwitch(summon,to:"0")
            XCTAssertTrue(screenshot.hasValue("0",within:8))
        }
        openBoardPage()
        XCTAssertFalse(scope.exists)
        XCTAssertFalse(summon.exists)
        XCTAssertFalse(screenshot.exists)
        XCTAssertTrue(model.appears(within: 8))

        let currentRemove = button("settings-remove-" + b)
        let otherRemove = button("settings-remove-" + a)
        let otherOpen = button("settings-open-" + a)
        reveal(currentRemove,in:boardList)
        XCTAssertFalse(otherRemove.exists)
        XCTAssertFalse(otherOpen.exists)
        // The native disclosure has an exact visible title. Its children
        // must retain their own notebook identifiers after it expands.
        let disclosures = boardList.buttons.matching(NSPredicate(format:"label == %@", "画板列表"))
        let disclosure = disclosures.firstMatch
        reveal(disclosure,in:boardList)
        XCTAssertEqual(disclosures.count,1)
        tap(disclosure)
        reveal(otherRemove,in:boardList)
        XCTAssertTrue(otherOpen.exists)
        XCTAssertEqual(disclosures.count,1)
        XCTAssertEqual(boardList.buttons.matching(identifier:"settings-remove-" + b).count,1)
        XCTAssertEqual(boardList.buttons.matching(identifier:"settings-remove-" + a).count,1)
        XCTAssertEqual(boardList.buttons.matching(identifier:"settings-open-" + a).count,1)
        // Archive and restore only the selected other fixture; it must never open.
        tap(otherRemove)
        tap(app.alerts.buttons["移除"].firstMatch)
        XCTAssertTrue(otherRemove.waitForNonExistence(timeout: 8))
        let restore = button("settings-restore-"+a)
        reveal(restore,in:boardList)
        tap(restore)
        XCTAssertTrue(restore.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS %@", "已恢复到画板列表")).firstMatch.appears(within: 5))
        // Verify the actual restored notebook is back in the expanded list,
        // not just that the receipt appeared.
        reveal(otherRemove,in:boardList,up:false)
        XCTAssertTrue(otherOpen.exists)
        XCTAssertEqual(boardList.buttons.matching(identifier:"settings-remove-" + a).count,1)
        XCTAssertEqual(boardList.buttons.matching(identifier:"settings-open-" + a).count,1)
        XCTAssertEqual(boardList.buttons.matching(identifier:"settings-remove-" + b).count,1)
        tap(button("settings-close"))
        XCTAssertTrue(button("go-home").hasValue(b,within: 10))
    }
}
