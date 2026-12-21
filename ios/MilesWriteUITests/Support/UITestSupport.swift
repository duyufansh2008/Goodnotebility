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
// Probe positive states immediately, then let XCTest synchronize transitions.
// Keep disappearance checks and gesture completion waits independent.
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

    @MainActor
    func becomesHittable(within timeout: TimeInterval) -> Bool {
        (exists && isHittable) || wait(for: \.isHittable, toEqual: true, timeout: timeout)
    }

    @MainActor
    func becomesEnabled(within timeout: TimeInterval) -> Bool {
        (exists && isEnabled) || wait(for: \.isEnabled, toEqual: true, timeout: timeout)
    }
}
