import XCTest

extension HomeTests {
    // Called only by the explicit performance diagnostic on a temporary simulator.
    // These durations include XCTest synchronization and accessibility queries.
    @MainActor
    func benchmarkHome(_ app: XCUIApplication) {
        func sample(_ scenario: String, start: Double, operations: Int = 1) {
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            print("native-benchmark-v1 \(scenario) {\"elapsedMS\":\(elapsed),\"operations\":\(operations)}")
        }

        // Cold process, previously used app data. Fixture generation is outside
        // both launch measurements.
        app.terminate()
        let start = ProcessInfo.processInfo.systemUptime
        app.launch()
        let create = app.buttons["library-create"].firstMatch
        XCTAssertTrue(create.becomesHittable(within: 15))
        sample("launch", start: start)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        let resume = ProcessInfo.processInfo.systemUptime
        app.activate()
        XCTAssertTrue(create.becomesHittable(within: 15))
        sample("resume", start: resume)

        app.terminate()
        let first = UUID().uuidString, last = UUID().uuidString
        app.launchEnvironment["MW_UI_SHELF_FIRST"] = first
        app.launchEnvironment["MW_UI_SHELF_LAST"] = last
        app.launch()
        let top = app.buttons["library-board-" + first].firstMatch
        let target = app.buttons["library-board-" + last].firstMatch
        XCTAssertTrue(top.becomesHittable(within: 30))
        let grid = app.scrollViews.containing(.button, identifier: "library-create").firstMatch
        XCTAssertTrue(grid.becomesHittable(within: 10))
        let scroll = ProcessInfo.processInfo.systemUptime
        var swipes = 0
        while swipes < 40 && !(target.exists && target.isHittable) {
            grid.swipeUp()
            swipes += 1
        }
        XCTAssertGreaterThan(swipes, 0)
        XCTAssertTrue(target.becomesHittable(within: 10))
        sample("shelf", start: scroll, operations: swipes)
        let open = ProcessInfo.processInfo.systemUptime
        target.tap()
        let home = app.buttons["go-home"].firstMatch
        XCTAssertTrue(home.hasValue(last, within: 15))
        XCTAssertTrue(app.scrollViews["writing-surface"].firstMatch.hasValue("0", within: 8))
        sample("switch", start: open)
        app.terminate()
    }
}
