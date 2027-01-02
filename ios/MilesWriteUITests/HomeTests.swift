import XCTest

final class HomeTests: XCTestCase {
    @MainActor
    func testNativeDemoAndOpenLocalBoard() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.appears(within: 15))
        XCTAssertTrue(app.buttons["library-search"].firstMatch.exists)
        XCTAssertTrue(app.buttons["library-settings"].firstMatch.exists)
        XCTAssertTrue(app.buttons["library-account"].firstMatch.exists)
        XCTAssertFalse(app.buttons["home-google"].firstMatch.exists)
        // The document preview and title open the note. Its separate menu
        // must remain discoverable and tappable without opening the canvas.
        let board = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-")).firstMatch
        XCTAssertTrue(board.becomesHittable(within: 6))
        let id = String(board.identifier.dropFirst("library-board-".count))
        let more = app.buttons["library-category-\(id)"].firstMatch
        XCTAssertTrue(more.isHittable)
        XCTAssertGreaterThanOrEqual(more.frame.height, 44)
        more.tap()
        let rename = app.buttons["重命名"].firstMatch
        XCTAssertTrue(rename.appears(within: 5))
        rename.tap()
        let cancel = app.alerts.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.appears(within: 5))
        cancel.tap()
        XCTAssertTrue(board.becomesHittable(within: 5))
        attachPreview(app, "Personal shelf")
        app.buttons["library-account"].firstMatch.tap()
        let close = app.buttons["settings-close"].firstMatch
        XCTAssertTrue(close.appears(within: 10))
        XCTAssertTrue(app.buttons["settings-sign-in"].firstMatch.appears(within: 10))
        attachPreview(app, "Account in settings")
        close.tap()
        XCTAssertTrue(create.becomesHittable(within: 6))
        // Intro resumes the active document. A blank paged notebook can
        // replace zoom with paper tools, depending on the previous test.
        createInfiniteWhiteboard(in: app)
        let home = app.buttons["go-home"].firstMatch
        XCTAssertTrue(home.becomesHittable(within: 10))
        let whiteboard = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        let realCanvas = app.scrollViews["writing-surface"].firstMatch
        XCTAssertTrue(realCanvas.hasValue("0", within: 8))
        home.tap()
        XCTAssertTrue(create.becomesHittable(within: 8))
        let intro = app.buttons["library-intro"].firstMatch
        XCTAssertTrue(intro.appears(within: 5))
        intro.tap()
        let start = app.buttons["home-start"].firstMatch
        XCTAssertTrue(start.appears(within: 15))
        XCTAssertTrue(start.becomesHittable(within: 5))
        XCTAssertEqual(start.label, "打开当前画板")
        XCTAssertTrue(app.buttons["home-google"].firstMatch.exists)
        let notice = app.staticTexts["home-demo-notice"].firstMatch
        XCTAssertTrue(notice.appears(within: 5))
        XCTAssertEqual(notice.label, "临时试写画板（不会保存）")
        let demo = app.descendants(matching: .any)["home-demo"].firstMatch
        XCTAssertTrue(demo.appears(within: 5))
        XCTAssertEqual(demo.label, "临时试写画板（不会保存）")
        XCTAssertGreaterThan(demo.frame.width, 250)
        XCTAssertGreaterThan(demo.frame.height, 300)
        attachPreview(app, "Home intro")

        let seeded = try XCTUnwrap(Int(demo.value as? String ?? ""))
        XCTAssertGreaterThan(seeded, 0)
        let from = demo.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.52))
        let to = demo.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.72))
        from.press(forDuration: 0.10, thenDragTo: to)
        XCTAssertTrue(demo.hasValue(String(seeded + 1), within: 5))
        attachPreview(app, "Home handwriting")
        start.tap()

        let pencil = app.buttons["tool-pencil"].firstMatch
        XCTAssertTrue(pencil.appears(within: 10))
        XCTAssertTrue(pencil.becomesHittable(within: 5))
        XCTAssertFalse(start.exists)
        let microphone = app.buttons["record-audio"].firstMatch
        XCTAssertTrue(microphone.appears(within: 5))
        XCTAssertGreaterThanOrEqual(pencil.frame.height, 44)
        XCTAssertGreaterThanOrEqual(microphone.frame.height, 44)
        XCTAssertEqual(pencil.frame.midX, microphone.frame.midX, accuracy: 2)
        XCTAssertTrue(home.hasValue(whiteboard.uuidString, within: 5))
        XCTAssertTrue(realCanvas.hasValue("0", within: 8), "The temporary demo must not add ink to the real board")
        let zoom = app.buttons["view-zoom"].firstMatch
        let redo = app.buttons["redo-action"].firstMatch
        XCTAssertTrue(zoom.appears(within: 5))
        XCTAssertTrue(redo.appears(within: 5))
        XCTAssertFalse(zoom.frame.intersects(redo.frame))
        attachPreview(app, "Home to local canvas")
        app.buttons["go-home"].firstMatch.tap()
        XCTAssertTrue(create.becomesHittable(within: 8))
        XCTAssertTrue(intro.becomesHittable(within: 5))
        intro.tap()
        XCTAssertTrue(demo.hasValue(String(seeded), within: 8), "Reopening the demo starts with its own sample")
        let shelf = app.buttons["home-shelf"].firstMatch
        XCTAssertTrue(shelf.becomesHittable(within: 5))
        shelf.tap()
        XCTAssertTrue(create.becomesHittable(within: 8))
        create.tap()
        XCTAssertTrue(app.scrollViews["writing-surface"].firstMatch.hasValue("0", within: 8))
        if ProcessInfo.processInfo.environment["MILESWRITE_BENCHMARKS"] == "1" {
            benchmarkHome(app)
        }
    }
}

