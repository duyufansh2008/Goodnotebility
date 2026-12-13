import XCTest

final class HomeTests: XCTestCase {
    @MainActor
    func testNativeDemoAndOpenLocalBoard() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)"]
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["library-search"].firstMatch.exists)
        XCTAssertTrue(app.buttons["library-settings"].firstMatch.exists)
        XCTAssertTrue(app.buttons["library-account"].firstMatch.exists)
        XCTAssertFalse(app.buttons["home-google"].firstMatch.exists)
        capture(app, "Personal shelf")
        app.buttons["library-account"].firstMatch.tap()
        let close = app.buttons["settings-close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["settings-sign-in"].firstMatch.waitForExistence(timeout: 10))
        capture(app, "Account in settings")
        close.tap()
        XCTAssertTrue(create.wait(for: \.isHittable, toEqual: true, timeout: 6))
        let intro = app.buttons["library-intro"].firstMatch
        XCTAssertTrue(intro.waitForExistence(timeout: 5))
        intro.tap()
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
        let microphone = app.buttons["record-audio"].firstMatch
        XCTAssertTrue(microphone.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(pencil.frame.height, 44)
        XCTAssertGreaterThanOrEqual(microphone.frame.height, 44)
        XCTAssertEqual(pencil.frame.midX, microphone.frame.midX, accuracy: 2)
        XCTAssertFalse(app.buttons["view-zoom"].firstMatch.frame.intersects(app.buttons["redo-action"].firstMatch.frame))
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
