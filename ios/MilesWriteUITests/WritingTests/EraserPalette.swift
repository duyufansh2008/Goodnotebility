import XCTest

extension WritingTests {
    @MainActor
    func testEraserPaletteKeepsWidthAvailableWhenSwitchingFromWholeStroke() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-toolbarEdge", "right"]
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        device.orientation = .portrait
        app.launch()
        createInfiniteWhiteboard(in: app)

        let ink = app.descendants(matching: .any)["writing-surface"].firstMatch
        XCTAssertTrue(ink.hasValue("0", within: 10))
        let pencil = app.buttons["tool-pencil"].firstMatch
        let eraser = app.buttons["tool-eraser"].firstMatch
        let undo = app.buttons["undo-action"].firstMatch
        let finger = app.switches["finger-input"].firstMatch
        let mode = app.switches["brush-eraser-by-stroke"].firstMatch
        let width = app.sliders["粗细"].firstMatch

        func tap(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(target.becomesHittable(within: 8), file: file, line: line)
            XCTAssertTrue(target.isEnabled, file: file, line: line)
            target.tap()
        }

        // Enable genuine touch drawing for this simulator, preserving its
        // existing rule that changing the finger preference closes the palette.
        if !pencil.isSelected { tap(pencil) }
        tap(pencil)
        XCTAssertTrue(finger.becomesHittable(within: 8))
        if finger.value as? String == "1" { tap(pencil) }
        else { finger.coordinate(withNormalizedOffset: CGVector(dx: 0.81, dy: 0.5)).tap() }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 5))

        func setMode(_ value: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(mode.becomesHittable(within: 5), file: file, line: line)
            XCTAssertTrue(mode.isEnabled, file: file, line: line)
            let before = mode.value as? String
            if before != value {
                // The labeled wrapper can describe either the switch row or
                // the entire palette. UIKit also lets the actual switch extend
                // a little past the label row's trailing edge. Require its
                // center inside that row and its entire bounds inside the
                // actual palette, rather than rejecting a valid native switch
                // or tapping the shifting wrapper.
                let palette = app.otherElements["brush-palette"].firstMatch
                XCTAssertTrue(palette.exists, app.debugDescription, file: file, line: line)
                let bounds = mode.frame
                let panelBounds = palette.frame
                let controls = app.switches.allElementsBoundByIndex.filter {
                    guard $0.identifier != "brush-eraser-by-stroke" else { return false }
                    let controlFrame = $0.frame
                    return !controlFrame.isEmpty &&
                        bounds.contains(CGPoint(x: controlFrame.midX, y: controlFrame.midY)) &&
                        panelBounds.contains(controlFrame)
                }
                XCTAssertEqual(controls.count, 1, app.debugDescription, file: file, line: line)
                guard let control = controls.first else { return }
                XCTAssertEqual(control.value as? String, before, file: file, line: line)
                tap(control, file: file, line: line)
                XCTAssertTrue(control.hasValue(value, within: 5), app.debugDescription, file: file, line: line)
            }
            XCTAssertTrue(mode.hasValue(value, within: 5), app.debugDescription, file: file, line: line)
        }

        func stroke(y: CGFloat, from: CGFloat, to: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: from, dy: y))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: to, dy: y))
            start.press(forDuration: 0.08, thenDragTo: end)
        }

        stroke(y: 0.40, from: 0.32, to: 0.52)
        XCTAssertTrue(ink.hasValue("1", within: 8))
        stroke(y: 0.63, from: 0.32, to: 0.52)
        XCTAssertTrue(ink.hasValue("2", within: 8))

        tap(eraser)
        XCTAssertTrue(eraser.isSelected)
        tap(eraser)
        XCTAssertTrue(mode.becomesHittable(within: 8))
        setMode("1")
        XCTAssertTrue(width.waitForNonExistence(timeout: 5))

        // This is the audited regression: the very same panel must stay open
        // when switching back to bitmap erasing, and width is directly usable.
        setMode("0")
        XCTAssertTrue(width.becomesHittable(within: 5))
        XCTAssertTrue(eraser.isSelected)
        if width.value as? String == "80" {
            width.adjust(toNormalizedSliderPosition: 0.25)
            XCTAssertTrue(width.becomesHittable(within: 5))
            XCTAssertNotEqual(width.value as? String, "80")
        }
        width.adjust(toNormalizedSliderPosition: 1)
        XCTAssertTrue(width.hasValue("80", within: 5))
        XCTAssertTrue(mode.becomesHittable(within: 5))

        // Whole-stroke mode hides rather than resets the bitmap width.
        setMode("1")
        XCTAssertTrue(width.waitForNonExistence(timeout: 5))
        setMode("0")
        XCTAssertTrue(width.hasValue("80", within: 5))

        // Erase the top stroke directly while the attributes are still open,
        // keeping the second stroke far outside the eraser's reach.
        let eraseStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.40)).screenPoint
        let eraseEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.56, dy: 0.40)).screenPoint
        XCTAssertTrue(ink.frame.contains(eraseStart) && ink.frame.contains(eraseEnd))
        XCTAssertLessThan(max(eraseStart.x, eraseEnd.x), mode.frame.minX)
        stroke(y: 0.40, from: 0.28, to: 0.56)
        XCTAssertTrue(mode.waitForNonExistence(timeout: 6))
        XCTAssertTrue(ink.hasValue("1", within: 8))
        XCTAssertTrue(eraser.isSelected)
        XCTAssertTrue(undo.becomesEnabled(within: 5))
        tap(undo)
        XCTAssertTrue(ink.hasValue("2", within: 8))

        // Reopen the same attributes and verify the adjusted value survived
        // the real eraser contact and undo, then return to normal writing.
        tap(eraser)
        XCTAssertTrue(mode.hasValue("0", within: 5))
        XCTAssertTrue(width.hasValue("80", within: 5))
        tap(pencil)
        XCTAssertTrue(mode.waitForNonExistence(timeout: 5))
        stroke(y: 0.51, from: 0.32, to: 0.52)
        XCTAssertTrue(ink.hasValue("3", within: 8))
    }
}
