import XCTest
@testable import MilesWrite

struct TestStateTimeout: LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
}

// Only sample non-sensitive test state here. Keep note contents, paths
// and account identifiers out of diagnostics, even when the fixture is local.
@MainActor
func waitForTestState(_ goal: String, within timeout: Duration, every interval: Duration = .milliseconds(10),
                      observed: @autoclosure () -> String, file: StaticString = #fileID, line: UInt = #line,
                      until ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !ready() {
        try Task.checkCancellation()
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else {
            throw TestStateTimeout(description: "\(file):\(line) timed out waiting for \(goal). Last state: \(observed())")
        }
        try await Task.sleep(for: min(interval, remaining))
    }
}

extension CanvasController {
    func waitForOpeningEnd(within timeout: Duration = .seconds(5),
                           file: StaticString = #fileID, line: UInt = #line) async throws {
        try await waitForTestState("opening to finish", within: timeout,
            observed: "openingReadOnly=\(openingReadOnly), ready=\(ready), status=\(status)",
            file: file, line: line) { !openingReadOnly }
    }

    func waitForInkIdle(file: StaticString = #fileID, line: UInt = #line) async throws {
        try await waitForTestState("PencilKit to settle", within: .seconds(2),
            observed: "inkBusy=\(inkBusy), status=\(status)", file: file, line: line) { !inkBusy }
    }

    func waitForSaveEnd(within timeout: Duration,
                        file: StaticString = #fileID, line: UInt = #line) async throws {
        // Return on failure immediately. Each caller still checks its own expected outcome.
        try await waitForTestState("save to finish", within: timeout, every: .milliseconds(20),
            observed: "status=\(status), inkBusy=\(inkBusy)", file: file, line: line) { status != .pending }
    }
}
