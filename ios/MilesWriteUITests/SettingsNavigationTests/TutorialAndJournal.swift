import XCTest

extension SettingsNavigationTests {
    @MainActor
    func testFilesTutorialAndJournalReturnToBoard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        // Settings can mount the desk before the first notebook is visible.
        // Exercise that cold path here and keep the text test opening paper first.
        let shelfSettings = app.buttons["library-settings"].firstMatch
        XCTAssertTrue(shelfSettings.appears(within: 15))
        XCTAssertTrue(shelfSettings.becomesHittable(within: 5))
        shelfSettings.tap()
        let dismiss = app.buttons["settings-close"].firstMatch
        XCTAssertTrue(dismiss.appears(within: 10))
        XCTAssertTrue(dismiss.becomesHittable(within: 5))
        dismiss.tap()
        XCTAssertTrue(dismiss.disappearsAfterInteraction(within: 5))
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.appears(within: 15))
        XCTAssertTrue(create.becomesHittable(within: 5))
        create.tap()

        func button(_ id: String) -> XCUIElement {
            let control = app.buttons[id].firstMatch
            XCTAssertTrue(control.appears(within: 10), "Missing button: \(id)")
            return control
        }
        func capture(_ name: String) {
            attachPreview(app, name)
        }

        let file = button("tool-file")
        XCTAssertTrue(file.becomesHittable(within: 8))
        let slot = file.frame
        file.tap()
        let fileImport = button("file-import")
        XCTAssertTrue(fileImport.isHittable)
        XCTAssertTrue(button("photo-import").isHittable)
        XCTAssertTrue(button("file-export-board").isHittable)
        capture("File panel")
        // Opening the panel must not move the hit point onto the graph tool.
        XCTAssertTrue(file.isSelected && file.isHittable)
        let selected = file.frame
        XCTAssertEqual(selected.midX, slot.midX, accuracy: 1)
        XCTAssertEqual(selected.midY, slot.midY, accuracy: 1)
        XCTAssertFalse(selected.intersects(button("graph-tool").frame))
        file.tap()
        XCTAssertTrue(fileImport.disappearsAfterInteraction(within: 5))
        let settings = button("tool-settings")
        XCTAssertTrue(settings.becomesHittable(within: 5))
        XCTAssertFalse(file.isSelected)
        settings.tap()
        let close = button("settings-close")
        capture("Paper settings")
        let about = app.buttons["settings-page-info.circle"].firstMatch
        let strip = app.scrollViews.containing(.button, identifier: "settings-page-pencil.tip").firstMatch
        for _ in 0..<4 where !about.isHittable && strip.exists { strip.swipeLeft() }
        button("settings-page-info.circle").tap()
        func waitForVersionLayout() {
            // The About page starts an automatic release lookup. Its result can
            // add a timestamp/status line above Help and move the tutorial while
            // XCTest is resolving its hit point. Wait for the existing lookup to
            // settle, not for a successful network response or a fixed delay.
            let update = app.buttons["check-for-updates"].firstMatch
            XCTAssertTrue(update.appears(within: 10), app.debugDescription)
            XCTAssertTrue(update.becomesEnabled(within: 35), app.debugDescription)
            XCTAssertTrue(update.wait(for: \.label, toEqual: "检查更新", timeout: 5), app.debugDescription)
        }
        waitForVersionLayout()
        let tutorial = button("settings-tutorial")
        if !tutorial.isHittable { app.swipeUp() }
        XCTAssertTrue(tutorial.becomesHittable(within: 8))
        XCTAssertTrue(tutorial.isEnabled)
        tutorial.tap()
        let previous = button("tutorial-previous")
        // A different test or a previous run may have left a lesson open.
        for _ in 0..<4 where previous.isEnabled { previous.tap() }
        XCTAssertTrue(app.staticTexts["把第一笔写在纸上"].firstMatch.becomesHittable(within: 8))
        button("tutorial-next").tap()
        let markupTitle = app.staticTexts["直接写在讲义上"].firstMatch
        XCTAssertTrue(markupTitle.becomesHittable(within: 8))
        capture("Tutorial")
        let tutorialClose = button("tutorial-close")
        XCTAssertTrue(tutorialClose.becomesHittable(within: 8))
        tutorialClose.tap()
        XCTAssertTrue(tutorialClose.disappearsAfterInteraction(within: 8))
        waitForVersionLayout()
        XCTAssertTrue(tutorial.becomesHittable(within: 8))
        XCTAssertTrue(tutorial.isEnabled)
        tutorial.tap()
        XCTAssertTrue(tutorialClose.becomesHittable(within: 8))
        XCTAssertTrue(markupTitle.becomesHittable(within: 8))
        button("tutorial-previous").tap()
        tutorialClose.tap()
        XCTAssertTrue(tutorialClose.disappearsAfterInteraction(within: 8))
        waitForVersionLayout()
        let journal = button("settings-journal")
        if !journal.isHittable { app.swipeUp() }
        XCTAssertTrue(journal.becomesHittable(within: 8))
        XCTAssertTrue(journal.isEnabled)
        journal.tap()
        XCTAssertTrue(app.descendants(matching: .any)["journal-status"].firstMatch.appears(within: 10))
        capture("Journal")
        let historyEntry = button("助教历史对话")
        XCTAssertTrue(historyEntry.becomesHittable(within: 8))
        historyEntry.tap()
        let history = app.navigationBars["助教历史对话"].firstMatch
        XCTAssertTrue(history.appears(within: 8))
        capture("Journal tutor history")
        let closeHistory = history.buttons["关闭"].firstMatch
        XCTAssertTrue(closeHistory.becomesHittable(within: 8))
        closeHistory.tap()
        XCTAssertTrue(history.disappearsAfterInteraction(within: 8))
        button("返回主页").tap()
        XCTAssertTrue(close.appears(within: 10))
        close.tap()
        XCTAssertTrue(button("tool-pencil").isHittable)
    }

    @MainActor
    func testPrivacyAcknowledgementKeepsTutorialEntryForVisit() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let base = ["-AppleLanguages", "(zh-Hans)"]
        app.launchArguments = base + ["--reset-tutorial-offer"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.becomesHittable(within: 12))
        let acknowledge = app.buttons["知道了"].firstMatch
        XCTAssertTrue(acknowledge.becomesHittable(within: 8))
        acknowledge.tap()
        let privacy = app.descendants(matching: .any)["tutorial-privacy"].firstMatch
        XCTAssertTrue(privacy.waitForNonExistence(timeout: 5))
        let tutorial = app.buttons["tutorial-shelf-open"].firstMatch
        XCTAssertTrue(tutorial.becomesHittable(within: 8), "Acknowledging privacy must keep the tutorial entry available.")
        XCTAssertTrue(app.descendants(matching: .any)["tutorial-offer"].firstMatch.appears(within: 5))
        tutorial.tap()
        let close = app.buttons["tutorial-close"].firstMatch
        XCTAssertTrue(close.becomesHittable(within: 8))
        close.tap()
        XCTAssertTrue(create.becomesHittable(within: 8))
        app.terminate()
        app.launchArguments = base
        app.launch()
        XCTAssertTrue(create.becomesHittable(within: 8))
        XCTAssertFalse(tutorial.exists, "The entry stays for this visit, not as a permanent shelf prompt.")
        XCTAssertFalse(privacy.exists)
        app.terminate()
    }

    @MainActor
    func testFirstVisitCanSkipOrFinishWithoutAnotherPrompt() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let base = ["-AppleLanguages", "(zh-Hans)"]
        let paper = app.scrollViews["writing-surface"].firstMatch
        func writeStroke(y: CGFloat, count: Int) {
            let pencil = app.buttons["tool-pencil"].firstMatch
            XCTAssertTrue(pencil.becomesHittable(within: 8))
            if !pencil.isSelected { pencil.tap() }
            pencil.tap()
            let finger = app.switches["finger-input"].firstMatch
            XCTAssertTrue(finger.appears(within: 6))
            if finger.value as? String == "1" { pencil.tap() }
            else { finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap() }
            XCTAssertTrue(finger.waitForNonExistence(timeout: 6))
            app.coordinate(withNormalizedOffset: .init(dx: 0.38, dy: y)).press(forDuration: 0.10,
                thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.55, dy: y + 0.07)))
            XCTAssertTrue(paper.hasValue(String(count), within: 8))
        }
        // Direct writing, deliberately skipping an opened guide, and finishing all
        // five lessons are independent first-visit paths.
        for path in ["write", "close", "finish"] {
            // Simulate a fresh, still-pending offer without deleting anybody's boards.
            app.launchArguments = base + ["--reset-tutorial-offer"]
            var writtenID: UUID?
            app.launch()
            let close = app.buttons["tutorial-close"].firstMatch
            let create = app.buttons["library-create"].firstMatch
            let offer = app.buttons["tutorial-shelf-open"].firstMatch
            XCTAssertTrue(create.becomesHittable(within: 12))
            XCTAssertTrue(offer.becomesHittable(within: 8))
            XCTAssertFalse(close.exists, "A new student should not need to skip a modal before writing.")
            XCTAssertTrue(app.descendants(matching: .any)["tutorial-privacy"].firstMatch.appears(within: 8))
            XCTAssertFalse(app.alerts["本机笔记与隐私"].exists)
            if path == "write" {
                create.tap()
                XCTAssertTrue(app.buttons["tool-pencil"].firstMatch.becomesHittable(within: 8))
                XCTAssertFalse(close.exists)
                let id = app.buttons["go-home"].firstMatch.value as? String
                writtenID = try XCTUnwrap(UUID(uuidString: id ?? ""))
                XCTAssertTrue(paper.hasValue("0", within: 6))
                writeStroke(y: 0.39, count: 1)
                XCUIDevice.shared.press(.home)
            } else {
                offer.tap()
                XCTAssertTrue(close.becomesHittable(within: 8))
                if path == "close" {
                    close.tap()
                } else {
                    let next = app.buttons["tutorial-next"].firstMatch
                    for title in ["把第一笔写在纸上", "直接写在讲义上", "把这道题留给下次复习", "用一个词找回那页笔记", "留一份还能接着写的副本"] {
                        XCTAssertTrue(app.staticTexts[title].firstMatch.becomesHittable(within: 8))
                        next.tap()
                    }
                }
                XCTAssertTrue(create.becomesHittable(within: 8))
            }
            app.terminate()
            app.launchArguments = base
            app.launch()
            XCTAssertTrue(create.becomesHittable(within: 8))
            XCTAssertFalse(close.exists)
            XCTAssertFalse(offer.exists, "Returning students can replay from Settings; do not prompt again.")
            if let writtenID {
                let saved = app.buttons["library-board-\(writtenID)"].firstMatch
                XCTAssertTrue(saved.becomesHittable(within: 8))
                saved.tap()
                XCTAssertTrue(paper.hasValue("1", within: 8))
                writeStroke(y: 0.51, count: 2)
            }
            app.terminate()
        }
    }
}