extension HomeTests {
    @MainActor
    func testCancellingARealPendingNotebookReturnsToShelfAndKeepsTheNextNotebook() {
        continueAfterFailure = false
        let a = UUID().uuidString, b = UUID().uuidString
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launch()

        let shelf = app.buttons["library-create"].firstMatch
        let cardA = app.buttons["library-board-" + a].firstMatch
        let cardB = app.buttons["library-board-" + b].firstMatch
        let cancel = app.buttons["cancel-opening-return-to-shelf"].firstMatch
        let home = app.buttons["go-home"].firstMatch
        let paper = app.scrollViews["writing-surface"].firstMatch
        let progress = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "正在读取当前画面")).firstMatch
        let held = app.staticTexts["opening-fixture-held"].firstMatch
        let late = app.staticTexts["opening-fixture-returned"].firstMatch

        func checkNotebook(_ id: String, strokes: Int) {
            XCTAssertTrue(home.becomesHittable(within: 10))
            XCTAssertEqual(home.value as? String, id)
            XCTAssertTrue(paper.hasValue(String(strokes), within: 8))
        }

        func draw(_ y: CGFloat) {
            let from = paper.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: y))
            let to = paper.coordinate(withNormalizedOffset: CGVector(dx: 0.60, dy: y + 0.04))
            from.press(forDuration: 0.08, thenDragTo: to)
        }

        XCTAssertTrue(shelf.becomesHittable(within: 12))
        XCTAssertTrue(cardA.isHittable)
        XCTAssertTrue(cardB.isHittable)
        cardA.tap()
        XCTAssertTrue(held.appears(within: 10), "Wait for the real A decode, not merely its progress UI.")
        XCTAssertTrue(cancel.becomesHittable(within: 8))
        XCTAssertTrue(progress.exists, "The live progress surface must remain accessible.")
        let returnActions = app.buttons.matching(NSPredicate(format: "label == %@", "返回书架"))
            .allElementsBoundByIndex.filter { $0.isEnabled && $0.isHittable }
        XCTAssertEqual(returnActions.map(\.identifier), ["cancel-opening-return-to-shelf"])
        XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(cancel.frame), "The return target must be fully on screen.")
        XCTAssertFalse(late.exists)
        cancel.tap()

        XCTAssertTrue(shelf.becomesHittable(within: 8))
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 6))
        XCTAssertTrue(cardB.becomesHittable(within: 8))
        cardB.tap()
        checkNotebook(b, strokes: 0)
        let pen = app.buttons["tool-pencil"].firstMatch
        XCTAssertTrue(pen.becomesHittable(within: 6))
        if !pen.isSelected { pen.tap() }
        XCTAssertTrue(pen.isSelected)
        pen.tap()
        let finger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(finger.becomesHittable(within: 6))
        if finger.value as? String == "1" { pen.tap() }
        else {
            XCTAssertEqual(finger.value as? String, "0")
            // The accessibility frame includes the label. Target the switch at its trailing edge.
            let toggle = finger.coordinate(withNormalizedOffset: .init(dx: 1, dy: 0.5))
                .withOffset(.init(dx: -25, dy: 0))
            toggle.tap()
            // Only repeat a missed setup tap while the same palette is still visibly off.
            if !finger.waitForNonExistence(timeout: 1.5), finger.exists, finger.isHittable,
               finger.value as? String == "0", pen.isSelected {
                toggle.tap()
            }
        }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 5))
        draw(0.42)
        XCTAssertTrue(paper.hasValue("1", within: 6))
        XCTAssertTrue(late.appears(within: 10), "A's real result must return after B saves its first stroke.")
        checkNotebook(b, strokes: 1)
        draw(0.56)
        XCTAssertTrue(paper.hasValue("2", within: 6))
        home.tap()
        XCTAssertTrue(shelf.becomesHittable(within: 8))

        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launch()
        XCTAssertTrue(shelf.becomesHittable(within: 12))
        XCTAssertTrue(cardB.isSelected, "The cold bookshelf should still select B before any new tap.")
        cardB.tap()
        checkNotebook(b, strokes: 2)
        home.tap()
        XCTAssertTrue(cardA.becomesHittable(within: 8))
        cardA.tap()
        checkNotebook(a, strokes: 1)
        XCTAssertFalse(late.exists, "Explicitly reopening A does not rearm the temporary fixture.")
    }
}

