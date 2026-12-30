import XCTest
import UIKit

extension SettingsNavigationTests {
    @MainActor
    func testLiveNotebookResultsPageWithoutRepeatingAndCancelWithoutOpening() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Use the existing disposable course library. Its numbered titles
        // supply five matches: the default board and 自习 1, 10, 11, 12.
        // The query is a local title command, not a model question.
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-live.spoken", "NO", "-live.online", "NO"]
        let a = UUID(), b = UUID()
        app.launchEnvironment["MW_UI_OPENING_A"] = a.uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = b.uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_COURSE_B"] = b.uuidString
        let device = XCUIDevice.shared
        let previousOrientation = device.orientation
        defer {
            app.terminate()
            device.orientation = previousOrientation.isValidInterfaceOrientation ? previousOrientation : .portrait
        }
        device.orientation = .portrait
        app.launch()

        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }
        func tap(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(item.becomesHittable(within: 10), app.debugDescription, file: file, line: line)
            XCTAssertTrue(item.becomesEnabled(within: 8), file: file, line: line)
            item.tap()
        }
        let shelf = button("library-create")
        let fixtureBook = button("library-board-\(b.uuidString)")
        XCTAssertTrue(shelf.becomesHittable(within: 15))
        XCTAssertTrue(fixtureBook.exists)
        XCTAssertTrue(fixtureBook.isSelected || fixtureBook.wait(for: \.isSelected, toEqual: true, timeout: 8))
        let launch = button("global-live")
        XCTAssertTrue(launch.becomesHittable(within: 10))
        XCTAssertTrue(launch.isEnabled)
        launch.press(forDuration: 0.8)
        tap(button("live-keyboard"))
        let input = app.descendants(matching: .any)["live-input"].firstMatch
        XCTAssertTrue(input.becomesHittable(within: 8))
        input.tap()
        input.typeText("open notebook 1")
        XCTAssertTrue(input.hasValue("open notebook 1", within: 5))
        tap(button("live-send"))

        let group = app.descendants(matching: .any)["live-choice-group"].firstMatch
        let previous = button("live-choice-previous-group")
        let next = button("live-choice-next-group")
        let cancel = button("live-choice-cancel")
        let expected = Set(["画板 1", "自习 1", "自习 10", "自习 11", "自习 12"])

        func titles(_ count: Int, file: StaticString = #filePath, line: UInt = #line) throws -> [String] {
            var result: [String] = []
            for index in 1...count {
                let row = button("live-choice-\(index)")
                XCTAssertTrue(row.appears(within: 8), app.debugDescription, file: file, line: line)
                XCTAssertTrue(row.becomesEnabled(within: 8), file: file, line: line)
                // A system symbol may add a prefix to the AX label. Use the
                // complete title at its end, not a substring such as "自习 1".
                let matches = expected.filter { row.label.hasSuffix($0) }
                XCTAssertEqual(matches.count, 1, row.label, file: file, line: line)
                result.append(try XCTUnwrap(matches.first, file: file, line: line))
            }
            XCTAssertEqual(Set(result).count, count, file: file, line: line)
            return result
        }

        XCTAssertTrue(group.wait(for: \.label, toEqual: "第 1 / 2 组", timeout: 10), app.debugDescription)
        XCTAssertTrue(previous.appears(within: 5))
        XCTAssertFalse(previous.isEnabled)
        XCTAssertTrue(next.becomesEnabled(within: 8))
        let first = try titles(3)
        tap(next)

        XCTAssertTrue(group.wait(for: \.label, toEqual: "第 2 / 2 组", timeout: 10), app.debugDescription)
        XCTAssertTrue(previous.becomesEnabled(within: 8))
        XCTAssertTrue(next.appears(within: 5))
        XCTAssertFalse(next.isEnabled)
        XCTAssertTrue(button("live-choice-3").waitForNonExistence(timeout: 8))
        let second = try titles(2)
        XCTAssertTrue(Set(first).isDisjoint(with: second))
        XCTAssertEqual(Set(first + second), expected)
        tap(previous)

        XCTAssertTrue(group.wait(for: \.label, toEqual: "第 1 / 2 组", timeout: 10), app.debugDescription)
        XCTAssertTrue(previous.appears(within: 5))
        XCTAssertFalse(previous.isEnabled)
        XCTAssertTrue(next.becomesEnabled(within: 8))
        XCTAssertEqual(try titles(3), first)

        tap(cancel)
        XCTAssertTrue(group.waitForNonExistence(timeout: 8))
        XCTAssertTrue(button("live-choice-1").waitForNonExistence(timeout: 8))
        XCTAssertTrue(input.appears(within: 8))
        tap(button("live-close"))
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 8))
        XCTAssertTrue(shelf.becomesHittable(within: 8))
        XCTAssertTrue(fixtureBook.becomesHittable(within: 8))
        XCTAssertTrue(fixtureBook.isSelected || fixtureBook.wait(for: \.isSelected, toEqual: true, timeout: 8))
        XCTAssertTrue(launch.becomesHittable(within: 8))
    }
}
