import XCTest

final class WritingTests: XCTestCase {
    @MainActor
    func testNativeCommandUndoAndRedoStayInTheActiveInlineEditor() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES",
                               "--diagnose-inline-undo"]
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
        func traceUndo(_ stage: String) {
            let proof = editor.exists ? editor.label : ""
            let pattern = #"^miles-inline-undo-v1 first=[01] marked=[01] commit=[01] undo=[01] reg=[01] group=(0|1|2|3plus) event=(none|will|did|redid) ticks=[0-7] accessory=(none|entered|calling|returned) accessoryMarked=(unknown|[01])$"#
            let state = proof.range(of: pattern, options: .regularExpression) == nil ? "probe unavailable" : proof
            print("Inline undo \(stage): \(state)")
        }
        let originalText = editor.value as? String
        editor.typeText("x")
        XCTAssertTrue(editor.value as? String == "x", "Synthetic text did not reach the active editor.")
        traceUndo("before command")
        app.typeKey("z", modifierFlags: .command)
        let privateExact = originalText.map { NSPredicate(format: "value == %@", $0) } ?? NSPredicate(format: "value == nil")
        // Do not expose the original value in XCTest's rendered predicate.
        let originalValue = NSPredicate { object, _ in privateExact.evaluate(with: object) }
        let removed = XCTNSPredicateExpectation(predicate: originalValue, object: editor)
        let commandResult = XCTWaiter.wait(for: [removed], timeout: 4)
        traceUndo("after command")
        guard commandResult == .completed else {
            let commandExists = editor.exists
            let afterCommand = commandExists ? editor.value as? String : nil
            let commandHittable = commandExists && editor.isHittable
            let keyboardPresent = app.keyboards.firstMatch.exists
            let undoMatches = app.buttons.matching(identifier: "rich-arrow.uturn.backward")
            let nativeUndo = undoMatches.firstMatch
            let accessoryUnique = undoMatches.count == 1
            let accessoryHittable = accessoryUnique && nativeUndo.exists && nativeUndo.isHittable
            let accessoryEnabled = accessoryHittable && nativeUndo.isEnabled
            func category(_ value: String?) -> String {
                switch value {
                case .none: return "absent"
                case .some(""): return "empty"
                case .some("x"): return "synthetic-x"
                default: return "other"
                }
            }
            let observation = "Command-Z did not restore the exact prior value; "
                + "before=\(category(originalText)), after command=\(category(afterCommand)), "
                + "editor exists=\(commandExists), "
                + "editor hittable=\(commandHittable), keyboard=\(keyboardPresent), "
                + "accessory unique=\(accessoryUnique), hittable=\(accessoryHittable), enabled=\(accessoryEnabled)"
            print(observation) // Preserve this even if UIKit cannot tap the diagnostic accessory.
            var accessoryObservation = "not exercised"
            if commandHittable, afterCommand == "x", accessoryEnabled {
                // Diagnostic only: the existing accessory must not turn a failed key command into a pass.
                nativeUndo.tap()
                let accessoryResult = XCTNSPredicateExpectation(predicate: originalValue, object: editor)
                let result = XCTWaiter.wait(for: [accessoryResult], timeout: 2)
                traceUndo("after accessory")
                let afterAccessory = editor.exists ? editor.value as? String : nil
                accessoryObservation = "value=\(category(afterAccessory)), restored prior value=\(result == .completed)"
            }
            XCTFail(observation + "; after accessory: " + accessoryObservation)
            return
        }
        XCTAssertTrue(editor.isHittable)
        app.typeKey("z", modifierFlags: [.command, .shift])
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "x"), object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 4), .completed)
        traceUndo("after redo")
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