#if DEBUG && targetEnvironment(simulator)
extension HomeTests {
    @MainActor
    func testFailedLastNotebookRemovalKeepsTheSameNoteWithoutOfferingUndo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let a = UUID().uuidString, b = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_LAST_REMOVAL_ARCHIVED"] = a
        app.launchEnvironment["MW_UI_LAST_REMOVAL_CURRENT"] = b
        app.launchEnvironment["MW_UI_LAST_REMOVAL_MODE"] = "fresh"
        app.launch()

        let shelf = app.buttons["library-create"].firstMatch
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-"))
        let current = app.buttons["library-board-\(b)"].firstMatch
        let home = app.buttons["go-home"].firstMatch
        let paper = app.scrollViews["writing-surface"].firstMatch
        let undos = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-undo-removal-"))
        let confirmation = app.alerts.containing(.button, identifier: "移除").firstMatch
        let failure = app.alerts["Goodnotebility"].firstMatch
        let sentinel = "Last notebook fixture: index write failed."

        func sameShelf() {
            XCTAssertTrue(shelf.becomesHittable(within: 12))
            XCTAssertTrue(current.becomesHittable(within: 8))
            XCTAssertEqual(cards.allElementsBoundByIndex.map(\.identifier), ["library-board-\(b)"])
            XCTAssertEqual(current.label, "Removal fixture B")
            XCTAssertTrue(current.isSelected, "The original must still be current before tapping it.")
            XCTAssertEqual(undos.count, 0, "A failed or cancelled removal must not offer Undo.")
        }

        func openOriginal() {
            current.tap()
            XCTAssertTrue(home.becomesHittable(within: 10))
            XCTAssertTrue(home.hasValue(b, within: 8))
            XCTAssertTrue(paper.hasValue("1", within: 8))
        }

        func askToRemoveOriginal() {
            let more = app.buttons["library-category-\(b)"].firstMatch
            XCTAssertTrue(more.becomesHittable(within: 5))
            more.tap()
            let remove = app.buttons["library-delete-\(b)"].firstMatch
            XCTAssertTrue(remove.becomesHittable(within: 5))
            remove.tap()
            XCTAssertTrue(confirmation.buttons["移除"].firstMatch.becomesHittable(within: 5))
        }

        sameShelf()
        openOriginal()
        home.tap()
        sameShelf()

        askToRemoveOriginal()
        let cancel = confirmation.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.becomesHittable(within: 5))
        cancel.tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        sameShelf()
        XCTAssertFalse(failure.exists)

        askToRemoveOriginal()
        confirmation.buttons["移除"].firstMatch.tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        XCTAssertTrue(failure.staticTexts[sentinel].firstMatch.appears(within: 8),
                      "Only the real archive path reaching the final index write can report this error.")
        let okay = failure.buttons["好"].firstMatch
        XCTAssertTrue(okay.becomesHittable(within: 5))
        okay.tap()
        XCTAssertTrue(failure.waitForNonExistence(timeout: 5))
        sameShelf()

        let recent = app.buttons["library-recently-removed"].firstMatch
        XCTAssertTrue(recent.becomesHittable(within: 5))
        recent.tap()
        let archived = app.buttons["library-restore-\(a)"].firstMatch
        XCTAssertTrue(archived.becomesHittable(within: 8))
        XCTAssertFalse(app.buttons["library-restore-\(b)"].firstMatch.exists)
        let close = app.buttons["library-recovery-close"].firstMatch
        XCTAssertTrue(close.becomesHittable(within: 5))
        close.tap()
        sameShelf()

        app.terminate()
        app.launchEnvironment["MW_UI_LAST_REMOVAL_MODE"] = "reopen"
        app.launch()
        sameShelf()
        XCTAssertFalse(failure.exists)
        openOriginal()
    }
}
#endif
