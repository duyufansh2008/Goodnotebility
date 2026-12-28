#if targetEnvironment(simulator)
import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testLandscapeHandoutRecoversAnOffscreenPreviewAndReopensBothPages() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let book = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-toolbarEdge", "right", "-pencilTap", "跟随系统"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = book
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_PDF_EXPORT_B"] = book
        app.launchEnvironment["MW_UI_PLACEMENT_B"] = book
        let device = XCUIDevice.shared
        let original = device.orientation
        addTeardownBlock {
            await MainActor.run {
                XCUIApplication().terminate()
                XCUIDevice.shared.orientation = original.isValidInterfaceOrientation ? original : .portrait
            }
        }
        device.orientation = .portrait
        app.launch()
        let window = app.windows.firstMatch
        func button(_ key: String) -> XCUIElement { app.buttons[key].firstMatch }
        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        func capture(_ name: String) {
            guard ProcessInfo.processInfo.environment["MW_CAPTURE_DESK"] == "1" else { return }
            let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = "SyntheticPlacement-" + name
            image.lifetime = .keepAlways
            add(image)
        }

        let notebook = button("library-board-" + book)
        XCTAssertTrue(notebook.appears(within: 15))
        let size = window.frame.size
        let short = min(size.width, size.height), long = max(size.width, size.height)
        XCTAssertTrue(window.wait(for: \.frame.size, toEqual: CGSize(width: short, height: long), timeout: 8))
        XCTAssertGreaterThan(window.frame.height, window.frame.width)
        tap(notebook)
        tap(button("保留整份作一份讲义"))
        let confirm = button("placement-confirm")
        let cancel = button("placement-cancel")
        let recenter = button("placement-recenter")
        let palette = app.switches["finger-input"].firstMatch
        let filePanel = app.descendants(matching: .any)["file-panel"].firstMatch
        XCTAssertTrue(palette.becomesHittable(within: 8))
        XCTAssertFalse(confirm.exists)
        XCTAssertFalse(button("tool-file").exists)
        XCTAssertFalse(filePanel.exists)
        XCTAssertFalse(button("go-home").exists)
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: 0.48)).tap()
        XCTAssertTrue(palette.disappearsAfterInteraction(within: 6))
        XCTAssertTrue(confirm.becomesHittable(within: 8))
        XCTAssertTrue(cancel.isHittable)
        XCTAssertFalse(button("tool-file").exists)
        // At page-fit zoom this is on the first sheet but below the part
        // that remains visible when the window rotates to landscape.
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.79, dy: 0.89)).tap()
        XCTAssertTrue(confirm.becomesHittable(within: 6))
        capture("before-turn")
        device.orientation = .landscapeLeft
        XCTAssertTrue(window.wait(for: \.frame.size, toEqual: CGSize(width: long, height: short), timeout: 8))
        XCTAssertTrue(recenter.becomesHittable(within: 8))
        XCTAssertFalse(confirm.exists)
        XCTAssertFalse(button("tool-file").exists)
        XCTAssertTrue(cancel.isHittable)
        XCTAssertFalse(cancel.frame.intersects(recenter.frame))
        capture("landscape")
        tap(recenter)
        XCTAssertTrue(recenter.disappearsAfterInteraction(within: 6))
        XCTAssertTrue(confirm.becomesHittable(within: 6))
        let destination = CGVector(dx: 0.65, dy: 0.44)
        window.coordinate(withNormalizedOffset: destination).tap()
        XCTAssertTrue(window.frame.contains(confirm.frame))
        XCTAssertFalse(cancel.frame.intersects(confirm.frame))
        tap(confirm)
        XCTAssertTrue(confirm.disappearsAfterInteraction(within: 6))
        XCTAssertTrue(button("打开或编辑").becomesHittable(within: 8))
        XCTAssertTrue(button("tool-file").becomesHittable(within: 8))
        XCTAssertFalse(filePanel.exists)
        let home = button("go-home")
        XCTAssertTrue(home.hasValue(book, within: 8))
        capture("placed")
        tap(home)
        XCTAssertTrue(notebook.becomesHittable(within: 8))

        // No import on the second launch. A handout left at the default
        // centre would not cover the off-centre point we chose on the paper.
        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launchEnvironment["MW_UI_PDF_EXPORT_B"] = nil
        app.launchEnvironment["MW_UI_PLACEMENT_B"] = nil
        device.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(window.wait(for: \.frame.size, toEqual: CGSize(width: long, height: short), timeout: 8))
        tap(notebook)
        XCTAssertTrue(home.hasValue(book, within: 8))
        XCTAssertTrue(button("note-page-count").hasValue("第 1 页，共 2 页", within: 8))
        let select = button("tool-select")
        tap(select)
        XCTAssertTrue(select.wait(for: \.isSelected, toEqual: true, timeout: 6))
        let open = button("打开或编辑")
        XCTAssertFalse(open.exists)
        window.coordinate(withNormalizedOffset: destination).tap()
        tap(open)
        let position = app.sliders["页码"].firstMatch
        XCTAssertTrue(position.hasValue("第 1 页，共 2 页", within: 8))
        XCTAssertTrue(position.becomesHittable(within: 6))
        position.adjust(toNormalizedSliderPosition: 1)
        XCTAssertTrue(position.hasValue("第 2 页，共 2 页", within: 8))
        tap(app.navigationBars["力学公式.pdf"].buttons["完成"].firstMatch)
        XCTAssertTrue(position.disappearsAfterInteraction(within: 6))
        XCTAssertTrue(home.hasValue(book, within: 8))
    }
}
#endif
