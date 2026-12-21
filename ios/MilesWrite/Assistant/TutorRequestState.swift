import Foundation
import Observation

/// A single operation owns progress and cancellation for one panel.
/// Retries keep their original input, route and evidence through TutorDelivery.
@MainActor @Observable
final class TutorRequestState {
    @ObservationIgnored private var task: Task<Void, Never>?
    private(set) var id: UUID?
    private var delivery = TutorDelivery()

    var isRunning: Bool { id != nil }
    var pending: TutorInput? { delivery.pending }
    var retry: TutorInput? { delivery.retry }
    var status = ""
    var partial = ""
    private(set) var interrupted = ""
    @ObservationIgnored var citations = TutorCitationHistory()

    func begin(_ input: TutorInput) -> Bool {
        guard !isRunning, delivery.begin(input) else { return false }
        interrupted = ""
        partial = ""
        return true
    }

    func complete(_ id: UUID) {
        delivery.complete(id)
    }

    func restoreRetry(_ value: TutorInput?) {
        delivery.retry = value
        interrupted = ""
    }

    func reset() {
        invalidate()
        delivery = TutorDelivery()
        interrupted = ""
        partial = ""
        citations = TutorCitationHistory()
    }

    func cancel(hasDraft: Bool) -> TutorInput? {
        invalidate()
        interrupt()
        return delivery.cancel(hasDraft: hasDraft || !interrupted.isEmpty)
    }

    private func invalidate() {
        id = nil
        task?.cancel()
        task = nil
        status = ""
    }

    private func interrupt() {
        if !partial.isEmpty { interrupted = partial }
        partial = ""
    }

    func start(_ title: String, active: @escaping @MainActor () -> Bool,
               action: @escaping @MainActor () async throws -> Void,
               failed: @escaping @MainActor (Error) -> Void) {
        guard !isRunning else { return }
        let token = UUID()
        id = token
        status = title
        task = Task { @MainActor in
            defer {
                if id == token {
                    task = nil
                    status = ""
                    id = nil
                }
            }
            do {
                try Task.checkCancellation()
                guard id == token, active() else { throw CloudFailure.identity }
                try await action()
            } catch {
                guard id == token, !Task.isCancelled else { return }
                // A stale failure must not expose the old input or partial answer
                // as a retry while the new workspace is being presented.
                guard active() else { reset(); return }
                delivery.fail()
                interrupt()
                failed(error)
            }
        }
    }
}
