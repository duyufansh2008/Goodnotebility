import UIKit
import XCTest

extension SettingsNavigationTests {
    @MainActor
    private func studySettingsApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        return app
    }

    @MainActor
    private func captureStudySettings(_ target: XCUIElement, size: String) {
        guard ProcessInfo.processInfo.environment["MW_CAPTURE_FILES"] == "1" else { return }
        let shot = XCTAttachment(data: target.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        shot.name = "SyntheticSettings-\(size)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testLandscapeSettingsReturnToTheSameNotebook() throws {
        continueAfterFailure = false
        let app = studySettingsApp()
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        app.launch()
        let home = app.buttons["go-home"].firstMatch
        let writing = app.buttons["settings-page-pencil.tip"].firstMatch
        let content = app.scrollViews["settings-content-pencil.tip"].firstMatch
        let finger = content.switches["finger-input"].firstMatch
        let window = app.windows.firstMatch

        func tap(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.becomesHittable(within: 12), id, file: file, line: line)
            button.tap()
        }

        tap("library-create")
        XCTAssertTrue(home.becomesHittable(within: 12))
        let book = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        tap("tool-settings")
        tap("settings-page-pencil.tip")
        XCTAssertTrue(finger.becomesHittable(within: 8))
        let initial = try XCTUnwrap(finger.value as? String)
        // During rotation the old portrait switch is still hittable. Wait for
        // the window itself to reach its new bounds before testing the columns.
        let size = window.frame.size
        let landscape = CGSize(width: max(size.width, size.height), height: min(size.width, size.height))
        device.orientation = .landscapeLeft
        XCTAssertTrue(window.wait(for: \.frame.size, toEqual: landscape, timeout: 8))
        XCTAssertTrue(finger.becomesHittable(within: 8))
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        XCTAssertTrue(writing.isSelected)
        XCTAssertLessThanOrEqual(writing.frame.maxX, content.frame.minX)
        XCTAssertTrue(window.frame.insetBy(dx: -1, dy: -1).contains(content.frame))
        XCTAssertTrue(content.buttons["双击笔身"].firstMatch.becomesHittable(within: 8))
        captureStudySettings(window, size: "wide")

        tap("settings-page-magnifyingglass")
        XCTAssertTrue(app.scrollViews["settings-content-magnifyingglass"].firstMatch.becomesHittable(within: 8))
        tap("settings-page-pencil.tip")
        XCTAssertTrue(finger.hasValue(initial, within: 8))
        tap("settings-close")
        XCTAssertTrue(home.hasValue(book.uuidString, within: 10))
        XCTAssertTrue(app.buttons["tool-pencil"].firstMatch.becomesHittable(within: 8))
        XCTAssertTrue(app.scrollViews["writing-surface"].firstMatch.hasValue("0", within: 8))
    }
}
