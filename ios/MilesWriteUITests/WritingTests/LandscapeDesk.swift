import XCTest

extension WritingTests {
    @MainActor
    func testLandscapeWritingToolsAndPageNavigationKeepTheSameNotebook() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let defaults = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                        "-nativePrivacyNoticeSeen", "YES"]
        app.launchArguments = defaults + ["-toolbarEdge", "right"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        device.orientation = .landscapeLeft
        app.launch()
        let window = app.windows.firstMatch
        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        func capture(_ stage: String) {
            XCTAssertGreaterThan(window.frame.width, window.frame.height)
            guard ProcessInfo.processInfo.environment["MW_CAPTURE_DESK"] == "1" else { return }
            let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = "SyntheticDesk-" + stage
            image.lifetime = .keepAlways
            add(image)
        }
        let create = button("library-create")
        XCTAssertTrue(create.becomesHittable(within: 15))
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        XCTAssertTrue(window.frame.contains(create.frame))
        create.tap()
        let home = button("go-home"), pencil = button("tool-pencil")
        XCTAssertTrue(home.becomesHittable(within: 10))
        let book = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        let pages = button("note-pages"), counter = button("note-page-count")
        XCTAssertTrue(counter.hasValue("第 1 页，共 1 页", within: 8))
        XCTAssertTrue(pencil.becomesHittable(within: 8))
        let picker = button("board-picker")
        let handle = app.descendants(matching: .any)["toolbar-handle"].firstMatch
        XCTAssertTrue(handle.hasValue("右侧", within: 5))
        XCTAssertGreaterThan(handle.frame.midX, window.frame.midX)
        XCTAssertFalse((picker.value as? String ?? "").isEmpty)
        if !pencil.isSelected { pencil.tap() }
        let quickBlue = button("desk-ink-blue")
        let quickBlack = button("desk-ink-black")
        XCTAssertTrue(quickBlue.becomesHittable(within: 5))
        var controls = [home, picker, pages, counter, pencil, button("tool-marker"),
                        button("tool-eraser"), button("tool-file"), button("tool-settings"),
                        quickBlack, quickBlue]
        let red = button("desk-ink-red")
        if window.frame.height >= 820 || red.exists { controls.append(red) }
        var regions: [(String, CGRect)] = []
        for control in controls {
            let id = control.identifier
            XCTAssertTrue(control.isHittable, id)
            let frame = control.frame
            XCTAssertGreaterThanOrEqual(frame.width, 44, id)
            XCTAssertGreaterThanOrEqual(frame.height, 44, id)
            for (other, occupied) in regions {
                XCTAssertFalse(frame.intersects(occupied), "\(id) / \(other)")
            }
            regions.append((id, frame))
        }
        XCTAssertGreaterThan(picker.frame.width, 112)
        capture("paper")
        pencil.tap()
        let finger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(finger.becomesHittable(within: 5))
        let blue = button("蓝")
        XCTAssertTrue(blue.becomesHittable(within: 5))
        capture("palette")
        blue.tap()
        XCTAssertTrue(finger.becomesHittable(within: 5))
        XCTAssertTrue(blue.isSelected)
        XCTAssertTrue(app.sliders["粗细"].firstMatch.isHittable)
        XCTAssertTrue(pencil.isSelected)
        pencil.tap()
        XCTAssertTrue(finger.waitForNonExistence(timeout: 5))
        pencil.tap()
        XCTAssertTrue(blue.becomesHittable(within: 5))
        XCTAssertTrue(blue.isSelected)
        pencil.tap()
        XCTAssertTrue(finger.waitForNonExistence(timeout: 5))

        XCTAssertTrue(quickBlue.isSelected)
        button("tool-marker").tap()
        let green = button("desk-ink-green")
        XCTAssertTrue(green.becomesHittable(within: 5))
        green.tap()
        XCTAssertTrue(green.isSelected)
        XCTAssertTrue(button("tool-marker").isSelected)
        pencil.tap()
        XCTAssertTrue(quickBlue.becomesHittable(within: 5))
        XCTAssertTrue(quickBlue.isSelected, "A highlighter edit must not recolor the pencil")
        button("tool-eraser").tap()
        XCTAssertTrue(button("tool-eraser").isSelected)
        quickBlack.tap()
        XCTAssertTrue(pencil.isSelected)
        XCTAssertTrue(quickBlack.isSelected)
        XCTAssertFalse(finger.exists)
        quickBlue.tap()
        XCTAssertTrue(quickBlue.isSelected)

        let files = button("tool-file"), graph = button("graph-tool")
        XCTAssertTrue(files.becomesHittable(within: 5))
        let slot = files.frame
        XCTAssertFalse(slot.intersects(graph.frame))
        files.tap()
        let export = button("file-export-board")
        XCTAssertTrue(export.becomesHittable(within: 5))
        capture("files")
        // Closing from the same button must not activate the adjacent graph tool.
        XCTAssertTrue(files.isSelected && files.isHittable)
        let selectedSlot = files.frame
        XCTAssertEqual(selectedSlot.midX, slot.midX, accuracy: 1)
        XCTAssertEqual(selectedSlot.midY, slot.midY, accuracy: 1)
        XCTAssertFalse(selectedSlot.intersects(graph.frame))
        files.tap()
        XCTAssertTrue(export.waitForNonExistence(timeout: 5))
        XCTAssertTrue(files.becomesHittable(within: 5))
        XCTAssertFalse(files.isSelected)
        XCTAssertTrue(pencil.isSelected && quickBlue.isSelected)
        XCTAssertTrue(pages.becomesHittable(within: 5))
        XCTAssertTrue(counter.hasValue("第 1 页，共 1 页", within: 5))
        pages.tap()
        let last = button("下一张空白纸，写后加入")
        XCTAssertTrue(last.becomesHittable(within: 8))
        capture("pages")
        last.tap()
        XCTAssertTrue(last.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(counter.hasValue("下一张空白纸，写后加入", within: 8))
        XCTAssertEqual(UUID(uuidString: home.value as? String ?? ""), book)
        XCTAssertTrue(pencil.isSelected)
        home.tap()
        let saved = button("library-board-" + book.uuidString)
        XCTAssertTrue(saved.becomesHittable(within: 10))
        // Reopen from disk. Tapping the current notebook without terminating
        // can reuse an editor that is still mounted underneath the shelf.
        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        // Exercise the opposite rotation and the shorter rail below the book picker.
        app.launchArguments = defaults + ["-toolbarEdge", "left"]
        device.orientation = .landscapeRight
        app.launch()
        XCTAssertTrue(saved.becomesHittable(within: 12))
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        XCTAssertTrue(window.frame.contains(saved.frame))
        saved.tap()
        XCTAssertTrue(quickBlue.becomesHittable(within: 10))
        XCTAssertTrue(quickBlue.isSelected)
        XCTAssertTrue(pencil.isSelected)
        XCTAssertEqual(UUID(uuidString: home.value as? String ?? ""), book)
        button("tool-marker").tap()
        XCTAssertTrue(green.becomesHittable(within: 5))
        XCTAssertTrue(green.isSelected)
        XCTAssertTrue(handle.hasValue("左侧", within: 5))
        XCTAssertLessThan(handle.frame.midX, window.frame.midX)
        XCTAssertGreaterThanOrEqual(handle.frame.minY, picker.frame.maxY)
        XCTAssertTrue(home.isHittable && picker.isHittable)
        XCTAssertFalse(counter.frame.intersects(green.frame))
        XCTAssertTrue(counter.hasValue("下一张空白纸，写后加入", within: 8))
        capture("left")
    }
}
