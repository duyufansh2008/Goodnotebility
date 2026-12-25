import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testLandscapeReaderTargetsBothPagesAndTheUnpairedLastPage() {
        exerciseHandout(profile: "full")
    }

    @MainActor
    func testReaderContinuousSpreadReopensTheAnnotatedPage() {
        exerciseHandout(profile: "continuous")
    }

    @MainActor
    func testReaderCompactWindowKeepsTheReturnAndPageControls() {
        exerciseHandout(profile: "small")
    }

    @MainActor
    func testReaderLargeTextKeepsTheReturnAndPageControls() {
        exerciseHandout(profile: "large-type")
    }

    @MainActor
    private func exerciseHandout(profile: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        let book = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-fingerDrawing", "YES", "-readerThumbnails", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = book
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_SPREAD_B"] = book
        app.launchEnvironment["MW_UI_SPREAD_WINDOW"] = profile
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        app.launch()
        device.orientation = .landscapeLeft

        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        func capture(_ stage: String) {
            let window = app.windows.firstMatch
            XCTAssertGreaterThan(window.frame.width, window.frame.height)
            guard ProcessInfo.processInfo.environment["MW_CAPTURE_SPREAD"] == "1" else { return }
            let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = (profile == "continuous" ? "SyntheticContinuous-" : "SyntheticSpread-") + stage
            image.lifetime = .keepAlways
            add(image)
        }
        let position = app.sliders["页码"].firstMatch
        let home = button("go-home")
        let surface = app.scrollViews["writing-surface"].firstMatch
        let fileTool = button("tool-file")
        func closeHandout() {
            tap(app.navigationBars["运动学.pdf"].buttons["完成"].firstMatch)
            XCTAssertTrue(position.disappearsAfterInteraction(within: 8))
            XCTAssertTrue(home.becomesHittable(within: 8))
            XCTAssertTrue(home.hasValue(book, within: 8))
            XCTAssertTrue(surface.appears(within: 8))
            XCTAssertTrue(surface.becomesHittable(within: 8))
            XCTAssertTrue(fileTool.becomesHittable(within: 8))
        }
        func openHandout() {
            tap(button("library-board-" + book))
            XCTAssertTrue(home.hasValue(book, within: 10))
            XCTAssertTrue(surface.appears(within: 8))
            tap(fileTool)
            let files = app.descendants(matching: .any)["file-panel"].firstMatch
            tap(files.buttons["运动学.pdf"].firstMatch)
            XCTAssertTrue(files.disappearsAfterInteraction(within: 6))
            tap(button("打开或编辑"))
            XCTAssertTrue(position.appears(within: 8))
            XCTAssertTrue(fileTool.disappearsAfterInteraction(within: 6))
            XCTAssertTrue(surface.disappearsAfterInteraction(within: 6))
            XCTAssertFalse(button("打开或编辑").exists)
        }
        openHandout()
        XCTAssertTrue(position.hasValue("第 1 页，共 3 页", within: 8))
        XCTAssertTrue(home.disappearsAfterInteraction(within: 6))
        for target in [button("reader-page-previous"), button("reader-page-next"), button("目录"), button("书签")] {
            XCTAssertGreaterThanOrEqual(target.frame.height, 44)
            XCTAssertGreaterThanOrEqual(target.frame.width, 44)
        }
        if profile == "small" || profile == "large-type" {
            capture(profile + "-start")
            XCTAssertFalse(button("reader-markup-2").exists)
            tap(button("reader-page-next"))
            XCTAssertTrue(position.hasValue("第 3 页，共 3 页", within: 8))
            tap(button("目录"))
            let destination = button("reader-thumbnail-1")
            tap(destination)
            XCTAssertTrue(destination.disappearsAfterInteraction(within: 8))
            XCTAssertTrue(position.hasValue("第 1 页，共 3 页", within: 8))
            let back = button("返回跳转前的位置")
            XCTAssertTrue(back.becomesHittable(within: 8))
            capture(profile + "-return")
            let window = app.windows.firstMatch.frame
            let bounds = window.insetBy(dx: (window.width - (profile == "small" ? 320 : 375)) / 2,
                                        dy: (window.height - 568) / 2)
            let targets = [back, button("目录"), button("书签"), button("reader-page-previous"), button("reader-page-next")]
            var previous = bounds.minX
            for target in targets {
                let frame = target.frame
                XCTAssertTrue(bounds.contains(frame))
                XCTAssertGreaterThanOrEqual(frame.width, 44)
                XCTAssertGreaterThanOrEqual(frame.height, 44)
                XCTAssertLessThanOrEqual(position.frame.maxY, frame.minY)
                XCTAssertGreaterThanOrEqual(frame.minX, previous)
                previous = frame.maxX
            }
            XCTAssertTrue(bounds.contains(position.frame))
            tap(back)
            XCTAssertTrue(position.hasValue("第 3 页，共 3 页", within: 8))
            tap(button("reader-page-previous"))
            XCTAssertTrue(position.hasValue("第 1 页，共 3 页", within: 8))
            tap(button("阅读方式"))
            tap(button("批注第 2 页"))
            let markup = app.navigationBars["批注第 2 页"].firstMatch
            tap(markup.buttons["取消"].firstMatch)
            XCTAssertTrue(markup.disappearsAfterInteraction(within: 8))
            XCTAssertTrue(position.hasValue("第 2 页，共 3 页", within: 8))
            closeHandout()
            return
        }
        XCTAssertLessThanOrEqual(button("reader-page-previous").frame.maxX, position.frame.minX)
        XCTAssertLessThanOrEqual(position.frame.maxX, button("reader-page-next").frame.minX)
        XCTAssertEqual(button("reader-page-previous").label, "上一页")
        XCTAssertEqual(button("reader-page-next").label, "下一页")
        XCTAssertFalse(button("reader-page-previous").isEnabled)
        let left = button("reader-markup-1"), right = button("reader-markup-2")
        for (number, target) in [(1, left), (2, right)] {
            XCTAssertTrue(target.becomesHittable(within: 8))
            XCTAssertEqual(target.label, "批注第 \(number) 页")
            XCTAssertGreaterThanOrEqual(target.frame.height, 44)
            XCTAssertGreaterThanOrEqual(target.frame.width, 44)
        }
        XCTAssertLessThanOrEqual(button("reader-page-next").frame.maxX, left.frame.minX)
        XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX)
        XCTAssertLessThanOrEqual(right.frame.maxX, app.windows.firstMatch.frame.maxX)
        capture("pair")
        tap(button("reader-page-next"))
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页", within: 8))
        XCTAssertFalse(button("reader-page-next").isEnabled)
        let lastMarkup = button("批注")
        XCTAssertTrue(lastMarkup.hasValue("第 3 页", within: 8))
        XCTAssertTrue(lastMarkup.becomesHittable(within: 8))
        XCTAssertGreaterThanOrEqual(lastMarkup.frame.width, 44)
        XCTAssertGreaterThanOrEqual(lastMarkup.frame.height, 44)
        let nextFrame = button("reader-page-next").frame
        XCTAssertEqual(lastMarkup.frame.midY, nextFrame.midY, accuracy: 1)
        XCTAssertGreaterThanOrEqual(lastMarkup.frame.minX, nextFrame.maxX)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(lastMarkup.frame))
        XCTAssertFalse(left.exists)
        XCTAssertFalse(right.exists)
        capture("last")
        tap(lastMarkup)
        let last = app.navigationBars["批注第 3 页"].firstMatch
        XCTAssertTrue(last.appears(within: 8))
        tap(last.buttons["取消"].firstMatch)
        XCTAssertTrue(last.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页", within: 8))
        tap(button("reader-page-previous"))
        XCTAssertTrue(position.hasValue("第 1 页，共 3 页", within: 8))
        tap(left)
        let first = app.navigationBars["批注第 1 页"].firstMatch
        tap(first.buttons["取消"].firstMatch)
        XCTAssertTrue(first.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(position.hasValue("第 1 页，共 3 页", within: 8))
        tap(right)
        let second = app.navigationBars["批注第 2 页"].firstMatch
        let save = second.buttons["保存"].firstMatch
        XCTAssertTrue(save.becomesEnabled(within: 10))
        app.coordinate(withNormalizedOffset: .init(dx: 0.42, dy: 0.47)).press(forDuration: 0.1,
            thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.58, dy: 0.54)))
        XCTAssertTrue(save.hasValue("edited", within: 8))
        tap(save)
        XCTAssertTrue(second.disappearsAfterInteraction(within: 10))
        XCTAssertTrue(position.hasValue("第 2 页，共 3 页", within: 10))
        closeHandout()
        tap(home)
        XCTAssertTrue(button("library-board-" + book).becomesHittable(within: 10))

        // A live reader can retain the edited page even when the checkpoint is wrong.
        // Relaunch on the same UUIDs, without reseeding the file or opening an ink draft.
        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launch()
        device.orientation = .landscapeRight
        openHandout()
        XCTAssertTrue(position.hasValue("第 2 页，共 3 页", within: 8))
        XCTAssertTrue(right.becomesHittable(within: 8))
        capture("reopened")
        tap(button("reader-page-next"))
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页", within: 8))
        tap(button("目录"))
        func thumbnail(_ page: Int) -> XCUIElement { button("reader-thumbnail-\(page)") }
        for page in 1...3 {
            XCTAssertTrue(thumbnail(page).becomesHittable(within: 8))
            XCTAssertTrue(thumbnail(page).label.contains("第 \(page) 页"))
        }
        let filter = app.segmentedControls.buttons["批注"].firstMatch
        tap(filter)
        XCTAssertTrue(filter.wait(for: \.isSelected, toEqual: true, timeout: 6))
        let annotated = thumbnail(2)
        XCTAssertTrue(annotated.becomesHittable(within: 8))
        XCTAssertTrue(annotated.label.contains("批注"))
        XCTAssertTrue(thumbnail(1).disappearsAfterInteraction(within: 8))
        XCTAssertTrue(thumbnail(3).disappearsAfterInteraction(within: 8))
        tap(annotated)
        XCTAssertTrue(filter.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(position.hasValue("第 2 页，共 3 页", within: 8))
        let back = button("返回跳转前的位置")
        XCTAssertTrue(back.becomesHittable(within: 8))
        XCTAssertGreaterThanOrEqual(back.frame.width, 44)
        XCTAssertGreaterThanOrEqual(back.frame.height, 44)
        XCTAssertLessThanOrEqual(back.frame.maxX, button("目录").frame.minX)
        tap(back)
        XCTAssertTrue(back.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页", within: 8))
        closeHandout()
    }
}
