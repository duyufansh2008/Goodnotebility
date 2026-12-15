import Foundation
import BackgroundAssets

/// User-initiated speech assets only. The App Group is optional when sideloaded.
/// Each completion owns one continuation. Expiry, SDK errors and cancellation
/// compete for the same entry, so a late event cannot resume another download.
final class SpeechAssetDownload: NSObject, BADownloadManagerDelegate, @unchecked Sendable {
    static let shared = SpeechAssetDownload()
    private struct Transfer {
        let task: BAURLDownload
        let progress: @Sendable (Int64) -> Void
        let result: CheckedContinuation<URL, Error>
    }
    private let queue = DispatchQueue(label: "bar.miles.speech-assets", qos: .utility)
    private var transfers = [String: Transfer]()
    private var timers = [String: DispatchWorkItem]()

    func fetch(_ url: URL, bytes: Int, group: String,
               progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let id = "speech-" + UUID().uuidString
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let cancelled = Task.isCancelled
                queue.async {
                    guard !cancelled else { continuation.resume(throwing: CancellationError()); return }
                    let manager = BADownloadManager.shared
                    manager.delegate = self
                    let task = BAURLDownload(identifier: id, request: URLRequest(url: url), essential: false,
                                             fileSize: bytes, applicationGroupIdentifier: group, priority: .default)
                    self.transfers[id] = Transfer(task: task, progress: progress, result: continuation)
                    do {
                        try manager.startForegroundDownload(task)
                        self.arm(id)
                    } catch { self.finish(id, .failure(error)) }
                }
            }
        } onCancel: {
            self.queue.async { self.stop(id, error: CancellationError()) }
        }
    }

    private func arm(_ id: String) {
        timers.removeValue(forKey: id)?.cancel()
        let timer = DispatchWorkItem { [weak self] in self?.stop(id, error: URLError(.timedOut)) }
        timers[id] = timer
        queue.asyncAfter(deadline: .now() + 90, execute: timer)
    }

    private func stop(_ id: String, error: Error) {
        guard let transfer = transfers[id] else { return }
        try? BADownloadManager.shared.cancel(transfer.task)
        finish(id, .failure(error))
    }

    private func finish(_ id: String, _ result: Result<URL, Error>) {
        timers.removeValue(forKey: id)?.cancel()
        transfers.removeValue(forKey: id)?.result.resume(with: result)
    }

    func download(_ download: BADownload, didWriteBytes bytesWritten: Int64,
                  totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let id = download.identifier
        queue.async {
            guard let transfer = self.transfers[id] else { return }
            self.arm(id)
            transfer.progress(totalBytesWritten)
        }
    }

    func download(_ download: BADownload, finishedWithFileURL fileURL: URL) {
        let id = download.identifier
        queue.async { self.finish(id, .success(fileURL)) }
    }

    func download(_ download: BADownload, failedWithError error: Error) {
        let id = download.identifier
        queue.async { self.finish(id, .failure(error)) }
    }
}
