import XCTest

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
