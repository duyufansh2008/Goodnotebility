import XCTest

final class HomeTests: XCTestCase {
    @MainActor
    func testNativeDemoAndOpenLocalBoard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        // Override the first-run preference for this process only. Keep user
        // defaults and stored notebooks intact across the other UI tests.
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-hasEntered", "NO"]
        app.launch()
        let start = app.buttons["home-start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        XCTAssertTrue(start.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.buttons["home-google"].firstMatch.exists)
        let demo = app.descendants(matching: .any)["home-demo"].firstMatch
        XCTAssertTrue(demo.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(demo.frame.width, 250)
        XCTAssertGreaterThan(demo.frame.height, 300)
        capture(app, "Home intro")

        let from = demo.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.52))
        let to = demo.coordinate(withNormalizedOffset: CGVector(dx: 0.64, dy: 0.72))
        from.press(forDuration: 0.10, thenDragTo: to)
        capture(app, "Home handwriting")
        start.tap()

        let pencil = app.buttons["tool-pencil"].firstMatch
        XCTAssertTrue(pencil.waitForExistence(timeout: 10))
        XCTAssertTrue(pencil.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(start.exists)
        capture(app, "Home to local canvas")
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}
