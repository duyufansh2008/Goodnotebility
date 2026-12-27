import XCTest

extension WritingTests {
    @MainActor
    func testTwoPageFileMenuDistinguishesHandoutFromEditableBackup() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        func tap(_ key: String) {
            let control = app.buttons[key].firstMatch
            XCTAssertTrue(control.becomesHittable(within: 10))
            control.tap()
        }
        tap("library-create")
        tap("tool-file")
        tap("页面操作")
        tap("加一页同样的纸")
        let page = app.buttons["note-page-count"].firstMatch
        XCTAssertTrue(page.hasValue("第 2 页，共 3 页", within: 8))
        tap("tool-file")
        let pdf = app.buttons["file-export-notebook-pdf"].firstMatch
        let backup = app.buttons["file-export-board"].firstMatch
        XCTAssertTrue(pdf.appears(within: 8))
        XCTAssertTrue(pdf.label.contains("2 页") && pdf.label.contains("用于交作业或分享"), pdf.label)
        XCTAssertTrue(backup.label.contains("用于恢复，不是 PDF"), backup.label)
        XCTAssertTrue(app.buttons["file-import"].firstMatch.exists)
    }

    @MainActor
    func testDismissingExcelShareAllowsWholePDFAndBackupInTheSameNotebook() throws {
        continueAfterFailure = false
        let seedA = UUID(), seedB = UUID()
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        // A fresh guest shelf keeps other UI tests' notebooks out of the native menu.
        app.launchEnvironment["MW_UI_OPENING_A"] = seedA.uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = seedB.uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launch()
        let paper = app.scrollViews["writing-surface"].firstMatch
        let home = app.buttons["go-home"].firstMatch
        let page = app.buttons["note-page-count"].firstMatch
        let pen = app.buttons["tool-pencil"].firstMatch
        let activity = app.descendants(matching: .any).matching(identifier: "activityCollectionView")
        let activityHost = app.descendants(matching: .any).matching(identifier: "ShareSheet.RemoteContainerView")

        func tap(_ control: XCUIElement) {
            XCTAssertTrue(control.becomesHittable(within: 10))
            control.tap()
        }
        func stroke(y: CGFloat) {
            let start = paper.coordinate(withNormalizedOffset: .init(dx: 0.25, dy: y))
            let end = paper.coordinate(withNormalizedOffset: .init(dx: 0.44, dy: y + 0.04))
            start.press(forDuration: 0.08, thenDragTo: end)
        }
        @MainActor
        func dismissRealShare() {
            XCTAssertTrue(activity.firstMatch.appears(within: 10))
            XCTAssertEqual(activity.count, 1)
            let host = activityHost.firstMatch
            XCTAssertTrue(host.appears(within: 6))
            XCTAssertEqual(activityHost.count, 1)
            XCTAssertTrue(host.frame.intersects(activity.firstMatch.frame))
            let close = host.buttons["header.closeButton"].firstMatch
            // The remote sheet can expose a hittable Close during presentation.
            // Compare its hit area across XCTest polls before tapping it once.
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            var previous = CGRect.null
            var ready = false
            while !ready {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0, close.wait(for: \.isHittable, toEqual: true, timeout: remaining) else { break }
                let frame = close.frame
                let center = CGPoint(x: frame.midX, y: frame.midY)
                ready = !frame.isEmpty && frame == previous && host.frame.contains(center) && close.isEnabled
                previous = frame
            }
            XCTAssertTrue(ready, "The share sheet close button must be stable, enabled and hittable.")
            close.tap()
            XCTAssertTrue(activity.firstMatch.waitForNonExistence(timeout: 8))
            XCTAssertTrue(activityHost.firstMatch.waitForNonExistence(timeout: 8))
        }
        func showFiles() {
            XCTAssertFalse(activity.firstMatch.exists)
            tap(app.buttons["tool-file"].firstMatch)
            XCTAssertTrue(app.descendants(matching: .any)["file-panel"].firstMatch.appears(within: 6))
        }

        tap(app.buttons["library-create"].firstMatch)
        XCTAssertTrue(home.becomesHittable(within: 8))
        let notebookID = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        XCTAssertNotEqual(notebookID, seedA)
        XCTAssertNotEqual(notebookID, seedB)
        func checkNotebook(_ strokes: Int) {
            XCTAssertTrue(home.becomesHittable(within: 8))
            XCTAssertEqual(home.value as? String, notebookID.uuidString)
            XCTAssertTrue(page.hasValue("第 1 页，共 2 页", within: 6))
            XCTAssertTrue(paper.hasValue(String(strokes), within: 6))
        }

        checkNotebook(0)
        if !pen.isSelected { tap(pen) }
        XCTAssertTrue(pen.isSelected)
        tap(pen)
        let finger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(finger.appears(within: 6))
        if finger.value as? String == "1" { tap(pen) }
        else {
            XCTAssertEqual(finger.value as? String, "0")
            finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap()
        }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 5))
        stroke(y: 0.40)
        checkNotebook(1)

        tap(app.buttons["board-picker"].firstMatch)
        tap(app.buttons["更多操作"].firstMatch)
        tap(app.buttons["添加表格"].firstMatch)
        let cell = app.textFields["第 1 行，第 1 列"].firstMatch
        tap(cell)
        cell.typeText("42")
        XCTAssertTrue(cell.hasValue("42", within: 6))
        tap(app.navigationBars["表格"].buttons["完成"].firstMatch)
        XCTAssertTrue(cell.waitForNonExistence(timeout: 8))
        // Inserting a table selects it and hides the page controls until writing resumes.
        let selection = app.buttons["tool-select"].firstMatch
        XCTAssertTrue(selection.becomesHittable(within: 8))
        XCTAssertTrue(selection.isSelected)
        XCTAssertTrue(page.waitForNonExistence(timeout: 5))
        tap(pen)
        XCTAssertTrue(pen.isSelected)
        checkNotebook(1)

        showFiles()
        let excel = app.buttons["下载 Excel 表格"].firstMatch
        tap(excel)
        dismissRealShare() // Close the system controller; never choose a receiver.
        checkNotebook(1)

        showFiles()
        tap(app.buttons["file-export-notebook-pdf"].firstMatch)
        dismissRealShare()
        checkNotebook(1)

        showFiles()
        tap(app.buttons["file-export-board"].firstMatch)
        dismissRealShare()
        checkNotebook(1)
        XCTAssertTrue(pen.isSelected)
        stroke(y: 0.58)
        checkNotebook(2)
    }
}

