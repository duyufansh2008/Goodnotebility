import CryptoKit
import Foundation
import SwiftUI

func searchText(_ key: String, _ number: Int? = nil) -> String {
    let text = NSLocalizedString(key, tableName: "Search", comment: "")
    guard let number else { return text }
    return String(format: text, Int32(clamping: number))
}

enum SearchModel: String, CaseIterable {
    case small, medium, quality, temporal, vision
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
        case .quality: return "PP-OCRv6 " + searchText("增强") + " · 160 MB"
        case .temporal: return searchText("笔迹融合") + " · 27.5 MB"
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

/// Only count files missing from the verified cache. Never treat cached bytes as network traffic.
struct SearchTransfer: Sendable {
    enum Phase: String, Sendable {
        case checking = "正在检查本机模型"
        case downloading = "正在下载识别文件"
        case verifying = "正在校验识别文件"
        case loading = "正在加载本机模型"
    }
    let phase: Phase
    var received = 0
    var total = 0
    var bytesPerSecond: Double = 0
    var sampledAt = ProcessInfo.processInfo.systemUptime

    var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }

    func speed(at time: TimeInterval) -> Double {
        phase == .downloading && time - sampledAt < 2 ? bytesPerSecond : 0
    }

    static func size(_ count: Double) -> String {
        if count >= 1_000_000 { return String(format: "%.2f MB", count / 1_000_000) }
        if count >= 1_000 { return String(format: "%.1f KB", count / 1_000) }
        return "\(Int(count)) B"
    }
}

/// Per-file samples use URLSession's cumulative count and monotonic time, including on slow links.
struct SearchTransferMeter {
    var time = ProcessInfo.processInfo.systemUptime
    private(set) var bytes = 0

    mutating func sample(_ count: Int, at now: TimeInterval) -> Double? {
        let interval = now - time
        guard interval >= 0.25, count > bytes else { return nil }
        let rate = Double(count - bytes) / interval
        bytes = count
        time = now
        return rate
    }
}

struct SearchTransferView: View {
    let transfer: SearchTransfer

