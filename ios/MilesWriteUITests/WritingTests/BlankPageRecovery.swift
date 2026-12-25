import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testLandscapeBlankPageRecoversAfterTheFirstWriteFails() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let id = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-toolbarEdge", "right"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = id
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_SAVE_FAILURE_B"] = id

        let device = XCUIDevice.shared
        let initial = device.orientation
        defer {
            app.terminate()
            device.orientation = initial.isValidInterfaceOrientation ? initial : .portrait
        }

        func button(_ name: String) -> XCUIElement { app.buttons[name].firstMatch }
        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 12), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        func capture(_ state: String) {
            let window = app.windows.firstMatch
            XCTAssertGreaterThan(window.frame.width, window.frame.height)
            guard ProcessInfo.processInfo.environment["MW_CAPTURE_DESK"] == "1" else { return }
            let shot = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            shot.name = "SyntheticRecovery-" + state
            shot.lifetime = .keepAlways
            add(shot)
        }
        let page = button("note-page-count")
        let home = button("go-home")
        let addPage = button("加一页同样的纸")
        let recovery = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
            "notebook-save-recovery", "处理保存失败")).firstMatch
        func open() {
            // Finish rotation before the shelf can accept a tap, including cold reopen.
            device.orientation = .landscapeLeft
            app.launch()
            let book = button("library-board-" + id)
            XCTAssertTrue(book.becomesHittable(within: 12))
            let window = app.windows.firstMatch.frame
            XCTAssertGreaterThan(window.width, window.height)
            XCTAssertTrue(window.contains(book.frame))
            tap(book)
            XCTAssertTrue(home.hasValue(id, within: 10))
            XCTAssertTrue(addPage.becomesHittable(within: 10))
        }

        open()
        XCTAssertTrue(page.hasValue("第 1 页，共 2 页", within: 8))
        XCTAssertTrue(button("本页纸张").becomesHittable(within: 6))
        XCTAssertFalse(recovery.exists)
        tap(addPage)
        XCTAssertTrue(page.hasValue("第 2 页，共 3 页", within: 8))
        XCTAssertTrue(recovery.becomesHittable(within: 10))
        capture("failed")
        XCTAssertTrue(addPage.disappearsAfterInteraction(within: 6))
        XCTAssertFalse(button("本页纸张").exists)
        XCTAssertFalse(page.frame.intersects(recovery.frame))
        XCTAssertGreaterThanOrEqual(recovery.frame.height, 44)
        tap(recovery)
        XCTAssertTrue(button("另存副本并打开").becomesHittable(within: 6))
        tap(button("重试保存"))
        XCTAssertTrue(recovery.disappearsAfterInteraction(within: 8))
        XCTAssertTrue(addPage.becomesHittable(within: 8))
        XCTAssertTrue(button("本页纸张").becomesHittable(within: 6))
        XCTAssertTrue(home.hasValue(id, within: 8))
        capture("retried")

        // No trip through the shelf that might save an uncommitted page.
        app.terminate()
        app.launchEnvironment["MW_UI_SAVE_FAILURE_B"] = nil
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        open()
        XCTAssertTrue(page.hasValue("第 2 页，共 3 页", within: 8))
        XCTAssertFalse(recovery.exists)
        tap(addPage)
        XCTAssertTrue(page.hasValue("第 3 页，共 4 页", within: 8))
    }
}
