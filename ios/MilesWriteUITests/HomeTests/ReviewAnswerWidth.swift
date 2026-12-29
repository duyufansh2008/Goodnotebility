#if targetEnvironment(simulator)
import UIKit
import XCTest

extension HomeTests {
    // Scan the actual pad, not PKDrawing or a replacement rendering. The three
    // horizontal strokes have disjoint heights and may use light or dark ink.
    @MainActor
    private func visibleAnswerStrokes(_ image: UIImage, size: CGSize) -> [Int]? {
        let w = Int(size.width.rounded()), h = Int(size.height.rounded())
        guard w > 96, h > 96,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        // XCTest can supply the native portrait bitmap for this landscape-left window.
        if w > h, image.size.width < image.size.height, let raw = image.cgImage, raw.width < raw.height {
            UIImage(cgImage: raw, scale: image.scale, orientation: .left).draw(in: CGRect(origin: .zero, size: size))
        } else {
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        context.flush()
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var visible = [Int]()
        for (index, y) in [32, 48, 73].enumerated() {
            // Compare each column with the plain paper immediately above the
            // stroke. Ignore the edges, separators and isolated noisy pixels.
            let columns = index == 0 ? (8..<(w * 2 / 3)) : ((w / 2)..<(w - 8))
            let center = h * y / 100, radius = h * 6 / 100
            var marked = 0
            for x in columns {
                let paper = Int(pixels[(center - radius - 3) * w + x])
                if ((center - radius)...(center + radius)).contains(where: {
                    abs(Int(pixels[$0 * w + x]) - paper) > 80
                }) { marked += 1 }
            }
            if marked >= 16 { visible.append(index + 1) }
        }
        return visible
    }

    @MainActor
    func testLandscapeAnswerRemainsWritableAcrossNarrowReopenAndClearUndo() {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let original = device.orientation
        let app = XCUIApplication()
        addTeardownBlock {
            await MainActor.run {
                XCUIApplication().terminate()
                XCUIDevice.shared.orientation = original.isValidInterfaceOrientation ? original : .portrait
            }
        }
        let book = UUID().uuidString
        let question = "Solve \(Int.random(in: 100000...999999))x = 7"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-questionGrid", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = book
        app.launchEnvironment["MW_UI_ANSWER_B"] = book
        let window = app.windows.firstMatch
        func button(_ name: String) -> XCUIElement { app.buttons[name].firstMatch }
        let scratch = app.descendants(matching: .any)["question-review-scratch"].firstMatch
        let left = button("question-review-left"), right = button("question-review-right")
        let clear = button("question-review-clear-ink")
        let form = app.collectionViews.firstMatch
        let close = button("question-review-close")

        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.becomesHittable(within: 8), file: file, line: line)
            XCTAssertTrue(element.becomesEnabled(within: 6), file: file, line: line)
            element.tap()
        }
        func capture(_ stage: String) {
            guard ProcessInfo.processInfo.environment["MW_CAPTURE_GRID"] == "1" else { return }
            let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = "SyntheticAnswer-" + stage
            image.lifetime = .keepAlways
            add(image)
        }
        var missingInk = [String]()
        func checkInk(_ stage: String, _ expected: [Int]) {
            // The accessibility count is updated before PencilKit paints the
            // restored drawing. Wait for the pixels, not a fixed settling delay.
            let size = scratch.frame.size
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(5)
            repeat {
                let sample = scratch.screenshot()
                let visible = visibleAnswerStrokes(sample.image, size: size)
                if visible == expected { return }
                if clock.now >= deadline {
                    let image = XCTAttachment(screenshot: sample)
                    image.name = "SyntheticAnswer-" + stage + "-pad"
                    image.lifetime = .keepAlways
                    add(image)
                    missingInk.append("\(stage) expected \(expected), visible \(String(describing: visible)), size \(size)")
                    return
                }
            } while true
        }
        // XCTest may publish a sheet's final AX coordinates, and call them
        // hittable, while UIKit is still moving the actual presentation.
        // Require the visible grid and its real pixels to have settled; do
        // not replace the original click with a retry or a longer blind wait.
        func gridPixels(around card: CGRect, in windowFrame: CGRect) -> Data? {
            let bounds = CGRect(origin: .zero, size: windowFrame.size)
            let region = card.offsetBy(dx: -windowFrame.minX, dy: -windowFrame.minY)
                .insetBy(dx: -8, dy: -8).intersection(bounds).integral
            guard !region.isEmpty, !region.isNull else { return nil }
            // Capture the actual displayed window, not an isolated view
            // rendering. Crop the card and a little neighboring grid to
            // avoid unrelated status bar or system clock changes.
            let image = window.screenshot().image
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let sample = UIGraphicsImageRenderer(size: region.size, format: format).image { _ in
                let destination = CGRect(origin: CGPoint(x: -region.minX, y: -region.minY), size: bounds.size)
                if bounds.width > bounds.height, image.size.width < image.size.height,
                   let raw = image.cgImage, raw.width < raw.height {
                    // Same native portrait bitmap correction as the real pad check.
                    UIImage(cgImage: raw, scale: image.scale, orientation: .left).draw(in: destination)
                } else { image.draw(in: destination) }
            }
            guard let bytes = sample.cgImage?.dataProvider?.data else { return nil }
            return bytes as Data
        }
        func settledGrid(_ card: XCUIElement) -> Bool {
            let navigation = app.navigationBars["题目本"].firstMatch
            let back = button("questions-close")
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(8)
            var prior: (card: CGRect, navigation: CGRect, pixels: Data, since: ContinuousClock.Instant)?
            repeat {
                if navigation.exists, back.exists, back.isHittable,
                   card.exists, card.isHittable, card.isEnabled {
                    let cardFrame = card.frame
                    let barFrame = navigation.frame
                    let windowFrame = window.frame
                    if windowFrame.contains(cardFrame), windowFrame.contains(barFrame),
                       cardFrame.minY >= barFrame.maxY,
                       barFrame.minY - windowFrame.minY <= barFrame.height,
                       let pixels = gridPixels(around: cardFrame, in: windowFrame) {
                        if let previous = prior, previous.card == cardFrame,
                           previous.navigation == barFrame, previous.pixels == pixels {
                            if previous.since.duration(to: clock.now) >= .milliseconds(500) { return true }
                        } else {
                            prior = (cardFrame, barFrame, pixels, clock.now)
                        }
                    } else { prior = nil }
                } else { prior = nil }
            } while clock.now < deadline
            return false
        }
        func open(_ strokes: Int, narrow: Bool = false) {
            app.launchEnvironment["MW_UI_OPENING_MODE"] = strokes == 0 ? "hold" : "reopen"
            app.launchEnvironment["MW_UI_NARROW_ANSWER"] = narrow ? question : nil
            // Launch the shelf at its final width. The live rotation under
            // test happens below with both answer strokes still on screen.
            device.orientation = .landscapeLeft
            app.launch()
            XCTAssertTrue(button("library-board-" + book).appears(within: 12))
            let initial = window.frame.size
            let wide = CGSize(width: max(initial.width, initial.height), height: min(initial.width, initial.height))
            XCTAssertTrue(window.wait(for: \.frame.size, toEqual: wide, timeout: 8))
            XCTAssertGreaterThan(window.frame.width, window.frame.height)
            tap(button("library-questions"))
            if strokes == 0 {
                tap(button("questions-add"))
                let prompt = app.descendants(matching: .any)["questions-prompt"].firstMatch
                tap(prompt)
                prompt.typeText(question)
                tap(button("questions-save"))
            }
            let card = button(question)
            XCTAssertTrue(settledGrid(card), "The actual question grid must settle before the one review tap.")
            tap(card)
            XCTAssertTrue(close.becomesHittable(within: 8))
            let identity = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "question-delete-")).firstMatch
            XCTAssertTrue(identity.hasValue(question, within: 6))
            XCTAssertTrue(app.textViews["question-review-attempt"].firstMatch.becomesEnabled(within: 8))
            XCTAssertTrue(scratch.hasValue(String(strokes), within: 6))
            if !clear.exists || !clear.isHittable || clear.frame.maxY > form.frame.maxY {
                // Scroll in the form gutter. A finger on the pad adds a mark.
                let start = form.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.8))
                let end = form.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
                XCTAssertLessThan(start.screenPoint.x, scratch.frame.minX)
                start.press(forDuration: 0.05, thenDragTo: end)
            }
            XCTAssertTrue(scratch.becomesHittable(within: 6))
            XCTAssertTrue(form.frame.contains(scratch.frame))
            XCTAssertTrue(scratch.hasValue(String(strokes), within: 6))
        }
        func write(from: CGFloat, to: CGFloat, at y: CGFloat, count: Int) {
            let start = scratch.coordinate(withNormalizedOffset: CGVector(dx: from, dy: y))
            let end = scratch.coordinate(withNormalizedOffset: CGVector(dx: to, dy: y + 0.06))
            start.press(forDuration: 0.08, thenDragTo: end)
            XCTAssertTrue(scratch.hasValue(String(count), within: 6))
        }
        func finishReview() {
            tap(close)
            XCTAssertTrue(close.waitForNonExistence(timeout: 8))
            XCTAssertTrue(button(question).becomesHittable(within: 8))
            app.terminate()
        }

        open(0)
        let wide = scratch.frame.size
        XCTAssertFalse(right.exists)
        write(from: 0.10, to: 0.29, at: 0.29, count: 1)
        write(from: 0.77, to: 0.92, at: 0.45, count: 2)
        checkInk("wide", [1, 2])
        capture("wide")
        let landscape = window.frame.size
        device.orientation = .portrait
        XCTAssertTrue(window.wait(for: \.frame.size, toEqual: CGSize(width: landscape.height, height: landscape.width), timeout: 8))
        XCTAssertTrue(scratch.hasValue("2", within: 6))
        finishReview()

        open(2, narrow: true)
        XCTAssertLessThanOrEqual(form.frame.width, 320)
        XCTAssertLessThan(scratch.frame.width, wide.width * 0.77)
        XCTAssertTrue(right.becomesHittable(within: 6))
        XCTAssertFalse(left.isEnabled)
        XCTAssertGreaterThanOrEqual(right.frame.width, 44)
        XCTAssertGreaterThanOrEqual(right.frame.height, 44)
        XCTAssertLessThanOrEqual(scratch.frame.maxY, right.frame.minY)
        XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX)
        checkInk("left", [1])
        capture("left")
        tap(clear)
        XCTAssertTrue(scratch.hasValue("0", within: 6))
        XCTAssertTrue(right.waitForNonExistence(timeout: 6))
        checkInk("cleared", [])
        let restore = button("question-review-restore-ink")
        tap(restore)
        XCTAssertTrue(scratch.hasValue("2", within: 6))
        XCTAssertTrue(right.becomesEnabled(within: 6))
        checkInk("restored", [1])
        for _ in 0..<8 {
            if !right.isEnabled { break }
            tap(right)
        }
        XCTAssertFalse(right.isEnabled)
        XCTAssertTrue(left.becomesEnabled(within: 6))
        XCTAssertTrue(scratch.hasValue("2", within: 6))
        checkInk("before-writing", [2])
        write(from: 0.61, to: 0.86, at: 0.70, count: 3)
        checkInk("right", [2, 3])
        capture("right")
        tap(left)
        XCTAssertTrue(right.becomesEnabled(within: 6))
        XCTAssertTrue(scratch.hasValue("3", within: 6))
        finishReview()

        open(3)
        XCTAssertEqual(scratch.frame.size, wide)
        XCTAssertFalse(left.exists)
        XCTAssertFalse(right.exists)
        XCTAssertFalse(restore.exists)
        checkInk("reopen", [1, 2, 3])
        capture("reopen")
        // Keep both cold-launch captures even when the first one was blank.
        XCTAssertTrue(missingInk.isEmpty, missingInk.joined(separator: "\n"))
    }
}
#endif
