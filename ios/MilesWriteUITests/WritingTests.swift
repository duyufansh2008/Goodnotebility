import XCTest

final class WritingTests: XCTestCase {
    @MainActor
    func testLeadingControlsStayFixedWhileMovingToolbarAndChangingBrushes() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.appears(within: 15))
        create.tap()
        let home = app.buttons["go-home"].firstMatch
        let picker = app.buttons["board-picker"].firstMatch
        let handle = app.descendants(matching: .any)["toolbar-handle"].firstMatch
        XCTAssertTrue(home.becomesHittable(within: 10))
        XCTAssertTrue(picker.becomesHittable(within: 5))
        XCTAssertTrue(handle.appears(within: 5))
        let initial = [home.frame, picker.frame]
        func checkCorner(file: StaticString = #filePath, line: UInt = #line) {
            for (button, expected) in zip([home, picker], initial) {
                let frame = button.frame
                XCTAssertEqual(frame.minX, expected.minX, accuracy: 1, file: file, line: line)
                XCTAssertEqual(frame.minY, expected.minY, accuracy: 1, file: file, line: line)
                XCTAssertEqual(frame.width, expected.width, accuracy: 1, file: file, line: line)
                XCTAssertEqual(frame.height, expected.height, accuracy: 1, file: file, line: line)
            }
        }

        // Exercise actual drag and snap, not just a stored dock preference.
        let edges: [(String, CGVector)] = [("顶部", .init(dx: 0.5, dy: 0.07)),
            ("左侧", .init(dx: 0.05, dy: 0.5)), ("底部", .init(dx: 0.5, dy: 0.93)),
            ("右侧", .init(dx: 0.95, dy: 0.5))]
        for (name, offset) in edges {
            if handle.value as? String != name {
                handle.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
                    .press(forDuration: 0.15, thenDragTo: app.coordinate(withNormalizedOffset: offset))
            }
            let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", name), object: handle)
            XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 5), .completed)
            checkCorner()
            XCTAssertTrue(home.isHittable && picker.isHittable)
        }

        app.buttons["tool-fountain"].firstMatch.tap()
        let pencil = app.buttons["tool-pencil"].firstMatch
        pencil.tap()
        XCTAssertTrue(pencil.isSelected)
        checkCorner()
        pencil.tap()
        let palette = app.switches["finger-input"].firstMatch
        XCTAssertTrue(palette.appears(within: 5))
        checkCorner()
        pencil.tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 5))
        checkCorner()
    }

    @MainActor
    func testFingerDrawUndoAndReopen() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        // The primary shelf action creates a paged notebook. The neighboring
        // menu creates the infinite board needed to exercise native ink at 13%.
        let more = app.buttons["library-create-more"].firstMatch
        XCTAssertTrue(more.becomesHittable(within: 15))
        more.tap()
        // Some UIKit menu presentations expose the action label, not its ID.
        let whiteboard = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
            "library-create-whiteboard", "新建无限白板")).firstMatch
        XCTAssertTrue(whiteboard.becomesHittable(within: 10), app.debugDescription)
        whiteboard.tap()
        let pencil = app.buttons["tool-pencil"].firstMatch
        XCTAssertTrue(pencil.appears(within: 8))
        let boardID = try XCTUnwrap(UUID(uuidString: app.buttons["go-home"].firstMatch.value as? String ?? ""))
        XCTAssertTrue(app.buttons["note-page-count"].waitForNonExistence(timeout: 8))
        if !pencil.isSelected { pencil.tap() }
        pencil.tap()
        let finger = app.switches["finger-input"].firstMatch
        attachPreview(app, "Brush palette")
        XCTAssertTrue(finger.appears(within: 6), app.debugDescription)
        if (finger.value as? String) == "1" { pencil.tap() }
        else { finger.coordinate(withNormalizedOffset: CGVector(dx: 0.81, dy: 0.5)).tap() }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 4), app.debugDescription)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.35))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.58))
        start.press(forDuration: 0.08, thenDragTo: end)
        let ink = app.descendants(matching: .any)["writing-surface"].firstMatch
        XCTAssertTrue(ink.appears(within: 4))
        XCTAssertEqual(ink.value as? String, "1")
        let undo = app.buttons["undo-action"].firstMatch
        XCTAssertTrue(undo.becomesEnabled(within: 5))
        attachPreview(app, "Stroke")
        undo.tap()
        XCTAssertEqual(ink.value as? String, "0", app.debugDescription)
        let redo = app.buttons["redo-action"].firstMatch
        XCTAssertTrue(redo.becomesEnabled(within: 5))
        redo.tap()
        XCTAssertTrue(undo.becomesEnabled(within: 5))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: ink)], timeout: 6), .completed)
        let zoom = app.buttons["view-zoom"].firstMatch
        XCTAssertTrue(zoom.appears(within: 4))
        ink.pinch(withScale: 1.8, velocity: 1.3)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", "100"), object: zoom)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 4), .completed)
        let magnification = Int(zoom.value as? String ?? "") ?? 0
        XCTAssertGreaterThan(magnification, 110)
        // Use real UIKit input at the reported 13%, in addition to tests
        // that inject PKStroke values to exercise delegate ordering.
        for _ in 0..<6 {
            if zoom.value as? String == "13" { break }
            ink.pinch(withScale: 0.3, velocity: -1.6)
        }
        XCTAssertEqual(zoom.value as? String, "13")
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.13, dy: 0.22))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.43))
        left.press(forDuration: 0.1, thenDragTo: right)
        let two = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "2"), object: ink)
        XCTAssertEqual(XCTWaiter.wait(for: [two], timeout: 5), .completed)
        XCUIDevice.shared.press(.home)
        app.terminate()
        app.launch()
        let recent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-")).firstMatch
        XCTAssertTrue(recent.appears(within: 12))
        let identifier = "library-board-\(boardID)"
        XCTAssertEqual(recent.identifier, identifier, "Edited whiteboard should sort first")
        let saved = app.buttons[identifier].firstMatch
        XCTAssertTrue(saved.becomesHittable(within: 8))
        saved.tap()
        XCTAssertTrue(ink.appears(within: 10))
        XCTAssertEqual(zoom.value as? String, "13")
        XCTAssertEqual(ink.value as? String, "2")
    }
}

