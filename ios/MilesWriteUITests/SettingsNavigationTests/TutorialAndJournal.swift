import XCTest

extension SettingsNavigationTests {
    @MainActor
    func testFilesTutorialAndJournalReturnToBoard() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        // Isolate the empty notebook and the notebook-name menu from other tests.
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.appears(within: 15))
        create.tap()

        func button(_ id: String) -> XCUIElement {
            let control = app.buttons[id].firstMatch
            XCTAssertTrue(control.appears(within: 10), "Missing button: \(id)")
            return control
        }
        func capture(_ name: String) {
            attachPreview(app, name)
        }

        let home = button("go-home")
        let original = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        button("tool-file").tap()
        XCTAssertTrue(button("file-import").isHittable)
        XCTAssertTrue(button("photo-import").isHittable)
        XCTAssertTrue(button("file-export-board").isHittable)
        let actions = button("页面操作")
        let questions = button("file-questions")
        XCTAssertTrue(actions.isHittable && questions.isHittable)
        XCTAssertEqual(actions.label, "页面操作")
        XCTAssertEqual(questions.label, "题目本")
        XCTAssertFalse(actions.frame.intersects(questions.frame))
        XCTAssertGreaterThanOrEqual(actions.frame.height, 44)
        XCTAssertGreaterThanOrEqual(questions.frame.height, 44)
        let share = button("file-export-notebook-pdf")
        XCTAssertLessThan(button("photo-import").frame.maxY, share.frame.midY)
        XCTAssertLessThan(share.frame.maxY, button("file-export-board").frame.midY)
        capture("File panel")
        if ProcessInfo.processInfo.environment["MW_CAPTURE_FILES"] == "1" {
            let shot = XCTAttachment(data: app.windows.firstMatch.screenshot().pngRepresentation,
                                    uniformTypeIdentifier: "public.png")
            shot.name = "SyntheticFiles-panel"
            shot.lifetime = .keepAlways
            add(shot)
        }
        let options = button("file-backup-options")
        XCTAssertTrue(options.becomesHittable(within: 8))
        options.tap()
        func menuItem(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
        }
        let preview = menuItem("预览备份（不导入）")
        XCTAssertTrue(preview.becomesHittable(within: 8))
        for label in ["备份到文件夹（含 iCloud Drive）", "从备份恢复为副本", "导入旧版 .mileswrite 备份"] {
            XCTAssertTrue(menuItem(label).becomesHittable(within: 8), label)
        }
        XCTAssertFalse(menuItem("Google Drive 备份").exists)
        preview.tap()
        let cancelButton = NSPredicate(format: "label IN %@", argumentArray: [["取消", "Cancel"] as NSArray])
        let cancel = app.buttons.matching(cancelButton).firstMatch
        XCTAssertTrue(cancel.becomesHittable(within: 10))
        cancel.tap()
        let choose = button("选择备份文件")
        XCTAssertTrue(choose.becomesHittable(within: 8))
        XCTAssertTrue(app.staticTexts["选择笔记备份"].firstMatch.appears(within: 8))
        XCTAssertFalse(app.staticTexts["无法预览这个备份"].firstMatch.exists)
        button("关闭预览").tap()
        XCTAssertTrue(home.hasValue(original.uuidString, within: 8))
        XCTAssertTrue(button("tool-file").becomesHittable(within: 8))
        button("tool-settings").tap()
        let close = button("settings-close")
        capture("Paper settings")
        let about = app.buttons["settings-page-info.circle"].firstMatch
        let strip = app.scrollViews.containing(.button, identifier: "settings-page-pencil.tip").firstMatch
        for _ in 0..<4 where !about.isHittable && strip.exists { strip.swipeLeft() }
        button("settings-page-info.circle").tap()
        let tutorial = button("settings-tutorial")
        if !tutorial.isHittable { app.swipeUp() }
        tutorial.tap()
        let previous = button("tutorial-previous")
        // A different test or a previous run may have left a lesson open.
        for _ in 0..<4 where previous.isEnabled { previous.tap() }
        XCTAssertTrue(app.staticTexts["把第一笔写在纸上"].firstMatch.becomesHittable(within: 8))
        button("tutorial-next").tap()
        let markupTitle = app.staticTexts["直接写在讲义上"].firstMatch
        XCTAssertTrue(markupTitle.becomesHittable(within: 8))
        capture("Tutorial")
        button("tutorial-close").tap()
        XCTAssertTrue(tutorial.becomesHittable(within: 8))
        tutorial.tap()
        XCTAssertTrue(markupTitle.becomesHittable(within: 8))
        button("tutorial-previous").tap()
        button("tutorial-close").tap()
        let journal = button("settings-journal")
        if !journal.isHittable { app.swipeUp() }
        journal.tap()
        XCTAssertTrue(app.descendants(matching: .any)["journal-status"].firstMatch.appears(within: 10))
        capture("Journal")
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
