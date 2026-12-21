import XCTest

extension XCTestCase {
    @MainActor
    func attachPreview(_ app: XCUIApplication, _ name: String) {
        guard ProcessInfo.processInfo.environment["MILESWRITE_PREVIEWS"] == "1" else { return }
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}

// XCTest's first polling interval can cost a second even for a visible control.
// Probe the expected state immediately, then let XCTest synchronize transitions.
extension XCUIElement {
    @MainActor
    func hasValue(_ expected: String, within timeout: TimeInterval) -> Bool {
        if exists, value as? String == expected { return true }
        let check = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: self)
        return XCTWaiter.wait(for: [check], timeout: timeout) == .completed
    }

    @MainActor
    func appears(within timeout: TimeInterval) -> Bool {
        exists || waitForExistence(timeout: timeout)
    }

    // Only for a previously visible control after an explicit dismissal.
    // Keep separate waits for gestures, system sheets and absence assertions.
    @MainActor
    func disappearsAfterInteraction(within timeout: TimeInterval) -> Bool {
        !exists || waitForNonExistence(timeout: timeout)
    }

    @MainActor
    func becomesHittable(within timeout: TimeInterval) -> Bool {
        (exists && isHittable) || wait(for: \.isHittable, toEqual: true, timeout: timeout)
    }

    @MainActor
    func becomesEnabled(within timeout: TimeInterval) -> Bool {
        (exists && isEnabled) || wait(for: \.isEnabled, toEqual: true, timeout: timeout)
    }
}
