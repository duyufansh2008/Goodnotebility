import XCTest

final class WritingTests: XCTestCase {
    @MainActor
    func testNativeCommandUndoAndRedoStayInTheActiveInlineEditor() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.appears(within: 15))
        create.tap()
        // The writing scroll view also includes the gutters. Locate the blank sheet from its title.
        let title = app.buttons["note-title"].firstMatch
        XCTAssertTrue(title.becomesHittable(within: 6))
        let textTool = app.buttons["tool-text"].firstMatch
        XCTAssertTrue(textTool.becomesHittable(within: 6))
        XCTAssertTrue(textTool.becomesEnabled(within: 6))
        textTool.tap()
        XCTAssertTrue(textTool.wait(for: \.isSelected, toEqual: true, timeout: 6))
        let paper = app.scrollViews["writing-surface"].firstMatch
        XCTAssertTrue(paper.becomesHittable(within: 6))
        let point = CGPoint(x: title.frame.midX, y: title.frame.maxY + title.frame.width * 0.35)
        XCTAssertTrue(paper.frame.contains(point))
        let offset = CGVector(dx: point.x - paper.frame.minX, dy: point.y - paper.frame.minY)
        paper.coordinate(withNormalizedOffset: .zero).withOffset(offset).tap()
        let editor = app.textViews["canvas-editor"].firstMatch
        XCTAssertTrue(editor.wait(for: \.isHittable, toEqual: true, timeout: 6))
        let originalText = editor.value as? String
        editor.typeText("x")
        XCTAssertTrue(editor.value as? String == "x", "Synthetic text did not reach the active editor.")
        app.typeKey("z", modifierFlags: .command)
        // VoiceOver may expose an empty UITextView as nil or an empty string.
        XCTAssertTrue(originalText?.isEmpty ?? true)
        let originalValue = NSPredicate(format: "exists == YES AND (value == nil OR value == %@)", "")
        let removed = XCTNSPredicateExpectation(predicate: originalValue, object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 4), .completed)
        XCTAssertTrue(editor.isHittable)
        app.typeKey("z", modifierFlags: [.command, .shift])
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "x"), object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 4), .completed)
        XCTAssertTrue(editor.isHittable)
    }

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
    func testGraphToolEdgesAndInkDoNotDependOnLayerCount() throws {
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
        let form = try sketchReviewForm(in: app)
        XCTAssertTrue(form.staticTexts["全部草图"].firstMatch.exists ||
                      form.buttons["整理范围"].firstMatch.value as? String == "全部草图")
        revealSketchControl(form.buttons["graph-sketch-apply"].firstMatch, in: form, towardDetails: true)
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
    func testSketchReviewSwitchesBetweenRecognitionAndTracingLocally() throws {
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
        let form = try sketchReviewForm(in: app)
        let accept = form.buttons["graph-sketch-apply"].firstMatch
        let preview = form.descendants(matching: .any)["graph-sketch-preview"].firstMatch
        attachPreview(app, "Recognized sketch")
        revealSketchControl(accept, in: form, towardDetails: true)
        let trace = form.buttons["沿稿描点"].firstMatch
        revealSketchControl(trace, in: form, towardDetails: false)
        trace.tap()
        XCTAssertTrue(preview.hasValue("24", within: 6), "The fitted spline must contain the requested sample count")
        attachPreview(app, "Traced sketch")
        revealSketchControl(accept, in: form, towardDetails: true)
        accept.tap()
        XCTAssertTrue(accept.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.navigationBars["数学助教"].firstMatch.waitForNonExistence(timeout: 6))
        app.buttons["graph-done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["undo-action"].firstMatch.becomesEnabled(within: 6))
        XCTAssertTrue(app.buttons["graph-tool"].firstMatch.hasValue("1", within: 6))
    }

    @MainActor
    private func sketchReviewForm(in app: XCUIApplication,
                                  file: StaticString = #filePath, line: UInt = #line) throws -> XCUIElement {
        XCTAssertTrue(app.navigationBars["数学助教"].firstMatch.appears(within: 6), file: file, line: line)
        let matching = app.collectionViews.containing(.segmentedControl, identifier: "graph-sketch-mode")
        XCTAssertTrue(matching.firstMatch.appears(within: 6), file: file, line: line)
        // Bind the native form itself; scrolling can recycle its segmented row.
        let forms = matching.allElementsBoundByAccessibilityElement
        XCTAssertEqual(forms.count, 1, "Expected one math-assistant sketch form", file: file, line: line)
        let form = try XCTUnwrap(forms.first, file: file, line: line)
        // Confirm the real local fit completed before any scroll can pass the controls.
        let preview = form.descendants(matching: .any)["graph-sketch-preview"].firstMatch
        XCTAssertTrue(preview.appears(within: 8), file: file, line: line)
        return form
    }

    @MainActor
    private func revealSketchControl(_ element: XCUIElement, in form: XCUIElement, towardDetails: Bool,
                                     file: StaticString = #filePath, line: UInt = #line) {
        // Form only realizes its visible rows. A centered iPad sheet can place
        // the apply button after the preview and fits below the visible edge.
        for _ in 0..<3 {
            if element.exists && element.isHittable { return }
            if towardDetails { form.swipeUp() } else { form.swipeDown() }
        }
        XCTAssertTrue(element.becomesHittable(within: 8), file: file, line: line)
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
    func testLocalFilesPDFSelectCancelInsertAndReopenInTheSameNotebook() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil,
                          "The PDF fixture is made entirely inside a disposable iPad simulator.")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()

        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 12), "Missing or obstructed: \(control)", file: file, line: line)
            control.tap()
        }
        func button(_ name: String) -> XCUIElement { app.buttons[name].firstMatch }
        let picker = button("board-picker")
        let ink = app.descendants(matching: .any)["writing-surface"].firstMatch
        func equals(_ value: String, on control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let check = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: control)
            XCTAssertEqual(XCTWaiter.wait(for: [check], timeout: 10), .completed,
                           "Expected \(value), saw \(control.value ?? "nil").", file: file, line: line)
        }
        func page(_ current: Int, of total: Int) {
            // The editor includes one trailing scratch sheet; the exported PDF
            // includes only the two materialized pages, not that scratch sheet.
            equals("第 \(current) 页，共 \(total) 页", on: button("note-page-count"))
        }
        func name(_ suffix: String) throws -> String {
            tap(button("note-title"))
            let rename = app.alerts["重命名画板"].firstMatch
            let field = rename.textFields.firstMatch
            tap(field); field.typeText(suffix)
            let title = try XCTUnwrap(field.value as? String)
            XCTAssertTrue(title.contains(suffix) && title.count < 50)
            tap(rename.buttons["保存"].firstMatch)
            return title
        }
        let pen = button("tool-pencil")
        func enableFingerInk() {
            XCTAssertTrue(pen.becomesHittable(within: 8))
            if !pen.isSelected { tap(pen) }
            tap(pen)
            let finger = app.switches["finger-input"].firstMatch
            XCTAssertTrue(finger.appears(within: 6))
            if finger.value as? String == "1" { tap(pen) }
            else { finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap() }
            XCTAssertTrue(finger.waitForNonExistence(timeout: 6))
        }
        func draw(_ height: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: .init(dx: 0.38, dy: height))
            let end = app.coordinate(withNormalizedOffset: .init(dx: 0.55, dy: height + 0.07))
            start.press(forDuration: 0.10, thenDragTo: end)
        }

        let nonce = String(UUID().uuidString.prefix(12)), sourceTag = "F02S-" + nonce
        tap(button("library-create"))
        let sourceTitle = try name(sourceTag)
        enableFingerInk()
        page(1, of: 2); draw(0.38); equals("1", on: ink)
        tap(button("tool-file")); tap(button("页面操作")); tap(button("note-add-following-page"))
        page(2, of: 3); draw(0.48); equals("2", on: ink)
        tap(button("tool-file")); tap(button("file-export-notebook-pdf"))
        // Match the system activity cell, not its duplicate label or an app control.
        let saveLabels = ["Save to Files", "保存到“文件”", "存储到“文件”", "存储到「文件」", "儲存到「檔案」"]
        let nativeShare = app.collectionViews["activityCollectionView"].firstMatch
        let shareAction = nativeShare.cells.matching(NSPredicate(
            format: "(identifier == %@ AND label IN %@) OR identifier == %@",
            "actionGroupCell", saveLabels, "com.apple.DocumentManagerUICore.SaveToFiles"
        )).firstMatch
        tap(shareAction)
        let save = WritingTests.localSaveAction(in: app, exactName: sourceTitle)
        XCTAssertTrue(save.becomesHittable(within: 10))
        XCTAssertTrue(["Save", "存储", "儲存", "保存"].contains(save.label))
        tap(save)
        XCTAssertTrue(save.waitForNonExistence(timeout: 12))
        addTeardownBlock {
            await WritingTests.removeSyntheticPDFImportFile(fromLocalFiles: sourceTitle, nonce: nonce)
        }
        if shareAction.isHittable { tap(button("关闭")) }
        tap(button("go-home"))

        tap(button("library-create"))
        let destination = try name("F02D-" + nonce)
        XCTAssertNotEqual(sourceTitle, destination)
        enableFingerInk()
        page(1, of: 2); draw(0.51); equals("1", on: ink)

        let split = button("把 2 页插入笔记")
        func openSyntheticPDF() throws {
            tap(button("tool-file")); tap(button("file-import"))
            let root = try XCTUnwrap(WritingTests.localPDFImportRoot(in: app))
            let rows = WritingTests.localPDFImportRows(in: root, title: sourceTitle)
            XCTAssertTrue(rows.firstMatch.becomesHittable(within: 12))
            XCTAssertEqual(rows.count, 1, "Only the UUID-named PDF created by this test may be selected.")
            tap(rows.firstMatch)
            let open = root.buttons["DOCPicker.actionButton"].firstMatch
            if open.isHittable && ["Open", "打开", "開啟"].contains(open.label) { tap(open) }
            XCTAssertTrue(split.becomesHittable(within: 12))
        }
        try openSyntheticPDF()
        tap(button("取消")) // Cancel the app's explicit split/import choice, not the system picker.
        XCTAssertTrue(split.waitForNonExistence(timeout: 8))
        page(1, of: 2); equals("1", on: ink); equals(destination, on: picker)

        try openSyntheticPDF()
        tap(split)
        page(2, of: 4); equals("1", on: ink); equals(destination, on: picker)
        tap(button("undo-action"))
        page(1, of: 2); equals("1", on: ink); equals(destination, on: picker)
        tap(button("redo-action"))
        page(2, of: 4); equals("1", on: ink)

        // The source file can still be chosen and PDFKit still finds two pages.
        // Cancellation must not add a second copy of the same source.
        try openSyntheticPDF(); tap(button("取消"))
        XCTAssertTrue(split.waitForNonExistence(timeout: 8))
        page(2, of: 4); equals(destination, on: picker)
        tap(button("go-home"))
        let note = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                    "library-board-", destination)).firstMatch
        XCTAssertTrue(note.becomesHittable(within: 10))
        let id = note.identifier
        app.terminate()
        app.launch()
        tap(button(id)); equals(destination, on: picker); equals("1", on: ink)
        let count = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value ENDSWITH %@", "共 4 页"),
                                               object: button("note-page-count"))
        XCTAssertEqual(XCTWaiter.wait(for: [count], timeout: 10), .completed)
        tap(button("tool-file"))
        for page in [1, 2] {
            let matching = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label ENDSWITH %@",
                                                            sourceTag, " · \(page)"))
            XCTAssertTrue(matching.firstMatch.appears(within: 8))
            XCTAssertEqual(matching.count, 1)
        }
    }

    @MainActor private static func localSaveAction(in app: XCUIApplication, exactName: String) -> XCUIElement {
        // The native exporting picker omits the provider root identifier used by the importer.
        // Confirm the selected device volume, its visible location and the exact generated file.
        let browsers = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", "Browse View (Picker)"))
        let browser = browsers.firstMatch
        XCTAssertTrue(browser.appears(within: 8))
        XCTAssertEqual(browsers.count, 1)

        let deviceTitle = "我的iPad"
        let locations = browser.cells.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "DOC.sidebar.item." + deviceTitle, deviceTitle
        ))
        let local = locations.firstMatch
        XCTAssertTrue(local.appears(within: 8))
        XCTAssertEqual(locations.count, 1)
        if !local.isSelected {
            XCTAssertTrue(local.becomesHittable(within: 8))
            local.tap()
        }

        let bars = browser.navigationBars.matching(NSPredicate(format: "identifier == %@", "FullDocumentManagerViewControllerNavigationBar"))
        let bar = bars.firstMatch
        XCTAssertTrue(bar.staticTexts[deviceTitle].firstMatch.appears(within: 8))
        XCTAssertEqual(bars.count, 1)
        XCTAssertTrue(local.isSelected)
        XCTAssertEqual(browser.collectionViews.matching(NSPredicate(format: "identifier == %@", "File View")).count, 1)

        let names = browser.textFields.matching(NSPredicate(format: "identifier == %@", "DOCPicker.filenameTextField"))
        XCTAssertTrue(names.firstMatch.hasValue(exactName, within: 8))
        XCTAssertEqual(names.count, 1)
        let actions = bar.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "DOCPicker.actionButton", "保存"
        ))
        let save = actions.firstMatch
        XCTAssertTrue(save.becomesHittable(within: 10))
        XCTAssertEqual(actions.count, 1)
        return save
    }

    @MainActor private static func localPDFImportRoot(in app: XCUIApplication) -> XCUIElement? {
        let titles = ["On My iPad", "我的iPad", "我的 iPad", "在我的 iPad 上", "在我的 iPad", "我的 iPad 上"]
        let prefix = "DOC.browsingRoot Source: com.apple.FileProvider.LocalStorage, Title: "
        let roots = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN %@", titles.map { prefix + $0 }))
        func confirmed() -> XCUIElement? {
            let root = roots.firstMatch
            guard roots.count == 1, root.exists, let title = titles.first(where: { root.identifier == prefix + $0 }),
                  root.navigationBars[title].exists || root.navigationBars.staticTexts[title].exists else { return nil }
            return root
        }
        if let root = confirmed() { return root }
        let location = app.cells.matching(NSPredicate(format: "identifier IN %@", titles.map { "DOC.sidebar.item." + $0 })).firstMatch
        if !location.isHittable {
            let browse = app.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "浏览", "瀏覽"])).firstMatch
            if browse.isHittable { browse.tap() }
        }
        if location.becomesHittable(within: 8) { location.tap() }
        guard roots.firstMatch.appears(within: 8) else { return nil }
        return confirmed()
    }

    @MainActor private static func localPDFImportRows(in root: XCUIElement, title: String) -> XCUIElementQuery {
        let name = title + ".pdf"
        return root.collectionViews["File View"].cells.matching(NSPredicate(
            format: "label IN %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@", [title, name], name + ",", title + ","
        ))
    }

    @MainActor private static func removeSyntheticPDFImportFile(fromLocalFiles title: String, nonce: String) {
        // No arbitrary path, Recents, trash or external provider: just this fixture.
        guard nonce.count == 12, title.contains("F02S-" + nonce) else { return XCTFail("Unexpected fixture identity.") }
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.activate()
        guard let root = localPDFImportRoot(in: files) else { return XCTFail("The test could not identify the local volume.") }
        let rows = localPDFImportRows(in: root, title: title)
        guard rows.firstMatch.becomesHittable(within: 8), rows.count == 1 else {
            return XCTFail("The test did not find exactly one local PDF it created.")
        }
        rows.firstMatch.press(forDuration: 1)
        let remove = files.buttons.matching(NSPredicate(format: "label IN %@", ["Delete", "删除", "刪除"])).firstMatch
        guard remove.becomesHittable(within: 6) else { return XCTFail("Native cleanup unavailable.") }
        remove.tap()
        if files.alerts.firstMatch.exists {
            let confirmation = files.alerts.firstMatch
            let named = confirmation.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", nonce)).firstMatch
            let confirm = confirmation.buttons.matching(NSPredicate(format: "label IN %@", ["Delete", "删除", "刪除"])).firstMatch
            guard named.exists, confirm.isHittable else { return XCTFail("Ambiguous cleanup confirmation.") }
            confirm.tap()
        }
        XCTAssertTrue(rows.firstMatch.waitForNonExistence(timeout: 8))
    }
    /// Uses only the new notebook and a UUID-named archive on the simulator's local
    /// volume. Never substitute Recents, iCloud, a mock picker or another file.
    @MainActor
    func testTwoPageExportCanCancelAndRestoreAnIndependentLocalBackup() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SIMULATOR_UDID"] != nil,
                          "Native Files fixtures are limited to a disposable simulator.")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 12), file: file, line: line)
            element.tap()
        }
        func button(_ key: String) -> XCUIElement { app.buttons[key].firstMatch }
        func element(_ labels: [String]) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@ OR identifier IN %@", labels, labels)).firstMatch
        }
        let shelf = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-"))
        let picker = button("board-picker")
        let ink = app.descendants(matching: .any)["writing-surface"].firstMatch
        func inkCount(_ count: Int, file: StaticString = #filePath, line: UInt = #line) {
            let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", String(count)), object: ink)
            XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 8), .completed, file: file, line: line)
        }
        func mark(_ height: CGFloat) {
            let from = app.coordinate(withNormalizedOffset: .init(dx: 0.38, dy: height))
            let to = app.coordinate(withNormalizedOffset: .init(dx: 0.55, dy: height + 0.07))
            from.press(forDuration: 0.10, thenDragTo: to)
        }
        func twoPageActions() {
            tap(button("tool-file"))
            let pdf = button("file-export-notebook-pdf"), backup = button("file-export-board")
            XCTAssertTrue(pdf.waitForExistence(timeout: 8))
            XCTAssertTrue(pdf.label.contains("2 页") && pdf.label.contains("用于交作业或分享"), pdf.label)
            XCTAssertTrue(backup.label.contains("用于恢复，不是 PDF"), backup.label)
        }
        let saveToFiles = app.collectionViews["activityCollectionView"].firstMatch.cells.matching(NSPredicate(
            format: "(identifier == %@ AND label IN %@) OR identifier == %@", "actionGroupCell",
            ["保存到“文件”", "存储到“文件”", "Save to Files"], "com.apple.DocumentManagerUICore.SaveToFiles")).firstMatch
        func chooseLocalVolume() {
            XCTAssertTrue(WritingTests.confirmLocalFilesRoot(in: app),
                          "The system picker did not confirm the On My iPad provider root.")
        }

        func renameFixture(_ tag: String) throws -> String {
            tap(picker)
            tap(app.buttons.matching(NSPredicate(format: "label == %@", "重命名")).firstMatch)
            let alert = app.alerts["重命名画板"].firstMatch, field = alert.textFields.firstMatch
            tap(field)
            // UIKit may select the prefilled text; read the actual title rather than guessing.
            field.typeText(tag)
            let title = try XCTUnwrap(field.value as? String)
            XCTAssertTrue(title.contains(tag) && title.count < 50)
            tap(alert.buttons["保存"])
            return title
        }
        func selectLocalFile(_ stem: String, _ ext: String) {
            chooseLocalVolume()
            let name = stem + "." + ext
            let row = app.cells.matching(NSPredicate(format: "label IN %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
                [stem, name], name + ",", stem + ","))
            XCTAssertTrue(row.firstMatch.waitForExistence(timeout: 10))
            XCTAssertEqual(row.count, 1, "Only the unique, locally generated fixture may be opened.")
            tap(row.firstMatch)
            let open = app.buttons.matching(NSPredicate(format: "label IN %@", ["Open", "打开", "開啟"])).firstMatch
            if open.isHittable { tap(open) }
        }
        let nonce = String(UUID().uuidString.prefix(12)), backupTag = "F14B-" + nonce
        tap(button("library-create"))
        let title = try renameFixture("F14P-" + nonce)
        let pencil = button("tool-pencil")
        if !pencil.isSelected { tap(pencil) }
        tap(pencil)
        let finger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(finger.waitForExistence(timeout: 6))
        if finger.value as? String == "1" { tap(pencil) }
        else { finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap() }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 5))
        func expectCurrentPage(_ page: Int) {
            let value = NSPredicate(format: "value BEGINSWITH %@", "第 \(page) 页")
            let expected = XCTNSPredicateExpectation(predicate: value, object: button("note-page-count"))
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 8), .completed)
        }
        expectCurrentPage(1); mark(0.39); inkCount(1)
        tap(button("tool-file")); tap(button("页面操作")); tap(button("note-add-following-page"))
        expectCurrentPage(2); mark(0.50); inkCount(2)
        tap(button("go-home"))
        let original = shelf.matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        let sourceID = original.identifier
        tap(original)

        twoPageActions()
        tap(button("file-export-notebook-pdf"))
        tap(saveToFiles)
        _ = WritingTests.localSaveAction(in: app, exactName: title)
        // Explicitly cancel the native destination; a presented sheet is not a saved PDF.
        tap(app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch)
        // UIKit can return to the share controller first; close it, never a suggested recipient.
        if saveToFiles.exists {
            tap(app.buttons.matching(NSPredicate(format: "label IN %@ OR identifier == %@",
                ["关闭", "關閉", "Close"], "Close")).firstMatch)
        }
        inkCount(2)
        // Save a real PDF locally, then ask the app to inspect those actual bytes via Files.
        // The two-page choice comes from PDFKit's parsed document, not the filename or export label.
        twoPageActions()
        tap(button("file-export-notebook-pdf")); tap(saveToFiles)
        let save = WritingTests.localSaveAction(in: app, exactName: title)
        tap(save)
        addTeardownBlock {
            await WritingTests.removeLocalExportFixture(title: title, ext: "pdf", nonce: nonce)
        }
        tap(button("tool-file")); tap(button("file-import"))
        selectLocalFile(title, "pdf")
        XCTAssertTrue(button("把 2 页插入笔记").waitForExistence(timeout: 10))
        tap(button("取消")); inkCount(2)

        // A distinct name avoids ambiguity even when Files hides known extensions.
        let backupName = try renameFixture(backupTag)
        twoPageActions()
        tap(button("file-export-board")); tap(saveToFiles)
        tap(WritingTests.localSaveAction(in: app, exactName: backupName))
        addTeardownBlock {
            await WritingTests.removeLocalExportFixture(title: backupName, ext: "mwpk", nonce: nonce)
        }
        tap(picker); tap(button("更多操作")); tap(button("从备份恢复为副本"))
        selectLocalFile(backupName, "mwpk")
        XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 12))
        inkCount(2)
        tap(button("go-home"))
        let notebooks = shelf.matching(NSPredicate(format: "label CONTAINS %@", backupTag))
        XCTAssertEqual(notebooks.count, 2)
        let source = shelf[sourceID]
        let copy = notebooks.matching(NSPredicate(format: "identifier != %@", sourceID)).firstMatch
        XCTAssertTrue(source.exists && copy.exists)
        tap(copy); inkCount(2)
        // The clone must remain editable and the original must not acquire the new stroke.
        if !pencil.isSelected { tap(pencil) }
        mark(0.45); inkCount(3)
        tap(button("go-home")); tap(source); inkCount(2)
        twoPageActions()
    }

    /// Provider identity and its matching top-level title are both required.
    /// A toolbar title, selected sidebar label or a same-named folder alone
    /// is not proof that the system is browsing the iPad's local volume.
    @MainActor
    private static func confirmLocalFilesRoot(in app: XCUIApplication) -> Bool {
        let titles = ["On My iPad", "我的iPad", "我的 iPad", "在我的 iPad 上", "在我的 iPad", "我的 iPad 上"]
        let prefix = "DOC.browsingRoot Source: com.apple.FileProvider.LocalStorage, Title: "
        let roots = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier IN %@", titles.map { prefix + $0 })
        )
        func showsLocalRoot(timeout: TimeInterval) -> Bool {
            let root = roots.firstMatch
            guard timeout == 0 ? root.exists : root.waitForExistence(timeout: timeout),
                  roots.count == 1 else { return false }
            let identifier = root.identifier
            guard let title = titles.first(where: { identifier == prefix + $0 }) else { return false }
            let titleMatch = NSPredicate(format: "label == %@", title)
            let namedBar = root.navigationBars.matching(titleMatch).firstMatch
            let childTitle = root.navigationBars.staticTexts.matching(titleMatch).firstMatch
            return namedBar.exists || childTitle.exists
        }
        if showsLocalRoot(timeout: 0) { return true }
        let location = app.cells.matching(
            NSPredicate(format: "identifier IN %@", titles.map { "DOC.sidebar.item." + $0 })
        ).firstMatch
        if !location.isHittable {
            let browse = app.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "浏览", "瀏覽"])).firstMatch
            if browse.isHittable { browse.tap() }
        }
        if location.wait(for: \.isHittable, toEqual: true, timeout: 6) { location.tap() }
        return showsLocalRoot(timeout: 8)
    }

    @MainActor
    private static func removeLocalExportFixture(title: String, ext: String, nonce: String) {
        // Never use Recents, trash contents, another provider, a reduced-uniqueness
        // prefix or a guessed coordinate. This test owns only its two outgoing files.
        guard title.contains(nonce), nonce.count == 12, ["pdf", "mwpk"].contains(ext) else {
            return XCTFail("Invalid fixture identity for local cleanup.")
        }
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        files.activate()
        guard confirmLocalFilesRoot(in: files) else { return XCTFail("No verified local volume for cleanup.") }
        let name = title + "." + ext
        let rows = files.cells.matching(NSPredicate(format: "label IN %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
            [title, name], name + ",", title + ","))
        guard rows.firstMatch.waitForExistence(timeout: 6), rows.count == 1 else {
            return XCTFail("No uniquely verified fixture to clean up.")
        }
        rows.firstMatch.press(forDuration: 1)
        let remove = files.buttons.matching(NSPredicate(format: "label IN %@", ["Delete", "删除", "刪除"])).firstMatch
        guard remove.wait(for: \.isHittable, toEqual: true, timeout: 5) else { return XCTFail("Fixture delete unavailable.") }
        remove.tap()
        let confirmation = files.alerts.firstMatch
        if confirmation.exists {
            let prompt = confirmation.descendants(matching: .staticText).matching(NSPredicate(format: "label CONTAINS %@", nonce)).firstMatch
            let confirm = confirmation.buttons.matching(NSPredicate(format: "label IN %@", ["Delete", "删除", "刪除"])).firstMatch
            guard prompt.exists, confirm.isHittable else { return XCTFail("Ambiguous confirmation; no further action.") }
            confirm.tap()
        }
        XCTAssertTrue(rows.firstMatch.waitForNonExistence(timeout: 6))
    }
}
