import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testLandscapeTableProtectsDraftDuringNotebookSwitchAndHome() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let other = UUID()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-toolbarEdge", "right"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = other.uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        let window = app.windows.firstMatch
        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ target: XCUIElement, line: UInt = #line) {
            XCTAssertTrue(target.becomesHittable(within: 10), line: line)
            XCTAssertTrue(target.isEnabled, line: line)
            target.tap()
        }
        func capture(_ stage: String) {
            let image = XCTAttachment(data: window.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            image.name = "SyntheticDeparture-" + stage
            image.lifetime = .keepAlways
            add(image)
        }

        app.launch()
        let create = button("library-create")
        XCTAssertTrue(create.becomesHittable(within: 15))
        let initial = window.frame.size
        let wide = CGSize(width: max(initial.width, initial.height), height: min(initial.width, initial.height))
        device.orientation = .landscapeLeft
        XCTAssertTrue(window.wait(for: \.frame.size, toEqual: wide, timeout: 8))
        tap(create)
        let home = button("go-home")
        XCTAssertTrue(home.becomesHittable(within: 8))
        let id = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        XCTAssertNotEqual(id, other)
        let picker = button("board-picker")
        tap(picker)
        tap(button("更多操作"))
        tap(button("添加表格"))
        let first = app.textFields["第 1 行，第 1 列"].firstMatch
        let last = app.textFields["第 5 行，第 1 列"].firstMatch
        tap(first)
        first.typeText("12")
        XCTAssertTrue(first.hasValue("12", within: 6))
        tap(app.navigationBars["表格"].buttons["完成"].firstMatch)
        XCTAssertTrue(first.disappearsAfterInteraction(within: 8))
        tap(button("打开或编辑"))
        let done = button("inline-sheet-done")
        XCTAssertTrue(done.becomesHittable(within: 8))
        let table = try XCTUnwrap(UUID(uuidString: done.value as? String ?? ""))
        tap(last)
        last.typeText("87")
        XCTAssertTrue(last.hasValue("87", within: 6))
        capture("draft")
        let target = app.buttons.matching(NSPredicate(format: "label == %@", "Opening fixture B")).firstMatch
        tap(picker)
        tap(target)
        XCTAssertTrue(home.hasValue(other.uuidString, within: 8))
        XCTAssertTrue(done.waitForNonExistence(timeout: 6))
        capture("other")
        tap(home)
        let saved = button("library-board-\(id)")
        XCTAssertTrue(saved.becomesHittable(within: 8))
        tap(saved)
        XCTAssertTrue(home.hasValue(id.uuidString, within: 8))
        tap(button("tool-file"))
        let files = app.descendants(matching: .any)["file-panel"].firstMatch
        tap(files.buttons["表格"].firstMatch)
        XCTAssertTrue(files.disappearsAfterInteraction(within: 6))
        tap(button("打开或编辑"))
        XCTAssertTrue(done.hasValue(table.uuidString, within: 8))
        XCTAssertTrue(first.hasValue("12", within: 6))
        XCTAssertTrue(last.becomesHittable(within: 6))
        capture("reopened")
        XCTAssertTrue(last.hasValue("87", within: 6))
        tap(button("inline-sheet-cancel"))
        XCTAssertTrue(done.disappearsAfterInteraction(within: 6))
        XCTAssertTrue(home.hasValue(id.uuidString, within: 8))
    }
}
