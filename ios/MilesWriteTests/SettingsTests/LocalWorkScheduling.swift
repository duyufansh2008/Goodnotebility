import XCTest
import SwiftUI
@testable import MilesWrite

extension SettingsTests {
    @MainActor
    func testFrameHistoryWrapsInTimeOrderAndInputSamplingIsOptIn() {
        XCTAssertTrue(FrameMonitor.tail([], next: 0).isEmpty)
        XCTAssertEqual(FrameMonitor.tail([1, 2, 3], next: 0), [1, 2, 3])
        let ring = (0..<1200).map { Double($0) }
        XCTAssertEqual(FrameMonitor.tail(ring, next: 10), Array(ring.suffix(50)) + Array(ring.prefix(10)))
        let monitor = FrameMonitor()
        monitor.recordInput(0.005)
        XCTAssertTrue(monitor.inputSamples.isEmpty)
        monitor.enabled = true
        for _ in 0..<1250 { monitor.recordInput(0.001) }
        monitor.recordInput(.infinity)
        XCTAssertEqual(monitor.inputSamples.count, 1200)
        XCTAssertEqual(SettingsSample(monitor.inputSamples).p95, 0.001, accuracy: 0.00001)
        monitor.reset()
        XCTAssertTrue(monitor.inputSamples.isEmpty)
    }

    func testAutomaticIndexPriorityCapsInteractiveWorkWithoutRaisingBackgroundWork() {
        XCTAssertEqual(LocalWorkScheduler.automaticIndexPriority(inheriting: .userInitiated), .utility)
        XCTAssertEqual(LocalWorkScheduler.automaticIndexPriority(inheriting: .medium), .utility)
        XCTAssertEqual(LocalWorkScheduler.automaticIndexPriority(inheriting: .utility), .utility)
        XCTAssertEqual(LocalWorkScheduler.automaticIndexPriority(inheriting: .background), .background)
    }

    @MainActor
    func testSpeculativeWorkYieldsWithoutDisablingVisibleRefinement() {
        typealias Load = LocalWorkScheduler.Load
        let constraints: [WritableKeyPath<Load, Bool>] = [
            \.writing, \.capturing, \.speech, \.warm, \.hot, \.lowPower, \.recovering
        ]
        for pressure in constraints {
            var state = Load()
            state[keyPath: pressure] = true
            XCTAssertTrue(state.shouldWait(.prefetch))
            state[keyPath: pressure] = false
            XCTAssertFalse(state.shouldWait(.prefetch))
        }
        for pressure in [\Load.warm, \Load.lowPower, \Load.capturing, \Load.speech] {
            var state = Load()
            state[keyPath: pressure] = true
            XCTAssertFalse(state.shouldWait(.thumbnail))
        }
        XCTAssertLessThan(LocalWorkScheduler.delay(for: .indexing), LocalWorkScheduler.delay(for: .prefetch))
    }

    @MainActor
    func testAutomaticNotebookBudgetDoesNotReleaseItsOwnerWhenAWaiterCancels() async throws {
        let scheduler = LocalWorkScheduler()
        let entered = AsyncStream<Void>.makeStream()
        let finish = AsyncStream<Void>.makeStream()
        var order = [String]()
        let first = Task {
            try await scheduler.withAutomaticNotebook {
                order.append("first")
                entered.continuation.finish()
                for await _ in finish.stream {}
                order.append("finished")
            }
        }
        for await _ in entered.stream {}
        let queued = AsyncStream<Void>.makeStream()
        let second = Task {
            queued.continuation.finish()
            try await scheduler.withAutomaticNotebook { order.append("cancelled") }
        }
        for await _ in queued.stream {}
        let lastQueued = AsyncStream<Void>.makeStream()
        let last = Task {
            lastQueued.continuation.finish()
            try await scheduler.withAutomaticNotebook { order.append("last") }
        }
        for await _ in lastQueued.stream {}
        second.cancel()
        do { try await second.value; XCTFail("Cancelled optional extraction must not run") }
        catch is CancellationError {}
        XCTAssertEqual(order, ["first"])
        finish.continuation.finish()
        try await first.value
        try await last.value
        XCTAssertEqual(order, ["first", "finished", "last"])
    }

    @MainActor
    func testFailedAutomaticNotebookReturnsTheBudget() async throws {
        let scheduler = LocalWorkScheduler()
        enum Expected: Error { case failure }
        do {
            try await scheduler.withAutomaticNotebook { throw Expected.failure }
            XCTFail("Must preserve the failure")
        } catch Expected.failure {}
        var admitted = false
        try await scheduler.withAutomaticNotebook { admitted = true }
        XCTAssertTrue(admitted)
    }

    @MainActor
    func testCooperativeWorkPriorities() async throws {
        var state = LocalWorkScheduler.Load()
        XCTAssertFalse(state.shouldWait(.recognition))
        state.writing = true
        XCTAssertTrue(state.shouldWait(.shelf))
        XCTAssertTrue(state.shouldWait(.thumbnail))
        XCTAssertTrue(state.shouldWait(.recordedSpeech))
        XCTAssertTrue(state.shouldWait(.indexing))
        XCTAssertTrue(state.shouldWait(.practice))
        XCTAssertTrue(state.shouldWait(.summary))
        XCTAssertTrue(state.shouldWait(.recognition))
        state.writing = false
        state.speech = true
        XCTAssertTrue(state.suspendOCR)
        XCTAssertFalse(state.shouldWait(.recordedSpeech))
        state.speech = false
        state.capturing = true
        XCTAssertTrue(state.shouldWait(.indexing))
        state.capturing = false
        state.lowPower = true
        XCTAssertTrue(state.suspendOCR)
        state.lowPower = false
        state.hot = true
        XCTAssertTrue(state.shouldWait(.shelf))
        XCTAssertTrue(state.shouldWait(.recordedSpeech))
        XCTAssertTrue(state.shouldWait(.summary))
        XCTAssertTrue(state.suspendOCR)
        state.hot = false
        state.recovering = true
        XCTAssertTrue(state.shouldWait(.recordedSpeech))
        let scheduler = LocalWorkScheduler()
        try await scheduler.beginSpeech(live: true)
        defer { scheduler.endSpeech() }
        do {
            try await scheduler.checkpoint(.recognition)
            XCTFail("Recognition must release the model during speech")
        } catch is CancellationError {}
        let waiting = Task { try await scheduler.checkpoint(.summary) }
        waiting.cancel()
        do { try await waiting.value; XCTFail("A cancelled summary must not start") }
        catch is CancellationError {}
    }

    @MainActor
    func testResumePriorityAndDelayedPresentationAfterReset() {
        XCTAssertLessThan(LocalWorkScheduler.delay(for: .thumbnail), LocalWorkScheduler.delay(for: .indexing))
        XCTAssertLessThan(LocalWorkScheduler.delay(for: .recognition), LocalWorkScheduler.delay(for: .practice))
        let monitor = FrameMonitor()
        monitor.enabled = true
        let epoch = monitor.sampleEpoch
        monitor.presentedMetalFrame(after: 0.012, epoch: epoch)
        XCTAssertEqual(monitor.presentationSamples, [0.012])
        monitor.reset()
        monitor.presentedMetalFrame(after: 0.020, epoch: epoch)
        XCTAssertTrue(monitor.presentationSamples.isEmpty)
    }
}
