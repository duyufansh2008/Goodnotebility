import XCTest

final class TutorRevealDraftTests: XCTestCase {
    @MainActor
    func testTutorCollapseRevealsPaperAndKeepsUnsentDraft() throws {
        continueAfterFailure = false
        let a = UUID(), b = UUID()
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-nativeTutorial.firstOffer", "seen", "-nativePrivacyNoticeSeen", "YES"]
        app.launchEnvironment["MW_UI_OPENING_A"] = a.uuidString
        app.launchEnvironment["MW_UI_OPENING_B"] = b.uuidString
        app.launchEnvironment["MW_UI_OPENING_MODE"] = "hold"
        app.launchEnvironment["MW_UI_INK_DIAGNOSTIC"] = "1"
        app.launch()

        func tap(_ control: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(control.becomesHittable(within: 10), file: file, line: line)
            XCTAssertTrue(control.isEnabled, file: file, line: line)
            control.tap()
        }
        func button(_ id: String) -> XCUIElement { app.buttons[id].firstMatch }

        tap(button("library-create"))
        let home = button("go-home")
        XCTAssertTrue(home.becomesHittable(within: 8))
        let note = try XCTUnwrap(UUID(uuidString: home.value as? String ?? ""))
        XCTAssertNotEqual(note, a)
        XCTAssertNotEqual(note, b)

        let paper = app.scrollViews["writing-surface"].firstMatch
        let page = button("note-page-count")
        let pageValue = "第 1 页，共 2 页"
        XCTAssertTrue(page.hasValue(pageValue, within: 6))
        // An empty native canvas can still be loading its notebook.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'ready=true'"), object: paper)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, paper.label)
        XCTAssertTrue(paper.hasValue("0", within: 6), paper.label)
        let pen = button("tool-pencil")
        if !pen.isSelected { tap(pen) }
        XCTAssertTrue(pen.isSelected)
        tap(pen)
        let finger = app.switches["finger-input"].firstMatch
        XCTAssertTrue(finger.appears(within: 6))
        if finger.value as? String == "1" { tap(pen) }
        else {
            XCTAssertEqual(finger.value as? String, "0")
            finger.coordinate(withNormalizedOffset: .init(dx: 0.81, dy: 0.5)).tap()
        }
        XCTAssertTrue(finger.waitForNonExistence(timeout: 5))
        let start = paper.coordinate(withNormalizedOffset: .init(dx: 0.25, dy: 0.40))
        let end = paper.coordinate(withNormalizedOffset: .init(dx: 0.44, dy: 0.44))
        start.press(forDuration: 0.08, thenDragTo: end)
        XCTAssertTrue(paper.hasValue("1", within: 12), paper.label)
        let move = button("tool-select")
        tap(move)
        XCTAssertTrue(move.wait(for: \.isSelected, toEqual: true, timeout: 5))

        let tutor = button("tool-search")
        tap(tutor)
        let minimize = button("chat-minimize")
        let transcript = app.descendants(matching: .any)["chat-transcript"].firstMatch
        let input = app.descendants(matching: .any)["chat-input"].firstMatch
        XCTAssertTrue(minimize.becomesHittable(within: 8))
        XCTAssertTrue(transcript.appears(within: 6))
        let window = app.windows.firstMatch
        let covered = paper.frame.intersection(transcript.frame).intersection(window.frame)
        XCTAssertGreaterThan(covered.width, 300, "Use the wide iPad Tutor panel.")
        XCTAssertGreaterThan(covered.height, 100)
        // SwiftUI can combine a title into its Button. The old minus alone had
        // the exact same accessibility label, but was the same width as Close.
        let close = button("chat-close")
        let more = button("chat-more")
        let scope = button("chat-scope-summary")
        for neighbor in [close, more, scope] {
            XCTAssertTrue(neighbor.becomesHittable(within: 6))
            XCTAssertTrue(minimize.frame.intersection(neighbor.frame).isEmpty)
        }
        XCTAssertEqual(minimize.label, "收起助教")
        XCTAssertGreaterThan(minimize.frame.width, close.frame.width + 12)
        XCTAssertGreaterThanOrEqual(minimize.frame.height, 44)
        XCTAssertTrue(window.frame.insetBy(dx: -1, dy: -1).contains(minimize.frame))

        let prompt = "unsent worksheet fixture"
        tap(input)
        input.typeText(prompt)
        XCTAssertTrue(input.hasValue(prompt, within: 6))
        tap(minimize)
        XCTAssertTrue(minimize.waitForNonExistence(timeout: 6))
        XCTAssertTrue(transcript.waitForNonExistence(timeout: 6))
        XCTAssertTrue(input.waitForNonExistence(timeout: 6))

        // Tap inside the now exposed paper in Move so the fixture is not edited.
        XCTAssertTrue(paper.becomesHittable(within: 6))
        XCTAssertTrue(move.isSelected)
        let point = CGPoint(x: covered.midX, y: covered.midY)
        let bounds = paper.frame
        XCTAssertTrue(bounds.contains(point))
        paper.coordinate(withNormalizedOffset: .zero)
            .withOffset(.init(dx: point.x - bounds.minX, dy: point.y - bounds.minY)).tap()
        XCTAssertTrue(home.hasValue(note.uuidString, within: 6))
        XCTAssertTrue(page.hasValue(pageValue, within: 6))
        XCTAssertTrue(paper.hasValue("1", within: 6))

        tap(tutor)
        XCTAssertTrue(minimize.becomesHittable(within: 6))
        XCTAssertTrue(input.hasValue(prompt, within: 6))
        tap(minimize)
        XCTAssertTrue(input.waitForNonExistence(timeout: 6))
        XCTAssertTrue(home.hasValue(note.uuidString, within: 6))
        XCTAssertTrue(paper.hasValue("1", within: 6))
    }
}
