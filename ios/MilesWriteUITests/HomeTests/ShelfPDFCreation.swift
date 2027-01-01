import UIKit
import XCTest

#if DEBUG && targetEnvironment(simulator)
extension HomeTests {
    @MainActor
    func testShelfPDFRetryAndOrdinaryCreationOpenTheRealPickerAndAllowCancel() throws {
        continueAfterFailure = false
        let a = UUID().uuidString, b = UUID().uuidString
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = a
        app.launchEnvironment["MW_UI_OPENING_B"] = b
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        // This isolated fixture seeds only a name-free warning receipt. It
        // never chooses a file, prepares a document or authorizes a write.
        app.launchEnvironment["MW_UI_SHELF_PDF_RETRY_B"] = b
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        device.orientation = .portrait
        app.launch()

        let more = app.buttons["library-create-more"].firstMatch
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-board-"))
        let cardA = app.buttons["library-board-" + a].firstMatch
        let current = app.buttons["library-board-" + b].firstMatch
        let warning = app.staticTexts["library-pdf-interrupted"].firstMatch
        let retry = app.buttons["library-pdf-reselect"].firstMatch
        let progress = app.descendants(matching: .any).matching(identifier: "library-pdf-preparing").firstMatch
        let finish = app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "取消", "Cancel"))
        let launchPicker = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
            "library-create-pdf", "从 PDF 建笔记"))

        XCTAssertTrue(more.becomesHittable(within: 12))
        XCTAssertTrue(cardA.appears(within: 8))
        XCTAssertTrue(current.appears(within: 8))
        // Real SwiftUI banner, not a screenshot or a simulated picker.
        XCTAssertTrue(warning.appears(within: 8))
        XCTAssertTrue(warning.label.contains("未完成"))
        XCTAssertTrue(retry.becomesHittable(within: 8))
        XCTAssertTrue(retry.isEnabled)
        let before = Set(cards.allElementsBoundByIndex.map(\.identifier))
        XCTAssertTrue(before.contains("library-board-" + a))
        XCTAssertTrue(before.contains("library-board-" + b))
        XCTAssertTrue(current.isSelected)

        func cancelActualDocumentPicker(file: StaticString = #filePath, line: UInt = #line) {
            // UIDocumentPicker's actual native Cancel. No progress overlay
            // or other in-app cancellation action is present before selection.
            XCTAssertFalse(progress.exists, file: file, line: line)
            let cancel = finish.firstMatch
            XCTAssertTrue(cancel.becomesHittable(within: 12), app.debugDescription, file: file, line: line)
            let visible = finish.allElementsBoundByIndex.filter { $0.isEnabled && $0.isHittable }
            XCTAssertEqual(visible.count, 1, app.debugDescription, file: file, line: line)
            visible.first?.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 10), file: file, line: line)
            XCTAssertTrue(more.becomesHittable(within: 10), file: file, line: line)
            XCTAssertFalse(progress.exists, file: file, line: line)
            XCTAssertFalse(warning.exists, file: file, line: line)
            XCTAssertFalse(retry.exists, file: file, line: line)
            XCTAssertEqual(Set(cards.allElementsBoundByIndex.map(\.identifier)), before, file: file, line: line)
            XCTAssertTrue(current.isSelected, file: file, line: line)
        }

        // The retry path must open the real Files sheet, not replay a
        // selection, write a note, or silently lose its attempt identity.
        retry.tap()
        cancelActualDocumentPicker()

        // The ordinary menu works twice following native dismissal. This
        // exercises actual sheet presentation + onDismiss, not model calls.
        for _ in 0..<2 {
            XCTAssertTrue(more.becomesHittable(within: 8))
            more.tap()
            let choice = launchPicker.firstMatch
            XCTAssertTrue(choice.becomesHittable(within: 6), app.debugDescription)
            XCTAssertEqual(choice.label, "从 PDF 建笔记")
            XCTAssertTrue(choice.isEnabled)
            choice.tap()
            cancelActualDocumentPicker()
        }
    }
}
#endif
