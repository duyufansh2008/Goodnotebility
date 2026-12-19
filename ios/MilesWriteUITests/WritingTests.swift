import XCTest

final class WritingTests: XCTestCase {
    @MainActor
    func testNativeCommandUndoAndRedoStayInTheActiveInlineEditor() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 15))
        create.tap()
        let textTool = app.buttons["tool-text"].firstMatch
        XCTAssertTrue(textTool.wait(for: \.isHittable, toEqual: true, timeout: 10))
        textTool.tap()
        let paper = app.descendants(matching: .any)["writing-surface"].firstMatch
        XCTAssertTrue(paper.wait(for: \.isHittable, toEqual: true, timeout: 6))
        paper.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32)).tap()
        let editor = app.textViews["canvas-editor"].firstMatch
        XCTAssertTrue(editor.wait(for: \.isHittable, toEqual: true, timeout: 6))
        let originalText = editor.value as? String
        editor.typeText("x")
        XCTAssertEqual(editor.value as? String, "x")
        app.typeKey("z", modifierFlags: .command)
        let originalValue = originalText.map { NSPredicate(format: "value == %@", $0) } ?? NSPredicate(format: "value == nil")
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
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let home = app.buttons["go-home"].firstMatch
        let picker = app.buttons["board-picker"].firstMatch
        let handle = app.descendants(matching: .any)["toolbar-handle"].firstMatch
        XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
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
        XCTAssertTrue(palette.waitForExistence(timeout: 5))
        checkCorner()
        pencil.tap()
        XCTAssertTrue(palette.waitForNonExistence(timeout: 5))
        checkCorner()
    }

    @MainActor
    func testFingerDrawUndoAndReopen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        // The primary shelf action creates a paged notebook. The neighboring
        // menu creates the infinite board needed to exercise native ink at 13%.
        let more = app.buttons["library-create-more"].firstMatch
        XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 15))
        more.tap()
        // Some UIKit menu presentations expose the action label, not its ID.
        let whiteboard = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
            "library-create-whiteboard", "新建无限白板")).firstMatch
        XCTAssertTrue(whiteboard.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        whiteboard.tap()
        let pencil = app.buttons["tool-pencil"].firstMatch
        XCTAssertTrue(pencil.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["note-page-count"].waitForNonExistence(timeout: 8))
        if !pencil.isSelected { pencil.tap() }
        pencil.tap()
        let finger = app.switches["finger-input"].firstMatch
        attachPreview(app, "Brush palette")
        XCTAssertTrue(finger.waitForExistence(timeout: 6), app.debugDescription)
        if (finger.value as? String) == "1" { pencil.tap() }
        else { finger.coordinate(withNormalizedOffset: CGVector(dx: 0.81, dy: 0.5)).tap() }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 4), app.debugDescription)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.35))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.58))
        start.press(forDuration: 0.08, thenDragTo: end)
        let ink = app.descendants(matching: .any)["writing-surface"].firstMatch
        XCTAssertTrue(ink.waitForExistence(timeout: 4))
        XCTAssertEqual(ink.value as? String, "1")
        let undo = app.buttons["undo-action"].firstMatch
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        attachPreview(app, "Stroke")
        undo.tap()
        XCTAssertEqual(ink.value as? String, "0", app.debugDescription)
        let redo = app.buttons["redo-action"].firstMatch
        XCTAssertTrue(redo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        redo.tap()
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: ink)], timeout: 6), .completed)
        let zoom = app.buttons["view-zoom"].firstMatch
        XCTAssertTrue(zoom.waitForExistence(timeout: 4))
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
        XCTAssertTrue(recent.waitForExistence(timeout: 12))
        recent.tap()
        XCTAssertTrue(ink.waitForExistence(timeout: 10))
        XCTAssertEqual(zoom.value as? String, "13")
        XCTAssertEqual(ink.value as? String, "2")
    }
}

