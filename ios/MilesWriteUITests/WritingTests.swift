import XCTest

final class WritingTests: XCTestCase {
    @MainActor
    func testFingerDrawUndoAndReopen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-fingerDrawing", "NO"]
        app.launch()
        let finger = app.buttons["finger-input"].firstMatch
        XCTAssertTrue(finger.waitForExistence(timeout: 12))
        finger.tap()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.35))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.58))
        start.press(forDuration: 0.08, thenDragTo: end)
        let undo = app.buttons["undo-action"].firstMatch
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        undo.tap()
        let redo = app.buttons["redo-action"].firstMatch
        XCTAssertTrue(redo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        redo.tap()
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        let ink = app.descendants(matching: .any)["writing-surface"].firstMatch
        XCTAssertTrue(ink.waitForExistence(timeout: 4))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: ink)], timeout: 6), .completed)
        XCUIDevice.shared.press(.home)
        app.terminate()
        app.launch()
        XCTAssertTrue(ink.waitForExistence(timeout: 10))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: ink)], timeout: 6), .completed)
    }
}
