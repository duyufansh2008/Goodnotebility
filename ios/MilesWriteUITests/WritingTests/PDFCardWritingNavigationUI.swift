import UIKit
import XCTest

extension WritingTests {
    @MainActor
    func testHandoutFileRowThenCardPageArrowsKeepWritingAndReopen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let book = UUID().uuidString
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-fingerDrawing", "YES",
                               "-toolbarEdge", "top", "-focusMode", "NO"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = book
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_SPREAD_B"] = book
        app.launchEnvironment["MW_UI_SPREAD_WINDOW"] = "continuous"
        let device = XCUIDevice.shared, orientation = device.orientation
        defer {
            app.terminate()
            device.orientation = orientation.isValidInterfaceOrientation ? orientation : .portrait
        }
        device.orientation = .landscapeLeft
        app.launch()

        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        let pencil = button("tool-pencil"), marker = button("tool-marker")
        let move = button("tool-select"), fileTool = button("tool-file")
        let home = button("go-home")
        let paper = app.scrollViews["writing-surface"].firstMatch
        let files = app.descendants(matching: .any)["file-panel"].firstMatch
        let previous = button("上一页"), next = button("下一页")
        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        func openBook() {
            let card = button("library-board-" + book)
            XCTAssertTrue(card.becomesHittable(within: 12))
            let window = app.windows.firstMatch.frame
            XCTAssertGreaterThan(window.width, window.height)
            XCTAssertTrue(window.contains(card.frame))
            tap(card)
            XCTAssertTrue(home.hasValue(book, within: 10))
            XCTAssertTrue(paper.becomesHittable(within: 8))
        }
        func locate(keeping tool: XCUIElement) {
            XCTAssertTrue(tool.wait(for: \.isSelected, toEqual: true, timeout: 8))
            tap(fileTool)
            tap(files.buttons["运动学.pdf"].firstMatch)
            XCTAssertTrue(files.disappearsAfterInteraction(within: 6))
            XCTAssertTrue(tool.wait(for: \.isSelected, toEqual: true, timeout: 8))
            XCTAssertFalse(move.isSelected)
            XCTAssertTrue(button("打开或编辑").becomesHittable(within: 6))
        }
        func write(from: CGFloat, to: CGFloat, count: String) {
            XCTAssertTrue(paper.becomesHittable(within: 8))
            app.coordinate(withNormalizedOffset: .init(dx: from, dy: 0.46))
                .press(forDuration: 0.08, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: to, dy: 0.49)))
            XCTAssertTrue(paper.hasValue(count, within: 8))
            XCTAssertTrue(button("undo-action").becomesEnabled(within: 6))
        }
        openBook()
        if !pencil.isSelected { tap(pencil) }
        locate(keeping: pencil)
        XCTAssertTrue(paper.hasValue("0", within: 8))
        XCTAssertTrue(next.becomesHittable(within: 8))
        XCTAssertFalse(previous.isEnabled)
        write(from: 0.36, to: 0.44, count: "1")

        // Changing tools intentionally dismisses selection; locate again with
        // the new highlighter active, then turn the card's own page arrow.
        tap(marker)
        locate(keeping: marker)
        tap(next)
        XCTAssertTrue(previous.becomesHittable(within: 8))
        XCTAssertTrue(previous.isEnabled)
        XCTAssertFalse(next.isEnabled)
        XCTAssertTrue(marker.wait(for: \.isSelected, toEqual: true, timeout: 8))
        XCTAssertFalse(move.isSelected)
        write(from: 0.43, to: 0.54, count: "2")
        tap(button("undo-action"))
        XCTAssertTrue(paper.hasValue("1", within: 8))
        tap(button("redo-action"))
        XCTAssertTrue(paper.hasValue("2", within: 8))
        XCTAssertTrue(marker.isSelected)
        tap(home)
        XCTAssertTrue(button("library-board-" + book).becomesHittable(within: 10))

        // Real save/leave/relaunch without re-creating the fixture.
        app.terminate()
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "reopen"
        app.launch()
        openBook()
        XCTAssertTrue(paper.hasValue("2", within: 8))
        locate(keeping: marker)
        XCTAssertTrue(previous.becomesHittable(within: 8))
        XCTAssertTrue(previous.isEnabled)
        XCTAssertFalse(next.isEnabled)
    }
}