extension WritingTests {
    @MainActor
    func testGraphToolEdgesAndInkDoNotDependOnLayerCount() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let graph = app.buttons["graph-tool"].firstMatch
        XCTAssertTrue(graph.waitForExistence(timeout: 12))
        graph.tap()
        let place = app.buttons["默认大小"].firstMatch
        XCTAssertTrue(place.waitForExistence(timeout: 6))
        place.tap()
        let ink = app.buttons["graph-ink"].firstMatch
        XCTAssertTrue(ink.waitForExistence(timeout: 6))
        XCTAssertEqual(ink.value as? String, "黑色")
        ink.tap()
        let purple = app.buttons["graph-ink-4"].firstMatch
        XCTAssertTrue(purple.waitForExistence(timeout: 5))
        purple.tap()
        XCTAssertTrue(purple.waitForNonExistence(timeout: 5))
        for name in ["直线", "抛物线", "擦除", "草图"] {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 5))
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
        app.buttons["AI 整理草图"].firstMatch.tap()
        XCTAssertTrue(app.buttons["graph-sketch-apply"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["全部草图"].firstMatch.exists ||
                      app.buttons["整理范围"].firstMatch.value as? String == "全部草图")
    }

    @MainActor
    func testFormulaPadCanEraseWithoutClearingAndSwitchBackToWriting() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let graph = app.buttons["graph-tool"].firstMatch
        XCTAssertTrue(graph.waitForExistence(timeout: 12))
        graph.tap()
        let place = app.buttons["默认大小"].firstMatch
        XCTAssertTrue(place.waitForExistence(timeout: 6))
        place.tap()
        let formula = app.buttons["graph-formula"].firstMatch
        XCTAssertTrue(formula.waitForExistence(timeout: 6))
        formula.tap()
        let pad = app.descendants(matching: .any)["formula-ink"].firstMatch
        XCTAssertTrue(pad.waitForExistence(timeout: 8))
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
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let graph = app.buttons["graph-tool"].firstMatch
        XCTAssertTrue(graph.waitForExistence(timeout: 12))
        graph.tap()
        let sketch = app.buttons["草图"].firstMatch
        XCTAssertTrue(sketch.waitForExistence(timeout: 6))
        sketch.tap()
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.58))
        let b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.42))
        a.press(forDuration: 0.12, thenDragTo: b)
        let tidy = app.buttons["AI 整理草图"].firstMatch
        XCTAssertTrue(tidy.waitForExistence(timeout: 6))
        tidy.tap()
        let accept = app.buttons["graph-sketch-apply"].firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 8))
        attachPreview(app, "Recognized sketch")
        let trace = app.buttons["沿稿描点"].firstMatch
        XCTAssertTrue(trace.waitForExistence(timeout: 5))
        trace.tap()
        XCTAssertTrue(app.buttons["24"].firstMatch.waitForExistence(timeout: 5))
        attachPreview(app, "Traced sketch")
        accept.tap()
        XCTAssertTrue(accept.waitForNonExistence(timeout: 6))
        app.buttons["graph-done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["undo-action"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 6))
    }

    @MainActor
    func testGraphToolCreatesEditableBoardObject() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let graph = app.buttons["graph-tool"].firstMatch
        XCTAssertTrue(graph.waitForExistence(timeout: 12))
        graph.tap()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.22))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.81, dy: 0.67))
        start.press(forDuration: 0.1, thenDragTo: end)
        let done = app.buttons["graph-done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        let line = app.buttons["直线"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 6))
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
        XCTAssertTrue(surface.waitForExistence(timeout: 6))
        surface.pinch(withScale: 1.45, velocity: 1.5)
        captureBoard("Graph after zoom")
        let undo = app.buttons["undo-action"].firstMatch
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        undo.tap()
        XCTAssertTrue(app.buttons["redo-action"].firstMatch.wait(for: \.isEnabled, toEqual: true, timeout: 6))
    }
}
