import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testLandscapeReaderTargetsBothPagesAndTheUnpairedLastPage() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let book = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-fingerDrawing", "YES", "-readerThumbnails", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = book
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_SPREAD_B"] = book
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
            image.name = "SyntheticSpread-" + stage
            image.lifetime = .keepAlways
            add(image)
        }
        let position = app.sliders["页码"].firstMatch
        let home = button("go-home")
        func openHandout() {
            tap(button("library-board-" + book))
            XCTAssertTrue(home.hasValue(book, within: 10))
            tap(button("tool-file"))
            let files = app.descendants(matching: .any)["file-panel"].firstMatch
            tap(files.buttons["运动学.pdf"].firstMatch)
            XCTAssertTrue(files.disappearsAfterInteraction(within: 6))
            tap(button("打开或编辑"))
            XCTAssertTrue(position.appears(within: 8))
        }
        openHandout()
        XCTAssertTrue(position.hasValue("第 1 页，共 3 页", within: 8))
        XCTAssertEqual(button("reader-page-previous").label, "上一页")
        XCTAssertEqual(button("reader-page-next").label, "下一页")
        XCTAssertFalse(button("reader-page-previous").isEnabled)
        capture("pair")
        tap(button("reader-page-next"))
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页", within: 8))
        XCTAssertFalse(button("reader-page-next").isEnabled)
        capture("last")
        tap(button("批注"))
        let last = app.navigationBars["批注第 3 页"].firstMatch
        XCTAssertTrue(last.appears(within: 8))
        tap(last.buttons["取消"].firstMatch)
        XCTAssertTrue(position.hasValue("第 3 页，共 3 页", within: 8))
        tap(button("reader-page-previous"))
        XCTAssertTrue(position.hasValue("第 1 页，共 3 页", within: 8))
        tap(button("完成"))
        XCTAssertTrue(home.hasValue(book, within: 8))
    }
}
