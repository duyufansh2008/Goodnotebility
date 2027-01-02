import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testLandscapeLassoResizesAtTheActionBarAndUndoRestoresTheInk() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-writeAppearance", "light", "-toolbarEdge", "right", "-fingerDrawing", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        let device = XCUIDevice.shared
        let original = device.orientation
        addTeardownBlock {
            await MainActor.run {
                XCUIApplication().terminate()
                XCUIDevice.shared.orientation = original.isValidInterfaceOrientation ? original : .portrait
            }
        }
        device.orientation = .landscapeLeft
        app.launch()
        createInfiniteWhiteboard(in: app)
        let home = app.buttons["go-home"].firstMatch
        XCTAssertTrue(home.becomesHittable(within: 10))
        let id = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        let paper = app.scrollViews["writing-surface"].firstMatch
        XCTAssertTrue(paper.hasValue("0", within: 8))
        let pencil = app.buttons["tool-pencil"].firstMatch
        XCTAssertTrue(pencil.becomesHittable(within: 8))
        if !pencil.isSelected { pencil.tap() }
        XCTAssertTrue(pencil.isSelected)

        let window = app.windows.firstMatch
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        func capture(_ stage: String) {
            guard ProcessInfo.processInfo.environment["MW_CAPTURE_DESK"] == "1" else { return }
            let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = "SyntheticLasso-" + stage
            image.lifetime = .keepAlways
            add(image)
        }
        let undo = app.buttons["undo-action"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 6))
        // The old bar was 86 pt above the work area's bottom, the history
        // row 24 pt above it. PencilKit can leave a different bottom inset
        // after dismissing the keyboard without moving the actual ink.
        func oldBarY() -> CGFloat { undo.frame.midY - (86 - 24) }
        let frame = window.frame
        let end = CGVector(dx: frame.width / 2 - 33, dy: oldBarY() - frame.minY)
        let corner = window.coordinate(withNormalizedOffset: .zero).withOffset(end)
        let diagonal = CGVector(dx: 220, dy: 180)
        // The old tail is beyond the half-size stroke. A correct selection
        // rectangle alone cannot prove PencilKit repainted the paper.
        let retained = CGPoint(x: end.dx - diagonal.dx * 0.75, y: end.dy - diagonal.dy * 0.75)
        let tail = CGPoint(x: end.dx - diagonal.dx / 4, y: end.dy - diagonal.dy / 4)
        let size = 64
        func sample(_ screenshot: XCUIScreenshot, at point: CGPoint, line: UInt)
            -> (columns: Int, rows: [Int], region: CGRect)? {
            guard let raw = screenshot.image.cgImage,
                  let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                          bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let data = context.data else { XCTFail("Could not read the paper.", line: line); return nil }
            // In a native portrait bitmap, landscape-left (x, y) maps to
            // (height - y, x). Read both axes back in landscape order.
            let portrait = raw.width < raw.height
            let scale = CGFloat(portrait ? raw.height : raw.width) / frame.width
            let center = portrait ? CGPoint(x: frame.height - point.y, y: point.x) : point
            let region = CGRect(x: (center.x - 16) * scale, y: (center.y - 16) * scale,
                                width: 32 * scale, height: 32 * scale)
            guard let crop = raw.cropping(to: region) else {
                XCTFail("Missing sample at \(region) in \(raw.width)×\(raw.height)", line: line)
                return nil
            }
            context.draw(crop, in: CGRect(x: 0, y: 0, width: size, height: size))
            context.flush()
            defer { withExtendedLifetime(context) {} }
            let pixels = data.assumingMemoryBound(to: UInt8.self)
            var columns = 0
            var rows = [Int](repeating: 0, count: size)
            for x in 0..<size {
                var marked = false
                for y in 0..<size {
                    if pixels[portrait ? x * size + (size - 1 - y) : y * size + x] < 150 {
                        marked = true
                        rows[y] += 1
                    }
                }
                if marked { columns += 1 }
            }
            return (columns, rows, region)
        }
        func checkTail(visible: Bool, line: UInt = #line) {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(5)
            repeat {
                let screenshot = window.screenshot()
                // Prove the shortened line is still visible in the same frame
                // that proves the old tail has gone. A blank canvas must fail.
                guard let body = sample(screenshot, at: retained, line: line),
                      let ink = sample(screenshot, at: tail, line: line) else { return }
                if body.columns >= 32, visible ? ink.columns >= 32 : ink.columns <= 2 { return }
                if clock.now >= deadline {
                    add(XCTAttachment(screenshot: screenshot))
                    let raw = screenshot.image.cgImage
                    XCTFail("Retained columns=\(body.columns), old tail visible=\(visible), marked columns=\(ink.columns), "
                            + "sample=\(ink.region) in \(raw?.width ?? 0)×\(raw?.height ?? 0)", line: line)
                    return
                }
            } while true
        }
        // The dashed lower edge is fixed to the ink, even when the grip
        // moves up to avoid the footer. Probe its left end, clear of the
        // diagonal, the status label and both possible action bar positions.
        func outlineBottom(line: UInt = #line) throws -> CGFloat {
            let probe = CGPoint(x: end.dx - diagonal.dx + 45, y: end.dy)
            let screenshot = window.screenshot()
            let outline = try XCTUnwrap(sample(screenshot, at: probe, line: line), line: line)
            let hits = outline.rows.indices.filter { outline.rows[$0] >= 24 }
            guard let first = hits.first, let last = hits.last, last - first <= 4 else {
                add(XCTAttachment(screenshot: screenshot))
                XCTFail("Expected one dashed edge near \(probe), got rows \(hits)", line: line)
                return .nan
            }
            let center = CGFloat(first + last + 1) / 2
            return probe.y - 16 + 32 * center / CGFloat(size)
        }
        // The 44 pt grip leaves 8 pt above the 48 pt history row.
        func gripLimit() -> CGFloat { undo.frame.midY - 24 - 8 - 22 }
        corner.withOffset(.init(dx: -diagonal.dx, dy: -diagonal.dy)).press(forDuration: 0.08, thenDragTo: corner)
        XCTAssertTrue(paper.hasValue("1", within: 8))
        XCTAssertTrue(undo.becomesEnabled(within: 6))
        checkTail(visible: true)
        let lasso = app.buttons["tool-lasso"].firstMatch
        XCTAssertTrue(lasso.becomesHittable(within: 6))
        lasso.tap()
        XCTAssertTrue(lasso.isSelected)
        let handle = app.descendants(matching: .any)["lasso-resize"].firstMatch
        func selectStroke() -> CGRect {
            // Cross the first quarter, common to the original and resized stroke.
            corner.withOffset(.init(dx: -204, dy: -96)).press(forDuration: 0.08,
                thenDragTo: corner.withOffset(.init(dx: -126, dy: -174)))
            // PencilKit's selection can acquire keyboard focus over the
            // bottom half of a landscape iPad. Keep the actual ink selected.
            XCTAssertTrue(app.buttons["lasso-more"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
            let keyboard = app.keyboards.firstMatch
            // After dismissal PencilKit may retain a zero-height keyboard
            // whose controls lie entirely below the window.
            func coversPaper() -> Bool {
                keyboard.exists && !window.frame.intersection(keyboard.frame).isEmpty
            }
            if coversPaper() {
                let hide = keyboard.buttons["隐藏键盘"].firstMatch
                XCTAssertTrue(hide.becomesHittable(within: 5))
                hide.tap()
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(5)
                while coversPaper(), clock.now < deadline {
                    if keyboard.waitForNonExistence(timeout: 0.25) { break }
                }
            }
            XCTAssertFalse(coversPaper())
            XCTAssertTrue(handle.becomesHittable(within: 6), app.debugDescription)
            let frame = handle.frame
            XCTAssertTrue(window.frame.contains(frame))
            XCTAssertGreaterThanOrEqual(frame.width, 44)
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            for name in ["lasso-tutor", "lasso-add-question", "lasso-more"] {
                let action = app.buttons[name].firstMatch
                XCTAssertTrue(action.becomesHittable(within: 6), name)
                XCTAssertFalse(action.frame.intersects(frame), name)
            }
            return frame
        }
        let before = selectStroke()
        let originalBottom = try outlineBottom()
        let originalLimit = gripLimit()
        XCTAssertEqual(before.midY, min(originalBottom, originalLimit), accuracy: 2)
        let originalY = oldBarY()
        XCTAssertEqual(before.midY, originalY, accuracy: 16)
        let middleAction = app.buttons["lasso-add-question"].firstMatch.frame
        let oldAction = middleAction.offsetBy(dx: 0, dy: originalY - middleAction.midY)
        XCTAssertTrue(oldAction.contains(CGPoint(x: before.midX, y: before.midY)))
        XCTAssertLessThanOrEqual(before.maxY, undo.frame.minY)
        capture("lower")
        // Shrink by half from the visible grip, even when its position is
        // constrained above the footer. The first quarter remains selectable.
        let grip = handle.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.12, thenDragTo: grip.withOffset(.init(dx: -diagonal.dx / 2, dy: -diagonal.dy / 2)))
        XCTAssertTrue(handle.waitForNonExistence(timeout: 6))
        XCTAssertTrue(paper.hasValue("1", within: 6))
        checkTail(visible: false)
        capture("resized-ink")
        let smaller = selectStroke()
        XCTAssertLessThan(smaller.midX, before.midX - 36)
        XCTAssertLessThan(smaller.midY, before.midY - 30)
        capture("smaller")
        XCTAssertTrue(undo.becomesHittable(within: 6))
        XCTAssertTrue(undo.becomesEnabled(within: 6))
        undo.tap()
        XCTAssertTrue(handle.waitForNonExistence(timeout: 6))
        checkTail(visible: true)
        capture("restored-ink")
        let restored = selectStroke()
        let restoredBottom = try outlineBottom()
        let restoredLimit = gripLimit()
        capture("restored")
        XCTAssertEqual(restoredBottom, originalBottom, accuracy: 2)
        XCTAssertEqual(restored.midX, before.midX, accuracy: 2)
        XCTAssertEqual(restored.midY, min(restoredBottom, restoredLimit), accuracy: 2)
        // The first keyboard dismissal can leave the history row higher
        // until the native selection ends. Only this measured clamp can
        // move the grip. With an unchanged footer the expected shift is zero.
        let shift = min(originalBottom, restoredLimit) - min(originalBottom, originalLimit)
        XCTAssertEqual(restored.midY, before.midY + shift, accuracy: 2)
        XCTAssertTrue(paper.hasValue("1", within: 6))
        XCTAssertEqual(home.value as? String, id.uuidString)
    }
}
