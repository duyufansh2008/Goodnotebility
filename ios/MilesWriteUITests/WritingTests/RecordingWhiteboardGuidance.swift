#if targetEnvironment(simulator)
import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testLiveRecordingWhiteboardMenuExplainsWhyCreationIsRefused() {
        continueAfterFailure = false
        let a = UUID().uuidString, b = UUID().uuidString
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-fingerDrawing", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_PDF_EXPORT_B"] = b // Seed a real paged notebook.
        app.launchEnvironment["MW_UI_INTERRUPTED_RECORDING"] = b // No microphone or real user data.
        let device = XCUIDevice.shared, orientation = device.orientation
        defer {
            app.terminate()
            device.orientation = orientation.isValidInterfaceOrientation ? orientation : .portrait
        }
        device.orientation = .landscapeLeft
        app.launch()
        func button(_ key: String) -> XCUIElement { app.buttons[key].firstMatch }
        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        tap(button("library-board-" + b))
        let home = button("go-home"), record = button("record-audio")
        XCTAssertTrue(home.hasValue(b, within: 10))
        XCTAssertTrue(button("note-page-count").hasValue("第 1 页，共 1 页", within: 8))
        tap(record)
        XCTAssertTrue(record.hasValue("正在录音", within: 8))

        // The actual paper menu must not replace the recording-specific
        // refusal with a generic file-write error, or leave the notebook.
        let paperMenu = button("本页纸张")
        tap(paperMenu)
        tap(button("另建无限白板"))
        let warning = app.alerts["未能完成操作"].firstMatch
        XCTAssertTrue(warning.appears(within: 8))
        XCTAssertTrue(warning.staticTexts["请先在工具栏结束录音，再切换笔记。"].firstMatch.appears(within: 5))
        tap(warning.buttons["好"].firstMatch)
        XCTAssertTrue(warning.disappearsAfterInteraction(within: 6))
        XCTAssertTrue(home.hasValue(b, within: 8))
        XCTAssertTrue(record.hasValue("正在录音", within: 6))
        XCTAssertTrue(button("note-page-count").hasValue("第 1 页，共 1 页", within: 8))
        // The deliberately interrupted fixture cannot be finalized
        // successfully; the independent valid AAC component covers that.
    }
}
#endif
