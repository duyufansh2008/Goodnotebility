import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testReaderNavigatorSearchGridAndListUseCurrentPhysicalPages() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let book = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-fingerDrawing", "YES",
                               "-localOCR", "NO", "-focusMode", "NO", "--mw-ui-reader-navigator-trace"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = book
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_SPREAD_B"] = book
        app.launchEnvironment["MW_UI_SPREAD_WINDOW"] = "full"
        let device = XCUIDevice.shared, originalOrientation = device.orientation
        defer {
            app.terminate()
            device.orientation = originalOrientation.isValidInterfaceOrientation ? originalOrientation : .portrait
        }
        device.orientation = .landscapeLeft
        app.launch()

        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 12), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        func pageControl(_ page: Int, prefix: String) -> XCUIElement {
            let id = prefix + "\(page)"
            // SwiftUI List can expose its actionable rows using the native
            // cell type rather than a standalone Button. Match their exact ID.
            if prefix == "reader-thumbnail-" { return button(id) }
            return app.descendants(matching: .any)[id].firstMatch
        }
        func expectOnly(_ page: Int, prefix: String) {
            let target = pageControl(page, prefix: prefix)
            for other in 1...3 where other != page {
                XCTAssertTrue(pageControl(other, prefix: prefix).waitForNonExistence(timeout: 8))
            }
            XCTAssertTrue(target.waitForExistence(timeout: 8))
            XCTAssertTrue(target.becomesHittable(within: 8))
            XCTAssertTrue(target.becomesEnabled(within: 8))
        }

        let card = button("library-board-" + book)
        XCTAssertTrue(card.becomesHittable(within: 12))
        let window = app.windows.firstMatch
        let initial = window.frame.size
        let wide = CGSize(width: max(initial.width, initial.height), height: min(initial.width, initial.height))
        XCTAssertTrue(window.wait(for: \.frame.size, toEqual: wide, timeout: 8))
        XCTAssertTrue(window.frame.contains(card.frame))
        tap(card)

        let home = button("go-home")
        XCTAssertTrue(home.hasValue(book, within: 10))
        let surface = app.scrollViews["writing-surface"].firstMatch
        XCTAssertTrue(surface.becomesHittable(within: 8))
        tap(button("tool-file"))
        let files = app.descendants(matching: .any)["file-panel"].firstMatch
        tap(files.buttons["运动学.pdf"].firstMatch)
        XCTAssertTrue(files.disappearsAfterInteraction(within: 6))
        tap(button("打开或编辑"))
        let position = app.sliders["页码"].firstMatch
        XCTAssertTrue(position.hasValue("第 1 页，共 3 页", within: 8))

        // The existing synthetic PDF prints 01, 02 and 03 on distinct leaves.
        tap(button("目录"))
        let navigator = app.navigationBars["目录"].firstMatch
        XCTAssertTrue(navigator.waitForExistence(timeout: 8))
        let modeToggle = navigator.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "文字列表", "缩略图")).firstMatch
        XCTAssertTrue(modeToggle.becomesHittable(within: 8))
        // A launch argument for readerThumbnails would override a real
        // @AppStorage write for the entire process. Set the starting mode
        // through the actual control and prove the expected mode is mounted.
        let startedWithGrid = modeToggle.label == "文字列表"
        if !startedWithGrid { tap(modeToggle) }
        let toList = navigator.buttons["文字列表"].firstMatch
        let toGrid = navigator.buttons["缩略图"].firstMatch
        XCTAssertTrue(toList.becomesHittable(within: 8))
        let grid = "reader-thumbnail-"
        for page in 1...3 {
            let control = pageControl(page, prefix: grid)
            XCTAssertTrue(control.waitForExistence(timeout: 8))
            XCTAssertTrue(control.becomesEnabled(within: 8))
        }
        var field = app.searchFields.firstMatch
        tap(field)
        field.typeText("02")
        expectOnly(2, prefix: grid)
        field.typeText(XCUIKeyboardKey.delete.rawValue + "3")
        expectOnly(3, prefix: grid)
        tap(button(grid + "3"))
        XCTAssertTrue(field.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页", within: 8))

        // Switch to the independent list path, then clear the query.
        // The ordinary full list must immediately allow manual selection again.
        tap(button("目录"))
        tap(toList)
        XCTAssertTrue(toGrid.becomesHittable(within: 8))
        XCTAssertTrue(pageControl(3, prefix: grid).waitForNonExistence(timeout: 8))
        let list = "reader-page-row-"
        let firstRow = pageControl(1, prefix: list)
        XCTAssertTrue(firstRow.waitForExistence(timeout: 8))
        XCTAssertTrue(firstRow.becomesEnabled(within: 8))
        field = app.searchFields.firstMatch
        tap(field)
        field.typeText("01")
        expectOnly(1, prefix: list)
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2))
        for page in 1...3 {
            let control = pageControl(page, prefix: list)
            XCTAssertTrue(control.waitForExistence(timeout: 8))
            XCTAssertTrue(control.becomesEnabled(within: 8))
        }
        tap(pageControl(2, prefix: list))
        XCTAssertTrue(field.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(position.hasValue("第 2 页，共 3 页", within: 8))
        tap(button("返回跳转前的位置"))
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页", within: 8))

        if startedWithGrid {
            // Leave the simulator's ordinary preference where it began.
            tap(button("目录"))
            tap(toGrid)
            XCTAssertTrue(toList.becomesHittable(within: 8))
            XCTAssertTrue(pageControl(3, prefix: grid).waitForExistence(timeout: 8))
            tap(navigator.buttons["完成"].firstMatch)
            XCTAssertTrue(navigator.disappearsAfterInteraction(within: 8))
            XCTAssertTrue(position.hasValue("第 3 页，共 3 页", within: 8))
        }
    }
}
