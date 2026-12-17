import Foundation

/// Owns one browser sheet. Only an immutable URL (or a cancellation) crosses
/// from the system callback; the browser and its continuation stay on MainActor.
@MainActor
final class CloudBrowserAuthorization {
    typealias Reply = @Sendable (URL?) -> Void
    typealias Cancel = @MainActor () -> Void
    typealias Launch = @MainActor (@escaping Reply) throws -> Cancel

    private enum State {
        case idle, waiting(CheckedContinuation<URL, Error>), finished
    }
    private var state: State = .idle
    private var cancelSession: Cancel?

    func response(launch: Launch) async throws -> URL {
        let url: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled, case .idle = state else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                state = .waiting(continuation)
                do {
                    let stop = try launch { [weak self] url in
                        guard let self else { return }
                        Task { @MainActor in self.receive(url) }
                    }
                    // A synchronous identity change while presenting can retire the attempt.
                    if case .waiting = state { cancelSession = stop } else { stop() }
                } catch {
                    take()?.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel() }
        }
        // The callback may win actor ordering after the caller has cancelled.
        try Task.checkCancellation()
        return url
    }

    func cancel() {
        let stop = cancelSession
        let pending = take()
        stop?()
        pending?.resume(throwing: CancellationError())
    }

    private func receive(_ url: URL?) {
        guard let pending = take() else { return }
        if let url { pending.resume(returning: url) }
        else { pending.resume(throwing: CancellationError()) }
    }

    private func take() -> CheckedContinuation<URL, Error>? {
        defer { state = .finished; cancelSession = nil }
        guard case let .waiting(pending) = state else { return nil }
        return pending
    }
}
