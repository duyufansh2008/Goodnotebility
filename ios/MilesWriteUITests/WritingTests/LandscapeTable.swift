import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testLandscapeTableKeepsTheLastRowAboveTheKeyboardAfterReopening() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-toolbarEdge", "right"]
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
        // Start in the final size class so the first nested menu is not
        // presented while the shelf's rotation is still settling.
        device.orientation = .landscapeLeft
        app.launch()
        let window = app.windows.firstMatch
        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(target.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(target.isEnabled, file: file, line: line)
            target.tap()
        }
        func capture(_ state: String) {
            guard ProcessInfo.processInfo.environment["MW_CAPTURE_DESK"] == "1" else { return }
            let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = "SyntheticTable-" + state
            image.lifetime = .keepAlways
            add(image)
        }
        let create = button("library-create")
        XCTAssertTrue(create.becomesHittable(within: 15))
        let initial = window.frame.size
        let wide = CGSize(width: max(initial.width, initial.height), height: min(initial.width, initial.height))
        XCTAssertTrue(window.wait(for: \.frame.size, toEqual: wide, timeout: 8))
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        tap(create)
        let home = button("go-home")
        XCTAssertTrue(home.becomesHittable(within: 8))
        let id = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        tap(button("board-picker"))
        tap(button("更多操作"))
        tap(button("添加表格"))
        let first = app.textFields["第 1 行，第 1 列"].firstMatch
        tap(first)
        first.typeText("12")
        XCTAssertTrue(first.hasValue("12", within: 6))
        tap(app.navigationBars["表格"].buttons["完成"].firstMatch)
        XCTAssertTrue(first.disappearsAfterInteraction(within: 8))
        tap(button("打开或编辑"))
        let done = button("inline-sheet-done")
        XCTAssertTrue(done.becomesHittable(within: 8))
        let table = try XCTUnwrap(UUID(uuidString: done.value as? String ?? ""))
        XCTAssertTrue(first.hasValue("12", within: 6))
        let last = app.textFields["第 5 行，第 1 列"].firstMatch
        let farCorner = app.textFields["第 5 行，第 4 列"].firstMatch
        let cancel = button("inline-sheet-cancel")
        XCTAssertTrue(last.becomesHittable(within: 6))
        XCTAssertTrue(farCorner.becomesHittable(within: 6))
        XCTAssertGreaterThanOrEqual(done.frame.minY, button("undo-action").frame.maxY)
        capture("opened")
        tap(last)
        let keyboard = app.keyboards.firstMatch
        #if targetEnvironment(simulator)
        XCTAssertTrue(keyboard.appears(within: 6))
        #endif
        // Ensure the keyboard transition did not remove the focused row from
        // the lazy grid. Don't scroll or refocus to recover a lost input.
        XCTAssertTrue(last.becomesHittable(within: 6))
        if keyboard.exists { XCTAssertLessThanOrEqual(last.frame.maxY, keyboard.frame.minY) }
        last.typeText("87")
        XCTAssertTrue(last.hasValue("87", within: 6))
        capture("typing")
        #if targetEnvironment(simulator)
        XCTAssertTrue(keyboard.appears(within: 6))
        #endif
        for element in [last, done, cancel] {
            XCTAssertTrue(element.isHittable)
            XCTAssertTrue(window.frame.contains(element.frame))
            if keyboard.exists { XCTAssertLessThanOrEqual(element.frame.maxY, keyboard.frame.minY) }
        }
        XCTAssertFalse(cancel.frame.intersects(done.frame))
        tap(done)
        XCTAssertTrue(done.disappearsAfterInteraction(within: 6))
        tap(home)
        let saved = button("library-board-\(id)")
        XCTAssertTrue(saved.becomesHittable(within: 8))

        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        device.orientation = .landscapeLeft
        app.launch()
        XCTAssertTrue(window.wait(for: \.frame.size, toEqual: wide, timeout: 8))
        tap(saved)
        XCTAssertTrue(home.hasValue(id.uuidString, within: 8))
        tap(button("tool-file"))
        let files = app.descendants(matching: .any)["file-panel"].firstMatch
        tap(files.buttons["表格"].firstMatch)
        XCTAssertTrue(files.disappearsAfterInteraction(within: 6))
        tap(button("打开或编辑"))
        XCTAssertTrue(done.hasValue(table.uuidString, within: 8))
        XCTAssertTrue(first.hasValue("12", within: 6))
        XCTAssertTrue(last.hasValue("87", within: 6))
        tap(cancel)
        XCTAssertTrue(done.disappearsAfterInteraction(within: 6))
        XCTAssertTrue(home.hasValue(id.uuidString, within: 8))
    }
}
