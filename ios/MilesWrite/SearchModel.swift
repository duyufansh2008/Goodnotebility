import CryptoKit
import Foundation

func searchText(_ key: String, _ number: Int? = nil) -> String {
    let text = NSLocalizedString(key, tableName: "Search", comment: "")
    guard let number else { return text }
    return String(format: text, Int32(clamping: number))
}

enum SearchModel: String, CaseIterable {
    case small, medium, vision
    static let initial = SearchModel.small

    // Text-only passes do not create a download task or start an ONNX session.
    static func passes(enabled: Bool, paused: Bool) -> [Bool] {
        enabled && !paused ? [false, true] : [false]
    }

    var title: String {
        switch self {
        case .vision: return "Apple Vision"
        case .small: return "PP-OCRv6 Small · 26 MB"
        case .medium: return "PP-OCRv6 Medium · 82 MB"
        }
    }

    static func checkPower() throws {
        try Task.checkCancellation()
        let process = ProcessInfo.processInfo
        guard !process.isLowPowerModeEnabled, ![.serious, .critical].contains(process.thermalState) else {
            throw CancellationError()
        }
    }
}

enum SearchModelError: LocalizedError {
    case integrity, invalid, unavailable
    var errorDescription: String? {
        switch self {
        case .integrity: return searchText("识别文件校验失败。请重新下载。")
        case .invalid: return searchText("模型输出与字典不匹配，请重新加载。")
        case .unavailable: return searchText("无法下载识别文件。请重试或使用 Apple Vision。")
        }
    }
}

/// Pin the deployment's search-v1 digest as well as the file length. Do not trust a remote
/// manifest to authorize a different ONNX graph. Only the immutable, public model URL is fetched.
struct SearchAsset {
    let name: String, bytes: Int, digest: String

    static let directory = URL.cachesDirectory.appending(path: "MilesWrite-search-v1", directoryHint: .isDirectory)

    var url: URL { Self.directory.appending(path: name) }

    static func suite(_ model: SearchModel) -> [SearchAsset] {
        guard model != .vision else { return [] }
        return [
            SearchAsset(name: model.rawValue + ".json", bytes: 112373,
                        digest: "b50d01361bea9087ccb896a6381c1a8334e2af14ae0f1036571bd06cdc3832bf"),
            SearchAsset(name: "det.onnx", bytes: 4826518,
                        digest: "a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d"),
            model == .small
                ? SearchAsset(name: "small.onnx", bytes: 21159378,
                              digest: "5435fd747c9e0efe15a96d0b378d5bd157e9492ed8fd80edf08f30d02fa24634")
                : SearchAsset(name: "medium.onnx", bytes: 76554979,
                              digest: "9c09abf0957f7968c7586464b7397b84ad2387a0497a351af40e9acc71b673ba")
        ]
    }

    func verified(_ file: URL) throws -> Bool {
        guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == bytes else { return false }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        var hash = SHA256()
        while let chunk = try reader.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try SearchModel.checkPower()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == digest
    }

    static func download(_ model: SearchModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        let files = suite(model)
        let total = files.reduce(0) { $0 + $1.bytes }
        var base = 0
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in files {
            try SearchModel.checkPower()
            if try !file.verified(file.url) {
                let done = base
                try await file.fetch { bytes in progress(Double(done + bytes) / Double(total)) }
            }
            base += file.bytes
            progress(Double(base) / Double(total))
        }
    }

    private func fetch(progress: @escaping @Sendable (Int) -> Void) async throws {
        guard let remote = URL(string: "https://miles.bar/write/search-v1/" + name) else { throw SearchModelError.invalid }
        let part = Self.directory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: part) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 300
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let (events, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        let handler = ModelDownload(target: part, expected: bytes, progress: progress, continuation: continuation)
        let session = URLSession(configuration: config, delegate: handler, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: remote)
        continuation.onTermination = { _ in task.cancel() }
        task.resume()
        for try await _ in events {}
        try SearchModel.checkPower()
        guard try verified(part) else { throw SearchModelError.integrity }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: part)
        } else {
            try FileManager.default.moveItem(at: part, to: url)
        }
    }
}

// URLSession serializes delegate callbacks on its own queue.
private final class ModelDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let target: URL
    let expected: Int
    let progress: @Sendable (Int) -> Void
    let continuation: AsyncThrowingStream<Void, Error>.Continuation
    private var last = 0

    init(target: URL, expected: Int, progress: @escaping @Sendable (Int) -> Void,
         continuation: AsyncThrowingStream<Void, Error>.Continuation) {
        self.target = target
        self.expected = expected
        self.progress = progress
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > expected {
            continuation.finish(throwing: SearchModelError.integrity)
            downloadTask.cancel()
        } else if totalBytesWritten - Int64(last) >= 262144 {
            last = Int(totalBytesWritten)
            progress(last)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { throw SearchModelError.unavailable }
            try FileManager.default.moveItem(at: location, to: target)
        } catch { continuation.finish(throwing: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuation.finish(throwing: error)
    }
}
