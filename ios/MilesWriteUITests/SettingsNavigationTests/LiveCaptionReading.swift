import XCTest
import UIKit

extension SettingsNavigationTests {
    @MainActor
    func testLongLiveCaptionCanBeReadWithoutStoppingHeldSpeechOrChangingItsPause() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen",
                               "-nativePrivacyNoticeSeen", "YES", "-live.spoken", "NO", "-live.online", "NO"]
        let book = UUID()
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = book.uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_LIVE_CAPTION_B"] = book.uuidString
        app.launchEnvironment["MW_UI_INK_DIAGNOSTIC"] = "1"
        let device = XCUIDevice.shared
        let original = device.orientation
        defer {
            app.terminate()
            device.orientation = original.isValidInterfaceOrientation ? original : .portrait
        }
        device.orientation = .portrait
        app.launch()

        func button(_ id: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
            let item = app.buttons[id].firstMatch
            XCTAssertTrue(item.becomesHittable(within: 12), id, file: file, line: line)
            XCTAssertTrue(item.isEnabled, id, file: file, line: line)
            return item
        }
        button("library-board-" + book.uuidString).tap()
        XCTAssertTrue(button("go-home").hasValue(book.uuidString, within: 10))
        let paper = app.scrollViews["writing-surface"].firstMatch
        XCTAssertTrue(paper.becomesHittable(within: 10))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'ready=true'"), object: paper)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, paper.label)
        XCTAssertTrue(paper.hasValue("0", within: 8))
        // Exercise the genuine keyboard entry; the fixture publishes a long
        // local segment only after this gesture and has no mic or provider.
        button("global-live").press(forDuration: 0.8)
        button("live-keyboard").tap()
        let pause = button("live-pause")
        let receipt = try XCTUnwrap(pause.value as? String)
        XCTAssertNotNil(UUID(uuidString: String(receipt.prefix(36))))
        XCTAssertEqual(receipt, String(receipt.prefix(36)) + ":0:held")

        func read(phase: String) throws {
            XCTAssertTrue(pause.becomesHittable(within: 8))
            XCTAssertEqual(pause.label, phase)
            XCTAssertTrue(pause.hasValue(receipt, within: 6))
            let expand = button("live-expand-caption")
            XCTAssertEqual(expand.label, "展开本段字幕")
            XCTAssertGreaterThanOrEqual(expand.frame.width, 43.9)
            XCTAssertGreaterThanOrEqual(expand.frame.height, 43.9)
            expand.tap()
            let scroll = app.scrollViews["live-full-caption-scroll"].firstMatch
            let text = app.staticTexts["live-full-caption-text"].firstMatch
            XCTAssertTrue(scroll.becomesHittable(within: 8))
            XCTAssertTrue(text.appears(within: 8))
            XCTAssertTrue(text.label.hasPrefix("FIRST-CAPTION-SENTINEL"))
            XCTAssertTrue(text.label.hasSuffix("LAST-CAPTION-SENTINEL"))
            XCTAssertGreaterThan(text.label.count, 600)
            // A DEBUG-only geometry receipt measures the actual rendered
            // text within this scroll view (not an assumed simulated swipe).
            let status = app.staticTexts["live-caption-phase"].firstMatch
            XCTAssertTrue(status.appears(within: 6))
            let ready = NSPredicate(format: "value MATCHES %@", "-?[0-9]+")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: status)],
                                          timeout: 6), .completed)
            let firstValue = try XCTUnwrap(status.value as? String)
            let firstY = try XCTUnwrap(Int(firstValue))
            attachPreview(app, "Live full caption - \(phase) - start")
            scroll.swipeUp()
            // Wait for the required offset instead of the first tiny animation
            // update. The receipt is a decimal AX string: match negative integer
            // magnitudes >= 21 - firstY (and still verify the exact delta).
            let limit = Array(String(max(1, 21 - firstY)))
            var terms = [String(limit), "[1-9][0-9]{\(limit.count),}"]
            for index in limit.indices {
                guard let digit = limit[index].wholeNumberValue, digit < 9 else { continue }
                let prefix = String(limit.prefix(index))
                let suffix = limit.count - index - 1
                terms.append(prefix + "[\(digit + 1)-9][0-9]{\(suffix)}")
            }
            let changed = NSPredicate(format: "value MATCHES %@", "-(?:\(terms.joined(separator: "|")))")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: changed, object: status)],
                                          timeout: 6), .completed)
            let scrolledY = try XCTUnwrap(Int(status.value as? String ?? ""))
            XCTAssertLessThan(scrolledY, firstY - 20)
            attachPreview(app, "Live full caption - \(phase) - scrolled")
            button("live-caption-done").tap()
            XCTAssertTrue(text.waitForNonExistence(timeout: 6))
            XCTAssertTrue(pause.becomesHittable(within: 8))
            XCTAssertEqual(pause.label, phase)
            XCTAssertTrue(pause.hasValue(receipt, within: 6),
                          "Opening the reader must not stop or start a new held playback")
        }
        try read(phase: "暂停")
        pause.tap()
        XCTAssertTrue(pause.wait(for: \.label, toEqual: "继续", timeout: 6))
        try read(phase: "继续")
        button("live-close").tap()
        XCTAssertTrue(pause.waitForNonExistence(timeout: 6))
        XCTAssertTrue(button("global-live").isHittable)
        XCTAssertTrue(button("go-home").hasValue(book.uuidString, within: 8))
        XCTAssertTrue(paper.hasValue("0", within: 8))
    }
}