#if targetEnvironment(simulator)
extension WritingTests {
    @MainActor
    func testWholeNotebookPDFProgressCancelsAndRetriesFromTheSameEditor() {
        continueAfterFailure = false
        let a = UUID().uuidString, b = UUID().uuidString
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_PDF_EXPORT_B"] = b
        app.launch()

        let paper = app.scrollViews["writing-surface"].firstMatch
        let home = app.buttons["go-home"].firstMatch
        let page = app.buttons["note-page-count"].firstMatch
        let pen = app.buttons["tool-pencil"].firstMatch
        let tutor = app.buttons["tool-search"].firstMatch
        func mathButtons() -> XCUIElementQuery {
            app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "graph-tool", "数学"))
        }
        let graphButtons = mathButtons()
        let otherTool = graphButtons.element(boundBy: 0)
        let progress = app.descendants(matching: .any).matching(identifier: "notebook-pdf-preparing")
        let cancels = app.buttons.matching(identifier: "notebook-pdf-cancel")
        let shares = app.descendants(matching: .any).matching(identifier: "activityCollectionView")

        func tap(_ button: XCUIElement) {
            XCTAssertTrue(button.becomesHittable(within: 10))
            button.tap()
        }
        func checkEditor(_ strokes: Int, pageLabel: String) {
            XCTAssertTrue(home.becomesHittable(within: 8))
            XCTAssertEqual(home.value as? String, b)
            XCTAssertTrue(page.hasValue(pageLabel, within: 8))
            XCTAssertTrue(paper.hasValue(String(strokes), within: 8))
        }
        func draw(_ y: CGFloat) {
            let start = paper.coordinate(withNormalizedOffset: .init(dx: 0.38, dy: y))
            let end = paper.coordinate(withNormalizedOffset: .init(dx: 0.60, dy: y + 0.04))
            start.press(forDuration: 0.08, thenDragTo: end)
        }
        func exportFromFiles() {
            XCTAssertFalse(shares.firstMatch.exists)
            tap(app.buttons["tool-file"].firstMatch)
            let export = app.buttons["file-export-notebook-pdf"].firstMatch
            XCTAssertTrue(export.becomesHittable(within: 8))
            XCTAssertTrue(export.label.contains("2 页"))
            export.tap()
        }

        tap(app.buttons["library-board-" + b].firstMatch)
        checkEditor(0, pageLabel: "第 1 页，共 2 页")
        if !pen.isSelected { tap(pen) }
        XCTAssertTrue(pen.isSelected)
        tap(pen)
        let finger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(finger.appears(within: 6))
        if finger.value as? String == "1" { tap(pen) }
        else {
            XCTAssertEqual(finger.value as? String, "0")
            finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap()
        }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 5))
        draw(0.42)
        checkEditor(1, pageLabel: "第 1 页，共 2 页")
        tap(app.buttons["tool-file"].firstMatch)
        tap(app.buttons["页面操作"].firstMatch)
        tap(app.buttons["加一页同样的纸"].firstMatch)
        checkEditor(1, pageLabel: "第 2 页，共 3 页")
        draw(0.42)
        checkEditor(2, pageLabel: "第 2 页，共 3 页")

        tap(tutor)
        XCTAssertTrue(tutor.isSelected)
        tap(tutor)
        XCTAssertFalse(tutor.isSelected)
        // Record the real target before the progress UI covers the desk.
        let window = app.windows.firstMatch
        XCTAssertTrue(otherTool.becomesHittable(within: 6))
        XCTAssertEqual(graphButtons.count, 1)
        XCTAssertTrue(otherTool.isEnabled)
        let windowFrame = window.frame
        let graphFrame = otherTool.frame
        XCTAssertTrue(windowFrame.contains(graphFrame))
        XCTAssertGreaterThanOrEqual(graphFrame.width, 44)
        XCTAssertGreaterThanOrEqual(graphFrame.height, 44)
        XCTAssertLessThan(graphFrame.height, windowFrame.height / 4)
        XCTAssertLessThan(graphFrame.width, windowFrame.width / 4)
        // After the desk is hidden/restored, XCUI can expose the glass
        // capsule as the button frame. Its chart image is the framed label
        // with the rectangular contentShape in DeskToolbar. In that case
        // require exactly that child at the original target, pixel for pixel.
        func checkGraphFrame(_ button: XCUIElement) {
            let frame = button.frame
            if frame == graphFrame { return }
            let labels = button.images.matching(identifier: "chart.xyaxis.line").allElementsBoundByIndex
            XCTAssertEqual(labels.count, 1, button.debugDescription)
            XCTAssertTrue(frame.contains(graphFrame))
            XCTAssertEqual(labels.first?.frame, graphFrame)
        }
        let graphPoint = CGPoint(x: graphFrame.midX, y: graphFrame.midY)
        exportFromFiles()
        let cancel = cancels.firstMatch
        XCTAssertTrue(progress.firstMatch.hasValue("50%", within: 8),
                      "A real two-page export must show one completed page before Cancel.")
        XCTAssertEqual(progress.count, 1)
        XCTAssertTrue(cancel.becomesHittable(within: 6))
        XCTAssertEqual(cancels.count, 1)
        XCTAssertTrue(cancel.isEnabled)
        XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
        XCTAssertEqual(window.frame, windowFrame)
        let coveredButtons = mathButtons().allElementsBoundByIndex
        XCTAssertLessThanOrEqual(coveredButtons.count, 1)
        if let covered = coveredButtons.first {
            checkGraphFrame(covered)
            XCTAssertFalse(covered.isEnabled)
        }
        XCTAssertTrue(windowFrame.contains(cancel.frame))
        let modalControls = progress.firstMatch.frame.union(cancel.frame).insetBy(dx: -24, dy: -24)
        XCTAssertFalse(modalControls.contains(graphPoint))
        let graphDone = app.buttons["graph-done"].firstMatch
        XCTAssertFalse(graphDone.exists)
        XCTAssertFalse(shares.firstMatch.exists)

        // XCUI can still report a geometric hit point for a disabled view.
        // Tap the real former toolbar coordinate to prove no action escapes.
        window.coordinate(withNormalizedOffset: .zero)
            .withOffset(.init(dx: graphPoint.x - windowFrame.minX, dy: graphPoint.y - windowFrame.minY)).tap()
        XCTAssertTrue(progress.firstMatch.hasValue("50%", within: 5))
        XCTAssertFalse(graphDone.exists, "The background tap must not open Math Studio.")
        XCTAssertEqual(cancels.count, 1)
        XCTAssertTrue(cancel.isEnabled && cancel.isHittable)
        XCTAssertFalse(shares.firstMatch.exists)
        cancel.tap()
        XCTAssertTrue(progress.firstMatch.waitForNonExistence(timeout: 8))
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 8))
        checkEditor(2, pageLabel: "第 2 页，共 3 页")
        let restored = mathButtons().allElementsBoundByIndex
        XCTAssertEqual(restored.count, 1)
        if let button = restored.first {
            XCTAssertTrue(button.becomesHittable(within: 6))
            checkGraphFrame(button)
        }
        XCTAssertTrue(pen.isSelected)
        XCTAssertFalse(tutor.isSelected)
        XCTAssertFalse(shares.firstMatch.exists)

        draw(0.56)
        checkEditor(3, pageLabel: "第 2 页，共 3 页")
        exportFromFiles()
        let share = shares.firstMatch
        XCTAssertTrue(share.appears(within: 10), "The ordinary retry must reach the system activity sheet.")
        XCTAssertEqual(shares.count, 1)
        XCTAssertTrue(progress.firstMatch.waitForNonExistence(timeout: 5))
        let hosts = app.descendants(matching: .any).matching(identifier: "ShareSheet.RemoteContainerView")
        let host = hosts.firstMatch
        XCTAssertTrue(host.appears(within: 6))
        XCTAssertEqual(hosts.count, 1)
        XCTAssertTrue(host.frame.intersects(share.frame))
        // Use the activity's own Close when present; otherwise dismiss the
        // identified iPad sheet from its upper edge, above its action list.
        let close = host.buttons.matching(NSPredicate(format: "label == %@", "关闭"))
            .allElementsBoundByIndex.filter { $0.isEnabled && $0.isHittable }
        XCTAssertLessThanOrEqual(close.count, 1)
        if let control = close.first { control.tap() }
        else {
            XCTAssertGreaterThan(host.frame.height, 140)
            let top = host.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.015))
            let bottom = host.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.86))
            top.press(forDuration: 0.08, thenDragTo: bottom)
        }
        XCTAssertTrue(share.waitForNonExistence(timeout: 8))
        checkEditor(3, pageLabel: "第 2 页，共 3 页")
        XCTAssertFalse(tutor.isSelected)
        XCTAssertFalse(shares.firstMatch.exists)
    }
}
#endif