    var body: some View {
        if transfer.total > 0 {
            VStack(alignment: .leading, spacing: 7) {
                ProgressView(value: transfer.fraction) {
                    Text(searchText(transfer.phase.rawValue) + " · \(Int(transfer.fraction * 100))%")
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let amount = SearchTransfer.size(Double(transfer.received)) + " / " + SearchTransfer.size(Double(transfer.total))
                    let rate = SearchTransfer.size(transfer.speed(at: ProcessInfo.processInfo.systemUptime))
                    Text(transfer.phase == .downloading ? amount + " · " + rate + "/s" : amount)
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        } else {
            ProgressView(searchText(transfer.phase.rawValue))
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

    // Immutable upstream locations for PaddlePaddle and Miles Write. No board, account,
    // search term or correction ever enters a download request.
    struct Origin {
        let url: URL
        let bytes: Int
        let yamlHash: String?
    }

    var upstream: Origin? {
        let repo: String, revision: String
        switch name {
        case "det.onnx":
            repo = "PP-OCRv5_mobile_det_onnx"
            revision = "e6f4fa85f00e168c862bc462aebca69eef9b3d3d"
        case "medium-det.onnx":
            repo = "PP-OCRv6_medium_det_onnx"
            revision = "61323801669c338b7891481ec7bac61ce31b576a"
        case "small.onnx", "small.json":
            repo = "PP-OCRv6_small_rec_onnx"
            revision = "b8f84f0b80c529de40b4fbb3544b84fa7233a513"
        case "medium.onnx", "medium.json":
            repo = "PP-OCRv6_medium_rec_onnx"
            revision = "50c7eacafc52fa7bcf4194e8cd08e46f8558504b"
        case "hanzi-v1.mwt", "notation-v1.mwt":
            let root = "https://raw.githubusercontent.com/duyufansh2008/milesbar-write/894e77b73d2eb9ab5c887f37b906aa5ab2b18bac/assets/inktext/"
            return Origin(url: URL(string: root + name)!, bytes: bytes, yamlHash: nil)
        default: return nil
        }
        let base = "https://huggingface.co/PaddlePaddle/\(repo)/resolve/\(revision)/inference."
        if name.hasSuffix(".json") {
            let small = name == "small.json"
            return Origin(url: URL(string: base + "yml")!, bytes: small ? 150579 : 150580,
                          yamlHash: small ? "ab078671bb49f06228eadccd34f1bb501e157f7a047095ffb943ba81512c77d1"
                                          : "991b700facf5b50a7de193468207d5f4255b538dde0d312ae3b7c7a9b6873129")
        }
        return Origin(url: URL(string: base + "onnx")!, bytes: bytes, yamlHash: nil)
    }

    static func permitsRedirect(_ url: URL) -> Bool {
        guard url.scheme == "https", let host = url.host?.lowercased(), url.port == nil || url.port == 443,
              url.user == nil, url.password == nil else { return false }
        return host == "huggingface.co" || host.hasSuffix(".cdn.hf.co") || host == "cas-bridge.xethub.hf.co"
    }

    // Decode just this fixed, pre-hashed one-scalar-per-row dictionary. Avoid a
    // general YAML interpreter, then verify the canonical JSON against our old pin.
    static func canonicalDictionary(_ data: Data, hash: String) throws -> Data {
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash,
              let text = String(data: data, encoding: .utf8),
              let marker = text.range(of: "  character_dict:\n") else { throw SearchModelError.integrity }
        var labels = [""]
        for row in text[marker.upperBound...].split(separator: "\n") {
            let bytes = row.utf8
            guard bytes.starts(with: [32, 32, 45, 32]) else { throw SearchModelError.invalid }
            let value = bytes.dropFirst(4)
            let label: String
            if value.first == 39 && value.last == 39 {
                label = String(decoding: value.dropFirst().dropLast(), as: UTF8.self)
                    .replacingOccurrences(of: "''", with: "'")
            } else { label = String(decoding: value, as: UTF8.self) }
            guard label.unicodeScalars.count == 1 else { throw SearchModelError.invalid }
            labels.append(label)
        }
        labels.append(" ")
        guard labels.count == 18710 else { throw SearchModelError.invalid }
        return try JSONSerialization.data(withJSONObject: labels, options: [.withoutEscapingSlashes])
    }

    static func suite(_ model: SearchModel) -> [SearchAsset] {
        guard model != .vision else { return [] }
        let dictionary = SearchAsset(name: model == .small || model == .temporal ? "small.json" : "medium.json", bytes: 112373,
                                     digest: "b50d01361bea9087ccb896a6381c1a8334e2af14ae0f1036571bd06cdc3832bf")
        let mobileDetector = SearchAsset(name: "det.onnx", bytes: 4826518,
                                        digest: "a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d")
        let mediumDetector = SearchAsset(name: "medium-det.onnx", bytes: 62032837,
                                        digest: "eb13b44b25bb36f89528b68720af8a61d9cf381176107f465db1757b65d086e1")
        let small = SearchAsset(name: "small.onnx", bytes: 21159378,
                                digest: "5435fd747c9e0efe15a96d0b378d5bd157e9492ed8fd80edf08f30d02fa24634")
        let medium = SearchAsset(name: "medium.onnx", bytes: 76554979,
                                 digest: "9c09abf0957f7968c7586464b7397b84ad2387a0497a351af40e9acc71b673ba")
        if model == .quality { return [dictionary, mediumDetector, medium, small] }
        if model == .temporal {
            let hanzi = SearchAsset(name: "hanzi-v1.mwt", bytes: 1238609,
                                    digest: "8890a0c7abb91c89e9252fa5ce77adadceb3669ecc207853aa61b888b79c3038")
            let notation = SearchAsset(name: "notation-v1.mwt", bytes: 145422,
                                       digest: "5991806d3c63ca87ef251c0d473906655a96fc3c073f9e3681a90f184b7783d1")
            return [dictionary, mobileDetector, small, hanzi, notation]
        }
        return [dictionary, mobileDetector, model == .small ? small : medium]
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

    static func download(_ model: SearchModel, progress: @escaping @Sendable (SearchTransfer) -> Void) async throws {
        guard model != .vision else { return }
        progress(SearchTransfer(phase: .checking))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = try suite(model).filter { try !$0.verified($0.url) }
        var total = files.reduce(0) { $0 + ($1.upstream?.bytes ?? $1.bytes) }
        var base = 0
        for file in files {
            try SearchModel.checkPower()
            if let origin = file.upstream {
                do {
                    try await file.fetch(origin: origin, base: base, total: total, progress: progress)
                    base += origin.bytes
                    continue
                } catch is CancellationError { throw CancellationError() }
                catch {
                    try SearchModel.checkPower()
                    // A CDN/network/integrity failure can retry only the same
                    // pinned asset from the original first-party mirror.
                    guard error is URLError || error is SearchModelError else { throw error }
                    total += file.bytes - origin.bytes
                }
            }
            try await file.fetch(origin: nil, base: base, total: total, progress: progress)
            base += file.bytes
        }
    }

    private func fetch(origin: Origin?, base: Int, total: Int,
                       progress: @escaping @Sendable (SearchTransfer) -> Void) async throws {
        guard let remote = origin?.url ?? URL(string: "https://miles.bar/write/search-v1/" + name) else {
            throw SearchModelError.invalid
        }
        let expected = origin?.bytes ?? bytes
        let part = Self.directory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: part) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 300
        config.timeoutIntervalForRequest = origin == nil ? 45 : 15
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let (events, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        let handler = ModelDownload(target: part, expected: expected, upstream: origin != nil, progress: { count, rate in
            progress(SearchTransfer(phase: .downloading, received: base + count, total: total, bytesPerSecond: rate))
        }, continuation: continuation)
        let session = URLSession(configuration: config, delegate: handler, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.downloadTask(with: remote)
        continuation.onTermination = { _ in task.cancel() }
        progress(SearchTransfer(phase: .downloading, received: base, total: total))
        task.resume()
        for try await _ in events {}
        try SearchModel.checkPower()
        let size = try part.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size == expected else { throw SearchModelError.integrity }
        progress(SearchTransfer(phase: .verifying, received: base + expected, total: total))
        if let hash = origin?.yamlHash {
            let converted = try Self.canonicalDictionary(Data(contentsOf: part), hash: hash)
            try converted.write(to: part, options: .atomic)
        }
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
    let progress: @Sendable (Int, Double) -> Void
    let continuation: AsyncThrowingStream<Void, Error>.Continuation
    private var meter = SearchTransferMeter()
    private let upstream: Bool
    private var redirects = 0

    init(target: URL, expected: Int, upstream: Bool, progress: @escaping @Sendable (Int, Double) -> Void,
         continuation: AsyncThrowingStream<Void, Error>.Continuation) {
        self.target = target
        self.expected = expected
        self.upstream = upstream
        self.progress = progress
        self.continuation = continuation
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard upstream, redirects <= 4, let url = request.url, SearchAsset.permitsRedirect(url) else {
            completionHandler(nil)
            return
        }
        completionHandler(URLRequest(url: url))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > expected {
            continuation.finish(throwing: SearchModelError.integrity)
            downloadTask.cancel()
        } else if let rate = meter.sample(Int(totalBytesWritten), at: ProcessInfo.processInfo.systemUptime) {
            progress(Int(totalBytesWritten), rate)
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