extension WritingTests {
    @MainActor
    private func openGraph(defaultSize: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.appears(within: 15))
        create.tap()
        let graph = app.buttons["graph-tool"].firstMatch
        XCTAssertTrue(graph.appears(within: 12))
        graph.tap()
        if defaultSize {
            let place = app.buttons["默认大小"].firstMatch
            XCTAssertTrue(place.appears(within: 6))
            place.tap()
        }
        return app
    }

    @MainActor
    private func revealApply(in app: XCUIApplication) -> XCUIElement {
        let apply = app.buttons["graph-sketch-apply"].firstMatch
        let forms = app.collectionViews.containing(.segmentedControl, identifier: "graph-sketch-mode")
        XCTAssertTrue(forms.firstMatch.appears(within: 6))
        // The form can recycle the picker as soon as a long review scrolls.
        if let form = forms.allElementsBoundByAccessibilityElement.first {
            for _ in 0..<3 {
                if apply.exists && apply.isHittable { break }
                form.swipeUp()
            }
        }
        XCTAssertTrue(apply.becomesHittable(within: 8))
        return apply
    }

    @MainActor
    func testGraphToolEdgesAndInkDoNotDependOnLayerCount() {
        let app = openGraph()
        let ink = app.buttons["graph-ink"].firstMatch
        XCTAssertTrue(ink.appears(within: 6))
        XCTAssertEqual(ink.value as? String, "黑色")
        ink.tap()
        let purple = app.buttons["graph-ink-4"].firstMatch
        XCTAssertTrue(purple.appears(within: 5))
        purple.tap()
        XCTAssertTrue(purple.waitForNonExistence(timeout: 5))
        for name in ["直线", "抛物线", "擦除", "草图"] {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.appears(within: 5))
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.22)).tap()
            XCTAssertTrue(button.isSelected)
        }
        for offset: CGFloat in [0.46, 0.54] {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: offset))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: offset))
            start.press(forDuration: 0.12, thenDragTo: end)
            XCTAssertEqual(ink.value as? String, "紫色")
        }
        let tidy = app.buttons["AI 整理草图"].firstMatch
        XCTAssertTrue(tidy.becomesHittable(within: 6))
        tidy.tap()
        XCTAssertTrue(app.buttons["沿稿描点"].firstMatch.appears(within: 8))
        XCTAssertTrue(app.staticTexts["全部草图"].firstMatch.exists ||
                      app.buttons["整理范围"].firstMatch.value as? String == "全部草图")
        _ = revealApply(in: app)
    }

    @MainActor
    func testFormulaPadCanEraseWithoutClearingAndSwitchBackToWriting() {
        let app = openGraph()
        let formula = app.buttons["graph-formula"].firstMatch
        XCTAssertTrue(formula.appears(within: 6))
        formula.tap()
        let pad = app.scrollViews["formula-ink"].firstMatch
        XCTAssertTrue(pad.appears(within: 8))
        func drag(_ start: CGVector, _ end: CGVector) {
            pad.coordinate(withNormalizedOffset: start).press(forDuration: 0.15,
                thenDragTo: pad.coordinate(withNormalizedOffset: end))
        }
        func inkCount(_ n: Int) {
            let value = NSPredicate(format: "value == %@", String(n))
            let check = XCTNSPredicateExpectation(predicate: value, object: pad)
            XCTAssertEqual(XCTWaiter.wait(for: [check], timeout: 5), .completed)
        }
        drag(.init(dx: 0.25, dy: 0.26), .init(dx: 0.25, dy: 0.74))
        drag(.init(dx: 0.62, dy: 0.26), .init(dx: 0.62, dy: 0.74))
        inkCount(2)
        app.buttons["橡皮"].firstMatch.tap()
        drag(.init(dx: 0.62, dy: 0.1), .init(dx: 0.62, dy: 0.9))
        inkCount(1)
        attachPreview(app, "Handwriting eraser")
        app.buttons["书写"].firstMatch.tap()
        drag(.init(dx: 0.52, dy: 0.5), .init(dx: 0.72, dy: 0.5))
        inkCount(2)
    }

    @MainActor
    func testSketchReviewSwitchesBetweenRecognitionAndTracingLocally() {
        let app = openGraph()
        let sketch = app.buttons["草图"].firstMatch
        XCTAssertTrue(sketch.appears(within: 6))
        sketch.tap()
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.58))
        let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.42))
        a.press(forDuration: 0.12, thenDragTo: b)
        let tidy = app.buttons["AI 整理草图"].firstMatch
        XCTAssertTrue(tidy.appears(within: 6))
        tidy.tap()
        let preview = app.descendants(matching: .any)["graph-sketch-preview"].firstMatch
        XCTAssertTrue(preview.appears(within: 8))
        attachPreview(app, "Recognized sketch")
        let trace = app.buttons["沿稿描点"].firstMatch
        XCTAssertTrue(trace.appears(within: 5))
        trace.tap()
        XCTAssertTrue(preview.hasValue("24", within: 6), "The fitted spline must contain the requested sample count")
        let accept = revealApply(in: app)
        attachPreview(app, "Traced sketch")
        accept.tap()
        XCTAssertTrue(accept.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.navigationBars["数学助教"].firstMatch.waitForNonExistence(timeout: 6))
        app.buttons["graph-done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["undo-action"].firstMatch.becomesEnabled(within: 6))
        XCTAssertTrue(app.buttons["graph-tool"].firstMatch.hasValue("1", within: 6))
    }

    @MainActor
    func testGraphToolCreatesEditableBoardObject() {
        let app = openGraph(defaultSize: false)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.22))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.81, dy: 0.67))
        start.press(forDuration: 0.1, thenDragTo: end)
        let done = app.buttons["graph-done"].firstMatch
        XCTAssertTrue(done.appears(within: 6))
        let line = app.buttons["直线"].firstMatch
        XCTAssertTrue(line.appears(within: 6))
        line.tap()
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.54))
        let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.32))
        a.press(forDuration: 0.1, thenDragTo: b)
        attachPreview(app, "Graphs")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        func captureBoard(_ name: String) {
            attachPreview(app, name)
        }
        captureBoard("Graph on board")
        let surface = app.descendants(matching: .any)["writing-surface"].firstMatch
        XCTAssertTrue(surface.appears(within: 6))
        surface.pinch(withScale: 1.45, velocity: 1.5)
        captureBoard("Graph after zoom")
        let undo = app.buttons["undo-action"].firstMatch
        XCTAssertTrue(undo.becomesEnabled(within: 6))
        undo.tap()
        let graph = app.buttons["graph-tool"].firstMatch
        XCTAssertTrue(graph.hasValue("0", within: 6))
        let redo = app.buttons["redo-action"].firstMatch
        XCTAssertTrue(redo.becomesEnabled(within: 6))
        redo.tap()
        XCTAssertTrue(graph.hasValue("1", within: 6))
    }
}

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
        let graphButtons = app.buttons.matching(identifier: "graph-tool")
        let otherTool = graphButtons.firstMatch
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
        XCTAssertGreaterThan(graphFrame.width, 0)
        XCTAssertGreaterThan(graphFrame.height, 0)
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
        if otherTool.exists { XCTAssertEqual(otherTool.frame, graphFrame) }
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

