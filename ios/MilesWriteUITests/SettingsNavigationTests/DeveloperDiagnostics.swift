import XCTest

extension SettingsNavigationTests {
    @MainActor
    private func openSettingsPage(_ symbol: String, in app: XCUIApplication) -> XCUIElement {
        let page = app.buttons["settings-page-" + symbol].firstMatch
        XCTAssertTrue(page.appears(within: 10), "Missing settings page: \(symbol)")
        if !page.isHittable {
            let strip = app.scrollViews.containing(.button, identifier: "settings-page-pencil.tip").firstMatch
            for _ in 0..<5 where !page.isHittable && strip.exists { strip.swipeLeft() }
            for _ in 0..<10 where !page.isHittable && strip.exists { strip.swipeRight() }
        }
        XCTAssertTrue(page.becomesHittable(within: 8), "Settings page is not reachable: \(symbol)")
        page.tap()
        let content = app.scrollViews["settings-content-" + symbol].firstMatch
        XCTAssertTrue(content.becomesHittable(within: 10), "Missing settings content: \(symbol)")
        return content
    }

    @MainActor
    func testPencilGuidanceAndTemporaryHoverPausePreserveTheChosenPreference() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = UUID().uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launch()
        for id in ["library-create", "tool-settings"] {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.becomesHittable(within: 12), id)
            button.tap()
        }
        let writing = openSettingsPage("pencil.tip", in: app)
        XCTAssertTrue(writing.staticTexts["Apple Pencil"].firstMatch.appears(within: 8))
        XCTAssertTrue(writing.switches["finger-input"].firstMatch.exists)
        XCTAssertTrue(writing.switches["停笔整形"].firstMatch.exists)
        for label in ["双击笔身", "挤压笔身"] {
            let button = writing.buttons[label].firstMatch
            XCTAssertTrue(button.becomesHittable(within: 8), label)
            XCTAssertFalse(try XCTUnwrap(button.value as? String).isEmpty, label)
        }
        attachPreview(app, "Pencil gestures")
        let performance = openSettingsPage("gauge.with.dots.needle.67percent", in: app)
        let power = performance.switches["省电模式"].firstMatch
        let hover = performance.switches["悬停笔尖"].firstMatch
        let explanation = performance.staticTexts["省电模式已暂停笔尖悬停。关闭省电模式后，悬停会恢复原来的设置。"].firstMatch
        func set(_ control: XCUIElement, _ value: String) {
            XCTAssertTrue(control.becomesHittable(within: 8))
            XCTAssertTrue(control.isEnabled)
            if control.value as? String != value {
                control.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                    .withOffset(CGVector(dx: -22, dy: 0)).tap()
            }
            XCTAssertTrue(control.hasValue(value, within: 6))
        }
        XCTAssertTrue(power.becomesHittable(within: 8))
        let wasLow = try XCTUnwrap(power.value as? String)
        set(power, "0")
        XCTAssertTrue(hover.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        let original = try XCTUnwrap(hover.value as? String)
        for choice in ["1", "0"] {
            set(hover, choice)
            set(power, "1")
            XCTAssertTrue(hover.wait(for: \.isEnabled, toEqual: false, timeout: 6))
            XCTAssertTrue(hover.hasValue("0", within: 6))
            XCTAssertTrue(explanation.appears(within: 6))
            if choice == "1" { attachPreview(app, "Hover paused") }
            set(power, "0")
            XCTAssertTrue(hover.wait(for: \.isEnabled, toEqual: true, timeout: 6))
            XCTAssertTrue(hover.hasValue(choice, within: 6))
            XCTAssertTrue(explanation.waitForNonExistence(timeout: 6))
        }
        set(hover, original)
        set(power, wasLow)
    }

    @MainActor
    func testPerformanceDiagnosticsLiveUnderAboutDeveloperOptions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launch()

        func button(_ identifier: String) -> XCUIElement {
            app.buttons[identifier].firstMatch
        }
        func capture(_ name: String) {
            attachPreview(app, name)
        }
        func openPage(_ symbol: String) -> XCUIElement {
            openSettingsPage(symbol, in: app)
        }
        func reveal(_ element: XCUIElement, in content: XCUIElement,
                    file: StaticString = #filePath, line: UInt = #line) {
            for _ in 0..<8 where !(element.exists && element.isHittable) {
                content.swipeUp()
            }
            XCTAssertTrue(element.becomesHittable(within: 8),
                          "Control is not visible: \(element)", file: file, line: line)
        }
        func labeled(_ label: String) -> XCUIElement {
            let button = app.buttons[label].firstMatch
            if button.exists { return button }
            let text = app.staticTexts[label].firstMatch
            if text.exists { return text }
            return app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
        }
        func assertDiagnosticsAbsentOnPerformancePage() {
            XCTAssertFalse(app.switches["performance-toggle"].exists,
                           "Diagnostics toggle must not be on the student performance page.")
            XCTAssertFalse(app.staticTexts["性能诊断"].exists)
            XCTAssertFalse(app.buttons["性能诊断"].exists)
            XCTAssertFalse(app.buttons["采样与笔迹追踪"].exists)
            XCTAssertFalse(app.buttons["开始采样"].exists)
            XCTAssertFalse(app.descendants(matching: .any)["performance-diagnostics"].exists)
        }
        let performanceToggle = app.switches["performance-toggle"].firstMatch
        let diagnostics = app.descendants(matching: .any)["performance-diagnostics"].firstMatch
        func setDiagnostics(_ on: Bool, in content: XCUIElement) {
            reveal(performanceToggle, in: content)
            let expected = on ? "1" : "0"
            if performanceToggle.value as? String == expected { return }
            // The accessible frame spans the entire row, while the switch
            // stays at its trailing edge regardless of the sheet width.
            let edge = performanceToggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            edge.withOffset(CGVector(dx: -22, dy: 0)).tap()
            XCTAssertTrue(performanceToggle.hasValue(expected, within: 6),
                          "Diagnostics toggle expected \(expected), observed \(performanceToggle.debugDescription).")
        }

        let create = button("library-create")
        XCTAssertTrue(create.appears(within: 15))
        create.tap()
        let settings = button("tool-settings")
        XCTAssertTrue(settings.becomesHittable(within: 10))
        settings.tap()
        let close = button("settings-close")
        XCTAssertTrue(close.appears(within: 10))
        let paper = app.scrollViews["settings-content-circle.lefthalf.filled"].firstMatch
        XCTAssertTrue(paper.becomesHittable(within: 10))
        assertDiagnosticsAbsentOnPerformancePage()

        let performance = openPage("gauge.with.dots.needle.67percent")
        for label in ["省电模式", "悬停笔尖"] {
            let control = app.switches.matching(NSPredicate(format: "label == %@", label)).firstMatch
            XCTAssertTrue(control.appears(within: 8), "Missing ordinary performance setting: \(label)")
        }
        assertDiagnosticsAbsentOnPerformancePage()
        let activeStop = button("停止采样")
        if activeStop.exists {
            reveal(activeStop, in: performance)
            activeStop.tap()
            XCTAssertTrue(activeStop.waitForNonExistence(timeout: 8))
        }
        let report = button("send-device-log")
        reveal(report, in: performance)
        XCTAssertTrue(report.isEnabled, "Device logs stay accessible from Performance.")
        capture("Performance settings")

        let about = openPage("info.circle")
        let developerHeading = app.staticTexts["开发者选项"].firstMatch
        reveal(developerHeading, in: about)
        XCTAssertTrue(developerHeading.isHittable)
        XCTAssertFalse(performanceToggle.exists, "Diagnostics should start collapsed.")
        XCTAssertFalse(app.buttons["开始采样"].exists)
        capture("About developer options collapsed")
        let disclosure = labeled("性能诊断")
        reveal(disclosure, in: about)
        disclosure.tap()
        XCTAssertTrue(performanceToggle.appears(within: 8), "Expanding Performance Diagnostics reveals the toggle.")
        XCTAssertTrue(button("采样与笔迹追踪").appears(within: 8))
        reveal(performanceToggle, in: about)

        let wasShown = performanceToggle.value as? String == "1"
        setDiagnostics(false, in: about)
        XCTAssertTrue(diagnostics.waitForNonExistence(timeout: 6))
        setDiagnostics(true, in: about)
        XCTAssertTrue(diagnostics.appears(within: 8), "Enabling diagnostics still renders the panel.")
        if !wasShown {
            setDiagnostics(false, in: about)
            XCTAssertTrue(diagnostics.waitForNonExistence(timeout: 6))
        }
        capture("About developer diagnostics expanded")

        let start = button("开始采样")
        reveal(start, in: about)
        start.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10), "Starting sampling returns to the board.")
        XCTAssertTrue(settings.becomesHittable(within: 10))
        settings.tap()
        XCTAssertTrue(close.appears(within: 10))

        // An active measurement can be stopped from About while collapsed and from Performance.
        let aboutRunning = openPage("info.circle")
        reveal(app.staticTexts["开发者选项"].firstMatch, in: aboutRunning)
        let aboutStop = button("停止采样")
        reveal(aboutStop, in: aboutRunning)
        capture("About developer options while sampling")
        let performanceRunning = openPage("gauge.with.dots.needle.67percent")
        assertDiagnosticsAbsentOnPerformancePage()
        let stop = button("停止采样")
        reveal(stop, in: performanceRunning)
        capture("Performance while sampling")
        stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 8), "Stopping sampling removes the active control.")

        let aboutStopped = openPage("info.circle")
        reveal(app.staticTexts["开发者选项"].firstMatch, in: aboutStopped)
        let disclosureAgain = labeled("性能诊断")
        reveal(disclosureAgain, in: aboutStopped)
        disclosureAgain.tap()
        XCTAssertTrue(performanceToggle.appears(within: 8))
        XCTAssertTrue(button("开始采样").appears(within: 8))
        XCTAssertFalse(button("停止采样").exists)
        capture("About developer diagnostics after sampling")
        close.tap()
        XCTAssertTrue(button("tool-pencil").becomesHittable(within: 10))
    }
}