extension WritingTests {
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
        func dismissRealShare() {
            XCTAssertTrue(activity.firstMatch.appears(within: 10))
            XCTAssertEqual(activity.count, 1)
            let host = activityHost.firstMatch
            XCTAssertTrue(host.appears(within: 6))
            XCTAssertEqual(activityHost.count, 1)
            XCTAssertTrue(host.frame.intersects(activity.firstMatch.frame))
            let close = host.buttons["header.closeButton"].firstMatch
            tap(close)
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

extension WritingTests {
    @MainActor
    func testInlineTableDoneDoesNotResurrectUndoneTableOrConsumeRedo() throws {
        continueAfterFailure = false
        let seedA = UUID(), seedB = UUID()
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = seedA.uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = seedB.uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launch()

        let home = app.buttons["go-home"].firstMatch
        let paper = app.scrollViews["writing-surface"].firstMatch
        let page = app.buttons["note-page-count"].firstMatch
        let pen = app.buttons["tool-pencil"].firstMatch
        let undo = app.buttons["undo-action"].firstMatch
        let redo = app.buttons["redo-action"].firstMatch
        let done = app.buttons["inline-sheet-done"].firstMatch
        let cancel = app.buttons["inline-sheet-cancel"].firstMatch
        let cell = app.textFields["第 1 行，第 1 列"].firstMatch
        let files = app.buttons["tool-file"].firstMatch
        let filePanel = app.descendants(matching: .any)["file-panel"].firstMatch
        let spreadsheet = filePanel.buttons.matching(NSPredicate(format: "label == %@", "下载 Excel 表格"))

        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        func showFiles() {
            tap(files)
            XCTAssertTrue(filePanel.appears(within: 6))
        }
        func openExistingTable() {
            showFiles()
            let excel = spreadsheet.firstMatch
            XCTAssertTrue(excel.appears(within: 6))
            XCTAssertEqual(spreadsheet.count, 1)
            // This is the normal document-list selection, not the Excel share.
            tap(filePanel.buttons["表格"].firstMatch)
            XCTAssertTrue(filePanel.waitForNonExistence(timeout: 5))
            tap(app.buttons["打开或编辑"].firstMatch)
            XCTAssertTrue(done.becomesHittable(within: 6))
        }
        func replaceCell(with value: String) {
            tap(cell)
            cell.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + value)
            XCTAssertTrue(cell.hasValue(value, within: 6))
        }

        tap(app.buttons["library-create"].firstMatch)
        XCTAssertTrue(home.becomesHittable(within: 8))
        let notebookID = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        XCTAssertNotEqual(notebookID, seedA)
        XCTAssertNotEqual(notebookID, seedB)
        XCTAssertTrue(page.hasValue("第 1 页，共 2 页", within: 6))
        XCTAssertTrue(paper.hasValue("0", within: 6))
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
        let start = paper.coordinate(withNormalizedOffset: .init(dx: 0.25, dy: 0.40))
        let end = paper.coordinate(withNormalizedOffset: .init(dx: 0.44, dy: 0.44))
        start.press(forDuration: 0.08, thenDragTo: end)
        XCTAssertTrue(paper.hasValue("1", within: 6))

        tap(app.buttons["board-picker"].firstMatch)
        tap(app.buttons["更多操作"].firstMatch)
        tap(app.buttons["添加表格"].firstMatch)
        tap(cell)
        cell.typeText("42")
        XCTAssertTrue(cell.hasValue("42", within: 6))
        tap(app.navigationBars["表格"].buttons["完成"].firstMatch)
        XCTAssertTrue(cell.waitForNonExistence(timeout: 8))
        let edit = app.buttons["打开或编辑"].firstMatch
        tap(edit)
        XCTAssertTrue(cell.hasValue("42", within: 6))
        XCTAssertTrue(done.becomesHittable(within: 6))
        let tableID = try XCTUnwrap(UUID(uuidString: done.value as? String ?? ""))

        // The untouched editor has no keyboard focus. Use the actual desk history.
        tap(undo)
        XCTAssertTrue(redo.becomesEnabled(within: 6))
        XCTAssertTrue(edit.waitForNonExistence(timeout: 6))
        XCTAssertTrue(cell.hasValue("42", within: 6))
        tap(done)
        XCTAssertTrue(done.waitForNonExistence(timeout: 6))
        showFiles()
        XCTAssertTrue(spreadsheet.firstMatch.waitForNonExistence(timeout: 6))
        XCTAssertFalse(filePanel.buttons["表格"].firstMatch.exists)
        tap(files)
        XCTAssertTrue(filePanel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(redo.becomesEnabled(within: 6))
        tap(redo)

        openExistingTable()
        XCTAssertEqual(done.value as? String, tableID.uuidString)
        XCTAssertTrue(cell.hasValue("42", within: 6))
        replaceCell(with: "73")
        tap(cancel)
        XCTAssertTrue(done.waitForNonExistence(timeout: 6))
        openExistingTable()
        XCTAssertTrue(cell.hasValue("42", within: 6))
        replaceCell(with: "43")
        tap(done)
        XCTAssertTrue(done.waitForNonExistence(timeout: 6))

        openExistingTable()
        XCTAssertEqual(done.value as? String, tableID.uuidString)
        XCTAssertTrue(cell.hasValue("43", within: 6))
        replaceCell(with: "74")
        tap(undo)
        XCTAssertTrue(redo.becomesEnabled(within: 6))
        tap(done)
        XCTAssertTrue(app.staticTexts["inline-sheet-conflict"].firstMatch.appears(within: 6))
        XCTAssertTrue(cell.hasValue("74", within: 6))
        tap(cancel)
        XCTAssertTrue(done.waitForNonExistence(timeout: 6))
        openExistingTable()
        XCTAssertEqual(done.value as? String, tableID.uuidString)
        XCTAssertTrue(cell.hasValue("42", within: 6))
        tap(cancel)
        tap(redo)
        openExistingTable()
        XCTAssertEqual(done.value as? String, tableID.uuidString)
        XCTAssertTrue(cell.hasValue("43", within: 6))
        tap(cancel)
        tap(pen)
        XCTAssertTrue(page.hasValue("第 1 页，共 2 页", within: 6))
        XCTAssertTrue(paper.hasValue("1", within: 6))
        tap(home)
        let saved = app.buttons["library-board-\(notebookID)"].firstMatch
        XCTAssertTrue(saved.becomesHittable(within: 8))

        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launch()
        tap(saved)
        XCTAssertTrue(home.hasValue(notebookID.uuidString, within: 8))
        XCTAssertTrue(page.hasValue("第 1 页，共 2 页", within: 6))
        XCTAssertTrue(paper.hasValue("1", within: 6))
        openExistingTable()
        XCTAssertEqual(done.value as? String, tableID.uuidString)
        XCTAssertTrue(cell.hasValue("43", within: 6))
        tap(cancel)
    }
}
